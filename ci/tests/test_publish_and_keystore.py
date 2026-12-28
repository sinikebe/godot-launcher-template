"""Tests for ci/publish_release.sh and ci/setup_keystore.sh.

publish_release.sh is the last step of a release: it decides which assets go up,
whether the release is "latest" or a prerelease (the whole mechanism that keeps a
branch build away from every player on the normal update path), what the notes
and download links say, and whether an existing release is refreshed or created.
setup_keystore.sh decides which key signs the APK; a different key on the next run
makes Android refuse every in-place update.

Both run against a fake gh and a fake keytool that record their arguments, inside a
throwaway git repository, so nothing is published and no secret is real. The fakes
prove what the scripts ASK for; whether GitHub or keytool then does the right thing
is not something they can say. A real keytool, where there is one, says whether it
takes a game's name.

    python3 -B -m unittest discover -s ci/tests -v
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import pathlib
import re
import shutil
import stat
import subprocess
import unittest

from test_release_dry_run import IS_TEMPLATE
from test_release_scripts import Sandbox

FAKE_GH = """#!/usr/bin/env bash
echo "$*" >> "$FAKE_GH_LOG"
echo "${GH_REPO:-}" >> "$FAKE_GH_LOG.repo"
prev=""
for arg in "$@"; do
  if [[ "$prev" == --notes-file ]]; then cp "$arg" "$FAKE_GH_NOTES"; fi
  prev="$arg"
done
if [[ "$1 $2" == "release view" ]]; then
  [[ "$FAKE_GH_EXISTS" == 1 ]] && exit 0
  exit 1
fi
[[ "$FAKE_GH_FAIL" == 1 ]] && exit 1
[[ "$1 $2" == "release delete-asset" && "${FAKE_GH_DELETE_FAIL:-}" == 1 ]] && exit 1
exit 0
"""

FAKE_KEYTOOL = """#!/usr/bin/env bash
echo "$*" >> "$FAKE_KEYTOOL_LOG"
prev=""
for arg in "$@"; do
  if [[ "$prev" == -keystore ]]; then printf 'generated keystore' > "$arg"; fi
  prev="$arg"
done
"""

ASSETS = {
    "launcher-demo.apk": b"apk bytes",
    "LauncherDemo.exe": b"exe bytes",
    "content-android.pck": b"android pack",
    "content-desktop.pck": b"desktop pack",
    "manifest.json": b'{"schema": 1}',
}


REPO = pathlib.Path(__file__).resolve().parent.parent.parent


class TheLicenceThatShips(unittest.TestCase):
    """#29: publish_release.sh ships addons/launcher/LICENSE, and without it a release only
    warns. A deletion here would reach every game on its next sync, so it fails here.
    Only here: a game that deleted its copy is told so by its release, and this test
    must not start failing its pull requests (ci/ is synced into games)."""

    @unittest.skipUnless(IS_TEMPLATE, "a game's copy is its own to keep; only the template's is held to this")
    def test_the_launchers_licence_is_there_to_ship(self):
        shipped = REPO / "addons" / "launcher" / "LICENSE"
        self.assertTrue(shipped.is_file() and shipped.stat().st_size > 0,
                        "addons/launcher/LICENSE is what every release carries; restore it")
        self.assertEqual(shipped.read_bytes(), (REPO / "ci" / "LICENSE").read_bytes())


class PublishBase(Sandbox):
    def setUp(self):
        super().setUp()
        self.skip_without_gnu_tools()
        self.shell_scripts = ("publish_release.sh", "setup_keystore.sh")
        for name in self.shell_scripts:
            shutil_copy = self.root / "ci" / name
            shutil_copy.write_bytes((self.CI_SRC / name).read_bytes())
        (self.bin / "gh").write_text(FAKE_GH, encoding="utf-8")
        keytool = self.bin / "keytool"
        keytool.write_text(FAKE_KEYTOOL, encoding="utf-8")
        keytool.chmod(0o755)
        self.notes = pathlib.Path(self._dir.name) / "notes.md"
        self.keytool_log = pathlib.Path(self._dir.name) / "keytool.log"
        self.commit("Add the first thing | with a pipe", {"README.md": "x"})
        self.release = self.root / "build" / "release"
        self.release.mkdir(parents=True)
        for name, data in ASSETS.items():
            (self.release / name).write_bytes(data)

    CI_SRC = pathlib.Path(__file__).resolve().parent.parent

    def publish(self, **env):
        base = {
            "TAG": "v0.1.0+3", "VERSION_NAME": "0.1.0", "GAME_NAME": "Launcher Demo",
            "APK_NAME": "launcher-demo.apk", "EXE_NAME": "LauncherDemo.exe",
            "BINARY_VERSION": "7", "CONTENT_VERSION": "3", "GITHUB_REPOSITORY": "me/game",
            "FAKE_GH_NOTES": str(self.notes), "FAKE_GH_EXISTS": "0", "FAKE_GH_FAIL": "0",
        }
        base.update(env)
        return self.run_script("publish_release.sh", **base)

    def gh_calls(self):
        return self.gh_log.read_text(encoding="utf-8").splitlines() if self.gh_log.exists() else []

    def notes_text(self):
        return self.notes.read_text(encoding="utf-8")

    def gh_repos(self):
        path = pathlib.Path(str(self.gh_log) + ".repo")
        return path.read_text(encoding="utf-8").splitlines() if path.exists() else []


class PublishRelease(PublishBase):
    def test_a_normal_release_is_created_as_the_latest_one_with_every_asset(self):
        result = self.publish()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        calls = self.gh_calls()
        self.assertEqual(calls[0], "release view v0.1.0+3")
        create = calls[1]
        self.assertTrue(create.startswith("release create v0.1.0+3 "), create)
        for name in list(ASSETS) + ["SHA256SUMS"]:
            self.assertIn("build/release/" + name, create)
        self.assertIn("--title Launcher Demo 0.1.0 (build 3) ", create + " ")
        self.assertIn("--latest", create)
        self.assertNotIn("--prerelease", create)
        self.assertIn("Published v0.1.0+3: https://github.com/me/game/releases/tag/v0.1.0+3", result.stdout)

    def test_the_templates_title_has_the_launchers_version(self):
        # Its tag has it; version_name, 0.1.0, is its demo game's.
        (self.root / "version.json").write_text('{"release_version": "launcher"}', encoding="utf-8")
        result = self.publish(TAG="v2.26.0+3")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("--title Launcher Demo 2.26.0 (build 3) ", self.gh_calls()[1] + " ")
        self.assertIn("## Launcher Demo 2.26.0 (build 3)\n", self.notes_text())
        self.assertIn("| Version in the app | `0.1.0` |", self.notes_text())

    def test_a_games_title_has_its_version_name_whatever_its_tag(self):
        for version in (None, '{"version_name": "0.1.0"}'):
            with self.subTest(version=version):
                self.gh_log.unlink(missing_ok=True)
                if version is not None:
                    (self.root / "version.json").write_text(version, encoding="utf-8")
                self.publish(TAG="v0.1.0-steam+3")
                self.assertIn("--title Launcher Demo 0.1.0 (build 3) ", self.gh_calls()[1] + " ")
                self.assertNotIn("Version in the app", self.notes_text())

    @unittest.skipUnless(IS_TEMPLATE, "a game's releases have its own version")
    def test_the_templates_version_json_can_lose_its_release_version(self):
        # The README tells a game that copied it to remove these two lines.
        lines = (REPO / "version.json").read_text(encoding="utf-8").splitlines()
        self.assertEqual(json.loads("\n".join(lines))["release_version"], "launcher")
        left = [line for line in lines if not re.match(r' *"_?release_version":', line)]
        self.assertEqual(len(left), len(lines) - 2)
        self.assertNotIn("release_version", json.loads("\n".join(left)))

    def test_a_branch_build_is_a_prerelease_and_never_latest(self):
        # --prerelease is what keeps /releases/latest/ from ever returning it.
        result = self.publish(TAG="branch-dev", RELEASE_BRANCH="dev")
        self.assertEqual(result.returncode, 0, result.stderr)
        create = self.gh_calls()[1]
        self.assertIn("--prerelease", create)
        self.assertNotIn("--latest", create)
        self.assertIn("--title Launcher Demo 0.1.0 (dev, build 3) ", create + " ")

    def test_a_release_is_never_a_draft(self):
        # a draft is invisible to every player's app, and /releases/latest/ skips it
        for env in ({}, {"TAG": "branch-dev", "RELEASE_BRANCH": "dev"}):
            with self.subTest(env=env):
                self.gh_log.unlink(missing_ok=True)
                self.publish(**env)
                self.assertTrue(all("--draft" not in call for call in self.gh_calls()), self.gh_calls())

    def test_an_existing_release_is_refreshed_in_place_not_recreated(self):
        result = self.publish(FAKE_GH_EXISTS="1", TAG="branch-dev", RELEASE_BRANCH="dev")
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.gh_calls()
        self.assertEqual([c.split()[1] for c in calls], ["view", "upload", "delete-asset", "delete-asset", "edit"])
        self.assertIn(" --clobber", calls[1])  # refresh in place: the URL the app polls must not change
        self.assertTrue(calls[1].startswith("release upload branch-dev "))
        for name in list(ASSETS) + ["SHA256SUMS"]:
            self.assertIn("build/release/" + name, calls[1])
        self.assertIn("--title Launcher Demo 0.1.0 (dev, build 3) --notes-file", calls[4])
        self.assertIn("--prerelease", calls[4])
        self.assertIn("--notes-file", calls[4])
        self.assertIn("Release branch-dev exists", result.stdout)

    def test_a_refresh_removes_only_the_app_build_zips_this_build_no_longer_makes(self):
        # A rolling release keeps what an earlier push uploaded (#140).
        (self.release / "LauncherDemo-windows.zip").write_bytes(b"zip")
        result = self.publish(FAKE_GH_EXISTS="1", TAG="branch-dev", RELEASE_BRANCH="dev",
                              LINUX_NAME="LauncherDemo.x86_64")
        self.assertEqual(result.returncode, 0, result.stderr)
        deletes = [c for c in self.gh_calls() if c.startswith("release delete-asset")]
        self.assertEqual(deletes, ["release delete-asset branch-dev LauncherDemo-linux.zip --yes"])

    def test_a_failed_removal_does_not_fail_the_release(self):
        # gh fails to delete an asset the release never had; that is the usual case.
        result = self.publish(FAKE_GH_EXISTS="1", FAKE_GH_DELETE_FAIL="1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Published", result.stdout)

    def test_an_existing_normal_release_keeps_its_latest_flag(self):
        self.publish(FAKE_GH_EXISTS="1")
        edit = [c for c in self.gh_calls() if c.startswith("release edit")][0]
        self.assertIn("--latest", edit)
        self.assertNotIn("--prerelease", edit)

    def test_a_failing_gh_fails_the_step_and_nothing_is_reported_published(self):
        result = self.publish(FAKE_GH_FAIL="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("Published", result.stdout)

    def test_each_required_variable_is_checked_before_gh_is_called(self):
        for name in ("TAG", "VERSION_NAME", "GAME_NAME", "APK_NAME", "EXE_NAME",
                     "BINARY_VERSION", "CONTENT_VERSION", "GITHUB_REPOSITORY"):
            with self.subTest(missing=name):
                result = self.publish(**{name: ""})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(name + " must be set", result.stderr)
        self.assertEqual(self.gh_calls(), [])

    # -- SHA256SUMS -------------------------------------------------------
    def test_sha256sums_covers_every_asset_exactly_and_not_itself(self):
        self.publish()
        lines = (self.release / "SHA256SUMS").read_text(encoding="utf-8").splitlines()
        want = ["%s  %s" % (hashlib.sha256(data).hexdigest(), name) for name, data in sorted(ASSETS.items())]
        self.assertEqual(lines, want)

    def test_running_it_again_gives_the_same_checksums(self):
        self.publish()
        first = (self.release / "SHA256SUMS").read_bytes()
        self.publish()
        self.assertEqual((self.release / "SHA256SUMS").read_bytes(), first)

    def test_only_the_top_level_files_are_checksummed(self):
        (self.release / "extra").mkdir()
        (self.release / "extra" / "nested.bin").write_bytes(b"nested")
        self.publish()
        names = [line.split("  ", 1)[1] for line in (self.release / "SHA256SUMS").read_text(encoding="utf-8").splitlines()]
        self.assertEqual(names, sorted(ASSETS))

    def test_a_changed_asset_changes_its_checksum(self):
        self.publish()
        (self.release / "manifest.json").write_bytes(b"different")
        self.publish()
        text = (self.release / "SHA256SUMS").read_text(encoding="utf-8")
        self.assertIn(hashlib.sha256(b"different").hexdigest() + "  manifest.json", text)

    def test_the_release_dir_can_be_somewhere_else(self):
        other = self.root / "out"
        other.mkdir()
        (other / "a.bin").write_bytes(b"a")
        self.publish(RELEASE_DIR="out")
        self.assertEqual((other / "SHA256SUMS").read_text(encoding="utf-8").split()[1], "a.bin")
        self.assertIn("out/a.bin", self.gh_calls()[1])

    # -- the launcher's licence ---------------------------------------------
    def test_the_launchers_licence_ships_beside_the_apps(self):
        """#29: MIT's notice reaches no build, so the release carries it."""
        launcher = self.root / "addons" / "launcher"
        launcher.mkdir(parents=True)
        (launcher / "LICENSE").write_bytes(b"MIT License\n\nthe launcher's terms\n")
        # The game's own after new_game.sh; never the one to ship as the launcher's.
        (self.root / "LICENSE").write_bytes(b"All rights reserved, the game's own terms\n")
        result = self.publish()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        shipped = self.release / "LAUNCHER-LICENSE.txt"
        self.assertEqual(shipped.read_bytes(), b"MIT License\n\nthe launcher's terms\n")
        self.assertIn("build/release/LAUNCHER-LICENSE.txt", self.gh_calls()[1])
        sums = (self.release / "SHA256SUMS").read_text(encoding="utf-8")
        self.assertIn(hashlib.sha256(shipped.read_bytes()).hexdigest() + "  LAUNCHER-LICENSE.txt", sums)
        self.assertIn("`LAUNCHER-LICENSE.txt` is the licence of the launcher", self.notes_text())
        self.assertNotIn("::warning::", result.stdout)

    def test_the_launchers_licence_ships_on_every_publish_path(self):
        launcher = self.root / "addons" / "launcher"
        launcher.mkdir(parents=True)
        (launcher / "LICENSE").write_bytes(b"MIT License\n")
        for env, verb in (({}, "create"), ({"TAG": "branch-dev", "RELEASE_BRANCH": "dev"}, "create"),
                          ({"RELEASE_REPO": "me/game-releases"}, "create"),
                          ({"FAKE_GH_EXISTS": "1"}, "upload"),
                          ({"FAKE_GH_EXISTS": "1", "TAG": "branch-dev", "RELEASE_BRANCH": "dev"}, "upload")):
            with self.subTest(env=env):
                self.gh_log.unlink(missing_ok=True)
                result = self.publish(**env)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                call = self.gh_calls()[1]
                self.assertTrue(call.startswith("release %s " % verb), call)
                self.assertIn("build/release/LAUNCHER-LICENSE.txt", call)

    def test_without_the_launchers_licence_the_release_still_goes_out_and_says_so(self):
        result = self.publish()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("::warning::addons/launcher/LICENSE is missing", result.stdout)
        self.assertFalse((self.release / "LAUNCHER-LICENSE.txt").exists())
        self.assertNotIn("LAUNCHER-LICENSE.txt", self.notes_text())
        self.assertIn("Published v0.1.0+3", result.stdout)

    # -- the notes --------------------------------------------------------
    def test_notes_say_what_was_built(self):
        self.publish()
        text = self.notes_text()
        self.assertIn("## Launcher Demo 0.1.0 (build 3)\n", text)
        self.assertIn("| Binary version | `7` |", text)
        self.assertIn("| Content version | `3` |", text)
        self.assertIn(self.git("rev-parse", "--short=8", "HEAD"), text)
        self.assertIn("Add the first thing | with a pipe", text)

    def test_notes_link_the_assets_through_the_stable_latest_path(self):
        self.publish()
        text = self.notes_text()
        self.assertIn("(https://github.com/me/game/releases/latest/download/launcher-demo.apk)", text)
        self.assertIn("(https://github.com/me/game/releases/latest/download/LauncherDemo.exe)", text)
        self.assertNotIn("Branch build", text)

    def test_a_desktop_build_with_files_beside_it_is_linked_as_its_zip(self):
        # #140: the executable alone would start without its libraries.
        (self.release / "LauncherDemo-windows.zip").write_bytes(b"zip")
        (self.release / "LauncherDemo.x86_64").write_bytes(b"elf")
        (self.release / "LauncherDemo-linux.zip").write_bytes(b"zip")
        self.publish(LINUX_NAME="LauncherDemo.x86_64")
        text = self.notes_text()
        base = "https://github.com/me/game/releases/latest/download"
        self.assertIn("**Windows** — [LauncherDemo-windows.zip](%s/LauncherDemo-windows.zip)" % base, text)
        self.assertIn("**Linux** — [LauncherDemo-linux.zip](%s/LauncherDemo-linux.zip)" % base, text)
        self.assertNotIn("(%s/LauncherDemo.exe)" % base, text)

    def test_a_linux_build_alone_is_linked_with_how_to_run_it(self):
        (self.release / "LauncherDemo.x86_64").write_bytes(b"elf")
        self.publish(LINUX_NAME="LauncherDemo.x86_64")
        text = self.notes_text()
        self.assertIn("**Linux** — [LauncherDemo.x86_64](https://github.com/me/game/releases/latest/download/LauncherDemo.x86_64)", text)
        self.assertIn("chmod +x LauncherDemo.x86_64", text)

    def test_no_linux_line_without_a_linux_build(self):
        for env in ({}, {"LINUX_NAME": "LauncherDemo.x86_64"}):
            with self.subTest(env=env):
                self.publish(**env)
                self.assertNotIn("**Linux**", self.notes_text())

    def test_a_branch_build_links_through_its_own_tag_never_through_latest(self):
        self.publish(TAG="branch-dev", RELEASE_BRANCH="dev")
        text = self.notes_text()
        self.assertIn("(https://github.com/me/game/releases/download/branch-dev/launcher-demo.apk)", text)
        self.assertNotIn("releases/latest", text)
        self.assertIn("**Branch build", text)
        self.assertIn("| Branch | `dev` |", text)
        self.assertIn("## Launcher Demo 0.1.0 (dev, build 3)\n", text)

    def test_the_debug_key_warning_is_shown_unless_the_key_is_a_release_key(self):
        for kind, warned in (("release", False), ("debug", True), ("", True)):
            with self.subTest(kind=kind):
                self.publish(SIGNING_KIND=kind) if kind else self.publish()
                self.assertEqual("signed with a CI debug key" in self.notes_text(), warned)

    def test_the_whats_new_section_lists_the_notes(self):
        notes = self.root / "build" / "notes"
        notes.mkdir(parents=True)
        (notes / "changes.json").write_text(json.dumps(["Fixed a thing", "Added é — another"]), encoding="utf-8")
        self.publish()
        text = self.notes_text()
        self.assertIn("### What's new\n\n- Fixed a thing\n- Added é — another\n", text)

    # -- the lines past the cap (#113) --------------------------------------
    def write_notes(self, changes, full=None, whole_history=False):
        notes = self.root / "build" / "notes"
        notes.mkdir(parents=True, exist_ok=True)
        (notes / "changes.json").write_text(json.dumps(changes), encoding="utf-8")
        if full is not None:
            (notes / "changes_full.json").write_text(
                json.dumps({"changes": full, "whole_history": whole_history}), encoding="utf-8")

    def whats_new(self, **env):
        result = self.publish(**env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.published = result.stdout
        text = self.notes_text()
        self.assertEqual((text.count("### What's new\n"), text.count("### Download\n")), (1, 1))
        return text.split("### What's new\n\n", 1)[1].split("\n### Download\n", 1)[0]

    def test_the_line_that_counts_the_rest_opens_to_list_them(self):
        full = ["change %d" % n for n in range(24, 0, -1)]
        self.write_notes(full[:19] + ["…and 5 more changes."], full)
        for env in ({}, {"FAKE_GH_EXISTS": "1"}, {"TAG": "branch-dev", "RELEASE_BRANCH": "dev"}):
            with self.subTest(env=env):
                self.assertEqual(self.whats_new(**env), "".join("- %s\n" % line for line in full[:19])
                                 + "\n<details><summary>…and 5 more changes.</summary>\n\n"
                                 + "- change 5\n- change 4\n- change 3\n- change 2\n- change 1\n\n</details>\n")

    def test_without_the_full_list_the_capped_one_is_published(self):
        # A workflow that carries only changes.json this far, or a full list cut short.
        full = ["change %d" % n for n in range(24, 0, -1)]
        capped = full[:19] + ["…and 5 more changes."]
        want = "".join("- %s\n" % line for line in capped)
        self.write_notes(capped)
        self.assertEqual(self.whats_new(), want)
        for broken in ("", "{not json", "null", "7", "{}", '"text"', "[]", '{"changes": null}', '{"changes": "text"}',
                       json.dumps({"changes": capped}), json.dumps({"changes": full[:-1]}), json.dumps(full)):
            with self.subTest(full=broken[:20]):
                (self.root / "build/notes/changes_full.json").write_text(broken, encoding="utf-8")
                self.assertEqual(self.whats_new(), want)

    def test_notes_the_game_wrote_itself_are_not_replaced_by_the_commits(self):
        full = ["change %d" % n for n in range(24, 0, -1)]
        for own in (["Our own words"], ["Our own words", "…and 5 more changes."], full[:19] + ["And our thanks"],
                    ["Ours %d" % n for n in range(19)] + ["…and 5 more changes."], []):
            with self.subTest(own=own[-1:]):
                self.write_notes(own, full)
                self.assertEqual(self.whats_new(), "".join("- %s\n" % line for line in own))

    def test_the_variable_decides_and_a_separate_public_repo_has_to_ask(self):
        full = ["change %d" % n for n in range(24, 0, -1)]
        capped = full[:19] + ["…and 5 more changes."]
        for repo, variable, whole, every_line in (
                (None, None, True, True), ("me/game", None, False, True), ("Me/GAME", "", True, True),
                ("me/game", "on", True, True), ("me/game", "off", False, False), (None, " OFF ", False, False),
                # The code may be private: no more of it is published than before, unasked.
                ("me/game-releases", None, False, False), ("me/game-releases", "", False, False),
                ("me/game-releases", "off", False, False), ("me/game-releases", "On", False, True),
                # And never its whole history, which one failed download can come down to.
                ("me/game-releases", "on", True, False), ("me/game-releases", "on", None, False),
                # Neither word: the shorter page, and it says so.
                ("me/game", "yes", False, False), ("me/game-releases", "true", False, False)):
            with self.subTest(release_repo=repo, variable=variable, whole_history=whole):
                self.write_notes(capped, full, whole)
                env = {} if repo is None else {"RELEASE_REPO": repo}
                if variable is not None:
                    env["FULL_RELEASE_NOTES"] = variable
                section = self.whats_new(**env)
                self.assertEqual("change 1\n" in section, every_line)
                self.assertEqual("<details>" in section, every_line)
                self.assertEqual("::warning::FULL_RELEASE_NOTES" in self.published, variable in ("yes", "true"))
                self.assertNotIn("::warning::", section)

    @unittest.skipUnless(IS_TEMPLATE, "a game's release.yml is its own; only the template's is held to this")
    def test_the_workflows_hand_the_variable_over(self):
        for name in ("release.yml", "ci.yml"):
            text = (self.CI_SRC.parent / ".github" / "workflows" / name).read_text(encoding="utf-8")
            top = text.split("\njobs:\n", 1)[0].split("\nenv:\n", 1)[1]
            self.assertIn("\n  FULL_RELEASE_NOTES: ${{ vars.FULL_RELEASE_NOTES }}\n", top, name)

    def test_html_in_a_subject_is_shown_and_not_obeyed(self):
        # In the fold most of all: a closing tag would end it, and an open comment hide the rest.
        subject = "Drop </details> and <!-- the <b>rest --> if 1 < 2, `<T>` and ``a ` <i>`` but not ` <u>"
        shown = "Drop &lt;/details> and &lt;!-- the &lt;b>rest --> if 1 < 2, `<T>` and ``a ` <i>`` but not ` &lt;u>"
        full = [subject] + ["change %d" % n for n in range(22)] + [subject]
        self.write_notes(full[:19] + ["…and 5 more changes."], full)
        section = self.whats_new()
        self.assertEqual([line[2:] for line in section.splitlines() if line.startswith("- ")], [shown] + full[1:-1] + [shown])
        # A backtick that opens no code, escaped or taken into a link, protects nothing. A
        # link in angle brackets still is one.
        cases = {"Escape \\`</details>\\` too": "Escape \\`&lt;/details>\\` too",
                 "See https://a.b`</details>`": "See https://a.b`&lt;/details>`",
                 "See www.a.b`<b>`": "See www.a.b`&lt;b>`",
                 "[x](a`b) </details> `c": "[x](a`b) &lt;/details> `c",
                 "<mailto:a`b> </details> `c": "<mailto:a`b> &lt;/details> `c",
                 "<1`b@c.d> </details> `c": "<1`b@c.d> &lt;/details> `c",
                 "Read <https://example.com/a?b=1> or <me@example.com>": "Read <https://example.com/a?b=1> or <me@example.com>",
                 "An open <details": "An open &lt;details", "A <br/> and <img src=x>": "A &lt;br/> and &lt;img src=x>"}
        self.write_notes(list(cases))
        self.assertEqual(self.whats_new(), "".join("- %s\n" % line for line in cases.values()))

    def test_a_list_too_long_for_a_release_is_cut_and_counted(self):
        # GitHub refuses a release body over 125,000 characters.
        for subject in ("Fix the thing numbered %05d, and say so at some length for the sake of the size",
                        "Corrige l'écran numéro %05d — 修正しました、とても長い説明をここに書いておきます"):
            with self.subTest(subject=subject):
                full = [subject % n for n in range(9000, 0, -1)]
                self.write_notes(full[:19] + ["…and 8981 more changes."], full)
                section = self.whats_new()
                self.assertLess(len(self.notes_text().encode("utf-8")), 125000)
                self.assertGreater(len(section.encode("utf-8")), 90000)
                self.assertIn("<summary>…and 8981 more changes.</summary>", section)
                self.assertTrue(section.endswith("\n\n</details>\n"), section[-60:])
                bullets = [line[2:] for line in section.splitlines() if line.startswith("- ")]
                self.assertEqual(bullets[:-1], full[:len(bullets) - 1])
                self.assertEqual(bullets[-1], "…and %d more changes." % (9000 - (len(bullets) - 1)))

    def test_a_single_subject_too_long_for_a_release_is_counted_too(self):
        self.write_notes(["x" * 200000])
        self.assertEqual(self.whats_new(), "- …and 1 more change.\n")
        full = ["change %d" % n for n in range(24, 2, -1)] + ["x" * 200000, "change 1"]
        self.write_notes(full[:19] + ["…and 5 more changes."], full)
        self.assertTrue(self.whats_new().endswith("- change 3\n- …and 2 more changes.\n\n</details>\n"))

    def test_a_subject_is_text_wherever_it_is_listed(self):
        nasty = ['$(touch pwned) `touch pwned` "; touch pwned; #', "$HOME ${TAG} %s \\n \\", "PY", "Added é — another"]
        full = nasty + ["change %d" % n for n in range(20)] + nasty
        self.write_notes(full[:19] + ["…and 9 more changes."], full)
        section = self.whats_new(LANG="C", LC_ALL="C")
        self.assertEqual([line[2:] for line in section.splitlines() if line.startswith("- ")], full)
        self.assertFalse((self.root / "pwned").exists())

    def test_no_notes_means_no_whats_new_section(self):
        self.publish()
        self.assertNotIn("What's new", self.notes_text())
        notes = self.root / "build" / "notes"
        notes.mkdir(parents=True)
        (notes / "changes.json").write_text("", encoding="utf-8")
        self.publish()
        self.assertNotIn("What's new", self.notes_text())

    def test_the_debug_key_warning_links_the_templates_public_docs(self):
        # A game's own docs/ may not exist, and a private repository's is unreadable
        # to everyone outside its team.
        self.publish()
        self.assertIn("(https://github.com/sinikebe/godot-launcher-template/blob/main/docs/UPDATES.md#signing)",
                      self.notes_text())
        self.publish(LAUNCHER_TEMPLATE_REPO="me/my-fork")
        self.assertIn("(https://github.com/me/my-fork/blob/main/docs/UPDATES.md#signing)", self.notes_text())

    # -- where it is published ----------------------------------------------
    def test_by_default_every_call_goes_to_this_repository(self):
        self.publish()
        self.assertEqual(set(self.gh_repos()), {"me/game"})

    def test_the_tag_is_created_at_the_commit_that_was_built(self):
        # Without --target, GitHub tags the default branch's tip, which moves on
        # while a release is being built.
        self.publish()
        head = self.git("rev-parse", "HEAD")
        self.assertIn(" --target %s " % head, self.gh_calls()[1] + " ")

    def test_a_separate_release_repo_gets_every_call_and_every_link(self):
        result = self.publish(RELEASE_REPO="me/game-releases")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(set(self.gh_repos()), {"me/game-releases"})
        text = self.notes_text()
        self.assertIn("(https://github.com/me/game-releases/releases/latest/download/launcher-demo.apk)", text)
        self.assertIn("(https://github.com/me/game-releases/releases/latest/download/LauncherDemo.exe)", text)
        self.assertNotIn("github.com/me/game/", text)
        self.assertIn("Published v0.1.0+3: https://github.com/me/game-releases/releases/tag/v0.1.0+3", result.stdout)

    def test_this_repository_named_in_another_case_is_still_this_repository(self):
        self.publish(RELEASE_REPO="Me/Game")
        self.assertIn("--target", self.gh_calls()[1])

    def test_a_separate_release_repo_is_not_asked_to_tag_a_commit_it_does_not_have(self):
        self.publish(RELEASE_REPO="me/game-releases")
        self.assertNotIn("--target", self.gh_calls()[1])

    def test_a_separate_release_repo_is_named_with_the_flag_too(self):
        # gh refuses a tag that exists in this checkout but not in the target repo,
        # unless the repo comes from --repo; GH_REPO alone is not enough.
        self.publish(RELEASE_REPO="me/game-releases")
        self.assertIn(" --repo me/game-releases ", self.gh_calls()[1] + " ")

    def test_a_branch_build_here_is_not_pinned_to_its_commit(self):
        # The workflow's token may not tag a commit that changes .github/workflows/
        # relative to the default branch, which a branch build's commit may do.
        self.publish(TAG="branch-dev", RELEASE_BRANCH="dev")
        self.assertNotIn("--target", self.gh_calls()[1])
        self.assertNotIn("--repo", self.gh_calls()[1])

    def test_a_branch_build_in_a_separate_release_repo_links_through_its_tag_there(self):
        self.publish(RELEASE_REPO="me/game-releases", TAG="branch-dev", RELEASE_BRANCH="dev")
        self.assertIn("(https://github.com/me/game-releases/releases/download/branch-dev/launcher-demo.apk)",
                      self.notes_text())
        self.assertIn("--prerelease", self.gh_calls()[1])

    def test_unreadable_notes_do_not_stop_the_release(self):
        notes = self.root / "build" / "notes"
        notes.mkdir(parents=True)
        (notes / "changes.json").write_text("{not json", encoding="utf-8")
        result = self.publish()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(self.gh_calls()[1].startswith("release create"))


FAKE_GH_API = """#!/usr/bin/env bash
echo "$*" >> "$FAKE_GH_LOG"
case "$*" in
  "api repos/$FAKE_REPO --jq .private") [[ "$FAKE_REPO_READABLE" == 1 ]] || exit 1; echo "$FAKE_PRIVATE" ;;
  "api repos/$FAKE_REPO/commits?per_page=1 --silent") [[ "$FAKE_HAS_COMMITS" == 1 ]] || exit 1 ;;
  *) exit 1 ;;
esac
"""


class CheckReleaseRepo(Sandbox):
    """ci/check_release_repo.sh, which release.yml runs before any export."""

    def setUp(self):
        super().setUp()
        shutil_copy = self.root / "ci" / "check_release_repo.sh"
        shutil_copy.write_bytes((PublishBase.CI_SRC / "check_release_repo.sh").read_bytes())
        (self.bin / "gh").write_text(FAKE_GH_API, encoding="utf-8")

    def check(self, **env):
        base = {"GITHUB_REPOSITORY": "me/game", "RELEASE_REPO": "me/game-releases", "RELEASE_TOKEN_SET": "true",
                "FAKE_REPO": "me/game-releases", "FAKE_REPO_READABLE": "1", "FAKE_PRIVATE": "false",
                "FAKE_HAS_COMMITS": "1"}
        base.update(env)
        return self.run_script("check_release_repo.sh", **base)

    def calls(self):
        return self.gh_log.read_text(encoding="utf-8").splitlines() if self.gh_log.exists() else []

    def test_publishing_here_needs_no_check_and_calls_nothing(self):
        for env in ({"RELEASE_REPO": ""}, {"RELEASE_REPO": "me/game"}, {"RELEASE_REPO": "ME/Game"}):
            with self.subTest(env=env):
                result = self.check(RELEASE_TOKEN_SET="false", **env)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("published to this repository, me/game", result.stdout)
        self.assertEqual(self.calls(), [])

    def test_a_usable_releases_repository_passes(self):
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("published to me/game-releases", result.stdout)

    def test_without_a_release_token_it_says_which_secret_to_add(self):
        for value in ("false", ""):
            with self.subTest(value=value):
                result = self.check(RELEASE_TOKEN_SET=value)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("no RELEASE_TOKEN secret", result.stderr)
        self.assertEqual(self.calls(), [])

    def test_a_value_that_is_not_owner_slash_name_is_refused_before_gh(self):
        for bad in ("game-releases", "me/game/releases", "me /game", "-me/game", "me/game releases", "https://github.com/me/x"):
            with self.subTest(repo=bad):
                result = self.check(RELEASE_REPO=bad)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("not an owner/name", result.stderr)
        self.assertEqual(self.calls(), [])

    def test_a_repository_that_cannot_be_seen_is_reported(self):
        result = self.check(FAKE_REPO_READABLE="0")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("does not exist, or is not visible", result.stderr)

    def test_a_classic_token_is_refused_without_being_printed(self):
        result = self.check(GH_TOKEN="ghp_secretvalue")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("classic personal access token", result.stderr)
        self.assertNotIn("secretvalue", result.stdout + result.stderr)
        self.assertEqual(self.calls(), [])

    def test_a_classic_token_from_before_2021_is_refused_too(self):
        result = self.check(GH_TOKEN="0123456789abcdef0123456789abcdef01234567")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("classic personal access token", result.stderr)
        self.assertNotIn("0123456789abcdef", result.stdout + result.stderr)

    def test_a_fine_grained_token_is_accepted(self):
        result = self.check(GH_TOKEN="github_pat_value")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_a_self_hosted_release_runner_is_warned_about(self):
        for env, warned in (({"RUNNER_ENVIRONMENT": "self-hosted"}, True),
                            ({"RUNNER_ENVIRONMENT": "github-hosted"}, False), ({}, False)):
            with self.subTest(env=env):
                result = self.check(RELEASE_REPO="", **env)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual("::warning::This release runs on a self-hosted runner" in result.stdout, warned)

    def test_a_private_releases_repository_is_refused(self):
        # Players' apps download with no token; a private repo's releases are out of reach.
        result = self.check(FAKE_PRIVATE="true")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("is private", result.stderr)

    def test_an_empty_releases_repository_is_reported_with_the_fix(self):
        result = self.check(FAKE_HAS_COMMITS="0")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("has no commits", result.stderr)
        self.assertIn("README", result.stderr)


class SetupKeystore(PublishBase):
    def setUp(self):
        super().setUp()
        self.temp = pathlib.Path(self._dir.name) / "runner_temp"
        self.cache = pathlib.Path(self._dir.name) / "cache"
        self.output = pathlib.Path(self._dir.name) / "gh_output"
        self.summary = pathlib.Path(self._dir.name) / "summary.md"

    def keystore(self, **env):
        base = {"RUNNER_TEMP": str(self.temp), "KEYSTORE_CACHE_DIR": str(self.cache),
                "GITHUB_OUTPUT": str(self.output), "GITHUB_STEP_SUMMARY": str(self.summary),
                "FAKE_KEYTOOL_LOG": str(self.keytool_log)}
        base.update(env)
        return self.run_script("setup_keystore.sh", **base)

    def outputs(self):
        return dict(line.split("=", 1) for line in self.output.read_text(encoding="utf-8").splitlines())

    @property
    def path(self):
        return self.temp / "launcher-signing" / "android.keystore"

    def mode(self, path):
        return stat.S_IMODE(os.stat(path).st_mode)

    def test_a_release_keystore_is_decoded_to_a_private_file_outside_the_workspace(self):
        secret = base64.b64encode(b"real keystore bytes").decode()
        result = self.keystore(ANDROID_KEYSTORE_BASE64=secret)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.path.read_bytes(), b"real keystore bytes")
        self.assertEqual(self.mode(self.path), 0o600)
        self.assertEqual(self.mode(self.path.parent), 0o700)
        self.assertEqual(self.outputs(), {"kind": "release", "path": str(self.path)})
        self.assertFalse(self.keytool_log.exists(), "a configured key must never trigger key generation")
        self.assertNotIn(str(self.root), str(self.path))

    def test_the_secret_is_never_printed(self):
        secret = base64.b64encode(b"super secret keystore bytes").decode()
        result = self.keystore(ANDROID_KEYSTORE_BASE64=secret)
        self.assertNotIn(secret, result.stdout + result.stderr)
        self.assertNotIn(secret, self.output.read_text(encoding="utf-8"))

    def test_a_secret_that_decodes_to_nothing_is_an_error(self):
        result = self.keystore(ANDROID_KEYSTORE_BASE64="\n")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("::error::ANDROID_KEYSTORE_BASE64 did not decode", result.stderr)
        self.assertFalse(self.output.exists() and "kind=" in self.output.read_text(encoding="utf-8"))

    def test_a_secret_that_is_not_base64_is_an_error(self):
        result = self.keystore(ANDROID_KEYSTORE_BASE64="!!!not base64!!!")
        self.assertNotEqual(result.returncode, 0)
        # The message has to be the script's own: under set -e a failing decode used to end it
        # silently, so the log showed only base64's complaint and no ::error:: annotation.
        self.assertIn("::error::ANDROID_KEYSTORE_BASE64 did not decode", result.stderr)
        self.assertNotIn("not base64", result.stdout + result.stderr, "the secret itself was echoed")
        self.assertFalse(self.path.exists(), "a half-decoded keystore was left behind")
        self.assertFalse(self.output.exists() and "kind=" in self.output.read_text(encoding="utf-8"))

    def test_without_a_secret_a_debug_key_is_generated_once_and_then_reused(self):
        first = self.keystore(GAME_NAME="My Game")
        self.assertEqual(first.returncode, 0, first.stdout + first.stderr)
        self.assertEqual(self.path.read_bytes(), b"generated keystore")
        self.assertEqual(self.mode(self.path), 0o600)
        self.assertEqual(self.outputs(), {"kind": "debug", "path": str(self.path)})
        args = self.keytool_log.read_text(encoding="utf-8")
        for want in ("-genkeypair", "-alias androiddebugkey", "-storepass android", "-keypass android",
                     "-keyalg RSA", "-keysize 2048", "-validity 10950", "-noprompt",
                     "-dname CN=My Game Debug, OU=CI, O=My Game, L=, S=, C=US"):
            self.assertIn(want, args)
        self.assertEqual((self.cache / "debug.keystore").read_bytes(), b"generated keystore")

        self.output.unlink()
        self.path.unlink()
        second = self.keystore(GAME_NAME="My Game")
        self.assertIn("Reusing the cached debug keystore", second.stdout)
        self.assertEqual(self.path.read_bytes(), b"generated keystore")
        self.assertEqual(len(self.keytool_log.read_text(encoding="utf-8").splitlines()), 1,
                         "the signature must stay the same: keytool may only run once")

    def test_a_cached_key_is_used_byte_for_byte(self):
        self.cache.mkdir()
        (self.cache / "debug.keystore").write_bytes(b"restored from the actions cache")
        result = self.keystore()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.path.read_bytes(), b"restored from the actions cache")
        self.assertFalse(self.keytool_log.exists())

    def test_an_empty_cached_key_is_not_trusted(self):
        self.cache.mkdir()
        (self.cache / "debug.keystore").write_bytes(b"")
        self.keystore()
        self.assertEqual(self.path.read_bytes(), b"generated keystore")

    def test_the_game_name_defaults_in_the_certificate(self):
        self.keystore()
        self.assertIn("-dname CN=Game Debug, OU=CI, O=Game,", self.keytool_log.read_text(encoding="utf-8"))

    # Names prepare_build.sh accepts, each of which keytool refuses or misreads unescaped,
    # and how it has to reach keytool.
    NAMES_TO_ESCAPE = {
        "Papers, Please": r"Papers\, Please",
        "#1 Game": r"\#1 Game",
        "Dungeon + Dragons": r"Dungeon \+ Dragons",
        "Semi;colon": r"Semi\;colon",
        "Less<More": r"Less\<More",
        "L'été & Co: $5, 100% #1": r"L'été & Co: $5\, 100% #1",
        # Java refuses this one with its backslashes written as "\\", and drops the last
        # space unescaped.
        '"Hi\\, > \\': r'\"Hi\5C\, \>\ \5C',
    }

    def test_the_game_name_is_escaped_in_the_distinguished_name(self):
        cases = {
            **self.NAMES_TO_ESCAPE,
            'Say "Hi" > \\o/': r'Say \"Hi\" \> \5Co/',
            "1+1=2": r"1\+1\=2",
            "##": r"\##",
            " two  spaces ": r"\ two  spaces\ ",
            " ": r"\ ",
            "ends in \\ ": r"ends in \5C\ ",
            "ends in \\\\": r"ends in\ \5C\5C",
            # Nothing special in these, so they are written as they always were.
            "Deep Cavern": "Deep Cavern",
            "C# & F#: 50% / $5 (it's *new*!)": "C# & F#: 50% / $5 (it's *new*!)",
            "Pokémon 日本 🎮": "Pokémon 日本 🎮",
        }
        for name, escaped in cases.items():
            with self.subTest(name=name):
                shutil.rmtree(self.cache, ignore_errors=True)
                self.keytool_log.unlink(missing_ok=True)
                result = self.keystore(GAME_NAME=name)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn(f"-dname CN={escaped} Debug, OU=CI, O={escaped}, L=, S=, C=US -noprompt",
                              self.keytool_log.read_text(encoding="utf-8"))

    def test_a_real_keytool_takes_the_game_name_as_it_is(self):
        (self.bin / "keytool").unlink()
        # Run, not only found: macOS has a keytool that does nothing but say where to get Java.
        if shutil.which("keytool") is None or subprocess.run(
                ["keytool", "-help"], env=self.env(), capture_output=True).returncode != 0:
            self.skipTest("needs a real keytool")
        for name in self.NAMES_TO_ESCAPE:
            with self.subTest(name=name):
                shutil.rmtree(self.cache, ignore_errors=True)
                result = self.keystore(GAME_NAME=name)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                certificate = subprocess.run(
                    ["keytool", "-exportcert", "-keystore", str(self.path), "-storepass", "android",
                     "-alias", "androiddebugkey"], env=self.env(), capture_output=True, check=True).stdout
                # In the certificate a value is its length, then its text, so this is all of it.
                for value in (f"{name} Debug".encode(), name.encode()):
                    self.assertIn(bytes([len(value)]) + value, certificate)

    def test_the_debug_key_fallback_leaves_a_warning_in_the_job_summary(self):
        self.keystore()
        text = self.summary.read_text(encoding="utf-8")
        self.assertIn("throwaway debug key", text)
        self.assertIn("ANDROID_KEYSTORE_BASE64", text)

    def test_the_job_summary_is_appended_to_not_overwritten(self):
        self.summary.write_text("written by an earlier step\n", encoding="utf-8")
        self.keystore()
        text = self.summary.read_text(encoding="utf-8")
        self.assertTrue(text.startswith("written by an earlier step\n"))
        self.assertIn("throwaway debug key", text)

    def test_the_debug_key_is_cached_under_the_default_directory_when_none_is_given(self):
        result = self.run_script("setup_keystore.sh", RUNNER_TEMP=str(self.temp), GITHUB_OUTPUT=str(self.output),
                                 GITHUB_STEP_SUMMARY=str(self.summary), FAKE_KEYTOOL_LOG=str(self.keytool_log))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        cached = self.temp / "launcher-keystore-cache" / "debug.keystore"
        self.assertTrue(cached.exists(), sorted(str(p) for p in self.temp.rglob("*")))
        self.assertEqual(cached.read_bytes(), b"generated keystore")

    def test_a_release_key_leaves_no_debug_warning(self):
        self.keystore(ANDROID_KEYSTORE_BASE64=base64.b64encode(b"k").decode())
        self.assertFalse(self.summary.exists())

    def test_the_output_file_is_appended_to(self):
        self.output.write_text("earlier=step\n", encoding="utf-8")
        self.keystore()
        self.assertEqual(self.output.read_text(encoding="utf-8").splitlines()[0], "earlier=step")

    def test_a_missing_keytool_is_an_error_not_a_silent_unsigned_build(self):
        (self.bin / "keytool").unlink()
        result = self.run_script("setup_keystore.sh", RUNNER_TEMP=str(self.temp), KEYSTORE_CACHE_DIR=str(self.cache),
                                 GITHUB_OUTPUT=str(self.output), PATH="/usr/bin:/bin")
        if subprocess.run(["bash", "-c", "command -v keytool"], capture_output=True,
                          env={"PATH": "/usr/bin:/bin"}).returncode == 0:
            self.skipTest("a real keytool is installed")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.output.exists() and "kind=" in self.output.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
