"""Tests for ci/release_dry_run.sh, the pull-request rehearsal of the end of release.yml.

The rehearsal runs the "Assemble release directory" and "Build update manifest"
steps of the real .github/workflows/release.yml, then checks the result and runs
publish_release.sh against a stand-in for gh. These tests check that it passes on a
healthy build, that it fails when a step of the release path is broken, that it copes
with a game that customises release.yml, and that ci.yml and release.yml still agree
about what is exported.

    python3 -B -m unittest discover -s ci/tests -v
"""

from __future__ import annotations

import json
import pathlib
import re
import unittest

from test_release_scripts import Sandbox

REPO = pathlib.Path(__file__).resolve().parent.parent.parent

# new_game.sh renames the game, so an un-renamed version.json is the template itself. The
# template's own workflows are held to the checks below; a game's are its own business, and
# a check that cannot apply to them is skipped, not failed: ci/ is synced into games and
# overwritten, so a game could not fix a test that broke its pull requests.
try:
    IS_TEMPLATE = json.loads((REPO / "version.json").read_text(encoding="utf-8")).get("game_name") == "Launcher Demo"
except (OSError, ValueError):
    IS_TEMPLATE = False

ENV = {
    "TAG": "v0.1.0+3", "VERSION_NAME": "0.1.0", "GAME_NAME": "Launcher Demo",
    "APK_NAME": "launcher-demo.apk", "EXE_NAME": "LauncherDemo.exe",
    "BINARY_VERSION": "7", "CONTENT_VERSION": "3", "COMMIT": "abcdef12",
    "GITHUB_REPOSITORY": "me/game",
}

# A reference release workflow, embedded so these tests do not depend on the game's own
# release.yml (which a game is free to change). It holds the two steps the rehearsal
# executes and the publish step it mirrors, copied from the template's release.yml.
FIXTURE_WORKFLOW = r"""name: Release

on:
  push:
    branches: [main]

jobs:
  release:
    runs-on: ubuntu-latest
    steps:
      - name: Check out
        uses: actions/checkout@v7

      - name: Assemble release directory
        run: |
          mkdir -p build/release
          cp build/android/${{ steps.version.outputs.apk_name }} build/release/
          # The executable, and a zip of it with whatever the export left beside it, such
          # as a GDExtension's libraries (#140).
          python3 -I ci/package_app_build.py --platform windows --export-dir build/windows \
            --executable "${{ steps.version.outputs.exe_name }}" --release-dir build/release
          if [[ -f "build/linux/${{ steps.version.outputs.linux_name }}" ]]; then
            python3 -I ci/package_app_build.py --platform linux --export-dir build/linux \
              --executable "${{ steps.version.outputs.linux_name }}" --release-dir build/release
          fi
          cp build/content/content-android.pck build/release/
          cp build/content/content-desktop.pck build/release/

      - name: Build update manifest
        run: |
          LINUX_APP=()
          if [[ -f "build/release/${{ steps.version.outputs.linux_name }}" ]]; then
            LINUX_APP=(--artifact "binary:linux:build/release/${{ steps.version.outputs.linux_name }}")
          fi
          python3 -I ci/make_manifest.py \
            --changes-file build/notes/changes.json \
            --previous-manifest build/notes/previous.json \
            --repo "${RELEASE_REPO}" \
            --version-name "${{ steps.version.outputs.version_name }}" \
            --binary-version "${{ steps.version.outputs.binary_version }}" \
            --content-version "${{ steps.version.outputs.content_version }}" \
            --commit "${{ steps.version.outputs.commit }}" \
            --tag "${{ steps.version.outputs.tag }}" \
            --artifact "binary:android:build/release/${{ steps.version.outputs.apk_name }}" \
            --artifact "binary:windows:build/release/${{ steps.version.outputs.exe_name }}" \
            --artifact "content:android:build/release/content-android.pck" \
            --artifact "content:windows:build/release/content-desktop.pck" \
            --artifact "content:linux:build/release/content-desktop.pck" \
            --artifact "content:macos:build/release/content-desktop.pck" \
            ${LINUX_APP[@]+"${LINUX_APP[@]}"} \
            --out build/release/manifest.json

      - name: Publish release
        env:
          # github.token can write only to this repository; RELEASE_TOKEN is the
          # one that reaches a separate RELEASE_REPO.
          GH_TOKEN: ${{ vars.RELEASE_REPO && vars.RELEASE_REPO != github.repository && secrets.RELEASE_TOKEN || github.token }}
          TAG: ${{ steps.version.outputs.tag }}
          VERSION_NAME: ${{ steps.version.outputs.version_name }}
          GAME_NAME: ${{ steps.version.outputs.game_name }}
          APK_NAME: ${{ steps.version.outputs.apk_name }}
          EXE_NAME: ${{ steps.version.outputs.exe_name }}
          LINUX_NAME: ${{ steps.version.outputs.linux_name }}
          BINARY_VERSION: ${{ steps.version.outputs.binary_version }}
          CONTENT_VERSION: ${{ steps.version.outputs.content_version }}
          SIGNING_KIND: ${{ steps.keystore.outputs.kind }}
        run: bash ci/publish_release.sh
"""

ASSEMBLE_EXE = ('          python3 -I ci/package_app_build.py --platform windows --export-dir build/windows \\\n'
                '            --executable "${{ steps.version.outputs.exe_name }}" --release-dir build/release\n')
MANIFEST_MACOS = '            --artifact "content:macos:build/release/content-desktop.pck" \\\n'


class Rehearsal(Sandbox):
    SCRIPTS = ("release_dry_run.sh", "publish_release.sh", "make_manifest.py", "package_app_build.py")

    def setUp(self):
        super().setUp()
        self.skip_without_gnu_tools()
        self.commit("Add the first thing", {"README.md": "x"})
        self.commit("Fix the second thing")
        workflows = self.root / ".github" / "workflows"
        workflows.mkdir(parents=True)
        (workflows / "release.yml").write_text(FIXTURE_WORKFLOW, encoding="utf-8")
        for path, data in {
            "build/android/launcher-demo.apk": b"apk bytes",
            "build/windows/LauncherDemo.exe": b"exe bytes",
            "build/content/content-android.pck": b"android pack",
            "build/content/content-desktop.pck": b"desktop pack",
        }.items():
            full = self.root / path
            full.parent.mkdir(parents=True, exist_ok=True)
            full.write_bytes(data)
        notes = self.root / "build" / "notes"
        notes.mkdir(parents=True)
        (notes / "changes.json").write_text(json.dumps(["Fix the second thing", "Add the first thing"]), encoding="utf-8")
        self.out = self.root / "build" / "release"

    def rehearse(self, **env):
        merged = dict(ENV)
        merged.update(env)
        return self.run_script("release_dry_run.sh", **merged)

    def break_file(self, relative, old, new):
        path = self.root / relative
        text = path.read_text(encoding="utf-8")
        self.assertEqual(text.count(old), 1, old)
        path.write_text(text.replace(old, new), encoding="utf-8")

    def break_workflow(self, old, new):
        self.break_file(".github/workflows/release.yml", old, new)

    # -- a healthy build passes -------------------------------------------
    def test_a_healthy_build_passes_and_publishes_nothing(self):
        result = self.rehearse()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("--- release.yml step: Assemble release directory ---", result.stdout)
        self.assertIn("--- release.yml step: Build update manifest ---", result.stdout)
        self.assertIn("manifest.json is consistent with the 6 artifact entries", result.stdout)
        self.assertIn("asked for a latest release with 6 assets", result.stdout)
        self.assertIn("Release rehearsal passed for v0.1.0+3: nothing was published.", result.stdout)
        self.assertEqual(sorted(p.name for p in self.out.iterdir()), sorted([
            "LauncherDemo.exe", "SHA256SUMS", "content-android.pck", "content-desktop.pck",
            "launcher-demo.apk", "manifest.json"]))
        self.assertFalse(self.gh_log.exists(), "the real gh must never be reached")

    def test_what_a_release_says_in_its_run_summary_is_not_said_by_a_rehearsal(self):
        (self.root / "ci" / "check_app_side.py").write_text(
            "import os\nprint('CHECKED [%s]' % os.environ['GITHUB_STEP_SUMMARY'])\n", encoding="utf-8")
        result = self.rehearse(GITHUB_STEP_SUMMARY=str(self.root / "summary.md"))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("    | CHECKED []", result.stdout)

    # -- desktop app builds with files beside the executable (#140) ---------
    def add_desktop_files(self):
        (self.root / "build" / "windows" / "libfoo.windows.x86_64.dll").write_bytes(b"windows library")
        (self.root / "build" / "windows" / "deps").mkdir()
        (self.root / "build" / "windows" / "deps" / "dep.dll").write_bytes(b"dependency")
        (self.root / "build" / "linux").mkdir()
        (self.root / "build" / "linux" / "LauncherDemo.x86_64").write_bytes(b"linux binary")
        (self.root / "build" / "linux" / "libfoo.linux.x86_64.so").write_bytes(b"linux library")

    def test_a_linux_build_and_libraries_are_published_zipped_and_listed(self):
        self.add_desktop_files()
        result = self.rehearse()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(sorted(p.name for p in self.out.iterdir()), sorted([
            "LauncherDemo.exe", "LauncherDemo-windows.zip", "LauncherDemo.x86_64", "LauncherDemo-linux.zip",
            "SHA256SUMS", "content-android.pck", "content-desktop.pck", "launcher-demo.apk", "manifest.json"]))
        manifest = json.loads((self.out / "manifest.json").read_text(encoding="utf-8"))
        windows = manifest["artifacts"]["binary"]["windows"]
        self.assertEqual(windows["package"]["file"], "LauncherDemo-windows.zip")
        self.assertEqual([f["path"] for f in windows["files"]], ["deps/dep.dll", "libfoo.windows.x86_64.dll"])
        linux = manifest["artifacts"]["binary"]["linux"]
        self.assertEqual(linux["file"], "LauncherDemo.x86_64")
        self.assertEqual([f["path"] for f in linux["files"]], ["libfoo.linux.x86_64.so"])
        # The rehearsal itself fails when the notes do not link each zip.
        self.assertIn("asked for a latest release with 9 assets", result.stdout)
        self.assertNotIn("that this release would not publish", result.stdout)

    def test_a_release_yml_from_before_140_still_rehearses(self):
        # ci/ is synced into a game; .github/workflows/ is copied by hand, later. Its old
        # steps copy the executable alone and name no Linux build, and must still pass.
        workflow = self.root / ".github" / "workflows" / "release.yml"
        text = workflow.read_text(encoding="utf-8")
        start = text.index("          # The executable, and a zip")
        end = text.index("          cp build/content/content-android.pck")
        text = text[:start] + "          cp build/windows/${{ steps.version.outputs.exe_name }} build/release/\n" + text[end:]
        start = text.index("          LINUX_APP=()")
        end = text.index("          python3 -I ci/make_manifest.py")
        text = text[:start] + text[end:]
        text = text.replace('            ${LINUX_APP[@]+"${LINUX_APP[@]}"} \\\n', "")
        text = text.replace("          LINUX_NAME: ${{ steps.version.outputs.linux_name }}\n", "")
        self.assertNotIn("linux_name", text)
        self.assertNotIn("package_app_build", text)
        workflow.write_text(text, encoding="utf-8")
        self.add_desktop_files()
        result = self.rehearse()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        manifest = json.loads((self.out / "manifest.json").read_text(encoding="utf-8"))
        windows = manifest["artifacts"]["binary"]["windows"]
        self.assertEqual(windows["files"], [])
        self.assertNotIn("package", windows)
        self.assertNotIn("linux", manifest["artifacts"]["binary"])
        self.assertIn("asked for a latest release with 6 assets", result.stdout)
        # It passes, but says the libraries beside the executable would not ship.
        self.assertIn("::warning::build/windows holds files beside LauncherDemo.exe", result.stdout)

    def test_a_linux_build_alone_is_linked_as_its_executable(self):
        (self.root / "build" / "linux").mkdir()
        (self.root / "build" / "linux" / "LauncherDemo.x86_64").write_bytes(b"linux binary")
        result = self.rehearse()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        manifest = json.loads((self.out / "manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["artifacts"]["binary"]["linux"]["files"], [])
        self.assertIn("asked for a latest release with 7 assets", result.stdout)

    def test_notes_that_do_not_link_the_zip_fail_the_check(self):
        self.add_desktop_files()
        self.break_file("ci/publish_release.sh", 'if [[ -f "$RELEASE_DIR/$WINDOWS_ZIP" ]]; then', "if false; then")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("do not link LauncherDemo-windows.zip", result.stderr)

    def test_a_manifest_whose_files_are_not_what_the_zip_holds_fails_the_check(self):
        self.add_desktop_files()
        self.break_file("ci/make_manifest.py", 'entry["files"] = sorted(files, key=lambda item: item["path"])',
                        'entry["files"] = sorted(files, key=lambda item: item["path"])[1:]')
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("are not what LauncherDemo-windows.zip holds", result.stderr)

    def test_a_package_with_the_wrong_hash_fails_the_check(self):
        self.add_desktop_files()
        self.break_file("ci/make_manifest.py", '"sha256": sha256_of(zip_path),', '"sha256": "0" * 64,')
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("package sha256 does not match", result.stderr)

    def test_a_zip_the_manifest_does_not_name_fails_the_check(self):
        self.add_desktop_files()
        self.break_file("ci/make_manifest.py", "    if not zip_path.is_file():\n", "    if True:\n")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("has no package, but LauncherDemo-windows.zip is in the release directory", result.stderr)

    def test_publish_output_is_marked_so_it_cannot_be_read_as_a_real_publish(self):
        result = self.rehearse()
        self.assertIn("nothing below was published", result.stdout)
        published = [line for line in result.stdout.splitlines() if "Published v0.1.0+3" in line]
        self.assertEqual(len(published), 1)
        self.assertTrue(published[0].startswith("    | "), published[0])

    def test_the_manifest_it_builds_is_the_one_the_app_reads(self):
        self.rehearse()
        manifest = json.loads((self.out / "manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(sorted(manifest["artifacts"]["binary"]), ["android", "windows"])
        self.assertEqual(sorted(manifest["artifacts"]["content"]), ["android", "linux", "macos", "windows"])
        self.assertEqual(manifest["release_tag"], "v0.1.0+3")

    def test_a_branch_build_is_rehearsed_as_a_prerelease(self):
        result = self.rehearse(TAG="branch-dev", RELEASE_BRANCH="dev")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("asked for a prerelease release with 6 assets", result.stdout)

    def test_a_stale_output_directory_is_cleared_first(self):
        self.out.mkdir(parents=True)
        (self.out / "left-over.bin").write_bytes(b"old")
        result = self.rehearse()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((self.out / "left-over.bin").exists())

    def test_it_can_be_run_twice(self):
        self.assertEqual(self.rehearse().returncode, 0)
        self.assertEqual(self.rehearse().returncode, 0)

    # -- a game that customises release.yml is rehearsed as it is ---------
    def test_a_game_that_publishes_more_is_still_checked_and_passes(self):
        (self.root / "build" / "linux").mkdir()
        (self.root / "build" / "linux" / "game.x86_64").write_bytes(b"linux binary")
        self.break_workflow(ASSEMBLE_EXE, ASSEMBLE_EXE + "          cp build/linux/game.x86_64 build/release/\n")
        self.break_workflow(MANIFEST_MACOS, MANIFEST_MACOS + '            --artifact "binary:linux:build/release/game.x86_64" \\\n')
        result = self.rehearse()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("with the 7 artifact entries", result.stdout.replace("manifest.json is consistent ", ""))
        self.assertIn("with 7 assets", result.stdout)

    def test_an_extra_entry_with_a_wrong_hash_is_caught_too(self):
        (self.root / "build" / "linux").mkdir()
        (self.root / "build" / "linux" / "game.x86_64").write_bytes(b"linux binary")
        self.break_workflow(ASSEMBLE_EXE, ASSEMBLE_EXE + "          cp build/linux/game.x86_64 build/release/\n")
        self.break_workflow(MANIFEST_MACOS, MANIFEST_MACOS + '            --artifact "binary:linux:build/release/game.x86_64" \\\n')
        self.break_file("ci/make_manifest.py", "digest.update(chunk)", "digest.update(chunk[:-1])")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("binary:linux sha256 does not match", result.stderr)

    # -- a broken release path fails --------------------------------------
    def test_a_missing_export_fails_and_is_named(self):
        for path in ("build/android/launcher-demo.apk", "build/windows/LauncherDemo.exe",
                     "build/content/content-android.pck", "build/content/content-desktop.pck"):
            with self.subTest(path=path):
                full = self.root / path
                original = full.read_bytes()
                full.unlink()
                result = self.rehearse()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(path, result.stderr)
                full.write_bytes(original)

    def test_an_empty_export_fails_and_is_named(self):
        sources = {"launcher-demo.apk": "build/android", "LauncherDemo.exe": "build/windows",
                   "content-android.pck": "build/content", "content-desktop.pck": "build/content"}
        for name, folder in sources.items():
            with self.subTest(name=name):
                path = self.root / folder / name
                original = path.read_bytes()
                self.assertTrue(original, "the fixture itself must not be empty")
                path.write_bytes(b"")
                result = self.rehearse()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("would be published empty", result.stderr)
                self.assertIn(name, result.stderr)
                path.write_bytes(original)

    def test_each_required_variable_is_checked(self):
        for name in ENV:
            with self.subTest(missing=name):
                result = self.rehearse(**{name: ""})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(name + " must be set", result.stderr)

    def test_a_manifest_with_the_wrong_hash_fails_the_check(self):
        self.break_file("ci/make_manifest.py", "digest.update(chunk)", "digest.update(chunk[:-1])")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("manifest check:", result.stderr)
        self.assertIn("sha256 does not match", result.stderr)

    def test_a_manifest_url_that_is_not_pinned_to_the_tag_fails_the_check(self):
        self.break_file("ci/make_manifest.py", "releases/download/", "releases/latest/download/")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("url is", result.stderr)

    def test_a_manifest_for_another_tag_fails_the_check(self):
        self.break_file("ci/make_manifest.py", '"release_tag": args.tag', '"release_tag": "v9.9.9+9"')
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("release_tag is", result.stderr)

    def test_a_wrong_size_fails_the_check(self):
        self.break_file("ci/make_manifest.py", '"size": path.stat().st_size', '"size": path.stat().st_size + 1')
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("size does not match", result.stderr)

    def test_a_platform_the_updater_asks_for_must_be_in_the_manifest(self):
        self.break_workflow(MANIFEST_MACOS, "")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("content:macos is missing from the manifest", result.stderr)

    def test_the_binaries_must_be_listed_under_the_names_the_app_downloads(self):
        self.break_workflow('--artifact "binary:windows:build/release/${{ steps.version.outputs.exe_name }}"',
                            '--artifact "binary:windows:build/release/${{ steps.version.outputs.apk_name }}"')
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("binary:windows names file", result.stderr)

    def test_an_empty_changelog_fails_the_check(self):
        self.break_file("ci/make_manifest.py", "return [entry] + history[: MAX_CHANGELOG_ENTRIES - 1]", "return []")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("changelog is empty", result.stderr)

    def test_a_changelog_whose_newest_entry_is_not_this_build_fails_the_check(self):
        self.break_file("ci/make_manifest.py", "return [entry] + history[: MAX_CHANGELOG_ENTRIES - 1]",
                        "return [dict(entry, content_version=99)]")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("the newest changelog entry is not this build", result.stderr)

    def test_a_publish_script_that_stops_marking_the_release_latest_fails_the_check(self):
        self.break_file("ci/publish_release.sh", "RELEASE_FLAGS=(--latest)", "RELEASE_FLAGS=()")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("publish check:", result.stderr)

    def test_a_branch_build_that_would_become_latest_fails_the_check(self):
        self.break_file("ci/publish_release.sh", "RELEASE_FLAGS=(--prerelease)", "RELEASE_FLAGS=(--prerelease --latest)")
        result = self.rehearse(TAG="branch-dev", RELEASE_BRANCH="dev")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("never latest", result.stderr)

    def test_an_asset_the_publish_script_would_leave_out_fails_the_check(self):
        self.break_file("ci/publish_release.sh", 'gh release create "$TAG" "$RELEASE_DIR"/* \\', 'gh release create "$TAG" "$RELEASE_DIR"/*.apk \\')
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("is not among the uploaded assets", result.stderr)

    def test_notes_that_link_the_wrong_place_fail_the_check(self):
        self.break_file("ci/publish_release.sh", 'releases/latest/download"', 'releases/download/oops"')
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("the release notes do not link", result.stderr)

    def test_a_publish_script_that_fails_fails_the_rehearsal(self):
        self.break_file("ci/publish_release.sh", ': "${TAG:?TAG must be set}"', "exit 3")
        self.assertNotEqual(self.rehearse().returncode, 0)

    # -- extraction must never run half a block and call it a pass --------
    def block_of(self, name):
        text = (self.root / ".github" / "workflows" / "release.yml").read_text(encoding="utf-8")
        start = text.index("- name: " + name)
        end = text.index("\n      - ", start + 1)
        return start, end

    def test_a_blank_line_made_of_spaces_does_not_end_the_block(self):
        # YAML reads a short whitespace-only line as empty; the block goes on after it.
        start, end = self.block_of("Build update manifest")
        path = self.root / ".github" / "workflows" / "release.yml"
        text = path.read_text(encoding="utf-8")
        path.write_text(text[:end] + "\n   \n          echo STILL-RUNNING >&2\n          exit 7\n" + text[end:], encoding="utf-8")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0, "the lines after the blank one must run")
        self.assertIn("STILL-RUNNING", result.stderr)

    def test_a_command_after_a_short_blank_line_in_the_assemble_step_runs(self):
        start, end = self.block_of("Assemble release directory")
        path = self.root / ".github" / "workflows" / "release.yml"
        text = path.read_text(encoding="utf-8")
        path.write_text(text[:end] + "\n \n          echo extra > build/release/extra.txt\n" + text[end:], encoding="utf-8")
        result = self.rehearse()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue((self.out / "extra.txt").exists())
        self.assertIn("with 7 assets", result.stdout)

    def test_a_block_that_is_the_last_thing_in_the_file_without_a_newline_is_whole(self):
        path = self.root / ".github" / "workflows" / "release.yml"
        text = path.read_text(encoding="utf-8")
        start = text.index("- name: Build update manifest")
        manifest = text[start:text.index("\n      - ", start)]
        # move the manifest step to the end of the file and drop the trailing newline
        rest = text[:start] + text[text.index("\n      - ", start):]
        path.write_text(rest.rstrip("\n") + "\n\n      " + manifest.rstrip("\n") + "\n          echo LAST-LINE >&2", encoding="utf-8")
        self.assertFalse(path.read_text(encoding="utf-8").endswith("\n"))
        result = self.rehearse()
        self.assertIn("LAST-LINE", result.stderr)

    def test_an_indented_heredoc_in_a_block_works_as_it_does_in_github(self):
        # YAML removes the block's indentation before bash sees it, so a heredoc terminator
        # written at the block's own indent is found; the extraction must do the same.
        self.break_workflow(ASSEMBLE_EXE, ASSEMBLE_EXE + "          cat > build/release/note.txt <<EOF\n          hello\n          EOF\n")
        result = self.rehearse()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.out / "note.txt").read_text(encoding="utf-8"), "hello\n")

    def test_every_block_indicator_that_yaml_allows_without_a_number_is_accepted(self):
        for indicator in ("|-", "|+", "| # a comment", "|-   # a comment"):
            with self.subTest(indicator=indicator):
                path = self.root / ".github" / "workflows" / "release.yml"
                original = path.read_text(encoding="utf-8")
                self.break_workflow("- name: Assemble release directory\n        run: |", "- name: Assemble release directory\n        run: " + indicator)
                self.assertEqual(self.rehearse().returncode, 0)
                path.write_text(original, encoding="utf-8")

    def test_a_step_name_may_be_quoted_either_way_or_followed_by_a_comment(self):
        for written in ("'Build update manifest'", '"Build update manifest"', "Build update manifest  # the manifest"):
            with self.subTest(name=written):
                path = self.root / ".github" / "workflows" / "release.yml"
                original = path.read_text(encoding="utf-8")
                self.break_workflow("- name: Build update manifest", "- name: " + written)
                result = self.rehearse()
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                path.write_text(original, encoding="utf-8")

    def test_a_comment_after_a_step_name_does_not_swallow_the_rest_of_the_file(self):
        # (?:#.*)? under re.S matched to the end of the file and gave "has no run block".
        self.break_workflow("- name: Assemble release directory", "- name: Assemble release directory  # copies")
        self.assertEqual(self.rehearse().returncode, 0)

    def test_the_default_shell_flags_are_e_not_u(self):
        # A command that fails in the middle of a block must stop it, as GitHub's bash -e does.
        self.break_workflow(ASSEMBLE_EXE, ASSEMBLE_EXE + "          false\n          echo AFTER-FALSE >&2\n")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("AFTER-FALSE", result.stderr)

    def test_run_with_a_strip_indicator_is_accepted(self):
        self.break_workflow("- name: Assemble release directory\n        run: |", "- name: Assemble release directory\n        run: |-")
        self.assertEqual(self.rehearse().returncode, 0)

    def test_a_step_name_may_be_quoted(self):
        self.break_workflow("- name: Build update manifest", '- name: "Build update manifest"')
        self.assertEqual(self.rehearse().returncode, 0)

    def test_a_step_whose_name_starts_like_another_is_not_mistaken_for_it(self):
        path = self.root / ".github" / "workflows" / "release.yml"
        text = path.read_text(encoding="utf-8")
        marker = "      - name: Build update manifest\n"
        decoy = "      - name: Build update manifest again\n        run: |\n          echo WRONG-STEP >&2\n          exit 9\n\n"
        path.write_text(text.replace(marker, decoy + marker), encoding="utf-8")
        result = self.rehearse()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("WRONG-STEP", result.stderr)

    def test_a_step_without_a_run_block_does_not_borrow_the_next_steps(self):
        self.break_workflow("      - name: Build update manifest\n        run: |\n",
                            "      - name: Build update manifest\n        uses: actions/x@v1\n\n"
                            "      - id: anonymous\n        run: |\n          exit 9\n\n"
                            "      - name: Orphaned\n        run: |\n")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("step 'Build update manifest'", result.stderr)
        self.assertIn("has no 'run: |' block", result.stderr)

    def test_two_steps_with_the_same_name_are_refused(self):
        path = self.root / ".github" / "workflows" / "release.yml"
        text = path.read_text(encoding="utf-8")
        marker = "      - name: Build update manifest\n"
        path.write_text(text.replace(marker, marker.replace("manifest", "manifest") + "        run: |\n          true\n\n" + marker), encoding="utf-8")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("has 2 steps named 'Build update manifest'", result.stderr)

    # -- more of what the rehearsal must catch ----------------------------
    def test_a_release_that_would_be_created_as_a_draft_fails_the_check(self):
        self.break_file("ci/publish_release.sh", 'gh release create "$TAG" "$RELEASE_DIR"/* \\', 'gh release create "$TAG" --draft "$RELEASE_DIR"/* \\')
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("a draft", result.stderr)

    def test_a_release_marked_both_latest_and_prerelease_fails_the_check(self):
        self.break_file("ci/publish_release.sh", "RELEASE_FLAGS=(--latest)", "RELEASE_FLAGS=(--latest --prerelease)")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("must be created as latest", result.stderr)

    def test_the_linux_content_pack_is_required_too(self):
        self.break_workflow('            --artifact "content:linux:build/release/content-desktop.pck" \\\n', "")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("content:linux is missing from the manifest", result.stderr)

    def test_a_manifest_with_the_wrong_version_fields_fails_the_check(self):
        for old, new, message in (
            ('        "binary_version": args.binary_version,\n        "content_version": args.content_version,\n        "commit"',
             '        "binary_version": 99,\n        "content_version": args.content_version,\n        "commit"', "binary_version does not match"),
            ('        "binary_version": args.binary_version,\n        "content_version": args.content_version,\n        "commit"',
             '        "binary_version": args.binary_version,\n        "content_version": 99,\n        "commit"', "content_version does not match"),
            ('        "version_name": args.version_name,\n        "binary_version": args.binary_version,\n        "content_version": args.content_version,\n        "commit"',
             '        "version_name": "9.9.9",\n        "binary_version": args.binary_version,\n        "content_version": args.content_version,\n        "commit"', "version_name does not match"),
        ):
            with self.subTest(message=message):
                source = (self.root / "ci" / "make_manifest.py").read_text(encoding="utf-8")
                self.break_file("ci/make_manifest.py", old, new)
                result = self.rehearse()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                (self.root / "ci" / "make_manifest.py").write_text(source, encoding="utf-8")

    # -- the real release.yml (the template only) -------------------------
    @unittest.skipUnless(IS_TEMPLATE, "a game's release.yml is its own; only the template's is held to this")
    def test_the_templates_own_release_yml_is_rehearsable_and_matches_the_reference(self):
        real = (REPO / ".github" / "workflows" / "release.yml").read_text(encoding="utf-8")
        def step_text(text, name):
            start = text.index("- name: " + name)
            end = text.find("\n      - ", start)
            return text[start:end if end != -1 else len(text)].rstrip("\n")

        for name in ("Assemble release directory", "Build update manifest", "Publish release"):
            if step_text(FIXTURE_WORKFLOW, name) != step_text(real, name):
                self.fail("FIXTURE_WORKFLOW in ci/tests/test_release_dry_run.py has drifted from release.yml's %r step: "
                          "copy that step into the fixture." % name)
        (self.root / ".github" / "workflows" / "release.yml").write_text(real, encoding="utf-8")
        result = self.rehearse()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    # -- a separate releases repository (RELEASE_REPO) ---------------------
    def test_a_separate_release_repo_is_rehearsed_against_that_repo(self):
        result = self.rehearse(RELEASE_REPO="me/game-releases")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        manifest = json.loads((self.out / "manifest.json").read_text(encoding="utf-8"))
        url = manifest["artifacts"]["binary"]["android"]["url"]
        self.assertTrue(url.startswith("https://github.com/me/game-releases/releases/download/"), url)

    def test_a_manifest_pointing_at_the_wrong_repo_fails_the_check(self):
        self.break_workflow('--repo "${RELEASE_REPO}"', '--repo "${GITHUB_REPOSITORY}"')
        result = self.rehearse(RELEASE_REPO="me/game-releases")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("url is 'https://github.com/me/game/", result.stderr)

    def test_a_release_yml_from_before_release_repo_still_rehearses(self):
        # ci/ is synced into games, their workflows are not: a game's release.yml may
        # still pass GITHUB_REPOSITORY, and must keep passing with RELEASE_REPO unset.
        self.break_workflow('--repo "${RELEASE_REPO}"', '--repo "${GITHUB_REPOSITORY}"')
        result = self.rehearse()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    # -- the workflow cannot be read: say so, loudly ----------------------
    def test_a_missing_step_is_named(self):
        self.break_workflow("- name: Build update manifest", "- name: Something else")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("has no step named 'Build update manifest'", result.stderr)

    def test_a_step_without_a_run_block_is_reported(self):
        self.break_workflow("- name: Assemble release directory\n        run: |", "- name: Assemble release directory\n        run: echo")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("has no 'run: |' block", result.stderr)

    def test_an_expression_it_cannot_resolve_is_reported_and_nothing_runs(self):
        self.break_workflow(ASSEMBLE_EXE, ASSEMBLE_EXE + "          echo ${{ github.token }}\n")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("uses an expression the rehearsal cannot resolve", result.stderr)
        self.assertIn("github.token", result.stderr)
        self.assertFalse(self.out.exists() and any(self.out.iterdir()))

    def test_an_output_the_ci_step_does_not_pass_stops_the_rehearsal(self):
        self.break_workflow(ASSEMBLE_EXE, ASSEMBLE_EXE + "          echo ${{ steps.version.outputs.game_slug }}\n")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("GAME_SLUG", result.stderr)

    def test_an_assemble_step_that_creates_no_release_directory_is_reported(self):
        path = self.root / ".github" / "workflows" / "release.yml"
        text = path.read_text(encoding="utf-8")
        start = text.index("- name: Assemble release directory")
        end = text.index("\n      - name:", start)
        path.write_text(text[:start] + "- name: Assemble release directory\n        run: |\n          echo nothing\n" + text[end:],
                        encoding="utf-8")
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("the assemble step did not create build/release", result.stderr)

    def test_a_manifest_entry_for_a_file_that_is_not_in_the_release_directory_fails_the_check(self):
        (self.root / "build" / "extra").mkdir()
        (self.root / "build" / "extra" / "extra.pck").write_bytes(b"never copied")
        self.break_workflow(MANIFEST_MACOS, MANIFEST_MACOS + '            --artifact "content:ios:build/extra/extra.pck" \\\n')
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("content:ios names 'extra.pck', which is not in the release directory", result.stderr)

    def test_a_missing_workflow_file_is_reported(self):
        (self.root / ".github" / "workflows" / "release.yml").unlink()
        result = self.rehearse()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("cannot read", result.stderr)


class KeepInStep(unittest.TestCase):
    """ci.yml must export what release.yml publishes, and hand the rehearsal what it reads."""

    def setUp(self):
        # Read here, not in the class body: a game may have no workflows at all, and a read
        # at import would turn that into an error for the whole module instead of a skip.
        if not IS_TEMPLATE:
            self.skipTest("these keep the template's two workflows in step; in a game the rehearsal "
                          "step itself fails when its release.yml and ci.yml disagree")
        self.release = (REPO / ".github" / "workflows" / "release.yml").read_text(encoding="utf-8")
        self.ci = (REPO / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")

    @staticmethod
    def normalise(text):
        text = re.sub(r"\$\{\{ steps\.version\.outputs\.(\w+) \}\}", lambda m: "$" + m.group(1).upper(), text)
        return re.sub(r"\$\{(\w+)\}", r"$\1", text)

    def step(self, text, name):
        match = re.search(r"- name: %s\n(.*?)(?=\n      - name: |\Z)" % re.escape(name), text, re.S)
        if match is None and not IS_TEMPLATE:
            self.skipTest("this game's workflow has no step %r, so this check does not apply" % name)
        self.assertIsNotNone(match, "no step named %r" % name)
        return match.group(1)

    def test_every_file_release_yml_collects_is_one_ci_yml_exports(self):
        assemble = self.normalise(self.step(self.release, "Assemble release directory"))
        collected = re.findall(r"cp (build/\S+) build/release/", assemble)
        # A desktop app build goes in through package_app_build.py (#140).
        collected += ["%s/%s" % (folder, name) for folder, name in re.findall(
            r'--export-dir (build/\S+) \\\n\s*--executable "(\S+)"', assemble)]
        self.assertGreaterEqual(len(collected), 5)
        exports = self.normalise(self.step(self.ci, "Export Android APK") + self.step(self.ci, "Export Windows executable")
                                 + self.step(self.ci, "Export Linux executable") + self.step(self.ci, "Export content packs"))
        for path in collected:
            self.assertIn(path, exports, "release.yml collects %s but ci.yml's export steps do not produce it" % path)

    def test_ci_passes_every_output_the_extracted_steps_read(self):
        rehearsal = self.step(self.ci, "Rehearse the release assembly and publish script")
        used = set()
        for name in ("Assemble release directory", "Build update manifest"):
            used |= set(re.findall(r"\$\{\{ steps\.version\.outputs\.(\w+) \}\}", self.step(self.release, name)))
        self.assertGreaterEqual(len(used), 6)
        for name in used:
            self.assertRegex(rehearsal, r"\n          %s: \$\{\{ steps\.version\.outputs\.%s \}\}" % (name.upper(), name))

    def test_ci_runs_the_rehearsal_after_the_exports(self):
        step = self.step(self.ci, "Rehearse the release assembly and publish script")
        self.assertIn("run: bash ci/release_dry_run.sh", step)
        self.assertLess(self.ci.index("- name: Export content packs"),
                        self.ci.index("- name: Rehearse the release assembly"))

    def test_both_workflows_publish_to_the_same_release_repo(self):
        # The rehearsal in ci.yml checks URLs against RELEASE_REPO; release.yml publishes
        # there. Defined differently, a PR would be checked against the wrong repository.
        line = re.compile(r"^  RELEASE_REPO: (.+)$", re.M)
        release, ci = line.findall(self.release), line.findall(self.ci)
        self.assertEqual(len(release), 1)
        self.assertEqual(release, ci)

    def runs_on(self, name):
        text = (REPO / ".github" / "workflows" / name).read_text(encoding="utf-8")
        found = re.findall(r"^    runs-on: (.+)$", text, re.M)
        self.assertEqual(len(found), 1, name)
        return found[0]

    def test_your_own_runner_is_used_only_on_a_private_repository(self):
        for name, var in (("ci.yml", "CI_RUNNER"), ("launcher-version.yml", "CI_RUNNER"),
                          ("release.yml", "RELEASE_RUNNER")):
            with self.subTest(workflow=name):
                runs_on = self.runs_on(name)
                self.assertTrue(runs_on.startswith("${{ github.event.repository.private && "), runs_on)
                self.assertTrue(runs_on.endswith("&& vars.%s || 'ubuntu-latest' }}" % var), runs_on)

    def test_a_fork_or_the_sync_pull_request_never_runs_on_a_runner_of_your_own(self):
        for name in ("ci.yml", "launcher-version.yml"):
            with self.subTest(workflow=name):
                runs_on = self.runs_on(name)
                self.assertIn("github.event.pull_request.head.repo.full_name == github.repository", runs_on)
                self.assertIn("github.event.pull_request.head.ref != 'launcher-sync'", runs_on)

    def test_the_sync_always_runs_on_githubs_machine(self):
        # It handles code just pulled from the template, before anyone reviews it.
        text = (REPO / ".github" / "workflows" / "sync-launcher.yml").read_text(encoding="utf-8")
        found = re.findall(r"^    runs-on: (.+)$", text, re.M)
        self.assertGreaterEqual(len(found), 1)
        self.assertEqual(set(found), {"ubuntu-latest"})

    def test_the_publish_step_of_the_real_workflow_passes_what_publish_release_reads(self):
        real = self.step(self.release, "Publish release")
        for name in ("TAG", "VERSION_NAME", "GAME_NAME", "APK_NAME", "EXE_NAME", "BINARY_VERSION", "CONTENT_VERSION"):
            self.assertIn(name + ": ", real)
        self.assertIn("bash ci/publish_release.sh", real)


if __name__ == "__main__":
    unittest.main()
