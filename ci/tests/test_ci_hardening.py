"""No Python of the template's can be made to load a module planted where it looks (#74).

Run as python3 ci/<script>.py, Python searches ci/ before the standard library; run as
python3 -c or python3 - from a script, it searches the current directory, the
repository root. A compiled .pyc, or a native .so, imports with no source beside it, so
one committed there by a merge, which a diff shows only as a binary file, would run in
place of argparse or json: in release.yml, with the signing key in reach, and in every
game the sync copies ci/ into. Each ci/*.py drops its own directory from the import path
before importing anything else; every python3 in ci/*.sh and the workflows runs with -I;
and the template's CI rejects a committed compiled module in a shell step, before any
Python runs, as a check made in Python could be fooled by one. These tests check all of
that, and the same rule, from Python, wherever the workflow step is missing.
"""

import ast
import json
import re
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
# `from __future__ import` would have looked up first. Not os, sys, stat or runpy,
# which are built in or frozen, so a planted one would prove nothing.
PLANTED = ("__future__", "argparse", "datetime", "hashlib", "json", "pathlib", "re",
           "shutil", "subprocess", "urllib", "zipfile")
# A compiled module where Python looks, as ci.yml's own step rejects it: a .pyc or .pyo
# anywhere, a __pycache__, a native .so or .pyd in the root or anywhere in ci/, which
# holds none, and a native package's __init__ anywhere. A game's own libraries, a
# GDExtension's, are none of these.
COMPILED = re.compile(r"\.py[co]$|(^|/)__pycache__/|^ci/.*\.(so|pyd)$|^[^/]+\.(so|pyd)$|(^|/)__init__(\.[^/]*)?\.(so|pyd)$")


class CompiledFiles(unittest.TestCase):
    def test_nothing_compiled_is_committed(self):
        try:
            # NUL-separated: git quotes an unusual name otherwise, which no pattern matches.
            # A name that is not valid UTF-8 is kept, to be reported rather than fail to decode.
            files = subprocess.run(["git", "ls-files", "-z"], cwd=ROOT, capture_output=True, text=True,
                                   errors="surrogateescape", check=True).stdout.split("\0")
        except (OSError, subprocess.CalledProcessError):
            self.skipTest("not a git checkout")
        compiled = [f for f in files if COMPILED.search(f)]
        self.assertEqual(compiled, [], "a compiled module can stand in for one the scripts import")

    def test_the_rule_catches_what_it_should_and_spares_a_games_libraries(self):
        for path in ("ci/argparse.pyc", "json.pyc", "ci/__pycache__/x.cpython-312.pyc", "a/b/c.pyo",
                     "json.so", "ci/json.so", "ci/tests/json.pyd", "ci/tests/json/__init__.so",
                     "json/__init__.cpython-312-x86_64-linux-gnu.so", "ci/tests/urllib/parse.so",
                     "dé/x.pyc", "nl\nx.pyc", b"\xff/__init__.so".decode("utf-8", "surrogateescape")):
            self.assertTrue(COMPILED.search(path), path)
        for path in ("bin/libgame.so", "addons/ext/bin/linux/libext.so",
                     "addons/x/bin/libx.linux.template_release.x86_64.so", "ci/make_manifest.py", "x.py"):
            self.assertFalse(COMPILED.search(path), path)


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


# python, python3 or python3.12 not followed at once by -I. A trailing comment saying
# -I, or the text of a -c, cannot hide one. A call through a variable ("$PY" -c) is not
# a line any rule sees.
UNISOLATED = re.compile(r"\bpython[\d.]*\b(?! -I\b)")


def python_calls(path):
    """The lines of [path] that mention python, comments left out: every one is a call,
    and one that only names it, in a message say, is better put another way."""
    return [line.strip() for line in path.read_text(encoding="utf-8").splitlines()
            if re.search(r"\bpython[\d.]*\b", line) and not line.strip().startswith("#")]


class ScriptsRunPythonIsolated(unittest.TestCase):
    def test_every_python3_in_the_shell_scripts_runs_isolated(self):
        # python3 -c and python3 - search the current directory, the repository root.
        calls = [(path.name, line) for path in sorted(CI_DIR.glob("*.sh")) for line in python_calls(path)]
        self.assertTrue(calls)
        for name, line in calls:
            with self.subTest(script=name, line=line):
                self.assertNotRegex(line, UNISOLATED)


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
        self.workflows = sorted((ROOT / ".github" / "workflows").glob("*.yml"))

    def test_every_python3_in_the_workflows_runs_isolated(self):
        calls = [(path.name, line) for path in self.workflows for line in python_calls(path)]
        self.assertTrue(calls)
        for name, line in calls:
            with self.subTest(workflow=name, line=line):
                self.assertNotRegex(line, UNISOLATED)

    def test_ci_rejects_a_compiled_module_before_any_python_runs(self):
        ci = (ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
        step = ci.index("- name: Nothing compiled is committed")
        self.assertLess(step, ci.index("python3"))
        body = ci[step:ci.index("- name:", step + 1)]
        self.assertIn(COMPILED.pattern, body)
        # Bytes, not characters, and from a file, so a failed listing fails the step.
        self.assertIn('git ls-files -z > "$RUNNER_TEMP/tracked"', body)
        self.assertIn("LC_ALL=C grep -zaE", body)
        self.assertIn('"$RUNNER_TEMP/tracked" | tr', body)


if __name__ == "__main__":
    unittest.main()
