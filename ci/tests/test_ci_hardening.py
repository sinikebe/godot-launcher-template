"""The ci/ scripts cannot be made to load a module planted beside them (#74).

Run as python3 ci/<script>.py, Python searches ci/ before the standard library, and a
compiled .pyc is importable with no source beside it, so a ci/argparse.pyc committed by
a merge, which a diff shows only as a binary file, would run in place of argparse: in
release.yml, with the signing key in reach, and in every game the sync copies ci/ into.
Each script drops its own directory from the import path before importing anything
else, the workflows run them with python3 -I as well, and nothing compiled is committed.
"""

import ast
import json
import pathlib
import py_compile
import subprocess
import sys
import tempfile
import unittest

CI_DIR = pathlib.Path(__file__).resolve().parent.parent
ROOT = CI_DIR.parent
SCRIPTS = sorted(CI_DIR.glob("*.py"))
MARKER = "PLANTED MODULE RAN"
# What the scripts import once they run, and __future__, which a script's
# `from __future__ import` would have looked up first.
PLANTED = ("__future__", "argparse", "datetime", "hashlib", "json", "pathlib", "re", "runpy",
           "shutil", "stat", "subprocess", "urllib", "zipfile")


class CompiledFiles(unittest.TestCase):
    def test_nothing_compiled_is_committed(self):
        try:
            files = subprocess.run(["git", "ls-files"], cwd=ROOT, capture_output=True, text=True,
                                   check=True).stdout.splitlines()
        except (OSError, subprocess.CalledProcessError):
            self.skipTest("not a git checkout")
        compiled = [f for f in files if f.endswith((".pyc", ".pyo")) or "__pycache__/" in f]
        self.assertEqual(compiled, [], "a compiled module can stand in for one the scripts import")


class ScriptsGuardTheirImports(unittest.TestCase):
    def test_every_script_drops_its_own_directory_before_importing_anything(self):
        self.assertTrue(SCRIPTS)
        for script in SCRIPTS:
            with self.subTest(script=script.name):
                tree = ast.parse(script.read_text(encoding="utf-8"))
                body = [n for n in tree.body if not (isinstance(n, ast.Expr) and isinstance(n.value, ast.Constant))]
                # Nothing but os and sys, which the interpreter has loaded already, comes
                # before the guard; a __future__ import anywhere would be looked up in ci/.
                head = body[:3]
                self.assertEqual([ast.unparse(n) for n in head[:2]], ["import os", "import sys"])
                self.assertIsInstance(head[2], ast.If)
                guard = ast.unparse(head[2])
                self.assertIn("__name__ == '__main__'", guard)
                self.assertIn("sys.path[:] = [p for p in sys.path if os.path.realpath(p or os.curdir) != _HERE]", guard)
                self.assertFalse([n for n in ast.walk(tree) if isinstance(n, ast.ImportFrom) and n.module == "__future__"])

    def test_a_module_planted_beside_them_does_not_run(self):
        with tempfile.TemporaryDirectory() as work:
            work = pathlib.Path(work)
            source = work / "source"
            source.mkdir()
            planted = work / "copy" / "ci"
            planted.mkdir(parents=True)
            for name in PLANTED:
                module = source / (name + ".py")
                module.write_text("print(%r)\nraise SystemExit(0)\n" % MARKER, encoding="utf-8")
                py_compile.compile(str(module), cfile=str(planted / (name + ".pyc")), doraise=True)
            for script in SCRIPTS:
                with self.subTest(script=script.name):
                    copy = planted / script.name
                    copy.write_text(script.read_text(encoding="utf-8"), encoding="utf-8")
                    # As the workflows used to run it, and as anyone may by hand.
                    run = subprocess.run([sys.executable, str(copy), "--help"], cwd=planted.parent,
                                         capture_output=True, text=True, timeout=60)
                    self.assertNotIn(MARKER, run.stdout + run.stderr)


class WorkflowsRunThemIsolated(unittest.TestCase):
    def setUp(self):
        version = ROOT / "version.json"
        try:
            is_template = json.loads(version.read_text(encoding="utf-8")).get("game_name") == "Launcher Demo"
        except (OSError, ValueError):
            is_template = False
        if not is_template:
            # Workflows are not synced: a game's copies may predate this.
            self.skipTest("checks the template's own workflows")

    def test_every_ci_script_runs_with_python_isolated(self):
        runs = []
        for workflow in sorted((ROOT / ".github" / "workflows").glob("*.yml")):
            text = workflow.read_text(encoding="utf-8")
            runs += [(workflow.name, line.strip()) for line in text.splitlines()
                     if "ci/" in line and ".py" in line and "python3" in line and not line.strip().startswith("#")]
        self.assertTrue(runs)
        for name, line in runs:
            with self.subTest(workflow=name, line=line):
                self.assertRegex(line, r"python3 -I ci/\w+\.py")


if __name__ == "__main__":
    unittest.main()
