# Working on Godot Launcher Template

The [README](README.md) explains what the launcher does and how a game adopts it.
This file describes how to contribute to the public template. Keep instructions
for a particular tool in that tool's own files; these rules apply to every agent.

## Before changing anything

- Start from current `main`. It is the only permanent branch in this repository.
  Check the working tree and the remote before editing, and preserve other
  contributors' changes.
- Search open and closed issues for the problem, including related issues and
  comments. Read the relevant code and [docs](docs/) before deciding whether a
  request is a defect or a preference of one game.
- Keep public repository content generic. Do not copy private game details,
  credentials, user data or unpublished material into code, tests, docs, commit
  messages or PR descriptions. Use synthetic examples.

## Keep the template reusable

Games sync `addons/launcher/` and `ci/` from this repository. A game-specific
value or behavior placed there reaches every adopter and may be overwritten by
the next sync in the game that requested it.

- Fix defects against the launcher's existing promises. For a requested change
  that reflects one game's preference, expose a `LauncherConfig` setting, a
  `launcher_hooks.gd` hook or a custom screen/dialog (see [SCREEN.md](docs/SCREEN.md)).
  Preserve the current default. A new default feature must be switchable off.
- Keep game-specific identity and release settings in the game's
  `launcher_config.tres`, `version.json`, `project.godot`, export presets or
  workflow configuration. Never hard-code them in synced paths.
- If it is unclear whether an issue describes a defect or a game's preference,
  clarify that choice before changing the shared behavior.
- Keep the README and docs accurate in the same PR as the behavior they describe.
  Check that the README's adoption steps still work for a new game.

## Preserve the update contract

- `BuildInfo` must stay the first autoload. It captures the app's build stamp
  and mounts a verified pack before scenes and pack-side scripts load.
- `BuildInfo` and `LauncherConfig` stay app-side in installed builds. `BuildInfo`
  preloads `build_version.gd` and `launcher_version.gd` before mounting a pack
  to identify that app. After the mount, `running_version.gd` identifies the
  running launcher, including the pack's version when one is mounted.
  Pack-side code must work with older app-side copies: check optional members
  by name with an older-behavior fallback. Do not directly read a member an
  older binary may lack. Run `ci/check_binary_skew.py` for launcher code changes.
- A change to `build_info.gd` or `launcher_config.gd`, engine version, project
  settings, permissions, native libraries or export settings needs a game's
  next `binary_version` bump to reach installed players. Do not silently assume
  that a content pack can deliver it. See [UPDATES.md](docs/UPDATES.md).
- Do not hand-edit `build_version.gd` or `content_version`: CI stamps the build
  file and derives the content version from commit history. A launcher change
  must update `VERSION` in `addons/launcher/launcher_version.gd` when required
  by `ci/check_launcher_version.sh`.
- Preserve pack checksum verification, branch separation, file-path checks and
  rollback behavior. For changes to the update state machine, test failure and
  cancellation paths as well as a successful download.
- The main scene's path, `res://addons/launcher/launcher.tscn`, is an adoption
  contract. A custom screen's named parts and version contract are documented
  in [SCREEN.md](docs/SCREEN.md).

## Branches, issues and pull requests

- Use a short-lived topic branch from `main` for every change. If an issue is
  the source, name it `<number>-<short-slug>`, link it in the PR and use
  `Closes #<number>` only when the change fully resolves it. Use `Refs #<number>`
  when the issue should remain open.
- Open a PR against `main` for review. Keep it as a draft while work or checks
  are incomplete; mark it ready when the diff and verification are reviewable.
  State the behavior changed, the checks actually run and any unverified paths.
- Do not push directly to `main`. `ci.yml` runs on PRs, while a push to `main`
  triggers the release workflow, even for documentation-only changes. Resolve
  CI failures before asking for a merge. Merge only after the requested review
  and approval; report any blocker instead of leaving work unaccounted for.
- Request an independent review for changes to the shared launcher or release
  pipeline. Review the final diff, including edge cases and compatibility with
  consuming games, rather than relying on a green CI result alone.
- Write commits and PR descriptions as standalone project content. Attribute
  actual contributors accurately; do not add a fixed model or tool signature.

## Verify the affected paths

The [CI workflow](.github/workflows/ci.yml) is the source of truth for full
release checks. Run focused local checks before opening or updating a PR:

| Change | Relevant checks |
|---|---|
| Docs or instructions | Check links, named paths and claims against the code; inspect the diff. |
| Python or shell in `ci/` | `python3 -I -B -m unittest discover -s ci/tests`; `shellcheck --severity=warning ci/*.sh` when shell changes. |
| Launcher code or scenes | Import with Godot 4.7; `ci/check_boot.sh`, `ci/check_launcher_screen.sh`, and `godot --headless --path . --script ci/tests/run_gd_tests.gd`. |
| Release or export behavior | Rehearse the affected build and manifest steps; inspect the PR's export and release-dry-run results. |

For launcher changes, also run `python3 -I ci/check_binary_skew.py` and
`bash ci/check_launcher_version.sh` where applicable. A game-specific Play
scene needs `ci/check_play_scene.sh`. Godot may exit successfully after logging
a script error; use the repository's check scripts and inspect their output.
State clearly what was tested locally, what CI tested and what still needs a
device or platform check.
