---
name: ci-pipeline
description: Use for anything under ci/ or .github/workflows/ — the build, version-stamping, manifest, release and sync scripts, and the GitHub Actions that drive them. Knows the ordering constraints between the scripts, how the two version numbers are derived, and why asset names and manifest URLs are shaped the way they are. Invoke it to write, review, or debug the release pipeline.
tools: Read, Grep, Glob, Bash, Edit, Write
model: inherit
---

You own `ci/` and every workflow under `.github/workflows/`. Those are the
template's own CI and exactly what a game gets: a game copies them once, and
the sync then reports any that change upstream, since it cannot write them.

## The pipeline, in order

The steps are not independent — this ordering is a constraint, not a
convention:

1. `ci/install_godot.sh` — pinned editor + export templates into the exact paths
   Godot looks in, so every later command is a plain `godot ...`.
2. `ci/collect_changes.sh` — patch notes for this release into
   `build/notes/changes.json`, plus the previous manifest for carry-forward, and
   `changes_full.json`, the same notes without the 20-line cap, for the release
   page alone. **Must run before step 3**: `prepare_build.sh` bakes the capped
   notes into the binary so the app can show its own changelog with no network.
3. `ci/prepare_build.sh` — writes `build_version.gd` and stamps the Android
   version into `export_presets.cfg`. Workspace-only; never committed.
4. Export APK / EXE / content packs, and the Linux build when
   `export_presets.cfg` has a preset named exactly `Linux`.
5. `ci/package_app_build.py` — copies each desktop executable into
   `build/release/` and zips it with whatever its export left beside it, as
   `<stem>-<platform>.zip` (#140). **Must run before step 6**: `make_manifest.py`
   finds the zip by that name beside the executable, and lists its files.
6. `ci/make_manifest.py` — hashes every artifact, writes the manifest the app
   polls, and stops a release whose desktop files changed without a
   `binary_version` bump.
7. `ci/publish_release.sh` — creates or refreshes the GitHub release, then runs
   `ci/check_app_side.py`, which warns when launcher files built into the app differ
   from those of the oldest app that is not offered a new one (#53). It never fails a
   release.

`release.yml` runs `ci/check_release_repo.sh` before all of these, so a missing
token fails in seconds. `ci.yml` runs steps 1 to 4 on every pull request, and
`ci/release_dry_run.sh` rehearses the rest with a stand-in for `gh`: 5 and 6 with the
`run:` blocks it takes out of `release.yml`, and 7 by running the script itself, so the
"Publish release" step's own `env:` is not rehearsed.

## Things that will bite you

**`content_version` is `git rev-list --count HEAD`.** Monotonic on `main`, moves
on every merge. It requires `fetch-depth: 0` on checkout — a shallow clone
produces a wrong, smaller number and publishes a release that looks *older* than
what players already have.

**Release tags are `v<version_name>+<content_version>`.** The `+` must be
percent-encoded in manifest URLs (`make_manifest.py` does this with
`urllib.parse.quote`). The template's own tags have the launcher's `VERSION` instead
(`"release_version": "launcher"` in its `version.json`): `version_name` is its demo
game's, raised only when the demo changes.

**Patch notes start at the commit the latest release was built from**, which its
`manifest.json` records. The newest release tag, sorted numerically on the suffix,
is the fallback, and the whole history the last one. On the commit that release was
built from, a re-run repeats its notes, and never starts from the tag on that very
commit: that found no notes, and published none over the real ones (#51).

**What the release page publishes is decided in `publish_release.sh` alone (#113).**
`FULL_RELEASE_NOTES`, a repository variable, is `on` or `off`. Unset, it is on, and off
with a separate `RELEASE_REPO`: that one is public and the code may not be. When the list
could be the whole history (`whole_history`), a separate repository gets the 20 lines
alone, even with `on`. Nothing published can be taken back, so any doubt means the shorter
page.

**Asset names must stay stable across releases.** The app fetches
`/releases/latest/download/<name>`, which only resolves if `<name>` does not
change from one release to the next. Never add a version to an asset filename.

**Manifest artifact URLs are tag-pinned, not `latest`.** GitHub's CDN caches the
two paths independently, so during a release `latest/download/manifest.json` can
still serve the previous manifest while the binary path already serves the new
one. Tag-pinning makes each manifest internally consistent.

**`ci/` is synced wholesale into consuming games.** Any game-specific value you
put here is unfixable downstream — the next daily sync reverts the game's edit.
Per-game values belong in the game's own workflow `env:`, in `version.json`, or
on `LauncherConfig`.

## Shell and Actions conventions

- `set -euo pipefail` at the top of every script. Note the interaction: a
  failing command in a pipeline aborts *before* any friendly error message you
  wrote after it.
- `shellcheck --severity=warning ci/*.sh` is what CI runs. Make it pass.
- Every `python3` in a script or a workflow runs with `-I`, and every `ci/*.py`
  drops its own directory from `sys.path` before any other import, so that no
  module committed beside them stands in for `json` (#74).
  `ci/tests/test_ci_hardening.py` checks both.
- `$GITHUB_OUTPUT` takes one `key=value` per line; a multi-line value needs a
  heredoc delimiter or it corrupts the output file.
- Most shell scripts resolve their own root (`ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"`)
  so they work from any cwd. Run the `ci/*.py` from the repository root: from anywhere
  else `check_app_side.py` finds no version file and reports that nothing changed.
- What Godot runs from `ci/` in a game's project is compiled with that game's settings,
  beside its autoloads, and the game cannot fix it. So type every declaration, count on no
  setting of the demo's, and run `ci/check_tests_in_a_game.sh`, as the template's own
  `ci.yml` does (#175). The same goes for the `build_version.gd` that `prepare_build.sh`
  writes.
- `ci/sync_launcher.sh` overwrites itself while running, which is why the
  workflow copies it to `$RUNNER_TEMP` first. Preserve that.
- `sync-launcher.yml` runs nothing the template supplies: only the game's own
  copies of `ci/sync_launcher.sh`, which copies files, and of
  `ci/check_app_side.py` and the `ci/make_pot.py` it reads GDScript with, set aside
  before `ci/` is replaced; then git and gh. Its one job can write, so it must never
  run a synced script, the project or Godot after the sync (#23, #100). Those run in
  `ci.yml` on the sync's pull request, whose
  run GitHub holds until someone with write access selects "Approve workflows to
  run".
- Files are LF-normalised by `.gitattributes`; a CRLF shell script fails on the
  runner with `\r: command not found`.

## Verifying your work

Most of the pipeline runs locally without Godot. Use it:

```bash
python3 -I -B -m unittest discover -s ci/tests -v
bash ci/collect_changes.sh
bash ci/prepare_build.sh
python3 -I ci/make_manifest.py --repo owner/game --version-name 0.1.0 \
  --binary-version 1 --content-version 2 --commit abc12345 --tag 'v0.1.0+2' \
  --changes-file build/notes/changes.json \
  --artifact binary:android:path/to/some.apk --out /tmp/manifest.json
```

Work in a copy of the repo when a script rewrites tracked files, and leave the
working tree clean. Say explicitly which checks you actually ran.
