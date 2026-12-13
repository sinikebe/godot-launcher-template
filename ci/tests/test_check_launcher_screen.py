"""Tests for ci/check_launcher_screen.sh and ci/new_launcher_screen.sh.

check_launcher_screen.sh opens the launcher headless through
ci/check_launcher_screen.gd, which prints what is wrong with the screen it shows, and
fails on that and on any SCRIPT ERROR. These run it against a stand-in for Godot that
records how it was called and prints what a test tells it to, as
test_check_play_scene.py does. That the real launcher reports what the stand-in is told
to print is covered by run_gd_tests.gd, which drives the launcher itself.

new_launcher_screen.sh copies the default screen and its script out of addons/launcher/
for a game to make its own.

    python3 -B -m unittest discover -s ci/tests -v
"""

from __future__ import annotations

import pathlib
import shutil

from test_check_play_scene import FAKE_GODOT, FAKE_TIMEOUT
from test_release_scripts import Sandbox

REPO = pathlib.Path(__file__).resolve().parent.parent.parent

FITS = "Godot Engine v4.7.stable\nLauncher screen: res://launcher_screen.tscn, in a 1280×720 window\nLauncher screen: no problems\n"


class CheckLauncherScreen(Sandbox):
    SCRIPTS = ("check_launcher_screen.sh",)

    def setUp(self):
        super().setUp()
        self.godot = self.bin / "godot"
        self.godot.write_text(FAKE_GODOT, encoding="utf-8")
        self.godot.chmod(0o755)
        self.godot_log = pathlib.Path(self._dir.name) / "godot.log"
        self.godot_output = pathlib.Path(self._dir.name) / "godot.out"
        self.godot_stderr = pathlib.Path(self._dir.name) / "godot.err"

    def check(self, output=FITS, exit_code=0, stderr="", **env):
        self.godot_output.write_text(output, encoding="utf-8")
        self.godot_stderr.write_text(stderr, encoding="utf-8")
        base = {"FAKE_GODOT_LOG": str(self.godot_log), "FAKE_GODOT_OUTPUT": str(self.godot_output),
                "FAKE_GODOT_STDERR": str(self.godot_stderr), "FAKE_GODOT_EXIT": str(exit_code),
                "GODOT": str(self.godot)}
        base.update(env)
        return self.run_script("check_launcher_screen.sh", **base)

    def calls(self):
        return self.godot_log.read_text(encoding="utf-8").splitlines() if self.godot_log.exists() else []

    def test_a_screen_that_fits_passes(self):
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("fits this launcher", result.stdout)

    def test_it_runs_the_checker_headless_from_the_project_with_a_scratch_home(self):
        self.check()
        self.assertIn("args: --headless --path . --script ci/check_launcher_screen.gd", self.calls())
        self.assertIn("cwd: %s" % self.root.resolve(), self.calls())
        home = next(line for line in self.calls() if line.startswith("home: "))
        self.assertNotEqual(home, "home: %s" % self.home)

    def test_a_problem_the_launcher_found_fails_and_is_shown(self):
        output = ("Launcher screen: res://launcher_screen.tscn, in a 1280×720 window\n"
                  "FAIL  %StatusLabel is a Button, and must be a Label; the launcher does not drive it.\n")
        result = self.check(output, exit_code=1)
        self.assertEqual(result.returncode, 1)
        self.assertIn("%StatusLabel is a Button", result.stdout)
        self.assertIn("does not fit this launcher", result.stderr)

    def test_a_script_error_fails_even_when_the_launcher_found_nothing_wrong(self):
        result = self.check(FITS, stderr="SCRIPT ERROR: Invalid access to property or key 'x'.\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("SCRIPT ERROR", result.stderr)

    def test_a_run_that_never_says_it_found_no_problems_fails(self):
        # Godot exits 0 after a crash in the checker itself; only its last line says it got that far.
        result = self.check("Godot Engine v4.7.stable\n")
        self.assertEqual(result.returncode, 1)

    def test_a_screen_still_running_at_the_timeout_fails_and_says_so(self):
        fake = self.bin / "timeout"
        fake.write_text(FAKE_TIMEOUT, encoding="utf-8")
        fake.chmod(0o755)
        result = self.check(FAKE_TIMEOUT_STATUS="124")
        self.assertEqual(result.returncode, 1)
        self.assertIn("still running after 120 seconds", result.stderr)
        self.assertIn("timeout: --kill-after=10 120", "\n".join(self.calls()))

    def test_without_godot_it_fails_and_says_where_it_looked(self):
        result = self.run_script("check_launcher_screen.sh", GODOT=str(self.root / "no-godot"))
        self.assertEqual(result.returncode, 1)
        self.assertIn("Godot is not at", result.stderr)


class NewLauncherScreen(Sandbox):
    SCRIPTS = ("new_launcher_screen.sh",)

    def setUp(self):
        super().setUp()
        screen = self.root / "addons" / "launcher" / "screen"
        screen.mkdir(parents=True)
        for name in ("default_screen.tscn", "default_screen.gd"):
            shutil.copy(REPO / "addons" / "launcher" / "screen" / name, screen / name)

    def test_it_copies_the_screen_and_its_script_and_points_the_copy_at_the_copy(self):
        result = self.run_script("new_launcher_screen.sh")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        scene = self.read("launcher_screen.tscn")
        self.assertIn('path="res://launcher_screen.gd"', scene)
        self.assertNotIn("default_screen.gd", scene)
        self.assertEqual(self.read("launcher_screen.gd"), self.read("addons/launcher/screen/default_screen.gd"))
        # Everything else is the default screen's, its dialog still the launcher's.
        self.assertIn('path="res://addons/launcher/screen/default_dialog.tscn"', scene)
        self.assertIn("metadata/launcher_screen_version", scene)

    def test_a_uid_on_the_script_is_dropped_so_godot_cannot_resolve_it_to_the_original(self):
        path = self.root / "addons/launcher/screen/default_screen.tscn"
        text = path.read_text(encoding="utf-8").replace(
            '[ext_resource type="Script" path="res://addons/launcher/screen/default_screen.gd"',
            '[ext_resource type="Script" uid="uid://b1x2y3" path="res://addons/launcher/screen/default_screen.gd"')
        self.assertIn("uid://b1x2y3", text)
        path.write_text(text, encoding="utf-8")
        result = self.run_script("new_launcher_screen.sh")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("uid://b1x2y3", self.read("launcher_screen.tscn"))

    def test_the_scenes_own_uid_is_dropped_so_the_copy_has_one_of_its_own(self):
        path = self.root / "addons/launcher/screen/default_screen.tscn"
        text = path.read_text(encoding="utf-8")
        header, rest = text.split("\n", 1)
        self.assertTrue(header.startswith("[gd_scene "), header)
        path.write_text(header.replace("[gd_scene ", '[gd_scene uid="uid://c4d5e6" ', 1) + "\n" + rest, encoding="utf-8")
        result = self.run_script("new_launcher_screen.sh")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        scene = self.read("launcher_screen.tscn")
        self.assertNotIn("uid://c4d5e6", scene)
        self.assertTrue(scene.startswith("[gd_scene "), scene[:80])

    def test_it_never_overwrites_a_screen_the_game_has(self):
        for existing in ("launcher_screen.tscn", "launcher_screen.gd"):
            with self.subTest(existing=existing):
                for name in ("launcher_screen.tscn", "launcher_screen.gd"):
                    (self.root / name).unlink(missing_ok=True)
                (self.root / existing).write_text("mine\n", encoding="utf-8")
                result = self.run_script("new_launcher_screen.sh")
                self.assertEqual(result.returncode, 1)
                self.assertIn("exists already", result.stderr)
                self.assertEqual(self.read(existing), "mine\n")

    def test_it_never_writes_through_a_link_to_a_file_that_does_not_exist(self):
        target = self.root / "elsewhere.tscn"
        (self.root / "launcher_screen.tscn").symlink_to(target)
        result = self.run_script("new_launcher_screen.sh")
        self.assertEqual(result.returncode, 1)
        self.assertIn("exists already", result.stderr)
        self.assertFalse(target.exists())
