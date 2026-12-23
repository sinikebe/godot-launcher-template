"""The launcher's version is written in one place, launcher_version.gd (#43).

A second one, written by hand, freezes: update_service.gd's User-Agent read
GodotLauncher/1.0 through every release there was, because the check that makes VERSION
move looks at launcher_version.gd alone. What a request really sends, and what the version
stamp says, is tested in run_gd_tests.gd.
"""

import pathlib
import re
import runpy
import unittest

CI_DIR = pathlib.Path(__file__).resolve().parent.parent
LAUNCHER = CI_DIR.parent / "addons" / "launcher"
MASK = runpy.run_path(str(CI_DIR / "make_pot.py"), run_name="make_pot")["mask"]
# A version by itself, or one after the launcher's name.
WRITTEN_VERSION = re.compile(r"^v?\d+(\.\d+)+|launcher[ /]v?\d", re.IGNORECASE)


def written_versions(source: "str") -> "list[str]":
    """The string literals in GDScript [source], comments aside, that hold a version."""
    return [text for text in MASK(source)[1] if WRITTEN_VERSION.search(text)]


class LauncherVersion(unittest.TestCase):
    def test_no_script_writes_a_version_of_its_own(self):
        found = {str(path.relative_to(LAUNCHER)): versions for path in sorted(LAUNCHER.rglob("*.gd"))
                 if (versions := written_versions(path.read_text(encoding="utf-8")))}
        self.assertEqual(list(found), ["launcher_version.gd"], found)
        self.assertEqual(len(found["launcher_version.gd"]), 1, found)

    def test_the_forms_it_would_come_back_in_are_found(self):
        for line in ('const USER_AGENT := "GodotLauncher/1.0 (+https://example.com)"',
                     'const VERSION := "2.25.0"', "var text := 'launcher 2.25.0'", 'const V = "v2.25"'):
            self.assertEqual(len(written_versions(line + "\n")), 1, line)
        for line in ('# "GodotLauncher/1.0"', 'const FORMAT := "GodotLauncher/%s (+https://example.com)"',
                     'var text := "launcher %s" % VERSION', "const TIMEOUT := 30.0"):
            self.assertEqual(written_versions(line + "\n"), [], line)


if __name__ == "__main__":
    unittest.main()
