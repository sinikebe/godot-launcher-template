"""Tests for ci/package_app_build.py, which puts a desktop app build into the release (#140).

    python3 -B -m unittest discover -s ci/tests -v
"""

from __future__ import annotations

import os
import pathlib
import stat
import subprocess
import sys
import tempfile
import unittest
import zipfile

SCRIPT = pathlib.Path(__file__).resolve().parent.parent / "package_app_build.py"


class PackageAppBuild(unittest.TestCase):
    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.addCleanup(self._dir.cleanup)
        self.tmp = pathlib.Path(self._dir.name)
        self.export = self.tmp / "build" / "windows"
        self.export.mkdir(parents=True)
        self.release = self.tmp / "build" / "release"
        (self.export / "Game.exe").write_bytes(b"exe bytes")

    def run_script(self, platform="windows", executable="Game.exe"):
        return subprocess.run(
            [sys.executable, str(SCRIPT), "--platform", platform, "--export-dir", str(self.export),
             "--executable", executable, "--release-dir", str(self.release)],
            capture_output=True, text=True)

    def test_an_executable_alone_is_copied_and_gets_no_zip(self):
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(sorted(p.name for p in self.release.iterdir()), ["Game.exe"])
        self.assertEqual((self.release / "Game.exe").read_bytes(), b"exe bytes")
        self.assertIn("no zip", result.stdout)

    def test_files_beside_the_executable_go_into_a_zip_with_it(self):
        (self.export / "libfoo.windows.x86_64.dll").write_bytes(b"library")
        (self.export / "deps").mkdir()
        (self.export / "deps" / "dep.dll").write_bytes(b"dependency")
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(sorted(p.name for p in self.release.iterdir()), ["Game-windows.zip", "Game.exe"])
        with zipfile.ZipFile(self.release / "Game-windows.zip") as archive:
            self.assertEqual(archive.namelist(), ["Game.exe", "deps/dep.dll", "libfoo.windows.x86_64.dll"])
            self.assertEqual(archive.read("deps/dep.dll"), b"dependency")
            self.assertEqual(archive.read("Game.exe"), b"exe bytes")

    def test_the_zip_keeps_the_linux_executable_executable(self):
        self.export = self.tmp / "build" / "linux"
        self.export.mkdir(parents=True)
        (self.export / "Game.x86_64").write_bytes(b"elf")
        os.chmod(self.export / "Game.x86_64", 0o644)
        (self.export / "libfoo.so").write_bytes(b"so")
        result = self.run_script("linux", "Game.x86_64")
        self.assertEqual(result.returncode, 0, result.stderr)
        with zipfile.ZipFile(self.release / "Game-linux.zip") as archive:
            mode = archive.getinfo("Game.x86_64").external_attr >> 16
            self.assertTrue(stat.S_ISREG(mode))
            self.assertEqual(stat.S_IMODE(mode) & 0o111, 0o111)
            self.assertEqual(stat.S_IMODE(archive.getinfo("libfoo.so").external_attr >> 16) & 0o111, 0)

    def test_the_same_export_gives_the_same_zip(self):
        (self.export / "lib.dll").write_bytes(b"library")
        self.assertEqual(self.run_script().returncode, 0)
        first = (self.release / "Game-windows.zip").read_bytes()
        os.utime(self.export / "lib.dll", (1, 1))
        self.assertEqual(self.run_script().returncode, 0)
        self.assertEqual((self.release / "Game-windows.zip").read_bytes(), first)

    def test_a_zip_from_an_earlier_run_is_removed_when_nothing_is_beside_the_executable(self):
        self.release.mkdir(parents=True)
        (self.release / "Game-windows.zip").write_bytes(b"stale")
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.release / "Game-windows.zip").exists())

    def test_a_missing_executable_is_named(self):
        (self.export / "Game.exe").unlink()
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Game.exe", result.stderr)

    def test_a_file_that_cannot_be_installed_stops_it(self):
        for name in ("bad:name.dll", "trailing.", "lib.dll.launcher-new"):
            with self.subTest(name=name):
                path = self.export / name
                path.write_bytes(b"x")
                result = self.run_script()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("cannot be installed beside the executable", result.stderr)
                path.unlink()

    def test_two_files_that_differ_only_in_case_stop_it(self):
        (self.export / "Lib.dll").write_bytes(b"one")
        (self.export / "lib.dll").write_bytes(b"two")
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("differs only in case", result.stderr)
        (self.export / "Lib.dll").unlink()
        (self.export / "game.EXE").write_bytes(b"three")
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0, "the executable's own name counts too")
        self.assertIn("differs only in case", result.stderr)

    def test_a_symbolic_link_inside_the_export_is_zipped_as_a_copy(self):
        # A library's soname link, as a [dependencies] folder keeps it on Linux.
        (self.export / "libdir").mkdir()
        (self.export / "libdir" / "libbar.so.1").write_bytes(b"bar")
        (self.export / "libdir" / "libbar.so").symlink_to("libbar.so.1")
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        with zipfile.ZipFile(self.release / "Game-windows.zip") as archive:
            self.assertEqual(archive.read("libdir/libbar.so"), b"bar")
            self.assertEqual(archive.read("libdir/libbar.so.1"), b"bar")
            self.assertFalse(stat.S_ISLNK(archive.getinfo("libdir/libbar.so").external_attr >> 16))

    def test_a_symbolic_link_out_of_the_export_or_to_a_folder_stops_it(self):
        outside = self.tmp / "secret.txt"
        outside.write_bytes(b"not the game's")
        (self.export / "link.dll").symlink_to(outside)
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("symbolic link", result.stderr)
        (self.export / "link.dll").unlink()
        (self.export / "sub").mkdir()
        (self.export / "linked").symlink_to(self.export / "sub", target_is_directory=True)
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("symbolic link", result.stderr)

    def test_a_linux_executable_for_another_architecture_stops_it(self):
        self.export = self.tmp / "build" / "linux"
        self.export.mkdir(parents=True)
        def elf(machine):
            return b"\x7fELF\x02\x01\x01" + bytes(11) + machine.to_bytes(2, "little") + bytes(40)
        (self.export / "Game.x86_64").write_bytes(elf(183))  # aarch64
        result = self.run_script("linux", "Game.x86_64")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not an x86_64 build", result.stderr)
        (self.export / "Game.x86_64").write_bytes(elf(62))
        result = self.run_script("linux", "Game.x86_64")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_an_executable_name_with_a_folder_is_refused(self):
        result = self.run_script(executable="sub/Game.exe")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("plain file name", result.stderr)

    def test_its_path_rules_are_make_manifests(self):
        # Two copies, because neither script may import the other. They must agree.
        import importlib.util
        loaded = {}
        for name in ("package_app_build", "make_manifest"):
            spec = importlib.util.spec_from_file_location(name, SCRIPT.parent / f"{name}.py")
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            loaded[name] = module
        for path in ("a.dll", "deps/b.so", "", "/abs", "a/../b", "a//b", "./a", "a\\b", "c:x", "a?",
                     "x.", "x ", "x.launcher-old", "tab\there", "dir/x.launcher-new"):
            with self.subTest(path=path):
                self.assertEqual(loaded["package_app_build"].unsafe_reason(path),
                                 loaded["make_manifest"].unsafe_reason(path))
                self.assertEqual(bool(loaded["make_manifest"].unsafe_reason(path)),
                                 path not in ("a.dll", "deps/b.so"))


if __name__ == "__main__":
    unittest.main()
