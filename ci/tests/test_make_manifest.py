"""Tests for ci/make_manifest.py -- the manifest every player's app polls.

A mistake here ships as a broken or misleading update, and nothing else in CI
runs this script before a release does. Standard library only (unittest), so it
needs no install step:

    python3 -B -m unittest discover -s ci/tests -v

-B matters: importing the script otherwise leaves a __pycache__ next to it.
"""

from __future__ import annotations

import contextlib
import hashlib
import importlib.util
import io
import json
import os
import pathlib
import sys
import tempfile
import types
import unittest
from unittest import mock

HERE = pathlib.Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("make_manifest", HERE.parent / "make_manifest.py")
mm = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mm)


def args(tmp: pathlib.Path, *, content_version=3, changes=None, previous=None, binary_version=1):
    """The attributes build_changelog() reads, with the files written to tmp."""
    changes_file = None
    if changes is not None:
        changes_file = tmp / "changes.json"
        changes_file.write_text(json.dumps(changes), encoding="utf-8")
    previous_file = None
    if previous is not None:
        previous_file = tmp / "previous.json"
        previous_file.write_text(
            previous if isinstance(previous, str) else json.dumps(previous), encoding="utf-8")
    return types.SimpleNamespace(
        content_version=content_version,
        binary_version=binary_version,
        version_name="1.0.%d" % content_version,
        changes_file=changes_file,
        previous_manifest=previous_file,
    )


def entry(content_version: int, changes=("x",)):
    return {"content_version": content_version, "binary_version": 1,
            "version_name": "v%d" % content_version, "released_at": "t", "changes": list(changes)}


class BuildChangelog(unittest.TestCase):
    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.tmp = pathlib.Path(self._dir.name)
        self.addCleanup(self._dir.cleanup)

    def build(self, **kw):
        with contextlib.redirect_stderr(io.StringIO()):
            return mm.build_changelog(args(self.tmp, **kw), "2026-01-01T00:00:00Z")

    def test_first_release_has_one_entry(self):
        log = self.build(changes=["a", "b"])
        self.assertEqual([e["content_version"] for e in log], [3])
        self.assertEqual(log[0]["changes"], ["a", "b"])
        self.assertEqual(log[0]["released_at"], "2026-01-01T00:00:00Z")

    def test_new_entry_goes_first_and_history_is_carried_forward(self):
        log = self.build(changes=["new"], previous={"changelog": [entry(2), entry(1)]})
        self.assertEqual([e["content_version"] for e in log], [3, 2, 1])

    def test_rerun_of_same_release_replaces_its_entry(self):
        log = self.build(changes=["fresh"], previous={"changelog": [entry(3, ["stale"]), entry(2)]})
        self.assertEqual([e["content_version"] for e in log], [3, 2])
        self.assertEqual(log[0]["changes"], ["fresh"])

    def test_history_is_capped(self):
        previous = {"changelog": [entry(v) for v in range(30, 3, -1)]}
        log = self.build(previous=previous)
        self.assertEqual(len(log), mm.MAX_CHANGELOG_ENTRIES)
        self.assertEqual(log[0]["content_version"], 3)
        self.assertEqual(log[1]["content_version"], 30)  # newest history kept, oldest dropped

    def test_changes_per_entry_are_capped_and_stringified(self):
        log = self.build(changes=list(range(mm.MAX_CHANGES_PER_ENTRY + 5)))
        self.assertEqual(len(log[0]["changes"]), mm.MAX_CHANGES_PER_ENTRY)
        self.assertTrue(all(isinstance(c, str) for c in log[0]["changes"]))

    def test_non_list_changes_file_means_no_changes(self):
        self.assertEqual(self.build(changes={"not": "a list"})[0]["changes"], [])

    def test_missing_or_unreadable_previous_manifest_is_nothing_yet(self):
        self.assertEqual(len(self.build()), 1)
        self.assertEqual(len(self.build(previous="{not json")), 1)

    def test_malformed_previous_changelog_is_ignored(self):
        self.assertEqual(len(self.build(previous={"changelog": "nope"})), 1)
        self.assertEqual(len(self.build(previous=[1, 2])), 1)
        # non-dict items inside a valid list are dropped, dict items kept
        log = self.build(previous={"changelog": [entry(2), "junk", 7]})
        self.assertEqual([e["content_version"] for e in log], [3, 2])


class Contract(unittest.TestCase):
    """Values the app and the docs rely on, written down rather than read back."""

    def test_pinned_constants(self):
        self.assertEqual(mm.SCHEMA_VERSION, 1)  # the app refuses a schema above its own
        self.assertEqual(mm.MAX_CHANGELOG_ENTRIES, 20)
        self.assertEqual(mm.MAX_CHANGES_PER_ENTRY, 20)
        self.assertEqual(mm.VALID_KINDS, ("binary", "content"))

    def test_entry_carries_every_field_the_app_reads(self):
        with tempfile.TemporaryDirectory() as d, contextlib.redirect_stderr(io.StringIO()):
            log = mm.build_changelog(args(pathlib.Path(d), changes=["a"], binary_version=4), "T")
        self.assertEqual(log[0], {"content_version": 3, "binary_version": 4,
                                  "version_name": "1.0.3", "released_at": "T", "changes": ["a"]})


class ParseArtifact(unittest.TestCase):
    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.addCleanup(self._dir.cleanup)
        self.file = pathlib.Path(self._dir.name) / "game.apk"
        self.file.write_bytes(b"apk")

    def test_valid_triple(self):
        kind, platform, path = mm.parse_artifact("binary:android:%s" % self.file)
        self.assertEqual((kind, platform, path), ("binary", "android", self.file))

    def test_path_may_contain_colons(self):
        # split(":", 2): everything after the second colon is the path
        odd = pathlib.Path(self._dir.name) / "a:b.pck"
        odd.write_bytes(b"x")
        self.assertEqual(mm.parse_artifact("content:android:%s" % odd)[2], odd)

    def test_a_directory_is_not_an_artifact(self):
        with self.assertRaises(SystemExit):
            mm.parse_artifact("content:android:%s" % self.file.parent)

    def test_rejects_malformed_unknown_kind_and_missing_file(self):
        for bad in ("nonsense", "binary:android", "weird:android:%s" % self.file,
                    "binary:android:%s/nope" % self.file.parent):
            with self.subTest(bad=bad), self.assertRaises(SystemExit):
                mm.parse_artifact(bad)


class EndToEnd(unittest.TestCase):
    """Runs main() the way release.yml does and checks what the app would read."""

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.addCleanup(self._dir.cleanup)
        self.tmp = pathlib.Path(self._dir.name)

    def run_main(self, *extra, tag="v0.1.0+7"):
        out = self.tmp / "out" / "manifest.json"
        argv = ["make_manifest.py", "--repo", "me/game", "--version-name", "0.1.0",
                "--binary-version", "2", "--content-version", "7", "--commit", "abc",
                "--tag", tag, "--out", str(out), *extra]
        old = sys.argv
        sys.argv = argv
        try:
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(mm.main(), 0)
        finally:
            sys.argv = old
        return json.loads(out.read_text(encoding="utf-8"))

    def test_manifest_shape_hashes_and_tag_pinned_urls(self):
        apk = self.tmp / "game.apk"
        apk.write_bytes(b"binary bytes")
        pck = self.tmp / "content-android.pck"
        pck.write_bytes(b"pack bytes")
        m = self.run_main("--artifact", "binary:android:%s" % apk,
                          "--artifact", "content:android:%s" % pck)

        self.assertEqual(m["schema"], mm.SCHEMA_VERSION)
        self.assertEqual((m["binary_version"], m["content_version"]), (2, 7))
        self.assertEqual(m["release_tag"], "v0.1.0+7")
        self.assertTrue(m["released_at"].endswith("Z"))

        binary = m["artifacts"]["binary"]["android"]
        self.assertEqual(binary["sha256"], hashlib.sha256(b"binary bytes").hexdigest())
        self.assertEqual(binary["size"], len(b"binary bytes"))
        # pinned to this release's tag, with "+" escaped, never to "latest"
        self.assertEqual(binary["url"],
                         "https://github.com/me/game/releases/download/v0.1.0%2B7/game.apk")
        self.assertNotIn("latest", binary["url"])
        self.assertEqual(m["artifacts"]["content"]["android"]["sha256"],
                         hashlib.sha256(b"pack bytes").hexdigest())

    def test_every_platform_release_yml_passes_is_kept(self):
        # release.yml hands over android, windows, linux and macos; one platform
        # must never overwrite another, and desktop packs share a file name.
        files = {}
        for name in ("a.apk", "g.exe", "content-android.pck", "content-desktop.pck"):
            f = self.tmp / name
            f.write_bytes(name.encode())
            files[name] = f
        m = self.run_main(
            "--artifact", "binary:android:%s" % files["a.apk"],
            "--artifact", "binary:windows:%s" % files["g.exe"],
            "--artifact", "content:android:%s" % files["content-android.pck"],
            "--artifact", "content:windows:%s" % files["content-desktop.pck"],
            "--artifact", "content:linux:%s" % files["content-desktop.pck"],
            "--artifact", "content:macos:%s" % files["content-desktop.pck"])
        self.assertEqual(sorted(m["artifacts"]["binary"]), ["android", "windows"])
        self.assertEqual(sorted(m["artifacts"]["content"]), ["android", "linux", "macos", "windows"])
        self.assertEqual(m["artifacts"]["binary"]["windows"]["file"], "g.exe")
        self.assertEqual(m["artifacts"]["content"]["linux"]["file"], "content-desktop.pck")
        self.assertEqual(m["artifacts"]["binary"]["android"]["sha256"],
                         hashlib.sha256(b"a.apk").hexdigest())

    def test_large_file_is_hashed_across_chunks(self):
        # sha256_of reads 1 MiB at a time; a real APK is tens of MiB.
        big = self.tmp / "big.apk"
        data = bytes(range(256)) * (3 * 1024 * 1024 // 256) + b"tail"
        big.write_bytes(data)
        m = self.run_main("--artifact", "binary:android:%s" % big)
        got = m["artifacts"]["binary"]["android"]
        self.assertEqual(got["sha256"], hashlib.sha256(data).hexdigest())
        self.assertEqual(got["size"], len(data))

    def test_top_level_fields_are_passed_through(self):
        m = self.run_main()
        self.assertEqual(m["version_name"], "0.1.0")
        self.assertEqual(m["commit"], "abc")
        self.assertEqual(m["release_tag"], "v0.1.0+7")
        self.assertEqual(m["changelog"][0]["version_name"], "0.1.0")
        self.assertEqual(m["changelog"][0]["binary_version"], 2)
        # one timestamp for the manifest and its own changelog entry
        self.assertEqual(m["changelog"][0]["released_at"], m["released_at"])
        self.assertNotIn(".", m["released_at"])  # whole seconds, as the app parses it

    def test_no_artifacts_still_lists_both_kinds_empty(self):
        m = self.run_main()
        self.assertEqual(m["artifacts"], {"binary": {}, "content": {}})

    def test_changelog_is_wired_through_main(self):
        changes = self.tmp / "changes.json"
        changes.write_text(json.dumps(["fixed a thing"]), encoding="utf-8")
        previous = self.tmp / "prev.json"
        previous.write_text(json.dumps({"changelog": [entry(6)]}), encoding="utf-8")
        m = self.run_main("--changes-file", str(changes), "--previous-manifest", str(previous))
        self.assertEqual([e["content_version"] for e in m["changelog"]], [7, 6])
        self.assertEqual(m["changelog"][0]["changes"], ["fixed a thing"])


class AppBuildFiles(unittest.TestCase):
    """A desktop app build's zip and the files it holds beside the executable (#140)."""

    run_main = EndToEnd.run_main

    def setUp(self):
        EndToEnd.setUp(self)
        # Either turns the check off; a run under CI or a shell may have them set.
        environ = mock.patch.dict(os.environ)
        environ.start()
        self.addCleanup(environ.stop)
        for name in ("RELEASE_BRANCH", "APP_BUILD_FILES_CHECK"):
            os.environ.pop(name, None)

    def write_zip(self, name, members):
        import zipfile
        with zipfile.ZipFile(self.tmp / name, "w") as archive:
            for member, data in members.items():
                archive.writestr(member, data)

    def exe(self, name="Game.exe", data=b"exe bytes"):
        path = self.tmp / name
        path.write_bytes(data)
        return path

    def fails(self, *extra):
        out = self.tmp / "out" / "manifest.json"
        old = sys.argv
        sys.argv = ["make_manifest.py", "--repo", "me/game", "--version-name", "0.1.0",
                    "--binary-version", "2", "--content-version", "7", "--commit", "abc",
                    "--tag", "v0.1.0+7", "--out", str(out), *extra]
        try:
            with contextlib.redirect_stdout(io.StringIO()), self.assertRaises(SystemExit) as caught:
                mm.main()
        finally:
            sys.argv = old
        return str(caught.exception)

    def test_an_executable_alone_says_it_has_no_files(self):
        m = self.run_main("--artifact", "binary:windows:%s" % self.exe())
        entry = m["artifacts"]["binary"]["windows"]
        self.assertEqual(entry["files"], [])
        self.assertNotIn("package", entry)

    def test_android_gets_no_list_of_files(self):
        apk = self.tmp / "game.apk"
        apk.write_bytes(b"apk")
        m = self.run_main("--artifact", "binary:android:%s" % apk)
        self.assertNotIn("files", m["artifacts"]["binary"]["android"])

    def test_the_zip_beside_the_executable_is_its_package(self):
        exe = self.exe()
        self.write_zip("Game-windows.zip", {"Game.exe": b"exe bytes", "lib.dll": b"library", "deps/d.dll": b"dep"})
        m = self.run_main("--artifact", "binary:windows:%s" % exe)
        entry = m["artifacts"]["binary"]["windows"]
        zip_bytes = (self.tmp / "Game-windows.zip").read_bytes()
        self.assertEqual(entry["url"], "https://github.com/me/game/releases/download/v0.1.0%2B7/Game.exe")
        self.assertEqual(entry["package"], {
            "file": "Game-windows.zip",
            "url": "https://github.com/me/game/releases/download/v0.1.0%2B7/Game-windows.zip",
            "size": len(zip_bytes), "sha256": hashlib.sha256(zip_bytes).hexdigest()})
        self.assertEqual(entry["files"], [
            {"path": "deps/d.dll", "size": 3, "sha256": hashlib.sha256(b"dep").hexdigest()},
            {"path": "lib.dll", "size": 7, "sha256": hashlib.sha256(b"library").hexdigest()}])

    def test_the_linux_zip_is_found_by_the_executables_stem(self):
        exe = self.exe("Game.x86_64", b"elf")
        self.write_zip("Game-linux.zip", {"Game.x86_64": b"elf", "lib.so": b"so"})
        m = self.run_main("--artifact", "binary:linux:%s" % exe)
        self.assertEqual(m["artifacts"]["binary"]["linux"]["package"]["file"], "Game-linux.zip")
        self.assertEqual([f["path"] for f in m["artifacts"]["binary"]["linux"]["files"]], ["lib.so"])

    def test_a_zip_without_the_executable_or_with_another_one_is_refused(self):
        exe = self.exe()
        self.write_zip("Game-windows.zip", {"lib.dll": b"library"})
        self.assertIn("does not hold Game.exe", self.fails("--artifact", "binary:windows:%s" % exe))
        self.write_zip("Game-windows.zip", {"Game.exe": b"another build", "lib.dll": b"library"})
        self.assertIn("another Game.exe", self.fails("--artifact", "binary:windows:%s" % exe))

    def test_a_zip_holding_a_path_that_cannot_be_installed_is_refused(self):
        exe = self.exe()
        for bad in ("../evil.dll", "/abs.dll", "a\\b.dll", "c:x.dll", "x.launcher-old"):
            with self.subTest(path=bad):
                self.write_zip("Game-windows.zip", {"Game.exe": b"exe bytes", bad: b"x"})
                self.assertIn("cannot be installed", self.fails("--artifact", "binary:windows:%s" % exe))

    def test_a_zip_holding_two_paths_windows_sees_as_one_is_refused(self):
        exe = self.exe()
        self.write_zip("Game-windows.zip", {"Game.exe": b"exe bytes", "Lib.dll": b"a", "lib.dll": b"b"})
        self.assertIn("different case", self.fails("--artifact", "binary:windows:%s" % exe))
        self.write_zip("Game-windows.zip", {"Game.exe": b"exe bytes", "GAME.EXE": b"b"})
        self.assertIn("different case", self.fails("--artifact", "binary:windows:%s" % exe))

    # -- a release that changes the files must change binary_version ---------
    def previous(self, files, binary_version=2, platform="windows"):
        path = self.tmp / "previous.json"
        path.write_text(json.dumps({"binary_version": binary_version, "changelog": [],
                                    "artifacts": {"binary": {platform: {"file": "Game.exe", "files": files}}}}),
                        encoding="utf-8")
        return path

    def listed(self, **files):
        return [{"path": p.replace("__", "/"), "size": len(d), "sha256": hashlib.sha256(d).hexdigest()}
                for p, d in files.items()]

    def test_the_same_files_under_the_same_binary_version_pass(self):
        exe = self.exe()
        self.write_zip("Game-windows.zip", {"Game.exe": b"exe bytes", "lib.dll": b"library"})
        m = self.run_main("--artifact", "binary:windows:%s" % exe,
                          "--previous-manifest", str(self.previous(self.listed(**{"lib.dll": b"library"}))))
        self.assertEqual(len(m["artifacts"]["binary"]["windows"]["files"]), 1)

    def test_changed_or_added_files_under_the_same_binary_version_stop_the_release(self):
        exe = self.exe()
        self.write_zip("Game-windows.zip", {"Game.exe": b"exe bytes", "lib.dll": b"new library", "new.dll": b"n"})
        message = self.fails("--artifact", "binary:windows:%s" % exe, "--previous-manifest",
                             str(self.previous(self.listed(**{"lib.dll": b"library", "gone.dll": b"g"}))))
        self.assertIn("binary:windows", message)
        self.assertIn("added: new.dll", message)
        self.assertIn("changed: lib.dll", message)
        self.assertNotIn("gone.dll", message)
        self.assertIn("Raise binary_version", message)
        self.assertIn("APP_BUILD_FILES_CHECK", message)

    def test_a_file_removed_needs_no_new_binary_version(self):
        # Installed apps keep it beside the executable, and nothing uses it any more.
        exe = self.exe()
        self.write_zip("Game-windows.zip", {"Game.exe": b"exe bytes", "lib.dll": b"library"})
        self.run_main("--artifact", "binary:windows:%s" % exe, "--previous-manifest",
                      str(self.previous(self.listed(**{"lib.dll": b"library", "gone.dll": b"g"}))))

    def test_a_previous_list_written_by_hand_is_read_leniently(self):
        exe = self.exe()
        self.write_zip("Game-windows.zip", {"Game.exe": b"exe bytes", "lib.dll": b"library"})
        upper = [{"path": "lib.dll", "size": 7, "sha256": hashlib.sha256(b"library").hexdigest().upper()},
                 {"size": 1, "sha256": "ab"}]
        self.run_main("--artifact", "binary:windows:%s" % exe, "--previous-manifest", str(self.previous(upper)))

    def test_the_check_is_skipped_on_a_branch_build_and_when_the_game_turns_it_off(self):
        # A branch build's previous manifest is the default branch's latest release, not its own.
        exe = self.exe()
        self.write_zip("Game-windows.zip", {"Game.exe": b"exe bytes", "lib.dll": b"new library"})
        previous = str(self.previous(self.listed(**{"lib.dll": b"library"})))
        for env in ({"RELEASE_BRANCH": "dev"}, {"APP_BUILD_FILES_CHECK": "off"}, {"APP_BUILD_FILES_CHECK": " OFF "}):
            with self.subTest(env=env), mock.patch.dict(os.environ, env):
                self.run_main("--artifact", "binary:windows:%s" % exe, "--previous-manifest", previous)
        for env in ({"RELEASE_BRANCH": ""}, {"APP_BUILD_FILES_CHECK": "on"}, {"APP_BUILD_FILES_CHECK": ""}):
            with self.subTest(env=env), mock.patch.dict(os.environ, env):
                self.assertIn("Raise binary_version",
                              self.fails("--artifact", "binary:windows:%s" % exe, "--previous-manifest", previous))

    def test_files_first_published_under_the_same_binary_version_stop_the_release(self):
        # The previous release, from this pipeline, said its build had nothing beside it.
        exe = self.exe()
        self.write_zip("Game-windows.zip", {"Game.exe": b"exe bytes", "lib.dll": b"library"})
        message = self.fails("--artifact", "binary:windows:%s" % exe, "--previous-manifest", str(self.previous([])))
        self.assertIn("added: lib.dll", message)

    def test_a_new_binary_version_may_change_them(self):
        exe = self.exe()
        self.write_zip("Game-windows.zip", {"Game.exe": b"exe bytes", "lib.dll": b"new library"})
        self.run_main("--artifact", "binary:windows:%s" % exe, "--previous-manifest",
                      str(self.previous(self.listed(**{"lib.dll": b"library"}), binary_version=1)))

    def test_a_previous_release_from_an_older_pipeline_is_not_held_against_it(self):
        exe = self.exe()
        self.write_zip("Game-windows.zip", {"Game.exe": b"exe bytes", "lib.dll": b"library"})
        path = self.tmp / "previous.json"
        path.write_text(json.dumps({"binary_version": 2, "artifacts": {"binary": {"windows": {"file": "Game.exe"}}}}),
                        encoding="utf-8")
        self.run_main("--artifact", "binary:windows:%s" % exe, "--previous-manifest", str(path))

    def test_a_platform_the_previous_release_had_no_app_build_for_is_not_held_against_it(self):
        exe = self.exe("Game.x86_64", b"elf")
        self.write_zip("Game-linux.zip", {"Game.x86_64": b"elf", "lib.so": b"so"})
        self.run_main("--artifact", "binary:linux:%s" % exe,
                      "--previous-manifest", str(self.previous([], platform="windows")))

    def test_the_main_pack_of_a_build_without_an_embedded_pack_may_change(self):
        exe = self.exe()
        self.write_zip("Game-windows.zip", {"Game.exe": b"exe bytes", "Game.pck": b"new content"})
        self.run_main("--artifact", "binary:windows:%s" % exe, "--previous-manifest",
                      str(self.previous(self.listed(**{"Game.pck": b"old content"}))))


if __name__ == "__main__":
    unittest.main()
