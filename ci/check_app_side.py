#!/usr/bin/env python3
"""Says when launcher files that only a new app build can replace have changed
since the app players have (#53).

BuildInfo mounts the content update, so build_info.gd always runs as it was
compiled into the installed app, and so does launcher_config.gd, which it names.
A content update carries newer copies of both, and they are never used. Players
get them with an app build, which the updater offers only when binary_version in
version.json goes up. A launcher sync that changes them and leaves that number
alone builds and publishes the right app, and offers it to nobody.

Whether that is worth a full download is the game's call, so this only reports:
it never fails a run, and it changes nothing. It compares the two files with
those of the oldest app a player can have without being offered a new one: the
oldest release whose binary_version is not below the current one. Comments do not
count. With RELEASE_REPO naming a separate repository, its releases count too; they
are read from its tags, and nothing is sent to it.

    ci/check_app_side.py          a warning, and a note in the run summary
    ci/check_app_side.py --note   only the note, for the sync's pull request

Run from the repository root. The sync runs the copy from before the sync, so
this must read what the sync brought in as text, and never run or import it.
"""

import os
import sys

# Not this script's own directory on the import path. Run as python3 ci/<script>.py,
# Python searches ci/ before the standard library, so a compiled module committed
# there, which a diff shows only as a binary file, would stand in for argparse or
# json, in the release job too (#74). sys is built in and os is frozen, so importing
# them reads nothing from ci/; the annotations below are strings, so that no
# `from __future__ import` is needed first, which would itself be looked up in ci/.
if __name__ == "__main__":
    _HERE = os.path.dirname(os.path.realpath(__file__))
    sys.path[:] = [p for p in sys.path if os.path.realpath(p or os.curdir) != _HERE]

import argparse
import json
import pathlib
import re
import runpy
import subprocess

# make_pot.py's tokeniser, run from its source file rather than imported, as
# check_binary_skew.py does and for its reason.
mask = runpy.run_path(str(pathlib.Path(__file__).resolve().with_name("make_pot.py")), run_name="make_pot")["mask"]

# Not launcher_version.gd, the third file compiled into the app: it only says which
# launcher this is, and every sync changes it.
APP_SIDE = ("addons/launcher/build_info.gd", "addons/launcher/launcher_config.gd")
VERSION_FILE = "version.json"
# The tag prepare_build.sh gives a release. Nothing else is read or printed, so a
# label holds no character the job log or the summary would act on.
RELEASE_TAG = re.compile(r"v[A-Za-z0-9][A-Za-z0-9._-]*\+([0-9]+)")

# Why the answer may be incomplete, or "".
unread = ""


def git(*args: "str", stdin: "str | None" = None) -> "str | None":
    """What git prints, or None when it fails: a path or a commit that is not there."""
    # Bytes git shows can be any, and a file that is not UTF-8 is not a reason to stop.
    run = subprocess.run(["git", *args], input=stdin, capture_output=True, text=True, encoding="utf-8", errors="replace")
    return run.stdout if run.returncode == 0 else None


def binary_version(text: "str | None") -> "int | None":
    try:
        value = json.loads(text or "")["binary_version"]
        # Whatever prepare_build.sh would build with: "2" and 2 are one number.
        return int(value)
    except (ValueError, KeyError, TypeError, OverflowError):
        return None


def read(path: "str") -> "str | None":
    # A regular file: a synced one that is a link to a device would never end.
    if not os.path.isfile(path):
        return None
    try:
        return pathlib.Path(path).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None


def numbered(tags: "str") -> "dict[int, str]":
    """Release tags by their number, the content version of the build."""
    return {int(found.group(1)): tag for tag in tags.splitlines() if (found := RELEASE_TAG.fullmatch(tag))}


def tags_in(repo: "str") -> "str | None":
    """The tags of a releases repository, or None when it cannot be read. It is public, as
    the app reads it too."""
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]*/[A-Za-z0-9._-]+", repo):
        return None
    try:
        # From outside this repository, whose configuration can hold this job's token.
        run = subprocess.run(["git", "ls-remote", "--tags", "--refs", f"https://github.com/{repo}.git"],
                             cwd=os.path.abspath(os.sep), env={**os.environ, "GIT_TERMINAL_PROMPT": "0"},
                             capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=15)
    except (OSError, subprocess.TimeoutExpired):
        run = None
    if run is None or run.returncode != 0:
        return None
    return "\n".join(line.partition("\trefs/tags/")[2] for line in run.stdout.splitlines())


def commits_by_count() -> "dict[int, str]":
    """The commits a release was built from, by content version: how many commits each has
    behind it, itself included, as prepare_build.sh counts them (git rev-list --count).

    Those on the branch's own line, the first parents. A release made while someone had
    commits of their own to push leaves that line when they merge and push: it is then not
    found, or taken for the one of theirs with its number, until the next app build."""
    parents = {}
    for line in (git("rev-list", "--parents", "HEAD") or "").splitlines():
        commit, *behind = line.split()
        parents[commit] = behind
    line, commit = [], (git("rev-parse", "HEAD") or "").strip()
    while commit in parents:
        line.append(commit)
        commit = parents[commit][0] if parents[commit] else ""
    counts, seen = {}, set()
    for commit in reversed(line):
        waiting = [commit]
        while waiting:
            one = waiting.pop()
            if one not in seen:
                seen.add(one)
                waiting.extend(parents.get(one, ()))
        counts[len(seen)] = commit
    return counts


def version_files(commits: "list[str]") -> "list[str | None]":
    """version.json as each commit has it, read in one go: a game has a tag a release."""
    out = subprocess.run(["git", "cat-file", "--batch"], input="".join(f"{c}:{VERSION_FILE}\n" for c in commits).encode(),
                         capture_output=True).stdout
    texts, at = [], 0
    for _ in commits:
        end = out.find(b"\n", at)
        header = out[at:end].split() if end >= 0 else []
        at = end + 1
        # "<object> blob <size>", or "<name> missing".
        if len(header) == 3 and header[1] == b"blob":
            size = int(header[2])
            texts.append(out[at:at + size].decode("utf-8", "replace"))
            at += size + 1
        else:
            texts.append(None)
    return texts


def app_players_have(current: "int") -> "tuple[str, str] | None":
    """The commit of the oldest app that is not offered a new one, and words for it."""
    global unread
    if (git("rev-parse", "--is-shallow-repository") or "").strip() == "true":
        # No history to look in, as in a sync run whose workflow is an older copy: all
        # that can be compared is what this run changed.
        return "HEAD", "in this sync"
    releases = {number: (f"refs/tags/{tag}", tag)
                for number, tag in numbered(git("tag", "--list", "v*+*", "--merged", "HEAD") or "").items()}
    # A game that publishes to a separate repository has its release tags there, on
    # commits of that repository. Their number says which commit here each was built from.
    here, there = os.environ.get("GITHUB_REPOSITORY", ""), os.environ.get("RELEASE_REPO", "")
    if there and there.lower() != here.lower():
        tags = tags_in(there)
        if tags is None:
            unread = "the releases in RELEASE_REPO could not be read"
        elsewhere = numbered(tags or "")
        commits = commits_by_count() if elsewhere else {}
        for number, tag in elsewhere.items():
            if number in commits:
                releases[number] = (commits[number], tag)
    # An app is offered a new one only for a higher number, so one with this number or a
    # higher one never is, whatever came between. None: no player has such an app.
    ordered = [releases[number] for number in sorted(releases)]
    for (commit, tag), text in zip(ordered, version_files([commit for commit, _ in ordered])):
        number = binary_version(text)
        if number is not None and number >= current:
            return commit, f"since {tag}, the oldest release whose app is not offered a new one"
    return None


def code(text: "str") -> "tuple[list[str], list[str]]":
    """A script without its comments and blank lines."""
    masked, literals = mask(text)
    return [line.rstrip() for line in masked.splitlines() if line.strip()], literals


def changed_files() -> "tuple[list[str], str]":
    current = binary_version(read(VERSION_FILE))
    since = app_players_have(current) if current is not None else None
    if since is None:
        return [], ""
    commit, words = since
    changed = []
    for path in APP_SIDE:
        then, now = git("show", f"{commit}:{path}"), read(path)
        # A file that was not there then is an app from before the launcher: the game
        # needed an app build to add it, and was told so (README, "Add it to an
        # existing game"). One that is gone now is not something an app build brings.
        if then is not None and now is not None and code(then) != code(now):
            changed.append(path)
    return changed, words


def note(changed: "list[str]", words: "str") -> "str":
    """What the run summary and the sync's pull request say. Every part of it is this
    script's own text, a commit's hash or a tag of RELEASE_TAG's shape."""
    listed = "\n".join(f"- `{name}`" for name in changed)
    return f"""### Launcher files that need a new app build

Changed {words}:

{listed}

These are built into the app, and a content update cannot replace them. Players who have the app keep the old ones until they install a new app build, which they are offered only when `binary_version` in `{VERSION_FILE}` goes up.

To send them out, raise `binary_version` by one in the pull request that brings them or after it is merged, not before: an app built without them would be downloaded for nothing. That release is then offered to every player as a whole new app.

To wait, do nothing: the rest of the launcher works with the older ones, and every release says this again until the number goes up."""


def main() -> "int":
    parser = argparse.ArgumentParser(description="Says when launcher files only a new app build can replace have "
                                                 "changed since the app players have.")
    parser.add_argument("--note", action="store_true", help="print only the note, or nothing when they have not changed")
    args = parser.parse_args()
    changed, words = changed_files()
    if unread:
        # The rest of --note's output is the pull request's text.
        print(f"::warning::Could not tell for certain whether launcher files built into the app have changed since "
              f"the app players have: {unread}.", file=sys.stderr if args.note else sys.stdout)
    if args.note:
        if changed:
            print(note(changed, words))
        return 0
    if not changed:
        if not unread:
            print("No launcher file built into the app has changed since the app players have.")
        return 0
    print(f"::warning::{' and '.join(changed)} changed {words}. A content update cannot replace what is built into "
          f"the app, so players who have it keep the old code until {VERSION_FILE} raises binary_version.")
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        try:
            with open(summary, "a", encoding="utf-8") as fh:
                fh.write(note(changed, words) + "\n\n")
        except OSError as error:
            print(f"::warning::Could not write the run summary: {error.strerror}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
