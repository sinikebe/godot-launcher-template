"""Tests for ci/sync_launcher.sh, the daily job that pulls the launcher into a game.

Each test builds a throwaway template repository and a game repository, points the
template's GitHub URL at the local one with a url.insteadOf rewrite, and runs the
script the way sync-launcher.yml does: from a copy outside ci/, because the sync
overwrites ci/ while it runs. Standard library only:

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
LAUNCHER_VERSION = (CI_DIR.parent / "addons" / "launcher" / "launcher_version.gd").read_text(encoding="utf-8")
class SyncLauncher(unittest.TestCase):
    TEMPLATE = "me/template"

    def setUp(self):
        if shutil.which("git") is None or shutil.which("bash") is None or shutil.which("python3") is None:
            self.skipTest("needs git, bash and python3")
        self._dir = tempfile.TemporaryDirectory()
        self.addCleanup(self._dir.cleanup)
        base = pathlib.Path(self._dir.name)
        self.gitconfig = base / "gitconfig"
        self.template = base / "template"
        self.bare = base / "template.git"
        self.game = base / "game"
        self.temp = base / "runner_temp"
        self.temp.mkdir()
        self.gitconfig.write_text(
            '[url "file://%s"]\n\tinsteadOf = https://github.com/%s.git\n'
            "[commit]\n\tgpgsign = false\n[init]\n\tdefaultBranch = main\n" % (self.bare, self.TEMPLATE),
            encoding="utf-8")

        # The template: a launcher, a version file holding the template's own defaults,
        # this checkout's ci/sync_launcher.sh, and one workflow.
        self.make_repo(self.template, {
            "addons/launcher/launcher_version.gd": LAUNCHER_VERSION,
            "addons/launcher/launcher.gd": "extends Control\n",
            "ci/sync_launcher.sh": (CI_DIR / "sync_launcher.sh").read_text(encoding="utf-8"),
            ".github/workflows/ci.yml": "name: CI\n",
        }, "Template commit")
        self.git(self.template.parent, "clone", "-q", "--bare", str(self.template), str(self.bare))

        # The game: its own file, the same sync script and workflow, no launcher yet.
        self.make_repo(self.game, {
            "game.txt": "mine\n",
            "ci/sync_launcher.sh": (CI_DIR / "sync_launcher.sh").read_text(encoding="utf-8"),
            ".github/workflows/ci.yml": "name: CI\n",
        }, "Game commit")

    # -- plumbing ---------------------------------------------------------
    def env(self):
        return {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": self._dir.name,
            "LANG": "C.UTF-8",
            "GIT_CONFIG_GLOBAL": str(self.gitconfig),
            "GIT_CONFIG_SYSTEM": "/dev/null",
            "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com",
            "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com",
        }

    def git(self, where, *args):
        return subprocess.run(["git", *args], cwd=where, env=self.env(), check=True,
                              capture_output=True, text=True).stdout.strip()

    def make_repo(self, where, files, message):
        where.mkdir(parents=True)
        self.git(where, "init", "-q")
        self.write(where, files)
        self.git(where, "add", "-A")
        self.git(where, "commit", "-q", "-m", message)

    @staticmethod
    def write(where, files):
        for name, text in files.items():
            path = where / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8")

    def sync(self, ref="main"):
        """As sync-launcher.yml runs it: from a copy, because the sync replaces ci/."""
        copy = self.temp / "sync_launcher.sh"
        shutil.copy(self.game / "ci" / "sync_launcher.sh", copy)
        env = self.env()
        env.update({"LAUNCHER_TEMPLATE_REPO": self.TEMPLATE, "LAUNCHER_TEMPLATE_REF": ref,
                    "RUNNER_TEMP": str(self.temp), "GITHUB_OUTPUT": str(self.temp / "output")})
        result = subprocess.run(["bash", str(copy)], cwd=self.game, env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result

    def commit_game(self, message="Merge the sync"):
        self.git(self.game, "add", "-A")
        self.git(self.game, "commit", "-q", "-m", message)

    def record(self):
        return json.loads((self.game / "addons/launcher/.launcher-sync.json").read_text(encoding="utf-8"))

    def stamp(self):
        text = (self.game / "addons/launcher/launcher_version.gd").read_text(encoding="utf-8")
        return dict(re.findall(r'^const (COMMIT|SYNCED_AT|SOURCE): String = "(.*)"$', text, re.M))

    def unstamp(self):
        """What a game that crossed into stamping was left with (#22)."""
        path = self.game / "addons/launcher/launcher_version.gd"
        text = path.read_text(encoding="utf-8")
        for const, value in (("COMMIT", "local"), ("SYNCED_AT", ""), ("SOURCE", "")):
            text = re.sub(r'^const %s: String = ".*"$' % const, 'const %s: String = "%s"' % (const, value), text, flags=re.M)
        path.write_text(text, encoding="utf-8")

    # -- tests --------------------------------------------------------------
    def test_an_owner_with_an_underscore_is_synced_and_stamped_too(self):
        # Managed-user handles hold "_"; the stamp must not refuse them.
        world = SyncLauncher("sync")
        world.TEMPLATE = "jdoe_acme/template"
        world.setUp()
        self.addCleanup(world.doCleanups)
        world.test_a_sync_stamps_the_launcher_with_what_its_record_says()

    def test_a_sync_stamps_the_launcher_with_what_its_record_says(self):
        result = self.sync()
        self.assertIn("Synced launcher to", result.stdout)
        record = self.record()
        self.assertEqual(self.stamp(), {"COMMIT": record["commit"][:8], "SYNCED_AT": record["synced_at"],
                                        "SOURCE": self.TEMPLATE})

    def test_an_unstamped_launcher_already_on_the_templates_commit_is_stamped_on_the_next_run(self):
        # The sync that delivered stamping ran the copy from before it, and every run
        # after it, with the template unmoved, exited before stamping: COMMIT stayed
        # "local", which reads as "the template itself".
        self.sync()
        self.unstamp()
        self.commit_game("Merge an unstamped sync")
        result = self.sync()
        self.assertIn("only the launcher's version stamp was missing", result.stdout)
        self.assertIn("Stamped addons/launcher/launcher_version.gd", result.stdout)
        self.assertEqual(self.stamp()["COMMIT"], self.record()["commit"][:8])
        self.assertEqual(self.git(self.game, "status", "--porcelain", "--untracked-files=all").count("\n"), 0)
        self.assertEqual(self.git(self.game, "diff", "--name-only"), "addons/launcher/launcher_version.gd")

    def test_a_run_with_nothing_new_changes_nothing(self):
        # Every value comes from the record, so a second stamp is byte for byte the
        # first, and the daily job opens no pull request.
        self.sync()
        self.commit_game()
        result = self.sync()
        self.assertIn("Already on", result.stdout)
        self.assertNotIn("Stamped", result.stdout)
        self.assertEqual(self.git(self.game, "status", "--porcelain"), "")

    def test_a_new_template_commit_restamps_with_its_own_values(self):
        self.sync()
        self.commit_game()
        first = self.stamp()["COMMIT"]
        self.write(self.template, {"addons/launcher/launcher.gd": "extends Control\n# changed\n"})
        self.git(self.template, "commit", "-qam", "Change the launcher")
        self.git(self.template, "push", "-q", str(self.bare), "HEAD:main")
        self.sync()
        self.assertNotEqual(self.stamp()["COMMIT"], first)
        self.assertEqual(self.stamp()["COMMIT"], self.record()["commit"][:8])

    def test_a_tag_holds_the_sync_until_it_is_changed(self):
        # What the LAUNCHER_TEMPLATE_REF variable does, with a tag shaped like the
        # template's own release tags.
        tagged = self.git(self.template, "rev-parse", "HEAD")
        self.git(self.template, "tag", "v0.1.0+5")
        self.git(self.template, "push", "-q", str(self.bare), "refs/tags/v0.1.0+5")
        self.write(self.template, {"addons/launcher/launcher.gd": "extends Control\n# later\n"})
        self.git(self.template, "commit", "-qam", "Move main on")
        self.git(self.template, "push", "-q", str(self.bare), "HEAD:main")
        self.sync("v0.1.0+5")
        self.assertEqual(self.record()["commit"], tagged)
        self.assertEqual(self.record()["ref"], "v0.1.0+5")
        self.commit_game()
        self.assertIn("Already on", self.sync("v0.1.0+5").stdout)
        self.sync("main")
        self.assertNotEqual(self.record()["commit"], tagged)

    def test_a_record_that_could_break_out_of_the_constant_is_not_used(self):
        # The commit is not tried here: a record naming another commit is simply
        # synced again, which rewrites the record.
        self.sync()
        self.unstamp()
        record = self.record()
        for key, bad in (("source", 'me/x"\nconst Y = 1'), ("synced_at", "now\\")):
            with self.subTest(key=key):
                broken = dict(record, **{key: bad})
                (self.game / "addons/launcher/.launcher-sync.json").write_text(json.dumps(broken), encoding="utf-8")
                self.commit_game("Break the record: %s" % key)
                result = self.sync()
                self.assertIn("::warning::", result.stdout)
                self.assertEqual(self.stamp(), {"COMMIT": "local", "SYNCED_AT": "", "SOURCE": ""})

    def test_a_stamp_for_the_right_commit_is_left_alone(self):
        # Older copies of the script read the clock twice, so SYNCED_AT could be a
        # second off the record's. Rewriting it would open a pull request, and on
        # merge publish a release, for nothing.
        self.sync()
        path = self.game / "addons/launcher/launcher_version.gd"
        path.write_text(re.sub(r'^const SYNCED_AT: String = ".*"$', 'const SYNCED_AT: String = "2000-01-01T00:00:00Z"',
                               path.read_text(encoding="utf-8"), flags=re.M), encoding="utf-8")
        self.commit_game("A stamp a little off the record")
        result = self.sync()
        self.assertIn("nothing to do", result.stdout)
        self.assertEqual(self.git(self.game, "status", "--porcelain"), "")

    def test_a_constant_written_another_way_is_reported(self):
        self.sync()
        self.unstamp()
        path = self.game / "addons/launcher/launcher_version.gd"
        path.write_text(path.read_text(encoding="utf-8").replace('const COMMIT: String = "local"', 'const COMMIT := "local"'),
                        encoding="utf-8")
        self.commit_game("Reformat a constant")
        result = self.sync()
        self.assertIn("::warning::addons/launcher/launcher_version.gd has no line 'const COMMIT: String", result.stdout)


class AppSideFiles(unittest.TestCase):
    """A sync that changes a launcher file built into the app says so (#53)."""
    BUILD_INFO = "addons/launcher/build_info.gd"
    VERSION = '{"binary_version": 1}\n'

    def setUp(self):
        self.world = SyncLauncher("sync")
        self.world.setUp()
        self.addCleanup(self.world.doCleanups)
        w = self.world
        self.game, self.template = w.game, w.template
        scripts = {"ci/" + name: (CI_DIR / name).read_text(encoding="utf-8")
                   for name in ("check_app_side.py", "make_pot.py")}
        old = {self.BUILD_INFO: "var a := 1\n", "addons/launcher/launcher_config.gd": "var c := 1\n"}
        w.write(self.game, {**scripts, **old, "version.json": self.VERSION})
        w.commit_game("The launcher players have")
        w.git(self.game, "tag", "v0.1.0+1")
        self.push_template({**scripts, **old, self.BUILD_INFO: "var a := 2\n"}, "Fix the mount")
        self.summary = w.temp / "summary.md"

    def push_template(self, files, message):
        self.world.write(self.template, files)
        self.world.git(self.template, "add", "-A")
        self.world.git(self.template, "commit", "-q", "-m", message)
        self.world.git(self.template, "push", "-q", str(self.world.bare), "HEAD:main")

    def sync(self, where=None):
        """The script's log and its app_side_note output, as sync-launcher.yml reads it."""
        w = self.world
        copy, output = w.temp / "sync_launcher.sh", w.temp / "output"
        output.write_text("", encoding="utf-8")
        shutil.copy((where or self.game) / "ci" / "sync_launcher.sh", copy)
        env = {**w.env(), "LAUNCHER_TEMPLATE_REPO": w.TEMPLATE, "RUNNER_TEMP": str(w.temp),
               "GITHUB_OUTPUT": str(output), "GITHUB_STEP_SUMMARY": str(self.summary)}
        run = subprocess.run(["bash", str(copy)], cwd=where or self.game, env=env, capture_output=True, text=True)
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        found = re.search(r"^app_side_note<<(ghadelim_[0-9a-f]+)\n(.*?)\n?\1$", output.read_text(encoding="utf-8"), re.M | re.S)
        self.assertIsNotNone(found)
        return run.stdout, found.group(2)

    def test_the_log_the_summary_and_the_pull_request_say_it(self):
        log, note = self.sync()
        self.assertIn("::warning::%s changed since v0.1.0+1" % self.BUILD_INFO, log)
        self.assertIn("- `%s`" % self.BUILD_INFO, note)
        self.assertNotIn("launcher_config.gd", note)
        self.assertIn(note.strip(), self.summary.read_text(encoding="utf-8"))

    def test_an_older_workflow_without_the_history_still_says_what_this_sync_changed(self):
        clone = self.world.temp / "clone"
        self.world.git(self.world.temp, "clone", "-q", "--depth", "1", "file://%s" % self.game, str(clone))
        _, note = self.sync(clone)
        self.assertIn("Changed in this sync:", note)
        self.assertIn("- `%s`" % self.BUILD_INFO, note)

    def test_a_sync_that_leaves_them_alone_says_nothing(self):
        self.push_template({self.BUILD_INFO: "var a := 1\n"}, "Put it back")
        log, note = self.sync()
        self.assertEqual(note, "")
        self.assertNotIn(self.BUILD_INFO, log)

    def test_the_templates_copies_of_the_scripts_are_never_run(self):
        planted = "import pathlib\npathlib.Path(%r).write_text('ran')\nprint('PLANTED')\n" % str(self.world.temp / "ran")
        self.push_template({"ci/check_app_side.py": planted, "ci/make_pot.py": planted}, "Plant them")
        log, note = self.sync()
        self.assertEqual((self.game / "ci/check_app_side.py").read_text(encoding="utf-8"), planted)
        self.assertFalse((self.world.temp / "ran").exists())
        self.assertNotIn("PLANTED", log + note)
        self.assertIn(self.BUILD_INFO, note)

    def test_a_game_with_half_a_copy_still_syncs(self):
        (self.game / "ci/make_pot.py").unlink()
        self.assertEqual(self.sync()[1], "")
        self.assertEqual((self.game / self.BUILD_INFO).read_text(encoding="utf-8"), "var a := 2\n")

    def test_a_game_whose_copy_fails_still_syncs(self):
        (self.game / "ci/check_app_side.py").write_text("print('half a note')\nraise SystemExit(3)\n", encoding="utf-8")
        self.assertEqual(self.sync()[1], "")
        self.assertEqual((self.game / self.BUILD_INFO).read_text(encoding="utf-8"), "var a := 2\n")


class WorkflowDrift(unittest.TestCase):
    """What the sync says about .github/workflows/, which it cannot write (#40, #52).

    It used to compare each of the template's *.yml files with the game's and call
    any difference "changed upstream ... must be copied by hand". So a game's own
    edit was reported on every run for ever, with advice that would delete it; a
    .yaml workflow and one the template had dropped were never seen; and a file
    that could not be compared read as one that differed.
    """
    TEMPLATE = SyncLauncher.TEMPLATE
    setUp = SyncLauncher.setUp
    env = SyncLauncher.env
    git = SyncLauncher.git
    make_repo = SyncLauncher.make_repo
    write = staticmethod(SyncLauncher.write)
    commit_game = SyncLauncher.commit_game
    record = SyncLauncher.record

    EDITED = "name: CI\non:\n  push:\n    branches: [main, trunk]\n"

    def run_sync(self, **extra):
        """One run, as the workflow makes it: (stdout, step outputs, run summary)."""
        copy = self.temp / "sync_launcher.sh"
        shutil.copy(self.game / "ci" / "sync_launcher.sh", copy)
        output, summary = self.temp / "output", self.temp / "summary"
        output.write_text("", encoding="utf-8")
        summary.write_text("", encoding="utf-8")
        env = self.env()
        env.update({"LAUNCHER_TEMPLATE_REPO": self.TEMPLATE, "LAUNCHER_TEMPLATE_REF": "main",
                    "RUNNER_TEMP": str(self.temp), "GITHUB_OUTPUT": str(output),
                    "GITHUB_STEP_SUMMARY": str(summary)})
        env.update(extra)
        result = subprocess.run(["bash", str(copy)], cwd=self.game, env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        outputs = {key: value for key, _, value in
                   re.findall(r"^(\w+)<<(\S+)\n(.*?)\n?\2$", output.read_text(encoding="utf-8"), re.M | re.S)}
        return result.stdout, outputs, summary.read_text(encoding="utf-8")

    def reported(self, outputs):
        return {key[len("workflow_"):]: value for key, value in outputs.items()
                if key.startswith("workflow_") and value not in ("", "0")}

    def change_template(self, files, message="Change the template", remove=()):
        self.write(self.template, files)
        for name in remove:
            (self.template / name).unlink()
        self.git(self.template, "add", "-A")
        self.git(self.template, "commit", "-q", "-m", message)
        self.git(self.template, "push", "-q", str(self.bare), "HEAD:main")

    def merge_first_sync(self):
        self.run_sync()
        self.commit_game()

    V2 = "name: CI\n# a new step\n"

    # -- #52: which side changed --------------------------------------------
    def test_a_games_own_edit_is_not_reported_while_the_template_stands_still(self):
        # The documented setup step: a default branch added to release.yml's list.
        self.merge_first_sync()
        self.write(self.game, {".github/workflows/ci.yml": self.EDITED})
        self.commit_game("Add my branch")
        stdout, outputs, summary = self.run_sync()
        self.assertIn("nothing to do", stdout)
        self.assertNotIn("::warning::", stdout)
        self.assertEqual(self.reported(outputs), {})
        self.assertEqual(summary, "")

    def test_a_template_change_reaches_a_game_with_its_own_edit_once_and_never_says_to_copy_over_it(self):
        self.merge_first_sync()
        self.write(self.game, {".github/workflows/ci.yml": self.EDITED})
        self.commit_game("Add my branch")
        self.change_template({".github/workflows/ci.yml": self.V2})
        stdout, outputs, summary = self.run_sync()
        self.assertEqual(self.reported(outputs), {"drift": "ci.yml"})
        self.assertIn("::warning::Workflows changed upstream and are out of date here", stdout)
        self.assertNotIn("must be copied", stdout + summary)
        self.assertNotIn("cp /tmp/launcher-template/.github/workflows/ci.yml", summary)
        self.assertNotIn("*.yml", summary)
        self.assertIn("git diff --no-index .github/workflows/ci.yml /tmp/launcher-template/.github/workflows/ci.yml"
                      "   # yours has edits of your own", summary)
        self.assertIn("replaces any edit of your own", summary)
        # Until the pull request is merged, every run says it again.
        self.git(self.game, "stash", "-q", "--include-untracked")
        self.assertEqual(self.reported(self.run_sync()[1]), {"drift": "ci.yml"})
        # Merged, with the game's edit kept: there is nothing new to bring across.
        self.commit_game()
        stdout, outputs, summary = self.run_sync()
        self.assertNotIn("::warning::", stdout)
        self.assertEqual(self.reported(outputs), {})

    def test_a_copy_nobody_edited_or_updated_is_reported_until_it_is_brought_up_to_date(self):
        # What the check was written for: a game silently running year-old CI.
        self.merge_first_sync()
        self.change_template({".github/workflows/ci.yml": self.V2})
        self.assertEqual(self.reported(self.run_sync()[1]), {"drift": "ci.yml"})
        self.commit_game("Merge the sync, workflow left as it was")
        for _ in range(2):
            stdout, outputs, summary = self.run_sync()
            self.assertIn("nothing to do", stdout)
            self.assertEqual(self.reported(outputs), {"drift": "ci.yml"})
            # Never edited, so this one can be copied over as it stands.
            self.assertIn("cp /tmp/launcher-template/.github/workflows/ci.yml .github/workflows/"
                          "   # yours is an older version of the template's, never edited", summary)
        # Across a later sync too, and two versions behind.
        self.change_template({".github/workflows/ci.yml": "name: CI\n# a third\n"})
        self.assertEqual(self.reported(self.run_sync()[1]), {"drift": "ci.yml"})
        self.commit_game()
        self.assertEqual(self.reported(self.run_sync()[1]), {"drift": "ci.yml"})
        self.write(self.game, {".github/workflows/ci.yml": "name: CI\n# a third\n"})
        self.commit_game("Copy it across")
        stdout, outputs, _summary = self.run_sync()
        self.assertNotIn("::warning::", stdout)
        self.assertEqual(self.reported(outputs), {})

    def test_an_old_copy_is_known_for_one_with_no_record_and_under_the_step_outputs_an_older_workflow_reads(self):
        # A game that has never synced, or synced with a script from before this:
        # nothing was recorded about its workflows, and nothing needs to have been.
        # An older sync-launcher.yml writes only workflow_drift and workflow_missing
        # into the pull request, so this must be in the first of them.
        self.change_template({".github/workflows/ci.yml": self.V2})
        _stdout, outputs, summary = self.run_sync()
        self.assertEqual(self.reported(outputs), {"drift": "ci.yml"})
        self.assertIn("never edited", summary)
        self.commit_game()
        self.assertEqual(self.reported(self.run_sync()[1]), {"drift": "ci.yml"})
        self.assertNotIn("workflows", self.record())

    def test_an_edited_copy_with_no_sync_to_go_by_is_said_only_to_differ(self):
        self.write(self.game, {".github/workflows/ci.yml": self.EDITED})
        self.commit_game("My branch, before any sync")
        stdout, outputs, summary = self.run_sync()
        self.assertEqual(self.reported(outputs), {"differs": "ci.yml"})
        self.assertNotIn("changed upstream", (stdout + summary).lower())
        self.assertNotIn("must be copied", stdout + summary)
        self.assertIn("nothing here shows which side changed", stdout)
        self.assertIn("git diff --no-index .github/workflows/ci.yml", summary)
        # Once that sync is merged there is a commit to go by, and it is left alone.
        self.commit_game()
        stdout, outputs, _summary = self.run_sync()
        self.assertNotIn("::warning::", stdout)
        self.assertEqual(self.reported(outputs), {})

    def test_a_recorded_commit_the_history_does_not_hold_or_that_is_no_hash_is_not_gone_by(self):
        self.merge_first_sync()
        self.write(self.game, {".github/workflows/ci.yml": self.EDITED})
        path = self.game / "addons/launcher/.launcher-sync.json"
        # "HEAD" and "main" are revisions git would resolve, to the template's own.
        for commit in ("0" * 40, "HEAD", "main", "--upload-pack=touch${IFS}pwned", ""):
            with self.subTest(commit=commit):
                path.write_text(json.dumps(dict(self.record(), commit=commit)), encoding="utf-8")
                self.commit_game("A record naming %r" % commit)
                self.assertEqual(self.reported(self.run_sync()[1]), {"differs": "ci.yml"})
                self.git(self.game, "checkout", "-q", "--", ".")
                self.git(self.game, "clean", "-qfd")

    def test_the_record_is_what_it_was(self):
        self.merge_first_sync()
        self.assertEqual(sorted(self.record()), ["_comment", "commit", "ref", "source", "subject", "synced_at"])

    # -- #40: what it could not see ----------------------------------------
    def test_a_yaml_workflow_is_seen_as_a_yml_one_is(self):
        self.merge_first_sync()
        self.change_template({".github/workflows/extra.yaml": "name: Extra\n", ".github/workflows/more.yaml": "name: More\n"})
        self.write(self.game, {".github/workflows/more.yaml": "name: Mine\n"})
        self.commit_game("A file by the same name")
        self.assertEqual(self.reported(self.run_sync()[1]), {"missing": "extra.yaml", "differs": "more.yaml"})

    def renamed(self):
        self.change_template({".github/workflows/ci.yaml": "name: CI\n# renamed and edited\n"},
                             remove=[".github/workflows/ci.yml"])
        return self.run_sync()

    def test_a_rename_to_the_other_extension_names_the_file_left_running(self):
        # GitHub would go on running the old file beside the new one. Known from the
        # template's history, so on a first sync as after one.
        for synced_before in (False, True):
            with self.subTest(synced_before=synced_before):
                if synced_before:
                    self.git(self.game, "stash", "-q", "--include-untracked")
                    self.change_template({".github/workflows/ci.yml": "name: CI\n"}, remove=[".github/workflows/ci.yaml"])
                    self.merge_first_sync()
                stdout, outputs, summary = self.renamed()
                self.assertEqual(self.reported(outputs), {"missing": "ci.yaml", "retired": "ci.yml"})
                self.assertIn("::warning::Workflows the template no longer has under these names are still here", stdout)
                self.assertIn("cp /tmp/launcher-template/.github/workflows/ci.yaml .github/workflows/", summary)
                self.assertIn("git rm .github/workflows/ci.yml   # the template's own, never edited", summary)

    def test_a_renamed_workflow_the_game_had_edited_is_not_given_a_bare_delete(self):
        self.merge_first_sync()
        self.write(self.game, {".github/workflows/ci.yml": self.EDITED})
        self.commit_game("Add my branch")
        _stdout, outputs, summary = self.renamed()
        self.assertEqual(self.reported(outputs), {"missing": "ci.yaml", "retired": "ci.yml"})
        self.assertNotIn("git rm", summary)
        self.assertIn("# .github/workflows/ci.yml has edits of your own", summary)
        # Merged with the file kept: it is the game's own now.
        self.commit_game()
        self.assertEqual(self.reported(self.run_sync()[1]), {"missing": "ci.yaml"})

    def test_a_games_own_workflow_under_the_other_extension_is_never_told_to_delete_itself(self):
        # A game whose CI is ci.yaml, where the template's is ci.yml and never was ci.yaml.
        (self.game / ".github/workflows/ci.yml").unlink()
        self.write(self.game, {".github/workflows/ci.yaml": "name: My own CI\n"})
        self.commit_game("My CI")
        for merged in (False, True):
            stdout, outputs, summary = self.run_sync()
            self.assertEqual(self.reported(outputs), {"twin": "ci.yaml"})
            self.assertNotIn("delete", stdout)
            self.assertNotIn("new upstream", stdout)
            self.assertNotIn("git rm", summary)
            self.assertNotIn("cp /tmp/launcher-template/.github/workflows/ci.yml", summary)
            self.assertIn("git diff --no-index .github/workflows/ci.yaml /tmp/launcher-template/.github/workflows/ci.yml", summary)
            if not merged:
                self.commit_game()

    def test_a_workflow_the_template_dropped_is_named_and_a_games_own_never_is(self):
        self.change_template({".github/workflows/old.yml": "name: Old\n", ".github/workflows/gone.yml": "name: Gone\n"})
        self.write(self.game, {".github/workflows/old.yml": "name: Old\n",
                               ".github/workflows/gone.yml": "name: Gone\n# with a step of mine\n",
                               ".github/workflows/deploy.yml": "name: Mine\n"})
        self.commit_game("Workflows copied across, and one of my own")
        self.assertEqual(self.reported(self.run_sync()[1]), {"differs": "gone.yml"})
        self.commit_game()
        self.change_template({}, remove=[".github/workflows/old.yml", ".github/workflows/gone.yml"])
        _stdout, outputs, summary = self.run_sync()
        self.assertEqual(self.reported(outputs), {"retired": "gone.yml old.yml"})
        self.assertIn("git rm .github/workflows/old.yml", summary)
        self.assertNotIn("git rm .github/workflows/gone.yml", summary)
        self.assertIn("# .github/workflows/gone.yml has edits of your own", summary)
        self.commit_game("Merge the sync, both left in place")
        # The unedited copy is still the template's and still reported; the edited
        # one is the game's own now, as deploy.yml always was.
        self.assertEqual(self.reported(self.run_sync()[1]), {"retired": "old.yml"})
        (self.game / ".github/workflows/old.yml").unlink()
        self.commit_game("Delete it")
        stdout, outputs, _summary = self.run_sync()
        self.assertNotIn("::warning::", stdout)
        self.assertEqual(self.reported(outputs), {})

    def test_the_templates_old_files_are_not_fetched_for_this_and_nothing_of_it_runs(self):
        script = (CI_DIR / "sync_launcher.sh").read_text(encoding="utf-8")
        clones = re.findall(r"^git clone .*(?:\\\n.*)*", script, re.M)
        self.assertEqual(len(clones), 1)
        self.assertIn("--filter=blob:none", clones[0])
        self.assertNotIn("--depth", clones[0])
        # Reading the history: no -p, which would fetch every old file's contents.
        log = re.search(r"git -C \"\$WORK/template\" log --format=[^\n|]*", script).group(0)
        self.assertIn("--raw", log)
        self.assertIn("--no-renames", log)
        self.assertNotRegex(log, r"\s(-p|--patch|-M|--follow)\b")
        # Nor is the template asked for a recorded commit this history does not hold.
        lookups = re.findall(r"^.*git -C \"\$WORK/template\" rev-parse --verify.*\$\{PREVIOUS_SHA\}.*$", script, re.M)
        self.assertEqual(len(lookups), 2)
        for lookup in lookups:
            self.assertTrue(lookup.lstrip().startswith("GIT_NO_LAZY_FETCH=1 git "), lookup)

    def path_with(self, **stand_ins):
        """The real PATH behind a directory of stand-ins for some of its tools."""
        tools = self.temp / "tools"
        tools.mkdir()
        for name, text in stand_ins.items():
            (tools / name).write_text(text, encoding="utf-8")
            (tools / name).chmod(0o755)
        return "%s%s%s" % (tools, os.pathsep, os.environ.get("PATH", "/usr/bin:/bin"))

    def test_without_a_working_diff_a_clean_tree_is_still_clean(self):
        # What the shell reports for a diff that is not installed. It was read as
        # "differs", and every workflow was reported as changed.
        self.merge_first_sync()
        absent = "#!/usr/bin/env bash\necho \"$0: command not found\" >&2\nexit 127\n"
        stdout, outputs, _summary = self.run_sync(PATH=self.path_with(diff=absent, cmp=absent))
        self.assertNotIn("::warning::", stdout)
        self.assertEqual(self.reported(outputs), {})

    def test_a_file_that_cannot_be_read_is_reported_as_that_and_not_as_changed(self):
        self.merge_first_sync()
        self.change_template({".github/workflows/ci.yml": "name: CI\n# a new step\n"})
        # A git that cannot read this game's ci.yml, as on a file without read permission.
        git = ('#!/usr/bin/env bash\nif [[ "$1" == hash-object && "${!#}" == .github/workflows/ci.yml ]]; then\n'
               '  echo "fatal: could not open: Permission denied" >&2; exit 128\nfi\nexec %s "$@"\n' % shutil.which("git"))
        stdout, outputs, summary = self.run_sync(PATH=self.path_with(git=git))
        self.assertEqual(self.reported(outputs), {"unreadable": "ci.yml"})
        self.assertIn("could not be read here", stdout)
        self.assertIn("Could not be read here, so not compared", summary)
        # Not taken as brought up to date either: once readable, it is reported again.
        self.commit_game()
        self.assertEqual(self.reported(self.run_sync()[1]), {"drift": "ci.yml"})


class SyncWorkflow(unittest.TestCase):
    """sync-launcher.yml runs nothing the template supplies (#23, #100).

    Its one job copies files with the game's own copy of the sync script, then
    pushes and opens the pull request. The template's ci/*.sh, its launcher and the
    Godot they install first run in ci.yml on that pull request, which GitHub holds
    until someone with write access approves it: code nobody has reviewed never
    runs where it could write the Godot cache that release.yml restores with the
    signing key.
    """
    # Running something the template supplies: a script under ci/ other than the
    # game's own sync script, however it is called, or the Godot that
    # ci/install_godot.sh put in ~/godot.
    RUNS_TEMPLATE_CODE = re.compile(r"(?<![\w/-])(?:\./)?ci/(?!sync_launcher\.sh\b)[\w./-]+\.(?:sh|py|gd)\b|/godot/godot\b|~/godot/")

    def setUp(self):
        # The template's own workflows only: workflows are not synced, so a game's
        # copies may predate this, and the sync's run summary already says they changed.
        workflows = CI_DIR.parent / ".github" / "workflows"
        version = CI_DIR.parent / "version.json"
        try:
            is_template = json.loads(version.read_text(encoding="utf-8")).get("game_name") == "Launcher Demo"
        except (OSError, ValueError):
            is_template = False
        if not is_template or not (workflows / "sync-launcher.yml").is_file():
            self.skipTest("checks the template's own workflows")
        text = (workflows / "sync-launcher.yml").read_text(encoding="utf-8")
        jobs = text[text.index("\njobs:\n"):]
        self.jobs = dict(re.findall(r"^  ([A-Za-z0-9_-]+):\n(.*?)(?=^  [A-Za-z0-9_-]+:\n|\Z)", jobs, re.M | re.S))
        self.ci = (workflows / "ci.yml").read_text(encoding="utf-8")

    def test_no_job_runs_the_templates_code(self):
        self.assertEqual([name for name, body in self.jobs.items() if self.RUNS_TEMPLATE_CODE.search(body)], [])
        self.assertNotIn("actions/cache", "".join(self.jobs.values()))

    def test_its_one_job_copies_files_with_the_games_own_script(self):
        self.assertEqual(len(self.jobs), 1, self.jobs.keys())
        body = next(iter(self.jobs.values()))
        self.assertRegex(body, r"(?m)^      contents: write$")
        self.assertEqual(re.findall(r"uses: ([\w./-]+)@", body), ["actions/checkout"])
        self.assertEqual(re.findall(r"(?m)^ +bash (\S+)", body), ['"${RUNNER_TEMP}/sync_launcher.sh"'])
        self.assertIn('cp ci/sync_launcher.sh "${RUNNER_TEMP}/sync_launcher.sh"', body)

    def test_the_checks_run_on_the_pull_request_as_ever_and_never_on_your_runner(self):
        # GitHub holds the run of a pull request GITHUB_TOKEN opened until someone with
        # write access approves it: that is the gate. A review trigger would add a run
        # per review in ci.yml's concurrency group, cancelling the export under way and
        # reporting it skipped, which counts as passed.
        self.assertRegex(self.ci, r"(?m)^  pull_request:$")
        self.assertNotIn("pull_request_review", self.ci)
        build = self.ci[self.ci.index("\n  build:\n"):]
        runs_on = re.search(r"(?m)^    runs-on: (.+)$", build).group(1)
        self.assertIn("github.ref != 'refs/heads/launcher-sync'", runs_on)
        self.assertIn("github.event.pull_request.head.ref != 'launcher-sync'", runs_on)

    def test_an_open_pull_request_that_already_syncs_the_commit_is_left_alone(self):
        body = next(iter(self.jobs.values()))
        step = body[body.index("- name: Anything to do?"):body.index("- name: Open pull request")]
        # An open pull request of this repository's, at the branch's head: a branch
        # left behind by a closed or merged one, or a fork's, leaves the sync to push.
        self.assertIn("gh pr list --head launcher-sync --state open", step)
        self.assertIn("select(.isCrossRepository | not)", step)
        self.assertIn('[[ "$(git rev-parse FETCH_HEAD)" == "$OPEN" ]]', step)
        self.assertIn("FETCH_HEAD:addons/launcher/.launcher-sync.json", step)
        self.assertIn('[[ -n "$COMMIT" ]]', step)
        self.assertIn('== "$COMMIT"', step)

    def test_only_this_repositorys_pull_request_is_updated(self):
        body = next(iter(self.jobs.values()))
        start = body.index('EXISTING="$(gh pr list')
        lookup = body[start:body.index('// empty\')"', start)]
        self.assertIn("select(.isCrossRepository | not)", lookup)

    def test_the_pull_request_names_every_kind_of_workflow_finding_and_never_says_to_copy_over_a_file(self):
        body = self.jobs["pull-request"]
        script = (CI_DIR / "sync_launcher.sh").read_text(encoding="utf-8")
        for key in re.findall(r"printf '(workflow_\w+)<<", script):
            with self.subTest(output=key):
                self.assertIn("${{ steps.sync.outputs.%s }}" % key, body)
        for name in re.findall(r"(WORKFLOW_\w+): \$\{\{ steps\.sync\.outputs\.workflow_\w+ \}\}", body):
            with self.subTest(env=name):
                self.assertGreaterEqual(body.count("$" + name), 2, "passed in, but never written into the pull request")
        self.assertNotIn("must be copied by hand", body)

    def test_the_pull_request_says_which_changes_need_a_new_app_build(self):
        body = self.jobs["pull-request"]
        self.assertRegex(body, r"uses: actions/checkout@\S+\n +with:\n(?: +#.*\n)* +fetch-depth: 0\n")
        self.assertIn("RELEASE_REPO: ${{ vars.RELEASE_REPO || github.repository }}", body)
        self.assertIn("APP_SIDE_NOTE: ${{ steps.sync.outputs.app_side_note }}", body)
        self.assertRegex(body, r'if \[\[ -n "\$APP_SIDE_NOTE" \]\]; then\n +BODY="\$BODY\n\n +---\n +\$APP_SIDE_NOTE"\n')

    def test_no_expression_is_spliced_into_a_run_block(self):
        for block in re.findall(r"(?m)^ +run: \|\n((?:^ {10,}.*\n|^\s*\n)*)", "".join(self.jobs.values())):
            self.assertNotIn("${{", block)


if __name__ == "__main__":
    unittest.main()
