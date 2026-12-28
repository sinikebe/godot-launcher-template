"""Tests for ci/new_game.sh, the one-time setup that turns the template into a game.

Each test builds a throwaway repository shaped like a fresh copy of the template, with
its own stand-ins for the files the script edits, copies the script into its ci/, and
runs it with bash, so nothing here touches this checkout and nothing depends on the
files a game has since changed. Standard library only:

    python3 -B -m unittest discover -s ci/tests -v

Needs bash, git and python3, as the script does.
"""

from __future__ import annotations

import json
import os
import pathlib
import re
import shutil
import subprocess
import tempfile
import unittest

CI_DIR = pathlib.Path(__file__).resolve().parent.parent

# The demo's files, as a repository made from the template has them before setup.
FILES = {
    "version.json": json.dumps({"game_name": "Launcher Demo", "version_name": "0.4.0", "binary_version": 3,
                                "_release_version": "For the template.", "release_version": "launcher"}) + "\n",
    "export_presets.cfg": 'package/unique_name="com.example.launcherdemo"\npackage/name="Launcher Demo"\n',
    "template/export_presets.cfg": (
        'package/unique_name="com.example.yourgame"\npackage/name="Your Game"\n'
        'application/product_name="Your Game"\napplication/file_description="Your Game"\n'),
    "launcher_config.tres": 'game_title = "LAUNCHER DEMO"\nupdate_repo = "me/template"\n',
    "project.godot": 'config/name="Launcher Demo"\n',
    "LICENSE": "Copyright (c) the template's author\n",
}

ARGS = ("Deep Cavern", "com.yourname.deepcavern", "you/deep-cavern")


class NewGame(unittest.TestCase):
    def setUp(self):
        if shutil.which("git") is None or shutil.which("bash") is None or shutil.which("python3") is None:
            self.skipTest("needs git, bash and python3")
        self.make_repo()

    # -- plumbing ---------------------------------------------------------
    def make_repo(self):
        self._dir = tempfile.TemporaryDirectory()
        self.addCleanup(self._dir.cleanup)
        self.root = pathlib.Path(self._dir.name) / "game"
        for name, text in FILES.items():
            self.write(name, text)
        (self.root / "ci").mkdir()
        shutil.copy(CI_DIR / "new_game.sh", self.root / "ci" / "new_game.sh")
        subprocess.run(["git", "init", "-q"], cwd=self.root, env=self.env(), check=True)

    def env(self, path=None):
        return {
            "PATH": path or os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": self._dir.name,
            "LANG": "C.UTF-8",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_SYSTEM": "/dev/null",
        }

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def read(self, name):
        return (self.root / name).read_text(encoding="utf-8")

    def setup_game(self, path=None, flags=(), args=ARGS):
        return subprocess.run(["bash", str(self.root / "ci" / "new_game.sh"), *flags, *args], cwd=self.root,
                              env=self.env(path), capture_output=True, text=True, errors="replace")

    def without_python(self):
        """A PATH holding what a machine without Python still has.

        mv and cp too, though the script does not use them: without them, a move put
        back ahead of the python step would fail on its own and change nothing, and
        this test would pass on the very bug it is here for (#28).
        """
        bin_dir = pathlib.Path(self._dir.name) / "bin"
        bin_dir.mkdir()
        for tool in ("bash", "git", "sed", "grep", "tr", "cat", "rm", "mv", "cp"):
            found = shutil.which(tool)
            if found is None and tool in ("bash", "git"):
                self.skipTest("needs %s" % tool)
            if found is not None:
                (bin_dir / tool).symlink_to(found)
        return str(bin_dir)

    def assert_set_up(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Done. Changed:", result.stdout)
        self.assertFalse((self.root / "template").exists())
        self.assertEqual(json.loads(self.read("version.json")),
                         {"game_name": "Deep Cavern", "version_name": "0.1.0", "binary_version": 1})
        presets = self.read("export_presets.cfg")
        self.assertIn('package/unique_name="com.yourname.deepcavern"', presets)
        self.assertIn('application/product_name="Deep Cavern"', presets)
        self.assertIn('game_title = "Deep Cavern"', self.read("launcher_config.tres"))
        self.assertIn('update_repo = "you/deep-cavern"', self.read("launcher_config.tres"))
        self.assertIn('config/name="Deep Cavern"', self.read("project.godot"))

    # -- tests --------------------------------------------------------------
    def test_a_run_sets_the_game_up_and_removes_template(self):
        self.assert_set_up(self.setup_game())

    def test_a_run_that_stops_partway_can_be_run_again(self):
        """#28: a failure after template/ was removed left the example package id for good."""
        # Each breaks one stage of the setup, and the repair undoes it.
        breakages = {
            "version.json will not parse": (
                lambda: self.write("version.json", '{"game_name": "Launcher Demo",}\n'),
                lambda: self.write("version.json", FILES["version.json"])),
            "launcher_config.tres is not UTF-8": (
                lambda: (self.root / "launcher_config.tres").write_bytes(b'game_title = "\xe9"\n'),
                lambda: self.write("launcher_config.tres", FILES["launcher_config.tres"])),
            "export_presets.cfg is a directory": (
                lambda: ((self.root / "export_presets.cfg").unlink(), (self.root / "export_presets.cfg").mkdir()),
                lambda: (self.root / "export_presets.cfg").rmdir()),
            "project.godot is a directory": (
                lambda: ((self.root / "project.godot").unlink(), (self.root / "project.godot").mkdir()),
                lambda: ((self.root / "project.godot").rmdir(), self.write("project.godot", FILES["project.godot"]))),
        }
        for what, (break_it, repair) in breakages.items():
            with self.subTest(what):
                self.make_repo()
                break_it()
                failed = self.setup_game()
                self.assertNotEqual(failed.returncode, 0, failed.stdout)
                self.assertNotIn("Done.", failed.stdout)
                self.assertTrue((self.root / "template" / "export_presets.cfg").is_file(),
                                "template/ is gone, so a re-run cannot finish the setup")
                repair()
                self.assert_set_up(self.setup_game())

    def test_without_python3_nothing_is_changed(self):
        failed = self.setup_game(path=self.without_python())
        self.assertNotEqual(failed.returncode, 0, failed.stdout)
        for name, text in FILES.items():
            self.assertEqual(self.read(name), text, "%s changed by a run that could not finish" % name)
        self.assert_set_up(self.setup_game())

    def test_a_template_folder_without_the_presets_changes_nothing(self):
        """Not a fresh copy of the template: some other template/ folder. Nothing may change."""
        (self.root / "template" / "export_presets.cfg").unlink()
        self.write("template/page.html", "<html>\n")
        failed = self.setup_game()
        self.assertNotEqual(failed.returncode, 0, failed.stdout)
        self.assertNotIn("Done.", failed.stdout)
        for name, text in FILES.items():
            if name != "template/export_presets.cfg":
                self.assertEqual(self.read(name), text, "%s changed by a run that could not finish" % name)
        self.assertEqual(self.read("template/page.html"), "<html>\n", "the other repository's template/ was touched")

    def test_unsafe_game_name_is_rejected_before_setup(self):
        """#108: avoid corrupt resource strings or inconsistent game names."""
        for name in (r"AC\DC", r"Dot\\Hack", 'The "Best" Game'):
            with self.subTest(name=name):
                self.make_repo()
                failed = self.setup_game(flags=["--delete-licence"], args=(name, *ARGS[1:]))
                self.assertNotEqual(failed.returncode, 0, failed.stdout)
                self.assertIn("game name", failed.stderr)
                self.assertNotIn("Done.", failed.stdout)
                for path, text in FILES.items():
                    self.assertEqual(self.read(path), text, f"{path} changed despite rejected name")
                self.assert_set_up(self.setup_game())

    def test_an_unusual_name_is_written_as_it_is(self):
        for name in ("L'\u00e9t\u00e9 & Co: $5, 100% #1", "\u65e5\u672c\u8a9e \U0001f3ae", "A/B {0} [x] (y) *",
                     "\u0645\u06cc\u200c\u0631\u0648\u0645"):  # Persian, whose words may hold a zero-width character
            with self.subTest(name=name):
                self.make_repo()
                result = self.setup_game(args=(name, *ARGS[1:]))
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(json.loads(self.read("version.json"))["game_name"], name)
                self.assertEqual(self.read("export_presets.cfg"), (
                    'package/unique_name="com.yourname.deepcavern"\npackage/name="%s"\n'
                    'application/product_name="%s"\napplication/file_description="%s"\n' % (name, name, name)))
                self.assertEqual(self.read("launcher_config.tres"), 'game_title = "%s"\nupdate_repo = "you/deep-cavern"\n' % name)
                self.assertEqual(self.read("project.godot"), 'config/name="%s"\n' % name)

    def test_a_name_or_a_repository_no_release_could_use_is_refused(self):
        names = ("Deep\nCavern", "Deep\tCavern", "Deep\u2028Cavern", "Deep\u2029Cavern", "Deep Caf\udce9")
        repos = ("C:\\Users\\me\\game", "C:/Users/me/game", "/home/me/game", 'you/"game"', "you/game/",
                 "git@github.com-work:you/game", "https://x-access-token:SECRET@github.com/you/game")
        cases = [((name, *ARGS[1:]), "one line") for name in names]
        cases += [((*ARGS[:2], repo), "third argument") for repo in repos]
        for args, reason in cases:
            with self.subTest(args=args):
                failed = self.setup_game(flags=["--delete-licence"], args=args)
                self.assertNotEqual(failed.returncode, 0, failed.stdout)
                self.assertIn(reason, failed.stderr)
                self.assertNotIn("Traceback", failed.stderr)
                self.assertNotIn("SECRET", failed.stdout + failed.stderr)
                self.assertEqual({path: self.read(path) for path in FILES}, FILES)
        self.assert_set_up(self.setup_game())

    def test_the_repository_is_found_from_git_remote(self):
        for url, found in (("https://github.com/you/deep-cavern.git", True),
                           ("https://github.com/you/deep-cavern/", True),
                           ("git@github.com:you/deep-cavern.git", True),
                           ("https://x-access-token:SECRET@github.com/you/deep-cavern.git", False)):
            with self.subTest(url=url):
                self.make_repo()
                subprocess.run(["git", "remote", "add", "origin", url], cwd=self.root, env=self.env(), check=True)
                result = self.setup_game(args=ARGS[:2])
                if found:
                    self.assert_set_up(result)
                    continue
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertNotIn("SECRET", result.stdout + result.stderr)
                self.assertEqual({path: self.read(path) for path in FILES}, FILES)

    def test_a_finished_game_has_nothing_to_do_whatever_its_remote(self):
        self.assert_set_up(self.setup_game())
        before = {path: self.read(path) for path in FILES if not path.startswith("template/")}
        result = self.setup_game(args=(*ARGS[:2], "C:/Users/me/game"))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("nothing to do", result.stdout)
        self.assertEqual({path: self.read(path) for path in before}, before)

    def test_missing_required_fields_leave_files_unchanged(self):
        """#109: do not claim a setup succeeded when a required line is missing."""
        fields = (
            ("template/export_presets.cfg", "package/unique_name"),
            ("template/export_presets.cfg", "package/name"),
            ("template/export_presets.cfg", "application/product_name"),
            ("template/export_presets.cfg", "application/file_description"),
            ("launcher_config.tres", "game_title"),
            ("launcher_config.tres", "update_repo"),
            ("project.godot", "config/name"),
        )
        for name, field in fields:
            with self.subTest(field=field):
                self.make_repo()
                self.write(name, "".join(line for line in self.read(name).splitlines(keepends=True)
                                         if not line.startswith(field + "=")
                                         and not line.startswith(field + " =")))
                before = {path: self.read(path) for path in FILES}
                failed = self.setup_game(flags=["--delete-licence"])
                self.assertNotEqual(failed.returncode, 0, failed.stdout)
                self.assertNotIn("Done.", failed.stdout)
                self.assertIn(name, failed.stderr)
                self.assertIn(field, failed.stderr)
                self.assertIn("Nothing was changed.", failed.stderr)
                self.assertIn("git checkout HEAD -- " + name, failed.stderr)
                self.assertEqual({path: self.read(path) for path in FILES}, before)
                self.write(name, FILES[name])
                self.assert_set_up(self.setup_game())

    def test_a_licence_that_cannot_be_deleted_can_be_run_again(self):
        (self.root / "LICENSE").unlink()
        (self.root / "LICENSE").mkdir()
        failed = self.setup_game(flags=["--delete-licence"])
        self.assertNotEqual(failed.returncode, 0, failed.stdout)
        self.assertTrue((self.root / "template" / "export_presets.cfg").is_file(),
                        "template/ is gone, so --delete-licence can no longer be retried")
        (self.root / "LICENSE").rmdir()
        self.write("LICENSE", FILES["LICENSE"])
        again = self.setup_game(flags=["--delete-licence"])
        self.assert_set_up(again)
        self.assertFalse((self.root / "LICENSE").exists())

    def test_a_finished_setup_is_not_run_twice(self):
        self.assert_set_up(self.setup_game())
        self.write("launcher_config.tres", 'game_title = "Renamed by hand"\nupdate_repo = "you/deep-cavern"\n')
        again = self.setup_game()
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertIn("nothing to do", again.stdout)
        self.assertIn('game_title = "Renamed by hand"', self.read("launcher_config.tres"))
        self.assertTrue((self.root / "LICENSE").is_file())


if __name__ == "__main__":
    unittest.main()
