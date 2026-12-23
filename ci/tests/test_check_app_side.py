"""Tests for ci/check_app_side.py, which says when launcher files that only a new
app build can replace have changed since the app players have (#53).

Each test builds a throwaway game repository with its releases as tags, as the
release workflow leaves them. Standard library only:

    python3 -B -m unittest discover -s ci/tests -v
"""

from __future__ import annotations

import json
import pathlib
import shutil
import subprocess
import sys
import time
import unittest

from test_release_scripts import CI_DIR, Sandbox

BUILD_INFO = "addons/launcher/build_info.gd"
CONFIG = "addons/launcher/launcher_config.gd"
CODE = 'extends Node\n## What it is.\nvar a := "one"  # why\n\nfunc f() -> int:\n\treturn 1\n'


def version(number):
    return json.dumps({"game_name": "Game", "version_name": "0.1.0", "binary_version": number})


class AppSideBase(Sandbox):
    SCRIPTS = ("check_app_side.py", "make_pot.py", "publish_release.sh")

    def setUp(self):
        super().setUp()
        self.summary = pathlib.Path(self._dir.name) / "summary.md"
        self.commit("Add the launcher", {BUILD_INFO: CODE, CONFIG: CODE, "version.json": version(1)})

    def check(self, *args, cwd=None, **env):
        run = subprocess.run([sys.executable, "-I", "ci/check_app_side.py", *args], cwd=cwd or self.root,
                             env=self.env(GITHUB_REPOSITORY="me/game", GITHUB_STEP_SUMMARY=str(self.summary), **env),
                             capture_output=True, text=True)
        self.assertEqual((run.returncode, run.stderr), (0, ""), run.stdout)
        return run.stdout

    def release(self, content, name="0.1.0"):
        self.git("tag", "v%s+%d" % (name, content))

    def assertSilent(self, **env):
        self.assertEqual(self.check("--note", **env), "")
        self.assertNotIn("::warning::", self.check(**env))
        self.assertFalse(self.summary.exists())


class CheckAppSide(AppSideBase):
    def test_a_changed_file_is_named_with_the_oldest_app_a_player_can_have(self):
        self.release(1)
        self.commit("Other work", {"game.gd": "extends Node\n"})
        self.release(2)
        self.commit("Sync launcher", {BUILD_INFO: CODE + "var b := 2\n"})
        out = self.check()
        self.assertIn("::warning::%s changed since v0.1.0+1, the oldest release whose app is not offered a new one." % BUILD_INFO, out)
        self.assertNotIn(CONFIG, out)
        note = self.check("--note")
        self.assertIn("- `%s`\n" % BUILD_INFO, note)
        self.assertEqual(self.summary.read_text(encoding="utf-8").strip(), note.strip())
        # Still said by every later release, until the number goes up.
        self.release(3)
        self.commit("More", {"game.gd": "extends Node2D\n"})
        self.assertIn("since v0.1.0+1,", self.check("--note"))

    def test_raising_the_number_ends_it_and_a_later_change_starts_from_there(self):
        self.release(1)
        self.commit("Sync launcher", {CONFIG: CODE + "var b := 2\n"})
        self.release(2)
        self.commit("New app build", {"version.json": version(2)})
        self.assertSilent()
        self.release(3)
        self.assertSilent()
        self.commit("Sync launcher", {CONFIG: CODE + "var b := 3\n"})
        self.assertIn("since v0.1.0+3, the oldest release whose app is not offered a new one", self.check("--note"))

    def test_releases_are_ordered_by_number_not_by_name(self):
        self.release(9, "0.9.0")
        self.commit("New app build", {"version.json": version(2), BUILD_INFO: CODE + "var b := 2\n"})
        self.release(99, "0.10.0")
        self.commit("Sync launcher", {BUILD_INFO: CODE + "var b := 3\n"})
        self.release(100, "0.1.0")
        self.assertIn("since v0.10.0+99,", self.check("--note"))

    def test_comments_and_blank_lines_are_not_a_reason_to_reinstall(self):
        self.release(1)
        self.commit("Reword", {BUILD_INFO: CODE.replace("What it is", "What else it is").replace("# why", "# because")
                               .replace("\n\nfunc", "\n\n\n# f\nfunc")})
        self.assertSilent()
        self.commit("A string is code", {BUILD_INFO: CODE.replace('"one"', '"two"')})
        self.assertIn(BUILD_INFO, self.check("--note"))

    def test_the_version_stamp_every_sync_writes_is_not_one_of_them(self):
        self.commit("Stamp", {"addons/launcher/launcher_version.gd": 'const COMMIT: String = "a"\n'})
        self.release(1)
        self.commit("Sync", {"addons/launcher/launcher_version.gd": 'const COMMIT: String = "b"\n',
                             "addons/launcher/update_service.gd": "extends Node\n"})
        self.assertSilent()

    def test_nothing_is_said_where_no_player_can_have_an_older_one(self):
        self.commit("Before any release", {BUILD_INFO: CODE + "var b := 2\n"})
        self.assertSilent()

    def test_a_launcher_added_or_removed_since_is_not_a_changed_one(self):
        self.git("rm", "-q", BUILD_INFO)
        self.commit("Before the launcher")
        self.release(1)
        self.commit("Add it", {BUILD_INFO: CODE})
        self.assertSilent()
        self.git("rm", "-q", CONFIG)
        self.commit("Take one away")
        self.assertSilent()

    def test_a_number_lowered_again_does_not_hide_the_apps_from_before(self):
        # An app is offered a new one for a higher number only, so both 1s and the 2 are stuck.
        self.release(1)
        self.commit("New app build", {"version.json": version(2)})
        self.release(2)
        self.commit("Take it back", {"version.json": version(1), BUILD_INFO: CODE + "var b := 2\n"})
        self.assertIn("since v0.1.0+1,", self.check("--note"))
        # And with the number raised past the lowest, the oldest 2 is the one, not the newest.
        self.release(3)
        self.commit("Raise it", {"version.json": version(2)})
        self.release(4)
        self.assertIn("since v0.1.0+2,", self.check("--note"))

    def test_an_app_with_a_higher_number_is_never_offered_a_lower_one(self):
        self.commit("Too high", {"version.json": version(9)})
        self.release(2)
        self.commit("Back to one", {"version.json": version(1), BUILD_INFO: CODE + "var b := 2\n"})
        self.assertIn("since v0.1.0+2,", self.check("--note"))

    def test_a_release_that_is_not_in_this_history_does_not_count(self):
        self.commit("New", {BUILD_INFO: CODE + "var b := 2\n"})
        self.git("checkout", "-q", "-b", "other", "HEAD~1")
        self.commit("Elsewhere")
        self.release(2)
        self.git("checkout", "-q", "-")
        self.assertSilent()

    # -- releases in a separate repository ----------------------------------
    def releases_repo(self, *tags):
        """A repository of releases alone: its tags are on commits of its own."""
        where = pathlib.Path(self._dir.name) / "releases"
        if not where.exists():
            self.git("init", "-q", str(where))
            self.git("-C", str(where), "commit", "-q", "--allow-empty", "-m", "README")
            (self.home / "gitconfig").write_text(
                '[url "file://%s"]\n\tinsteadOf = https://github.com/me/releases.git\n' % where, encoding="utf-8")
        for tag in tags:
            self.git("-C", str(where), "tag", "-a", "-m", tag, tag)
        return {"RELEASE_REPO": "me/releases", "GIT_CONFIG_GLOBAL": str(self.home / "gitconfig")}

    def release_elsewhere(self):
        return self.releases_repo("v0.1.0+%s" % self.git("rev-list", "--count", "HEAD"))

    def test_a_game_that_releases_elsewhere_is_compared_with_the_commit_each_was_built_from(self):
        self.commit("One")
        self.git("checkout", "-q", "-b", "side")
        self.commit("Two", {"side.gd": "extends Node\n"})
        self.git("checkout", "-q", "-")
        self.commit("Three")
        self.git("merge", "-q", "--no-ff", "-m", "Merge side", "side")
        env = self.release_elsewhere()
        self.assertSilent(**env)
        self.commit("Sync launcher", {BUILD_INFO: CODE + "var b := 2\n"})
        self.assertIn("since v0.1.0+5,", self.check("--note", **env))
        self.commit("New app build", {"version.json": version(2)})
        self.assertEqual(self.check("--note", **env), "")
        self.release_elsewhere()
        self.commit("Sync launcher", {BUILD_INFO: CODE + "var b := 3\n"})
        self.assertIn("since v0.1.0+7,", self.check("--note", **env))

    def test_a_game_that_releases_elsewhere_and_has_not_yet_is_told_nothing(self):
        # A sync merged before the first release: the only app there is has the new files.
        env = self.releases_repo()
        self.commit("Sync launcher", {BUILD_INFO: CODE + "var b := 2\n"})
        self.assertSilent(**env)
        self.release_elsewhere()
        self.commit("More")
        self.assertSilent(**env)

    def test_a_number_raised_with_the_sync_in_one_push_is_not_reported_either(self):
        self.release_elsewhere()
        self.commit("New app build", {"version.json": version(2)})
        self.commit("Sync launcher", {BUILD_INFO: CODE + "var b := 2\n"})
        self.assertSilent(**self.release_elsewhere())

    def test_releases_from_before_a_move_elsewhere_still_count(self):
        self.release(1)
        self.commit("Sync launcher", {BUILD_INFO: CODE + "var b := 2\n"})
        self.assertIn("since v0.1.0+1,", self.check("--note", **self.release_elsewhere()))

    UNREAD = "::warning::Could not tell for certain whether launcher files built into the app have changed"

    def run_unread(self, *args, script="ci/check_app_side.py", **env):
        run = subprocess.run([sys.executable, "-I", script, *args], cwd=self.root,
                             env=self.env(GITHUB_REPOSITORY="me/game", GITHUB_STEP_SUMMARY=str(self.summary), **env),
                             capture_output=True, text=True)
        self.assertEqual(run.returncode, 0, run.stderr)
        return run.stdout, run.stderr

    def test_a_releases_repository_that_cannot_be_read_is_said_and_stops_nothing(self):
        env = self.releases_repo()
        (self.home / "gitconfig").write_text('[url "file:///nowhere"]\n\tinsteadOf = https://github.com/\n', encoding="utf-8")
        self.commit("Sync launcher", {BUILD_INFO: CODE + "var b := 2\n"})
        # Not that nothing has changed, which it cannot know. A name that is not one is not
        # asked for.
        for repo in ("me/releases", "--upload-pack=x", "me/../../x", "me"):
            with self.subTest(repo=repo):
                env["RELEASE_REPO"] = repo
                out, err = self.run_unread(**env)
                self.assertTrue(out.startswith(self.UNREAD), out)
                self.assertEqual((out.count("\n"), err), (1, ""))
                # The pull request's text is what --note prints, so there it goes to the log.
                out, err = self.run_unread("--note", **env)
                self.assertEqual(out, "")
                self.assertTrue(err.startswith(self.UNREAD), err)
        # This repository's own releases still count, and it under another case is not elsewhere.
        self.git("tag", "v0.1.0+1", "HEAD~1")
        env["RELEASE_REPO"] = "me/releases"
        self.assertIn("since v0.1.0+1,", self.run_unread("--note", **env)[0])
        env["RELEASE_REPO"] = "Me/Game"
        self.assertIn("since v0.1.0+1,", self.check("--note", **env))

    def test_the_jobs_own_git_configuration_is_not_used_for_it(self):
        # actions/checkout leaves the job's token in it, for every request to github.com.
        env = self.release_elsewhere()
        # Here it would refuse the local repository that stands in for the releases one.
        self.git("config", "protocol.file.allow", "never")
        self.commit("Sync launcher", {BUILD_INFO: CODE + "var b := 2\n"})
        self.assertIn("since v0.1.0+1,", self.check("--note", **env))

    def test_a_server_that_never_answers_is_not_waited_for(self):
        text = (self.root / "ci/check_app_side.py").read_text(encoding="utf-8")
        self.assertEqual(text.count("timeout=15"), 1)
        quick = self.root / "ci/quick.py"
        quick.write_text(text.replace("timeout=15", "timeout=0.5"), encoding="utf-8")
        real = shutil.which("git")
        (self.bin / "git").write_text('#!/bin/sh\n[ "$1" = ls-remote ] && exec sleep 30\nexec "%s" "$@"\n' % real, encoding="utf-8")
        (self.bin / "git").chmod(0o755)
        started = time.monotonic()
        out, _ = self.run_unread(script="ci/quick.py", RELEASE_REPO="me/releases")
        self.assertTrue(out.startswith(self.UNREAD), out)
        self.assertLess(time.monotonic() - started, 20)

    def test_a_clone_without_history_compares_what_is_not_committed_yet(self):
        self.release(1)
        self.commit("An earlier sync", {CONFIG: CODE + "var b := 2\n"})
        clone = pathlib.Path(self._dir.name) / "clone"
        self.git("clone", "-q", "--depth", "1", "file://%s" % self.root, str(clone))
        self.assertEqual(self.check("--note", cwd=clone), "")
        (clone / BUILD_INFO).write_text(CODE + "var b := 2\n", encoding="utf-8")
        note = self.check("--note", cwd=clone)
        self.assertIn("Changed in this sync:", note)
        self.assertNotIn(CONFIG, note)

    def test_the_advice_says_when_to_raise_the_number(self):
        # Raised before the sync is merged, everyone downloads an app without the files.
        self.release(1)
        self.commit("Sync launcher", {BUILD_INFO: CODE + "var b := 2\n"})
        self.assertIn("in the pull request that brings them or after it is merged, not before", self.check("--note"))

    def test_a_launcher_file_that_is_a_link_to_a_device_is_not_read(self):
        self.release(1)
        (self.root / BUILD_INFO).unlink()
        (self.root / BUILD_INFO).symlink_to("/dev/zero")
        self.assertSilent()

    def test_a_tag_that_is_not_a_releases_is_neither_read_nor_printed(self):
        self.release(1)
        for tag in ("v`x`+5", "v1$(id)+6", "vnext+rc", "v1+2+3"):
            self.git("tag", tag)
        self.commit("Sync launcher", {BUILD_INFO: CODE + "var b := 2\n"})
        self.assertIn("since v0.1.0+1,", self.check("--note"))

    def test_a_version_file_it_cannot_read_stops_nothing(self):
        self.release(1)
        for text in ("{", "[]", '{"binary_version": null}', '{"binary_version": "x"}', "{}"):
            with self.subTest(text=text):
                self.commit("Break it", {"version.json": text, BUILD_INFO: CODE + "var b := 2\n"})
                self.assertSilent()

    def test_a_summary_it_cannot_write_stops_nothing(self):
        self.release(1)
        self.commit("Sync launcher", {BUILD_INFO: CODE + "var b := 2\n"})
        self.summary.mkdir()
        self.assertIn("Could not write the run summary", self.check())


class TheReleaseSaysIt(AppSideBase):
    """publish_release.sh, which every game has after a sync, runs it."""

    def setUp(self):
        super().setUp()
        self.skip_without_gnu_tools()
        # Release exists or not, and every call works.
        (self.bin / "gh").write_text("#!/usr/bin/env bash\nexit 0\n", encoding="utf-8")
        self.release(1)
        self.commit("Sync launcher", {BUILD_INFO: CODE + "var b := 2\n"})
        out = self.root / "build" / "release"
        out.mkdir(parents=True)
        (out / "manifest.json").write_text("{}", encoding="utf-8")

    def publish(self, **env):
        base = {"TAG": "v0.1.0+3", "VERSION_NAME": "0.1.0", "GAME_NAME": "Game", "APK_NAME": "game.apk",
                "EXE_NAME": "Game.exe", "BINARY_VERSION": "1", "CONTENT_VERSION": "3",
                "GITHUB_REPOSITORY": "me/game", "GITHUB_STEP_SUMMARY": str(self.summary)}
        base.update(env)
        result = self.run_script("publish_release.sh", **base)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout

    def test_after_it_is_published(self):
        out = self.publish()
        self.assertLess(out.index("Published v0.1.0+3"), out.index("::warning::" + BUILD_INFO))
        self.assertIn(BUILD_INFO, self.summary.read_text(encoding="utf-8"))

    def test_not_for_a_branch_build(self):
        self.assertNotIn(BUILD_INFO, self.publish(RELEASE_BRANCH="dev"))
        self.assertFalse(self.summary.exists())

    def test_a_check_that_breaks_does_not_fail_a_release_that_is_out(self):
        (self.root / "ci" / "check_app_side.py").write_text("raise SystemExit(3)\n", encoding="utf-8")
        self.assertIn("Could not tell whether", self.publish())


if __name__ == "__main__":
    unittest.main()
