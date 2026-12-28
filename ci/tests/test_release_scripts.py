"""Tests for ci/collect_changes.sh and ci/prepare_build.sh, the release steps that
run before anything is exported: they decide the version a build carries, the tag
it is published under, which patch notes ship, and (for a branch build) which app
and which user:// it is. A mistake in either ships a build that updates wrongly or
overwrites the player's real app, and no export is needed to see it.

Each test builds a throwaway git repository, copies the scripts into its ci/, and
runs them with bash, so nothing here touches this checkout. Standard library only:

    python3 -B -m unittest discover -s ci/tests -v

Needs bash 4 (mapfile) and git, as the scripts do.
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

# binary_version differs from every commit count the tests reach, so a script that
# stamps one where it means the other cannot pass by coincidence.
VERSION_JSON = {"game_name": "Launcher Demo", "version_name": "0.1.0", "binary_version": 7}

PRESETS = """[preset.0]

name="Android"
platform="Android"

[preset.0.options]

version/code=1
version/name="0.0.0"
package/unique_name="com.example.game"
package/name="Game"

[preset.1]

name="Windows Desktop"
platform="Windows Desktop"

[preset.1.options]

application/product_name="Game"
application/file_description="Game"
"""

PROJECT = """config_version=5

[application]

config/name="Launcher Demo"
run/main_scene="res://main.tscn"

[display]

window/size/viewport_width=1280
"""

SECOND_ANDROID = """
[preset.2]

name="Android Demo"
platform="Android"

[preset.2.options]

version/code=1
version/name="0.0.0"
package/unique_name="com.example.game2"
package/name="Game Two"
"""


def options_of(text, number):
    """The key="value" pairs of one [preset.N.options] section."""
    match = re.search(r"^\[preset\.%d\.options\]\n(.*?)(?=^\[|\Z)" % number, text, re.M | re.S)
    assert match, "no [preset.%d.options] section" % number
    return dict(re.findall(r'^([A-Za-z0-9_/]+)="([^"]*)"$', match.group(1), re.M))


FAKE_GH = """#!/usr/bin/env bash
echo "$@" >> "$FAKE_GH_LOG"
echo "${GH_REPO:-}" >> "$FAKE_GH_LOG.repo"
if [[ "$1" == api ]]; then
  case "${FAKE_GH_LATEST:-}" in
    found) exit 0 ;;
    404) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
    *) echo "error connecting to api.github.com" >&2; exit 1 ;;
  esac
fi
if [[ "$FAKE_GH_MODE" == ok ]]; then
  out=""
  while [[ $# -gt 0 ]]; do
    [[ "$1" == --output ]] && out="$2"
    shift
  done
  if [[ -n "${FAKE_GH_MANIFEST:-}" ]]; then printf '%s' "$FAKE_GH_MANIFEST" > "$out"; else printf '{"changelog": []}' > "$out"; fi
  exit 0
fi
exit 1
"""


class Sandbox(unittest.TestCase):
    """A scratch repo with the release scripts in ci/."""

    SCRIPTS = ("collect_changes.sh", "prepare_build.sh")

    def setUp(self):
        if shutil.which("git") is None or shutil.which("bash") is None or shutil.which("python3") is None:
            self.skipTest("needs git, bash and python3")
        bash_major = subprocess.run(["bash", "-c", "echo $BASH_VERSINFO"], capture_output=True, text=True).stdout.strip()
        if not bash_major.isdigit() or int(bash_major) < 4:
            self.skipTest("the scripts need bash 4 (mapfile); this is bash %s" % (bash_major or "?"))
        self._dir = tempfile.TemporaryDirectory()
        self.addCleanup(self._dir.cleanup)
        self.root = pathlib.Path(self._dir.name) / "repo"
        (self.root / "ci").mkdir(parents=True)
        for name in self.SCRIPTS:
            shutil.copy(CI_DIR / name, self.root / "ci" / name)
        self.bin = pathlib.Path(self._dir.name) / "bin"
        self.bin.mkdir()
        gh = self.bin / "gh"
        gh.write_text(FAKE_GH, encoding="utf-8")
        gh.chmod(0o755)
        self.gh_log = pathlib.Path(self._dir.name) / "gh.log"
        self.home = pathlib.Path(self._dir.name) / "home"
        self.home.mkdir()
        self.git("init", "-q")
        self.git("config", "commit.gpgsign", "false")

    # -- plumbing ---------------------------------------------------------
    def env(self, **extra):
        env = {
            "PATH": "%s:%s" % (self.bin, os.environ.get("PATH", "/usr/bin:/bin")),
            "HOME": str(self.home),
            "LANG": "C.UTF-8",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_SYSTEM": "/dev/null",
            "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com",
            "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com",
            "FAKE_GH_LOG": str(self.gh_log),
            "FAKE_GH_MODE": "fail",
        }
        env.update(extra)
        return env

    def skip_without_gnu_tools(self):
        """publish_release.sh uses find -printf and sha256sum, which macOS does not ship."""
        probe = subprocess.run(["find", ".", "-maxdepth", "0", "-printf", "x"], capture_output=True, cwd=self.root)
        if probe.returncode != 0 or shutil.which("sha256sum") is None:
            self.skipTest("needs GNU find and sha256sum")

    def git(self, *args):
        return subprocess.run(["git", *args], cwd=self.root, env=self.env(), check=True,
                              capture_output=True, text=True).stdout.strip()

    def commit(self, message="work", files=None):
        for name, text in (files or {}).items():
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8")
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-m", message)

    def run_script(self, script, **env):
        return subprocess.run(["bash", str(self.root / "ci" / script)], cwd=self.root,
                              env=self.env(**env), capture_output=True, text=True)

    def read(self, name):
        return (self.root / name).read_text(encoding="utf-8")


class CollectChanges(Sandbox):
    def changes(self):
        return json.loads(self.read("build/notes/changes.json"))

    def test_no_tag_describes_the_whole_history_newest_first(self):
        for subject in ("first", "second", "third"):
            self.commit(subject)
        result = self.run_script("collect_changes.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.changes(), ["third", "second", "first"])
        self.assertIn("No previous release found", result.stdout)

    def test_only_commits_since_the_latest_release_tag(self):
        self.commit("old")
        self.git("tag", "v0.1.0+1")
        self.commit("new one")
        self.commit("new two")
        result = self.run_script("collect_changes.sh")
        self.assertEqual(self.changes(), ["new two", "new one"])
        self.assertIn("Previous release: v0.1.0+1", result.stdout)

    def test_the_previous_release_is_the_highest_number_not_the_last_alphabetically(self):
        self.commit("a")
        self.git("tag", "v0.1.0+9")
        self.commit("b")
        self.git("tag", "v0.1.0+10")
        self.commit("c")
        result = self.run_script("collect_changes.sh")
        self.assertIn("Previous release: v0.1.0+10", result.stdout)
        self.assertEqual(self.changes(), ["c"])

    def test_a_rerun_that_cannot_read_the_latest_manifest_still_has_its_notes(self):
        # Its own tag, on the commit being built, is not the previous release (#51).
        self.commit("old")
        self.git("tag", "v0.1.0+1")
        self.commit("new")
        self.git("tag", "v0.1.0+2")
        result = self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="fail")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Previous release: v0.1.0+1", result.stdout)
        self.assertEqual(self.changes(), ["new"])

    def test_tags_that_are_not_release_tags_are_ignored(self):
        self.commit("a")
        self.git("tag", "v0.1.0+3")
        self.commit("b")
        # "v1+9+3" and "v1+12abc" would win a numeric sort if the filter let them through
        for tag in ("branch-dev", "v1+abc", "v1+2+3", "vfoo", "v0.9.9", "rc+99", "nightly+100", "v1+9+3", "v1+12abc"):
            self.git("tag", tag)
        self.commit("c")
        result = self.run_script("collect_changes.sh")
        self.assertIn("Previous release: v0.1.0+3", result.stdout)
        self.assertEqual(self.changes(), ["c", "b"])

    def test_housekeeping_commits_are_left_out_of_player_notes(self):
        for subject in ("Bump version", "chore: tidy", "ci: pin", "WIP half", "Merge branch x",
                        "Revert \"y\"", "Fix the thing", "Add the other thing"):
            self.commit(subject)
        self.run_script("collect_changes.sh")
        self.assertEqual(self.changes(), ["Add the other thing", "Fix the thing"])

    def test_noise_is_matched_at_the_start_only(self):
        self.commit("Add a chore wheel")
        self.commit("Stop the ci: prefix leaking")
        self.run_script("collect_changes.sh")
        self.assertEqual(self.changes(), ["Stop the ci: prefix leaking", "Add a chore wheel"])

    def test_real_merge_commits_do_not_appear(self):
        self.commit("base")
        main = self.git("branch", "--show-current")
        self.git("checkout", "-q", "-b", "side")
        self.commit("from the side")
        self.git("checkout", "-q", main)
        self.commit("on main")
        self.git("merge", "-q", "--no-ff", "-m", "Join the side", "side")
        self.run_script("collect_changes.sh")
        self.assertEqual(sorted(self.changes()), ["base", "from the side", "on main"])

    def test_nothing_for_players_since_the_tag_is_an_empty_list(self):
        self.commit("a")
        self.git("tag", "v0.1.0+1")
        self.commit("chore: tidy")
        result = self.run_script("collect_changes.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.changes(), [])

    def test_non_ascii_subjects_survive(self):
        self.commit("Corrige l'écran de démarrage — vite")
        self.run_script("collect_changes.sh")
        self.assertEqual(self.changes(), ["Corrige l'écran de démarrage — vite"])

    def test_without_a_token_the_previous_manifest_is_not_fetched(self):
        self.commit("a")
        self.git("tag", "v0.1.0+1")
        self.commit("b")
        self.run_script("collect_changes.sh", FAKE_GH_MODE="ok")
        self.assertFalse((self.root / "build/notes/previous.json").exists())
        self.assertFalse(self.gh_log.exists())

    def test_with_a_token_the_latest_manifest_is_carried_forward(self):
        self.commit("a")
        self.git("tag", "v0.1.0+1")
        self.commit("b")
        result = self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="ok")
        self.assertEqual(json.loads(self.read("build/notes/previous.json")), {"changelog": []})
        # No tag: gh's latest release, which is what /releases/latest/ serves players.
        self.assertIn("release download --pattern manifest.json", self.gh_log.read_text())
        self.assertIn("Carried forward", result.stdout)
        # A manifest with no commit leaves the tag to say where the notes start.
        self.assertEqual(self.changes(), ["b"])

    def test_a_failed_download_does_not_fail_the_build(self):
        self.commit("a")
        self.git("tag", "v0.1.0+1")
        self.commit("b")
        result = self.run_script("collect_changes.sh", GITHUB_TOKEN="x", FAKE_GH_MODE="fail")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.root / "build/notes/previous.json").exists())
        self.assertIn("No previous manifest to carry forward", result.stdout)
        self.assertEqual(self.changes(), ["b"])

    def test_the_first_release_finds_no_manifest_and_describes_the_whole_history(self):
        self.commit("a")
        self.commit("b")
        result = self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="fail")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.changes(), ["b", "a"])
        self.assertIn("No previous release found", result.stdout)
        self.assertFalse((self.root / "build/notes/previous.json").exists())

    # -- where the notes start: the latest release's own commit -------------
    def manifest(self, commit, changes=("before",)):
        return json.dumps({"commit": commit, "changelog": [{"content_version": 9, "changes": list(changes)}]})

    def test_the_notes_start_at_the_commit_the_latest_release_was_built_from(self):
        # A releases-only repository shares none of this history, so no tag is here.
        self.commit("old")
        self.commit("released")
        released = self.git("rev-parse", "--short=8", "HEAD")
        self.commit("new one")
        self.commit("new two")
        result = self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="ok",
                                 FAKE_GH_MANIFEST=self.manifest(released))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.changes(), ["new two", "new one"])
        self.assertIn("Previous release: commit " + released, result.stdout)

    def test_the_manifests_commit_wins_over_a_tag_on_another_commit(self):
        # The tag GitHub made on the default branch's tip rather than on the commit
        # built: the commits between them would otherwise be in no release's notes.
        self.commit("a")
        released = self.git("rev-parse", "--short=8", "HEAD")
        self.commit("landed during the build")
        self.git("tag", "v0.1.0+2")
        self.commit("c")
        self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="ok",
                        FAKE_GH_MANIFEST=self.manifest(released))
        self.assertEqual(self.changes(), ["c", "landed during the build"])

    def gh_repos(self):
        return pathlib.Path(str(self.gh_log) + ".repo").read_text().split()

    def test_release_repo_is_where_gh_looks(self):
        self.commit("a")
        self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="fail",
                        GITHUB_REPOSITORY="me/game", RELEASE_REPO="me/game-releases")
        self.assertEqual(set(self.gh_repos()), {"me/game-releases"})

    def test_a_releases_repo_with_no_release_yet_starts_from_this_repos_latest(self):
        # Moving a game that has shipped: its releases, and its players' history, are
        # still here, and the releases repository has nothing to carry forward.
        self.commit("old")
        released = self.git("rev-parse", "--short=8", "HEAD")
        self.commit("new")
        result = self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="ok", FAKE_GH_LATEST="404",
                                 FAKE_GH_MANIFEST=self.manifest(released),
                                 GITHUB_REPOSITORY="me/game", RELEASE_REPO="me/game-releases")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("me/game-releases has no release yet", result.stdout)
        calls = self.gh_log.read_text().splitlines()
        # `gh api`, which every gh has: `release list --json` needs gh 2.43.
        self.assertEqual(calls[0], "api repos/me/game-releases/releases/latest --silent")
        self.assertTrue(calls[1].startswith("release download"), calls)
        self.assertEqual(self.gh_repos(), ["me/game-releases", "me/game"])
        self.assertEqual(self.changes(), ["new"])

    def test_a_releases_repo_with_a_release_is_read_and_this_repo_is_not(self):
        self.commit("a")
        # one release, or the question itself failed: either way not "none"
        for latest, warned in (("found", False), ("", True)):
            with self.subTest(latest=latest):
                self.gh_log.unlink(missing_ok=True)
                pathlib.Path(str(self.gh_log) + ".repo").unlink(missing_ok=True)
                result = self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="fail", FAKE_GH_LATEST=latest,
                                         GITHUB_REPOSITORY="me/game", RELEASE_REPO="me/game-releases")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertNotIn("has no release yet", result.stdout)
                self.assertEqual(set(self.gh_repos()), {"me/game-releases"})
                self.assertEqual("::warning::Could not tell whether me/game-releases has a release" in result.stdout, warned)

    def test_publishing_here_never_lists_releases(self):
        self.commit("a")
        for repo in ("", "me/game", "Me/GAME"):
            with self.subTest(release_repo=repo):
                self.gh_log.unlink(missing_ok=True)
                self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="fail", FAKE_GH_LATEST="404",
                                GITHUB_REPOSITORY="me/game", RELEASE_REPO=repo)
                self.assertFalse(any(c.startswith("api ") for c in self.gh_log.read_text().splitlines()))

    def test_without_release_repo_gh_looks_in_this_repository(self):
        self.commit("a")
        self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="fail", GITHUB_REPOSITORY="me/game")
        self.assertEqual(pathlib.Path(str(self.gh_log) + ".repo").read_text().split(), ["me/game"])

    def test_a_commit_not_in_this_history_falls_back_to_the_tag(self):
        self.commit("a")
        self.git("tag", "v0.1.0+1")
        self.commit("b")
        result = self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="ok",
                                 FAKE_GH_MANIFEST=self.manifest("deadbeef"))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("not in this history", result.stdout)
        self.assertEqual(self.changes(), ["b"])

    def test_a_commit_that_is_not_a_hash_is_never_handed_to_git(self):
        self.commit("a")
        self.commit("b")
        for bad in ("--output=x", "HEAD~1", "a b", "", 7, None):
            with self.subTest(commit=bad):
                result = self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="ok",
                                         FAKE_GH_MANIFEST=json.dumps({"commit": bad, "changelog": []}))
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.changes(), ["b", "a"])
                self.assertFalse((self.root / "x").exists())

    def test_a_rerun_of_the_latest_release_keeps_its_notes(self):
        self.commit("a")
        self.commit("b")
        head = self.git("rev-parse", "--short=8", "HEAD")
        result = self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="ok",
                                 FAKE_GH_MANIFEST=self.manifest(head, ["b", "what it said"]))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.changes(), ["b", "what it said"])
        self.assertIn("reusing its notes", result.stdout)

    def test_a_stale_previous_manifest_is_not_carried_forward(self):
        self.commit("a")
        notes = self.root / "build" / "notes"
        notes.mkdir(parents=True)
        (notes / "previous.json").write_text('{"changelog": [{"content_version": 1}]}', encoding="utf-8")
        self.run_script("collect_changes.sh")
        self.assertFalse((notes / "previous.json").exists())

    # -- the cap ------------------------------------------------------------
    def test_up_to_twenty_lines_are_kept_whole(self):
        for n in range(20):
            self.commit("change %02d" % n)
        self.run_script("collect_changes.sh")
        self.assertEqual(len(self.changes()), 20)
        self.assertEqual(self.changes()[-1], "change 00")

    def test_past_twenty_lines_the_newest_are_kept_and_the_rest_counted(self):
        for n in range(22):
            self.commit("change %02d" % n)
        self.run_script("collect_changes.sh")
        changes = self.changes()
        self.assertEqual(len(changes), 20)
        self.assertEqual(changes[0], "change 21")
        self.assertEqual(changes[18], "change 03")
        self.assertEqual(changes[19], "…and 3 more changes.")

    # -- the lines past the cap, for the release page (#113) ------------------
    def full(self):
        return self.full_file()["changes"]

    def full_file(self):
        return json.loads(self.read("build/notes/changes_full.json"))

    def commit_many(self, count):
        """Newest first, the subjects of `count` commits just made."""
        for n in range(count):
            self.commit("change %02d" % n)
        return ["change %02d" % n for n in reversed(range(count))]

    def test_every_line_is_kept_beside_the_capped_list(self):
        self.commit("old")
        self.git("tag", "v0.1.0+1")
        subjects = self.commit_many(24)
        self.commit("chore: tidy")
        self.run_script("collect_changes.sh")
        self.assertEqual(self.full(), subjects)
        self.assertEqual(self.changes(), subjects[:19] + ["…and 5 more changes."])

    def test_under_the_cap_both_lists_are_the_same(self):
        self.commit_many(3)
        notes = self.root / "build" / "notes"
        notes.mkdir(parents=True)
        (notes / "changes_full.json").write_text('["left by an earlier run"]', encoding="utf-8")
        self.run_script("collect_changes.sh")
        self.assertEqual(self.full(), self.changes())
        self.assertEqual(len(self.full()), 3)

    def test_a_rerun_has_the_lines_its_manifest_only_counts(self):
        self.commit("old")
        self.git("tag", "v0.1.0+1")
        subjects = self.commit_many(24)
        self.git("tag", "v0.1.0+25")
        capped = subjects[:19] + ["…and 5 more changes."]
        head = self.git("rev-parse", "--short=8", "HEAD")
        result = self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="ok",
                                 FAKE_GH_MANIFEST=self.manifest(head, capped))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.changes(), self.full()), (capped, subjects))
        # Not when the commits found are not the ones it described: another start, here.
        self.git("tag", "-d", "v0.1.0+1")
        self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="ok",
                        FAKE_GH_MANIFEST=self.manifest(head, capped))
        self.assertEqual((self.changes(), self.full()), (capped, capped))

    def test_the_full_list_says_whether_it_starts_at_the_first_commit(self):
        # publish_release.sh never puts that one on a separate, public releases repository:
        # the code may be private, and with no tag here one failed download gets there.
        subjects = self.commit_many(24)
        separate = {"GITHUB_REPOSITORY": "me/game", "RELEASE_REPO": "me/game-releases"}
        self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="fail", **separate)
        self.assertEqual(self.full_file(), {"changes": subjects, "whole_history": True})
        # Nor when that first release is run again.
        capped = subjects[:19] + ["…and 5 more changes."]
        self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="ok", FAKE_GH_LATEST="found",
                        FAKE_GH_MANIFEST=self.manifest(self.git("rev-parse", "HEAD"), capped), **separate)
        self.assertEqual(self.full_file(), {"changes": subjects, "whole_history": True})
        # The next one lists its own commits, whose start is known.
        start = self.git("rev-parse", "HEAD")
        since = self.commit_many(21)
        self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="ok", FAKE_GH_LATEST="found",
                        FAKE_GH_MANIFEST=self.manifest(start, capped), **separate)
        self.assertEqual(self.full_file(), {"changes": since, "whole_history": False})
        self.git("tag", "v0.1.0+24", start)
        self.run_script("collect_changes.sh")
        self.assertEqual(self.full_file(), {"changes": since, "whole_history": False})
        # Nor is a start that a rewrite of the history left out of it, all or a part of it.
        for name, first in (("all", ["--orphan", "all"]), ("part", ["-b", "part", start + "~1"])):
            with self.subTest(name):
                self.git("checkout", "-q", "-f", *first)
                self.commit("Rewritten")
                self.run_script("collect_changes.sh")
                self.assertEqual(self.full_file(), {"changes": ["Rewritten"], "whole_history": True})
                self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="ok", FAKE_GH_LATEST="found",
                                FAKE_GH_MANIFEST=self.manifest(start, capped), **separate)
                self.assertEqual(self.full_file(), {"changes": ["Rewritten"], "whole_history": True})

    def test_a_history_with_a_part_missing_does_not_stop_the_release(self):
        self.commit("old")
        old = self.git("rev-parse", "HEAD")
        self.commit("released")
        self.git("tag", "v0.1.0+2")
        self.git("checkout", "-q", "--orphan", "rewritten")
        self.commit("new")
        (self.root / ".git" / "objects" / old[:2] / old[2:]).unlink()
        done = self.run_script("collect_changes.sh")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIs(self.full_file()["whole_history"], True)

    def test_a_rerun_caps_a_manifest_that_lists_more(self):
        self.commit("the one")
        mine = ["line %d" % n for n in range(25)]
        self.run_script("collect_changes.sh", GH_TOKEN="x", FAKE_GH_MODE="ok",
                        FAKE_GH_MANIFEST=self.manifest(self.git("rev-parse", "HEAD"), mine))
        self.assertEqual(self.changes(), mine[:19] + ["…and 6 more changes."])

    def test_a_subject_that_is_not_utf8_does_not_stop_the_release(self):
        self.commit("fine")
        subprocess.run(["git", "-c", "i18n.commitEncoding=latin1", "commit", "-q", "--allow-empty", "-F", "-"], cwd=self.root,
                       env=self.env(), input="Corrigé".encode("latin-1"), check=True)
        # Declared, git turns it into UTF-8 itself; an unknown name leaves the bytes as they are.
        subprocess.run(["git", "-c", "i18n.commitEncoding=nonsense", "commit", "-q", "--allow-empty", "-F", "-"], cwd=self.root,
                       env=self.env(), input="Corrigé".encode("latin-1"), check=True)
        result = self.run_script("collect_changes.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.changes(), ["Corrig\ufffd", "Corrigé", "fine"])

    def test_the_cap_fits_the_manifest_so_the_count_is_never_cut_off(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("make_manifest", CI_DIR / "make_manifest.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        for n in range(30):
            self.commit("change %02d" % n)
        self.run_script("collect_changes.sh")
        self.assertLessEqual(len(self.changes()), module.MAX_CHANGES_PER_ENTRY)


class PrepareHelpers(Sandbox):
    """Repo with a committed game and the helpers prepare_build.sh tests share (no tests of its own)."""

    def setUp(self):
        super().setUp()
        self.files = {
            "version.json": json.dumps(VERSION_JSON),
            "export_presets.cfg": PRESETS,
            "project.godot": PROJECT,
            "build_version.gd": "const BINARY_VERSION: int = 0\n",
        }
        self.commit("one", self.files)
        self.commit("two")

    def prepare(self, **env):
        result = self.run_script("prepare_build.sh", **env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return dict(line.split("=", 1) for line in result.stdout.splitlines()
                    if re.match(r"^[a-z_]+=", line))

    def const(self, name):
        match = re.search(r"^const %s(?:: \w+)? :?= (.*)$" % name, self.read("build_version.gd"), re.M)
        self.assertIsNotNone(match, name)
        return match.group(1)

    def snapshot(self):
        return {name: self.read(name) for name in ("export_presets.cfg", "project.godot", "build_version.gd")}

    def write_notes(self, text):
        path = self.root / "build/notes"
        path.mkdir(parents=True, exist_ok=True)
        (path / "changes.json").write_text(text, encoding="utf-8")

    def changes_literal(self):
        return json.loads(re.search(r"^const CHANGES: Array = (.*)$", self.read("build_version.gd"), re.M).group(1))


class PrepareBuild(PrepareHelpers):
    # -- where it polls against where it is published ----------------------
    def test_a_build_that_polls_another_repo_than_it_is_published_to_says_so(self):
        (self.root / "launcher_config.tres").write_text('[resource]\nupdate_repo = "me/game-releases"\n', encoding="utf-8")
        cases = (
            ({"GITHUB_REPOSITORY": "me/game"}, True),  # an older release.yml ignoring RELEASE_REPO
            ({"GITHUB_REPOSITORY": "me/game", "RELEASE_REPO": "me/game-releases"}, False),
            ({"GITHUB_REPOSITORY": "me/game", "RELEASE_REPO": "ME/Game-Releases"}, False),
            ({}, False),  # outside Actions: nothing to compare
        )
        for env, warned in cases:
            with self.subTest(env=env):
                result = self.run_script("prepare_build.sh", **env)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual("::warning::This build checks me/game-releases for updates" in result.stdout, warned)

    def test_the_warning_reads_the_config_the_build_reads(self):
        # project.godot's launcher/config_path, which BuildInfo reads, not the default
        # file that may still sit at the root.
        (self.root / "launcher_config.tres").write_text('[resource]\nupdate_repo = "me/game"\n', encoding="utf-8")
        (self.root / "config").mkdir()
        (self.root / "config" / "game.tres").write_text('[resource]\nupdate_repo = "me/game-releases"\n', encoding="utf-8")
        (self.root / "project.godot").write_text(PROJECT + '\n[launcher]\n\nconfig_path="res://config/game.tres"\n',
                                                 encoding="utf-8")
        result = self.run_script("prepare_build.sh", GITHUB_REPOSITORY="me/game")
        self.assertIn("::warning::This build checks me/game-releases for updates", result.stdout)
        result = self.run_script("prepare_build.sh", GITHUB_REPOSITORY="me/game", RELEASE_REPO="me/game-releases")
        self.assertNotIn("::warning::", result.stdout)

    def test_an_updater_turned_off_is_not_warned_about(self):
        (self.root / "launcher_config.tres").write_text('[resource]\nupdate_repo = ""\n', encoding="utf-8")
        result = self.run_script("prepare_build.sh", GITHUB_REPOSITORY="me/game")
        self.assertNotIn("::warning::", result.stdout)

    # -- the stamp --------------------------------------------------------
    def test_build_version_carries_what_the_app_compares(self):
        out = self.prepare()
        self.assertEqual(self.const("BINARY_VERSION"), "7")
        self.assertEqual(self.const("CONTENT_VERSION"), "2")  # two commits
        self.assertEqual(self.const("VERSION_NAME"), '"0.1.0"')
        self.assertEqual(self.const("COMMIT"), '"%s"' % self.git("rev-parse", "--short=8", "HEAD"))
        self.assertEqual(self.const("IS_CI_BUILD"), "false")
        self.assertEqual(self.const("RELEASE_BRANCH"), '""')
        self.assertTrue(re.fullmatch(r'"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ"', self.const("BUILT_AT")))
        self.assertEqual(out["content_version"], "2")
        self.assertEqual(out["binary_version"], "7")
        self.assertEqual(out["tag"], "v0.1.0+2")
        self.assertEqual(out["release_branch"], "")

    def test_content_version_moves_with_every_commit(self):
        self.prepare()
        first = int(self.const("CONTENT_VERSION"))
        self.commit("three")
        self.prepare()
        self.assertEqual(int(self.const("CONTENT_VERSION")), first + 1)

    def test_a_ci_run_says_so(self):
        self.prepare(GITHUB_ACTIONS="true")
        self.assertEqual(self.const("IS_CI_BUILD"), "true")

    def test_android_version_code_follows_content_not_binary(self):
        self.prepare()
        presets = self.read("export_presets.cfg")
        self.assertIn("version/code=2\n", presets)
        self.assertNotIn("version/code=7", presets)
        self.assertIn('version/name="0.1.0"\n', presets)
        self.assertNotIn("version/code=1", presets)

    def test_a_project_without_export_presets_still_gets_a_stamp(self):
        (self.root / "export_presets.cfg").unlink()
        self.git("rm", "-q", "--cached", "export_presets.cfg")
        self.git("commit", "-q", "-m", "drop presets")
        result = self.run_script("prepare_build.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("No export_presets.cfg", result.stdout)
        self.assertEqual(self.const("BINARY_VERSION"), "7")

    # -- names ------------------------------------------------------------
    def test_artifact_names_come_from_the_game_name(self):
        out = self.prepare()
        self.assertEqual((out["game_name"], out["apk_name"], out["exe_name"]),
                         ("Launcher Demo", "launcher-demo.apk", "LauncherDemo.exe"))

    def test_artifact_names_are_made_safe(self):
        self.commit("rename", {"version.json": json.dumps(dict(VERSION_JSON, game_name="  Mon Jeu: l'été!  "))})
        out = self.prepare()
        self.assertEqual(out["game_name"], "Mon Jeu: l'été!")
        self.assertEqual(out["apk_name"], "mon-jeu-l-t.apk")
        self.assertEqual(out["exe_name"], "MonJeult.exe")

    def test_a_missing_or_blank_game_name_falls_back(self):
        for name in ("", "   ", "!!!"):
            with self.subTest(name=name):
                self.commit("rename", {"version.json": json.dumps(dict(VERSION_JSON, game_name=name))})
                out = self.prepare()
                self.assertEqual((out["apk_name"], out["exe_name"]), ("game.apk", "Game.exe"))
        self.commit("no name", {"version.json": json.dumps({"version_name": "0.1.0", "binary_version": 2})})
        self.assertEqual(self.prepare()["game_name"], "Game")

    def test_a_game_name_of_more_than_one_line_is_refused_before_any_file_is_written(self):
        # The derived names are read back one per line and pasted into release.yml's
        # run: blocks: a line break would hand a step the rest of the name as shell.
        payload = "Launcher Demo\nlauncher-demo\nlauncher-demo.apk\nLauncherDemo.exe\nGame$(touch pwned).x86_64"
        for name in ("a\nb", payload, "a\rb", "a\u2028b", "a\x07b", "a\x85b"):
            with self.subTest(name=name):
                self.commit("rename", {"version.json": json.dumps(dict(VERSION_JSON, game_name=name))})
                before = self.snapshot()
                result = self.run_script("prepare_build.sh")
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertIn("::error::game_name", result.stderr)
                self.assertNotIn("linux_name=", result.stdout)
                self.assertEqual(self.snapshot(), before, "a refused name must not touch any file")
                self.assertFalse((self.root / "pwned").exists())

    def test_a_malformed_version_json_stops_with_its_own_error_not_the_game_name_one(self):
        self.commit("broken", {"version.json": '{"game_name": "X", "version_name": "0.1.0", "binary_version": 7,}'})
        before = self.snapshot()
        result = self.run_script("prepare_build.sh")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("JSONDecodeError", result.stderr)
        self.assertNotIn("::error::game_name", result.stderr)
        self.assertEqual(self.snapshot(), before)

    def test_one_line_names_of_any_script_are_accepted(self):
        for name, exe in (("Café Ñandú: Episode 2!", "CafandEpisode2"), ("日本語", "Game"), ("Evil$(id)", "Evilid")):
            with self.subTest(name=name):
                self.commit("rename", {"version.json": json.dumps(dict(VERSION_JSON, game_name=name))})
                out = self.prepare()
                self.assertEqual((out["exe_name"], out["linux_name"]), (exe + ".exe", exe + ".x86_64"))

    # -- version_name -----------------------------------------------------
    def test_plain_version_names_are_accepted_and_written_everywhere(self):
        for name in ("1.2.0", "1.0-beta", "2024.10", "rc.1", "0.1.0_x", "10", "v1"):
            with self.subTest(name=name):
                self.commit("rename", {"version.json": json.dumps(dict(VERSION_JSON, version_name=name))})
                out = self.prepare()
                self.assertEqual(out["tag"], "v%s+%s" % (name, out["content_version"]))
                self.assertIn('version/name="%s"\n' % name, self.read("export_presets.cfg"))
                self.assertEqual(self.const("VERSION_NAME"), '"%s"' % name)

    def test_a_version_name_that_would_corrupt_a_file_is_refused_before_any_is_written(self):
        # "&" in a sed replacement is the matched text: it exited 0 and wrote
        # version/name="1.0 version/name="0.1.0" beta" into the preset file.
        for name in ("1.0 & beta", "a|b", 'x"y', "1.0\\x", "a/b", "", "a..b", "-x", "é", "1.0 beta", "a;b", "2.0.0+build5",
                     "$(touch pwned)", "a\nb"):
            with self.subTest(name=name):
                self.commit("rename", {"version.json": json.dumps(dict(VERSION_JSON, version_name=name))})
                before = self.snapshot()
                result = self.run_script("prepare_build.sh")
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertIn("::error::version_name", result.stderr)
                self.assertEqual(self.snapshot(), before, "a refused name must not touch any file")
                self.assertFalse((self.root / "pwned").exists())

    def test_the_templates_releases_are_tagged_with_the_launchers_version(self):
        named = json.dumps(dict(VERSION_JSON, release_version="launcher"))
        for version in ("2.26.0", "2.27.0"):
            with self.subTest(version=version):
                self.commit("launcher " + version, {
                    "version.json": named, "addons/launcher/launcher_version.gd":
                    '## const VERSION: String = "0.0.0"\nconst VERSION: String = "%s"\nconst COMMIT: String = "local"\n' % version})
                out = self.prepare()
                self.assertEqual(out["tag"], "v%s+%s" % (version, out["content_version"]))
                # The game's own version, everywhere but there.
                self.assertEqual(out["version_name"], "0.1.0")
                self.assertIn('version/name="0.1.0"\n', self.read("export_presets.cfg"))
                self.assertEqual(self.const("VERSION_NAME"), '"0.1.0"')
        self.assertEqual(self.prepare(RELEASE_BRANCH="dev")["tag"], "branch-dev")

    def test_a_game_that_kept_the_templates_release_version_is_told(self):
        # One that added the launcher by hand copied the template's version.json.
        files = {"version.json": json.dumps(dict(VERSION_JSON, release_version="launcher")),
                 "addons/launcher/launcher_version.gd": 'const VERSION: String = "2.26.0"\n'}
        self.commit("the template", files)
        self.assertNotIn("::warning::version.json", self.run_script("prepare_build.sh").stderr)
        self.commit("a game", {"addons/launcher/.launcher-sync.json": "{}"})
        result = self.run_script("prepare_build.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("::warning::version.json has the launcher template's release_version", result.stderr)

    def test_a_release_version_that_cannot_be_used_is_refused_before_any_file_is_written(self):
        launcher = "addons/launcher/launcher_version.gd"
        for value, text in (("launcher", None), ("launcher", 'const COMMIT: String = "local"\n'),
                            ("launcher", 'const VERSION: String = "1 & 2"\n'), ("2.26.0", 'const VERSION: String = "2.26.0"\n'),
                            (None, 'const VERSION: String = "2.26.0"\n'), ("", 'const VERSION: String = "2.26.0"\n')):
            with self.subTest(value=value, text=text):
                files = {"version.json": json.dumps(dict(VERSION_JSON, release_version=value))}
                if text is not None:
                    files[launcher] = text
                self.commit("release_version", files)
                before = self.snapshot()
                result = self.run_script("prepare_build.sh")
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertIn("::error::release_version", result.stderr)
                self.assertEqual(self.snapshot(), before)

    def test_a_missing_version_name_is_an_error(self):
        self.commit("no name", {"version.json": json.dumps({"game_name": "X", "binary_version": 7})})
        result = self.run_script("prepare_build.sh")
        self.assertNotEqual(result.returncode, 0)

    # -- patch notes ------------------------------------------------------
    def test_notes_that_are_not_a_list_mean_an_empty_list(self):
        # null, a number and a boolean raised a TypeError; a string was split into characters.
        for text in ("null", "0", "7.5", "true", '"ab"', '{"a": "b"}'):
            with self.subTest(text=text):
                self.write_notes(text)
                self.prepare()
                self.assertEqual(self.changes_literal(), [])

    def test_a_list_of_notes_is_still_used(self):
        self.write_notes(json.dumps(["one", "two"]))
        self.prepare()
        self.assertEqual(self.changes_literal(), ["one", "two"])

    def test_notes_are_baked_in_capped_and_quoted(self):
        items = ['Fixé "le" bug', "back\\slash", "ligne"] + ["n%d" % i for i in range(30)]
        self.write_notes(json.dumps(items))
        self.prepare()
        self.assertEqual(self.changes_literal(), items[:20])

    def test_no_notes_or_broken_notes_mean_an_empty_list(self):
        self.prepare()
        self.assertEqual(self.changes_literal(), [])
        self.write_notes("{not json")
        self.prepare()
        self.assertEqual(self.changes_literal(), [])

    # -- GITHUB_OUTPUT ----------------------------------------------------
    def test_github_output_gets_every_value_the_workflow_reads(self):
        target = pathlib.Path(self._dir.name) / "gh_output"
        self.prepare(GITHUB_OUTPUT=str(target))
        got = dict(line.split("=", 1) for line in target.read_text(encoding="utf-8").splitlines())
        self.assertEqual(sorted(got), sorted([
            "game_name", "game_slug", "apk_name", "exe_name", "linux_name", "version_name", "binary_version",
            "content_version", "commit", "built_at", "release_branch", "app_identity", "tag"]))
        self.assertEqual(got["game_slug"], "launcher-demo")
        self.assertEqual(got["binary_version"], "7")
        self.assertEqual(got["tag"], "v0.1.0+2")
        built_at = got.pop("built_at")
        self.assertRegex(built_at, r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")
        self.assertEqual(got, {
            "game_name": "Launcher Demo", "game_slug": "launcher-demo", "apk_name": "launcher-demo.apk",
            "exe_name": "LauncherDemo.exe", "linux_name": "LauncherDemo.x86_64", "version_name": "0.1.0", "binary_version": "7",
            "content_version": "2", "commit": self.git("rev-parse", "--short=8", "HEAD"),
            "release_branch": "", "app_identity": "", "tag": "v0.1.0+2"})

    def test_stdout_and_github_output_agree_and_the_file_is_appended_to(self):
        target = pathlib.Path(self._dir.name) / "gh_output"
        target.write_text("earlier=step\n", encoding="utf-8")
        out = self.prepare(GITHUB_OUTPUT=str(target), RELEASE_BRANCH="dev")
        lines = target.read_text(encoding="utf-8").splitlines()
        self.assertEqual(lines[0], "earlier=step")
        got = dict(line.split("=", 1) for line in lines[1:])
        self.assertEqual(got.pop("game_slug"), "launcher-demo")
        self.assertEqual(got, out)
        self.assertEqual((got["release_branch"], got["tag"]), ("dev", "branch-dev"))


class BranchBuild(PrepareHelpers):
    """RELEASE_BRANCH makes a build that must sit next to the real app, not replace it."""

    def test_tag_is_the_rolling_branch_tag(self):
        out = self.prepare(RELEASE_BRANCH="dev")
        self.assertEqual(out["tag"], "branch-dev")
        self.assertEqual(out["release_branch"], "dev")
        self.assertEqual(self.const("RELEASE_BRANCH"), '"dev"')

    def test_names_that_cannot_be_a_tag_and_a_url_segment_are_refused_before_anything_is_written(self):
        before = {n: self.read(n) for n in self.files}
        for bad in ("a/b", "-x", ".x", "a..b", "x.", "x.lock", "a b", "a;b", "é"):
            with self.subTest(branch=bad):
                result = self.run_script("prepare_build.sh", RELEASE_BRANCH=bad)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("::error::RELEASE_BRANCH", result.stderr)
                for name, text in before.items():
                    self.assertEqual(self.read(name), text, name)

    def test_names_the_app_can_poll_are_accepted(self):
        for good in ("dev", "Feature-1.2", "a_b", "1x", "x.locked", "rc.1"):
            with self.subTest(branch=good):
                self.assertEqual(self.prepare(RELEASE_BRANCH=good)["tag"], "branch-" + good)

    def test_android_package_id_gains_a_segment_and_the_names_a_label(self):
        self.prepare(RELEASE_BRANCH="dev")
        presets = self.read("export_presets.cfg")
        self.assertIn('package/unique_name="com.example.game.dev"', presets)
        self.assertIn('package/name="Game (dev)"', presets)
        self.assertIn('application/product_name="Game (dev)"', presets)
        self.assertIn('application/file_description="Game (dev)"', presets)

    def test_branch_names_are_mapped_to_a_valid_android_segment(self):
        for branch, segment in (("Feature-1.2", "feature_1_2"), ("1x", "b1x"), ("rc.1", "rc_1")):
            with self.subTest(branch=branch):
                self.git("checkout", "-q", "--", "export_presets.cfg", "project.godot")
                self.prepare(RELEASE_BRANCH=branch)
                self.assertIn('package/unique_name="com.example.game.%s"' % segment,
                              self.read("export_presets.cfg"))

    def test_running_it_twice_changes_nothing_the_second_time(self):
        self.prepare(RELEASE_BRANCH="dev")
        first = (self.read("export_presets.cfg"), self.read("project.godot"))
        self.prepare(RELEASE_BRANCH="dev")
        self.assertEqual((self.read("export_presets.cfg"), self.read("project.godot")), first)
        self.assertEqual(self.read("export_presets.cfg").count(".dev"), 1)
        self.assertEqual(self.read("export_presets.cfg").count("(dev)"), 3)

    def test_a_package_id_that_already_ends_in_the_branch_still_gets_a_distinct_id(self):
        # The old guess ("does it already end in .<segment>?") kept the release app's
        # exact id here, so the branch APK would have replaced the player's app.
        self.commit("dev game", {"export_presets.cfg": PRESETS.replace("com.example.game", "com.example.dev")})
        self.prepare(RELEASE_BRANCH="dev")
        self.assertIn('package/unique_name="com.example.dev.dev"', self.read("export_presets.cfg"))

    def test_two_android_presets_with_different_package_ids_each_keep_their_own(self):
        # One dictionary for the whole file made the last preset's id win for every preset:
        # both got com.example.game2.dev, and "Game Two (dev)" overwrote the first name.
        self.commit("two android presets", {"export_presets.cfg": PRESETS + SECOND_ANDROID})
        result = self.run_script("prepare_build.sh", RELEASE_BRANCH="dev")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("applied to 2 Android package id(s)", result.stdout)
        presets = self.read("export_presets.cfg")
        first, second = options_of(presets, 0), options_of(presets, 2)
        self.assertEqual(first["package/unique_name"], "com.example.game.dev")
        self.assertEqual(first["package/name"], "Game (dev)")
        self.assertEqual(second["package/unique_name"], "com.example.game2.dev")
        self.assertEqual(second["package/name"], "Game Two (dev)")
        self.assertEqual(options_of(presets, 1)["application/product_name"], "Game (dev)")

    def test_two_android_presets_sharing_a_package_id_both_get_it_extended(self):
        # The common case: an APK preset and an AAB preset for the same app.
        shared = SECOND_ANDROID.replace("com.example.game2", "com.example.game").replace("Game Two", "Game")
        self.commit("apk and aab", {"export_presets.cfg": PRESETS + shared})
        self.prepare(RELEASE_BRANCH="dev")
        presets = self.read("export_presets.cfg")
        self.assertEqual(options_of(presets, 0)["package/unique_name"], "com.example.game.dev")
        self.assertEqual(options_of(presets, 2)["package/unique_name"], "com.example.game.dev")

    def test_the_first_android_preset_is_not_overwritten_by_a_later_one(self):
        # Same as above with the presets the other way round, so "last wins" and "first wins"
        # cannot both pass.
        swapped = SECOND_ANDROID + PRESETS.replace("preset.0", "preset.3").replace("preset.1", "preset.4")
        self.commit("order", {"export_presets.cfg": swapped})
        self.prepare(RELEASE_BRANCH="dev")
        presets = self.read("export_presets.cfg")
        self.assertEqual(options_of(presets, 2)["package/unique_name"], "com.example.game2.dev")
        self.assertEqual(options_of(presets, 3)["package/unique_name"], "com.example.game.dev")

    def test_running_it_twice_with_two_android_presets_changes_nothing_the_second_time(self):
        self.commit("two android presets", {"export_presets.cfg": PRESETS + SECOND_ANDROID})
        self.prepare(RELEASE_BRANCH="dev")
        first = self.read("export_presets.cfg")
        self.prepare(RELEASE_BRANCH="dev")
        self.assertEqual(self.read("export_presets.cfg"), first)

    def test_preset_numbers_of_two_digits_are_handled_like_any_other(self):
        # Presets 1 and 10 must not be confused, and 10 and above must be branded at all.
        many = PRESETS
        for n in (10, 11):
            many += SECOND_ANDROID.replace("preset.2", "preset.%d" % n).replace("com.example.game2", "com.example.game%d" % n)
        self.commit("many presets", {"export_presets.cfg": many})
        self.prepare(RELEASE_BRANCH="dev")
        presets = self.read("export_presets.cfg")
        self.assertEqual(options_of(presets, 0)["package/unique_name"], "com.example.game.dev")
        self.assertEqual(options_of(presets, 10)["package/unique_name"], "com.example.game10.dev")
        self.assertEqual(options_of(presets, 11)["package/unique_name"], "com.example.game11.dev")

    def test_an_android_preset_numbered_ten_without_an_id_is_refused_too(self):
        bare = SECOND_ANDROID.replace("preset.2", "preset.10").replace('package/unique_name="com.example.game2"\n', "")
        self.commit("preset 10 without an id", {"export_presets.cfg": PRESETS + bare})
        result = self.run_script("prepare_build.sh", RELEASE_BRANCH="dev")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("preset.10 has no package/unique_name", result.stderr)

    def test_a_line_starting_with_a_bracket_inside_a_value_does_not_end_the_section(self):
        # The old pattern stopped at any "[" line: the label after it was dropped silently.
        tricky = PRESETS.replace('package/name="Game"\n', 'notes="first\n[not a header]\nlast"\npackage/name="Game"\n')
        self.assertIn("[not a header]", tricky)
        self.commit("multi-line value", {"export_presets.cfg": tricky})
        self.prepare(RELEASE_BRANCH="dev")
        presets = self.read("export_presets.cfg")
        self.assertIn('package/name="Game (dev)"', presets)
        self.assertIn('package/unique_name="com.example.game.dev"', presets)

    def test_a_branch_build_also_refuses_a_bad_version_name(self):
        self.commit("bad name", {"version.json": json.dumps(dict(VERSION_JSON, version_name="1.0 & beta"))})
        before = self.snapshot()
        result = self.run_script("prepare_build.sh", RELEASE_BRANCH="dev")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("::error::version_name", result.stderr)
        self.assertEqual(self.snapshot(), before)

    def test_presets_that_are_not_committed_yet_are_branded_from_the_working_copy(self):
        (self.root / "export_presets.cfg").write_text(PRESETS.replace("com.example.game", "com.example.fresh"), encoding="utf-8")
        self.git("rm", "-q", "--cached", "export_presets.cfg")
        self.git("commit", "-q", "-m", "untrack presets")
        self.prepare(RELEASE_BRANCH="dev")
        self.assertEqual(options_of(self.read("export_presets.cfg"), 0)["package/unique_name"], "com.example.fresh.dev")

    def test_every_android_preset_needs_its_own_package_id(self):
        # One preset with an id must not cover another without: that one would build an
        # APK that replaces the release app.
        bare = SECOND_ANDROID.replace('package/unique_name="com.example.game2"\n', "")
        self.commit("one preset without an id", {"export_presets.cfg": PRESETS + bare})
        result = self.run_script("prepare_build.sh", RELEASE_BRANCH="dev")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("preset.2 has no package/unique_name", result.stderr)
        self.assertNotIn(".dev", self.read("export_presets.cfg"))
        self.assertNotIn("(dev)", self.read("export_presets.cfg"))

    def test_an_android_preset_without_a_package_id_is_refused_without_a_label_written(self):
        bad = PRESETS.replace('package/unique_name="com.example.game"\n', "")
        self.commit("no package id", {"export_presets.cfg": bad})
        result = self.run_script("prepare_build.sh", RELEASE_BRANCH="dev")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no package/unique_name", result.stderr)
        self.assertNotIn("(dev)", self.read("export_presets.cfg"))

    def test_user_dir_is_separate_and_lands_in_the_application_section(self):
        out = self.prepare(RELEASE_BRANCH="Feature-1.2")
        project = self.read("project.godot")
        start, end = project.index("[application]"), project.index("[display]")
        section = project[start:end]
        self.assertIn("config/use_custom_user_dir=true", section)
        self.assertIn('config/custom_user_dir_name="launcher-demo-feature-1-2"', section)
        self.assertIn('config/name="Launcher Demo"', section)
        self.assertEqual(project[end:], PROJECT[PROJECT.index("[display]"):])
        self.assertEqual(out["tag"], "branch-Feature-1.2")

    def test_existing_user_dir_keys_are_replaced_not_duplicated(self):
        text = PROJECT.replace('config/name="Launcher Demo"\n',
                               'config/name="Launcher Demo"\nconfig/use_custom_user_dir=false\nconfig/custom_user_dir_name="old"\n')
        self.commit("old keys", {"project.godot": text})
        self.prepare(RELEASE_BRANCH="dev")
        project = self.read("project.godot")
        self.assertEqual(project.count("config/use_custom_user_dir"), 1)
        self.assertEqual(project.count("config/custom_user_dir_name"), 1)
        self.assertIn('config/custom_user_dir_name="launcher-demo-dev"', project)
        self.assertIn("config/use_custom_user_dir=true", project)

    def test_a_header_lookalike_inside_a_string_is_not_mistaken_for_the_section(self):
        # Taking the first line that looked like [application] wrote the keys into a
        # multi-line string, destroyed the section, exited 0, and shared user://.
        tricky = PROJECT.replace('run/main_scene="res://main.tscn"\n',
                                 'run/main_scene="res://main.tscn"\nconfig/description="""\n[application]\n"""\n')
        self.commit("tricky", {"project.godot": tricky})
        result = self.run_script("prepare_build.sh", RELEASE_BRANCH="dev")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("2 [application] section headers", result.stderr)
        self.assertEqual(self.read("project.godot"), tricky)

    def test_a_project_with_no_application_section_is_refused(self):
        self.commit("no section", {"project.godot": "config_version=5\n\n[display]\n\nwindow/size/viewport_width=1280\n"})
        result = self.run_script("prepare_build.sh", RELEASE_BRANCH="dev")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("0 [application] section headers", result.stderr)

    def test_a_branch_build_with_no_export_presets_still_gets_its_own_user_dir(self):
        self.git("rm", "-q", "-f", "export_presets.cfg")
        self.git("commit", "-q", "-m", "drop presets")
        result = self.run_script("prepare_build.sh", RELEASE_BRANCH="dev")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((self.root / "export_presets.cfg").exists())
        self.assertIn('config/custom_user_dir_name="launcher-demo-dev"', self.read("project.godot"))

    def test_a_desktop_only_project_gets_the_labels_and_needs_no_package_id(self):
        desktop = PRESETS[PRESETS.index("[preset.1]"):].replace("preset.1", "preset.0")
        self.commit("desktop only", {"export_presets.cfg": desktop})
        result = self.run_script("prepare_build.sh", RELEASE_BRANCH="dev")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        presets = self.read("export_presets.cfg")
        self.assertIn('application/product_name="Game (dev)"', presets)
        self.assertNotIn("package/unique_name", presets)

    def test_more_names_that_cannot_be_a_tag_and_a_url_segment(self):
        for bad in ("_x", "a~b", "a:b", "a?b", "a*b", "a[b", "a\\b"):
            with self.subTest(branch=bad):
                result = self.run_script("prepare_build.sh", RELEASE_BRANCH=bad)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("::error::RELEASE_BRANCH", result.stderr)

    def test_awkward_but_valid_names_map_cleanly(self):
        for branch, segment, slug in (("a--b", "a_b", "a-b"), ("dev-", "dev", "dev"), ("block", "block", "block")):
            with self.subTest(branch=branch):
                self.git("checkout", "-q", "--", "export_presets.cfg", "project.godot")
                self.assertEqual(self.prepare(RELEASE_BRANCH=branch)["tag"], "branch-" + branch)
                self.assertIn('package/unique_name="com.example.game.%s"' % segment, self.read("export_presets.cfg"))
                self.assertIn('config/custom_user_dir_name="launcher-demo-%s"' % slug, self.read("project.godot"))

    def test_a_normal_build_leaves_identity_and_user_dir_alone(self):
        self.prepare()
        presets = self.read("export_presets.cfg")
        self.assertIn('package/unique_name="com.example.game"', presets)
        self.assertNotIn("(", presets)
        self.assertEqual(self.read("project.godot"), PROJECT)


class SharedAppIdentity(PrepareHelpers):
    """app_identities in the launcher config makes several branches one installed app (#148)."""

    TYPED = ('[resource]\napp_identities = Dictionary[String, String]({\n'
             '"dev": "test",\n"qa": "test"\n})\nupdate_repo = "me/game"\n')

    def config(self, text, path="launcher_config.tres"):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text, encoding="utf-8")

    def identity_of(self, branch):
        self.git("checkout", "-q", "--", "export_presets.cfg", "project.godot")
        out = self.prepare(RELEASE_BRANCH=branch)
        presets, project = self.read("export_presets.cfg"), self.read("project.godot")
        package = re.search(r'^package/unique_name="(.*)"$', presets, re.M).group(1)
        user_dir = re.search(r'^config/custom_user_dir_name="(.*)"$', project, re.M).group(1)
        name = re.search(r'^application/product_name="(.*)"$', presets, re.M).group(1)
        return out["app_identity"], package, user_dir, name, out["tag"]

    def test_branches_mapped_to_one_name_share_its_package_id_user_dir_and_label(self):
        self.config(self.TYPED)
        for branch in ("dev", "qa"):
            with self.subTest(branch=branch):
                self.assertEqual(self.identity_of(branch),
                                 ("test", "com.example.game.test", "launcher-demo-test", "Game (test)", "branch-" + branch))

    def test_a_branch_not_mapped_is_an_app_of_its_own(self):
        self.config(self.TYPED)
        self.assertEqual(self.identity_of("other"),
                         ("other", "com.example.game.other", "launcher-demo-other", "Game (other)", "branch-other"))

    def test_a_branch_joins_another_by_being_mapped_to_its_name(self):
        self.config('[resource]\napp_identities = Dictionary[String, String]({\n"beta": "qa"\n})\n')
        self.assertEqual(self.identity_of("beta")[:3], self.identity_of("qa")[:3])

    def test_an_untyped_dictionary_and_the_config_path_setting_are_read(self):
        self.config('[resource]\napp_identities = {\n"dev": "test"\n}\n', "config/game.tres")
        (self.root / "project.godot").write_text(PROJECT + '\n[launcher]\n\nconfig_path="res://config/game.tres"\n',
                                                 encoding="utf-8")
        self.git("add", "-A")
        self.git("commit", "-qm", "config path")
        self.assertEqual(self.identity_of("dev")[:2], ("test", "com.example.game.test"))

    def test_a_mapping_that_cannot_be_read_is_refused_before_anything_is_written(self):
        before = {n: self.read(n) for n in self.files}
        for text in ('"dev": "a/b"', '"dev": ""', '"x y": "test"', '"dev": "test.lock"', '"dev": 1', '"dev" "test"'):
            with self.subTest(pairs=text):
                self.config('[resource]\napp_identities = Dictionary[String, String]({\n%s\n})\n' % text)
                result = self.run_script("prepare_build.sh", RELEASE_BRANCH="qa")
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertIn("::error::app_identities", result.stderr)
                for name, content in before.items():
                    self.assertEqual(self.read(name), content, name)

    def test_the_identity_is_stamped_into_the_build(self):
        self.config(self.TYPED)
        self.identity_of("qa")
        self.assertEqual(self.const("APP_IDENTITY"), '"test"')
        self.git("checkout", "-q", "--", "export_presets.cfg", "project.godot")
        self.prepare()
        self.assertEqual(self.const("APP_IDENTITY"), '""')

    def test_a_binary_config_makes_every_branch_an_app_of_its_own(self):
        # Godot writes every field into a .res, an empty app_identities too: none is read there.
        (self.root / "launcher_config.res").write_bytes(
            b"RSRC\x00\x00\x00\x00\x04\x00\x00\x00app_identities\x00\x1b\x00\x00\x00\x01\xff\xfe"
            b'\x04\x00\x00\x00"qa": "test"')
        (self.root / "project.godot").write_text(PROJECT + '\n[launcher]\n\nconfig_path="res://launcher_config.res"\n',
                                                 encoding="utf-8")
        self.git("add", "-A")
        self.git("commit", "-qm", "binary config")
        self.assertEqual(self.identity_of("qa")[:3], ("qa", "com.example.game.qa", "launcher-demo-qa"))

    def test_what_godot_would_read_otherwise_is_refused_not_guessed(self):
        for text in ('app_identities={"qa": "test"}\n',
                     'app_identities = Dictionary[String,String]({"qa": "test"})\n',
                     'tagline = "a\napp_identities = {}\n"\napp_identities = Dictionary[String, String]({\n"qa": "test"\n})\n'):
            with self.subTest(text=text):
                self.config("[resource]\n" + text)
                result = self.run_script("prepare_build.sh", RELEASE_BRANCH="qa")
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertIn("::error::app_identities", result.stderr)

    def test_a_normal_build_is_the_release_app_whatever_the_mapping(self):
        self.config(self.TYPED)
        out = self.prepare()
        self.assertEqual(out["app_identity"], "")
        self.assertIn('package/unique_name="com.example.game"', self.read("export_presets.cfg"))
        self.assertEqual(self.read("project.godot"), PROJECT)


class OneAppCatalog(PrepareHelpers):
    """catalog_is_one_app makes every branch build the app itself, a test edition's (#159)."""

    def config(self, text):
        (self.root / "launcher_config.tres").write_text("[resource]\n" + text, encoding="utf-8")

    def built(self, branch):
        self.git("checkout", "-q", "--", "export_presets.cfg", "project.godot")
        out = self.prepare(RELEASE_BRANCH=branch)
        return out, self.read("export_presets.cfg"), self.read("project.godot")

    def test_every_branch_build_keeps_the_apps_own_identity(self):
        self.config("catalog_is_one_app = true\n")
        for branch in ("beta", "preview", "brand-new"):
            with self.subTest(branch=branch):
                out, presets, project = self.built(branch)
                self.assertEqual((out["app_identity"], out["tag"]), ("", "branch-" + branch))
                self.assertIn('package/unique_name="com.example.game"', presets)
                self.assertNotIn("(", presets)
                self.assertEqual(project, PROJECT)
                self.assertEqual(self.const("APP_IDENTITY"), '""')
                self.assertEqual(self.const("RELEASE_BRANCH"), '"%s"' % branch)

    def test_with_app_identities_every_branch_build_is_the_one_app_it_names(self):
        # A repository that also ships the production app: its test edition is the app the
        # mapping names, which a branch it does not list joins as well.
        self.config('app_identities = Dictionary[String, String]({\n"beta": "test",\n"preview": "test"\n})\n'
                    'catalog_is_one_app = true\n')
        for branch in ("beta", "preview", "brand-new"):
            with self.subTest(branch=branch):
                out, presets, project = self.built(branch)
                self.assertEqual(out["app_identity"], "test")
                self.assertIn('package/unique_name="com.example.game.test"', presets)
                self.assertIn('config/custom_user_dir_name="launcher-demo-test"', project)
        self.git("checkout", "-q", "--", "export_presets.cfg", "project.godot")
        self.assertEqual(self.prepare()["app_identity"], "")

    def test_a_mapping_that_names_two_apps_is_refused(self):
        self.config('app_identities = Dictionary[String, String]({\n"beta": "test",\n"qa": "other"\n})\n'
                    'catalog_is_one_app = true\n')
        result = self.run_script("prepare_build.sh", RELEASE_BRANCH="beta")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("names more than one app", result.stderr)

    def test_off_each_branch_is_as_before(self):
        self.config("catalog_is_one_app = false\n")
        out, presets, project = self.built("beta")
        self.assertEqual(out["app_identity"], "beta")
        self.assertIn('package/unique_name="com.example.game.beta"', presets)
        self.assertIn('config/custom_user_dir_name="launcher-demo-beta"', project)

    def test_what_godot_would_read_otherwise_is_refused(self):
        before = {n: self.read(n) for n in self.files}
        for text in ("catalog_is_one_app=true\n", "catalog_is_one_app = 1\n",
                     'tagline = "x\ncatalog_is_one_app = false\n"\ncatalog_is_one_app = true\n'):
            with self.subTest(text=text):
                self.config(text)
                result = self.run_script("prepare_build.sh", RELEASE_BRANCH="beta")
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertIn("::error::catalog_is_one_app", result.stderr)
                for name, content in before.items():
                    self.assertEqual(self.read(name), content, name)

    def test_a_binary_config_is_not_read(self):
        (self.root / "launcher_config.res").write_bytes(b"RSRC\x00\x00catalog_is_one_app\x00\x01\x00\x00\x00")
        (self.root / "project.godot").write_text(PROJECT + '\n[launcher]\n\nconfig_path="res://launcher_config.res"\n',
                                                 encoding="utf-8")
        self.git("add", "-A")
        self.git("commit", "-qm", "binary config")
        self.assertEqual(self.built("beta")[0]["app_identity"], "beta")

    def test_a_release_build_is_the_app_as_ever(self):
        self.config("catalog_is_one_app = true\n")
        out = self.prepare()
        self.assertEqual(out["app_identity"], "")
        self.assertEqual(self.read("project.godot"), PROJECT)


if __name__ == "__main__":
    unittest.main()
