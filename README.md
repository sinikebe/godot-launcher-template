# Godot Launcher Template

[![AI-assisted development](https://img.shields.io/badge/AI-assisted%20development-6f42c1)](#ai-assisted-development)

A drop-in main menu for Godot 4.7 games that **keeps the game up to date by
itself**: it pulls a content pack and restarts, and when a release needs a new
app build, it installs the new APK in place on Android and swaps in the new
build on Windows and Linux.

Skin it from one resource file. Pull launcher improvements into every game you
own with a scheduled job.

```
┌──────────────────────────────────────────┐
│  YOUR GAME                               │   title      ← placeable
│  build 12 · updates itself               │   tagline
│                                          │
│                 ┌──────────────┐         │
│                 │     Play     │         │   menu       ← placeable
│                 │   Settings   │         │              ← your own buttons
│                 │     Quit     │         │
│                 └──────────────┘         │
│                                          │
│ ┌──────────────────────────────────────┐ │
│ │ Up to date.    What's new │ Check ▸  │ │   update bar
│ └──────────────────────────────────────┘ │
│                  v1.2.0 · bin 2 · content 12
│                         launcher 2.7.1
└──────────────────────────────────────────┘
```

## What you get

- **Self-updating builds.** Content packs are published for Android, Windows,
  Linux and macOS. A new *binary* installs itself on Android, which swaps the APK
  in place, and on Windows and Linux, which swap in the new executable together
  with whatever the export put beside it, such as a GDExtension's libraries. The
  pipeline builds the app itself for Android and Windows, and for Linux once your
  project has a preset named `Linux`. If you ship on macOS, export that build
  yourself: it takes content packs, and says so plainly when a release needs a new
  binary. Every download is checked against a SHA-256 before it is installed.
- **Two update tracks.** A content update is a `.pck` of your game's resources
  with no engine inside (the demo's is about 80 KB, against a 50 MB APK), and
  it applies on restart. It still carries all game resources, so its size grows
  with your game. Only genuine binary changes — engine version, permissions,
  plugins, the icon, any `project.godot`
  setting, and two of the launcher's own files — need a new APK or `.exe`. You
  mark those by bumping `binary_version` in `version.json`; forget, and players
  download a content pack that cannot deliver the change. See [the two version
  numbers](docs/UPDATES.md#the-two-version-numbers).
- **Patch notes**, generated from your commit subjects, shown before the download
  and readable at any time, including offline.
- **A release pipeline.** One merge to `main` builds the APK, the Windows `.exe`,
  the Linux build if there is a `Linux` preset, and both content packs, then
  publishes them with the manifest the app polls. A build with libraries beside
  its executable is also published as a zip of them all.
  See [Releasing](#releasing).
- **Branch builds.** A push to `dev` publishes a prerelease that installs beside
  the real app and updates itself from that branch, so a change reaches a device
  before any player sees it ([how](docs/UPDATES.md#trying-a-change-on-a-device-before-it-ships)).

## Try it

Install the demo and watch it update itself before you commit to anything:

| | |
|---|---|
| Android | [**launcher-demo.apk**](https://github.com/sinikebe/godot-launcher-template/releases/latest/download/launcher-demo.apk) |
| Windows | [**LauncherDemo.exe**](https://github.com/sinikebe/godot-launcher-template/releases/latest/download/LauncherDemo.exe) |
| Linux | [**LauncherDemo.x86_64**](https://github.com/sinikebe/godot-launcher-template/releases/latest/download/LauncherDemo.x86_64) (`chmod +x` it first) |

It is this repository, built by the same workflows a game gets, polling this
repository for its own updates. Whatever it does there, your game will do.

Or run it from source:

```bash
git clone https://github.com/sinikebe/godot-launcher-template
godot --path godot-launcher-template
```

## Start a new game

**[→ Getting started](docs/GETTING-STARTED.md)** walks through it end to end,
with what you should see at each step. The short version:

1. **Use this template** → create your repository → clone it. Make it public:
   players' apps download releases with no token. A private game publishes to a
   separate public repository instead
   ([how](docs/UPDATES.md#publishing-from-a-private-repository)).
2. Name it, in one command:

   ```bash
   bash ci/new_game.sh "Deep Cavern" com.yourname.deepcavern
   ```

   It sets the name, the Android package id, and `update_repo` to your
   repository. A private game passes its public releases repository as a third
   argument, `owner/name`.
3. Replace the rest of the demo. In `launcher_config.tres`, set `play_scene` to
   your first scene, change `tagline` (it still says *template demo*), and
   clear `extra_buttons` unless you will wire up its Settings button. Replace
   `icon.svg` too: it is your app's icon, and changing it later needs a new app
   build.
4. Commit, push, and enable *Settings → Actions → General → Allow GitHub
   Actions to create and approve pull requests*.

The first push builds an APK, a Windows `.exe`, a Linux build if the project
has a `Linux` preset (the template's has), and the update manifest, and
publishes them as a release.

Before other people install it, [set up Android
signing](docs/GETTING-STARTED.md#android-set-up-signing-before-you-share-it) —
changing the key afterwards forces everyone to uninstall first.

## Add it to an existing game

The copy below overwrites files of yours with the same names: workflows such
as `ci.yml`, and `version.json`, `build_version.gd` and `launcher_config.tres`
at the root. Every sync also replaces `ci/` and `addons/launcher/` wholesale.
Move anything of your own out of those first.

```bash
cd your-game
rm -rf /tmp/lt && git clone --depth 1 https://github.com/sinikebe/godot-launcher-template /tmp/lt
mkdir -p addons .github/workflows
cp -R /tmp/lt/addons/launcher addons/
cp -R /tmp/lt/ci .
cp /tmp/lt/build_version.gd /tmp/lt/build_version.gd.uid /tmp/lt/version.json /tmp/lt/launcher_config.tres .
cp -R /tmp/lt/.github/workflows/. .github/workflows/
cat >> .gitignore <<'EOF'

# Build output, Godot's import cache, and Android signing material, which must
# never be committed.
/build/
.godot/
*.keystore
*.jks
*.p12
*.idsig
# The release exports from the committed presets.
!/export_presets.cfg
EOF
printf '\n# The launcher scripts must stay LF, or bash cannot run them.\nci/** text eol=lf\n' >> .gitattributes
```

**Export presets.** The workflows export by preset name. Your committed
`export_presets.cfg` needs one preset called exactly `Android` and one called
exactly `Windows Desktop`. A game with no presets yet can take the template's:

```bash
cp /tmp/lt/template/export_presets.cfg .
```

If yours has presets already, keep the file and add or rename those two, but
give them the settings the pipeline relies on, as the template's file does.
Godot's defaults for a new preset leave them off, and CI stays green without
them:

- `Android`: `permissions/internet=true`, and
  `android.permission.REQUEST_INSTALL_PACKAGES` in
  `permissions/custom_permissions`. Without the first the app cannot check
  for updates, and without the second it cannot install one.
- `Windows Desktop`: `binary_format/embed_pck=true`. A build that keeps its
  data in a separate `.pck` ships it beside the `.exe`, in the zip: every
  release then changes that file, and a player who downloads the bare `.exe` by
  hand goes without it.

A third preset is optional: one called exactly `Linux`, with the same filters as
`Windows Desktop` and `binary_format/embed_pck=true`, as the template's file has.
With it, the release also exports and publishes the Linux build, and installed
Linux builds update themselves. Without it, nothing changes: Linux players run a
build you export yourself, on content packs. `Linux` is also the name Godot gives
a new Linux preset, so a project that already has one turns this on as soon as it
takes the new workflows; rename the preset to keep it off.

Copying the template's file over yours would replace your own settings.

Then add these to `project.godot`, merging them into sections of the same name
if you have them. The two autoloads go at the top of `[autoload]`, above any
of your own, **in this order**:

```ini
[autoload]
BuildInfo="*res://addons/launcher/build_info.gd"
UpdateService="*res://addons/launcher/update_service.gd"

[launcher]
config_path="res://launcher_config.tres"

[rendering]
textures/vram_compression/import_etc2_astc=true
```

`BuildInfo` must come first — it mounts content packs before anything loads a
scene out of `res://`. The last line turns on the texture format Android
needs; without it, the release's Android export fails. Set the main scene to
`res://addons/launcher/launcher.tscn`.

The launcher is laid out for the template's `[display]` settings: a 1280×720
viewport, `window/stretch/mode="canvas_items"` and
`window/stretch/aspect="expand"`. Your game keeps its own, orientation
included; see [Screen orientation](docs/CUSTOMIZATION.md#screen-orientation).

Last, give it your game's identity. `ci/new_game.sh` does this only for a
repository made from the template, and it does nothing here, so edit the
copies by hand before your first release:

- **`launcher_config.tres`**: set `update_repo` to your game's own
  `owner/name`, or to the public releases repository a private game
  [publishes to](docs/UPDATES.md#publishing-from-a-private-repository). Left
  as the template's, your game checks the template's releases for updates,
  and can be offered the demo's content pack as one. Once a launcher sync pull
  request has been merged, app builds made after it refuse instead, with
  `update_repo still points at the launcher template`.
  Set `play_scene` to the scene that used to be your main scene, or Play has
  nothing to start. Set `game_title` and `tagline`, and clear `extra_buttons`
  unless you want the demo's Settings button.
- **`version.json`**: set `game_name`. The APK, the `.exe`, the Linux build,
  their zips and the release are all named from it. Remove the
  `_release_version` and `release_version` lines: they tag the template's own
  releases with the launcher's version, where your game's have your
  `version_name`.
- **`export_presets.cfg`**, if it came from the template: set
  `package/unique_name` to your own Android package id, and
  `package/name`, `application/product_name` and
  `application/file_description` to your game's name. Two apps with the same
  package id cannot both be installed on one device.

There is no editor plugin to enable: the launcher is two autoloads and a
scene.

Then commit, push, and enable *Settings → Actions → General → Allow GitHub
Actions to create and approve pull requests*. If your default branch is not
`main`, see [Releasing](#releasing) first.

[Set up Android
signing](docs/GETTING-STARTED.md#android-set-up-signing-before-you-share-it)
before other people install it.

## Releasing

Every push to your default branch publishes a release, once that branch is
listed in `release.yml` (`main` is, as shipped; see **Branches** below). Pull
requests build the
same way through `ci.yml` and publish nothing, so open one: a push straight to
`main` skips those checks.

- **Version numbers.** `content_version` is the commit count; you never set it.
  `binary_version` and `version_name`, your game's own version, live in
  `version.json`, and stay the same until you change them. So what tells two
  releases apart is the `content_version`, in the tag and in the title: *Deep
  Cavern 0.1.0 (build 57)*. `version_name` goes into the release tag, so it takes
  ASCII letters, digits, `.`, `_` and `-` only, starts with a letter or digit, and
  has no `..`.
- **Patch notes** are your commit subjects since the last release, minus merge
  commits and subjects starting, in any case, `chore`, `ci:`, `bump `, `wip`,
  `merge ` or `revert ` (so *Wipe old saves* is dropped too). The game shows at
  most 20 lines of them, and the GitHub release page can list the rest. Write
  subjects on `main` for players; see [Patch notes](docs/UPDATES.md#patch-notes).
- **Branches.** Releases come from pushes to the branches listed at the top of
  `.github/workflows/release.yml`. A push to any branch there other than the
  default one (`dev`, as shipped) publishes a separate [prerelease
  build](docs/UPDATES.md#trying-a-change-on-a-device-before-it-ships). Add your
  default branch to that list if it is not `main`, and take `dev` out if your
  game uses that branch for something else. The daily sync leaves an edit of
  your own alone once a sync has been merged: it then reports `release.yml`
  only when the template's has changed since. Bring that change into your file
  then, and keep your edit; copying the template's file over yours would drop
  it.

### Repository settings

These are set under *Settings → Secrets and variables → Actions*. None is a
workflow edit, so none has to be carried across when the template changes a
workflow.

| Name | Kind | Does |
|---|---|---|
| `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` | secrets | Your signing key ([set up](docs/GETTING-STARTED.md#android-set-up-signing-before-you-share-it)). Unset, CI uses a cached debug key |
| `RELEASE_REPO` | variable | Publish to this public `owner/name` instead ([how](docs/UPDATES.md#publishing-from-a-private-repository)) |
| `RELEASE_TOKEN` | secret | A fine-grained token that can write to `RELEASE_REPO` |
| `FULL_RELEASE_NOTES` | variable | `on` or `off`: whether the release page lists the changes past the 20 lines the game shows. Unset, on, and off with `RELEASE_REPO` ([patch notes](docs/UPDATES.md#patch-notes)) |
| `CI_RUNNER`, `RELEASE_RUNNER` | variables | Runner label for pull-request checks and for releases; private repositories only ([own machine](docs/UPDATES.md#running-the-workflows-on-your-own-machine)) |
| `LAUNCHER_TEMPLATE_REF` | variable | The template tag or branch the launcher sync follows; unset, `main` ([what a sync trusts](#what-a-sync-trusts)) |

## Making it yours

Set your game's title, background, layout, buttons, Play scene and update options
in `launcher_config.tres`. Add `launcher_hooks.gd` or a custom screen for behavior
and layout beyond those settings. Keep game-specific edits out of
`addons/launcher/`, which the sync replaces.

The [customization guide](docs/CUSTOMIZATION.md) lists every config field and
covers Android Back, orientation, themes, translations and the version stamp.
[SCREEN.md](docs/SCREEN.md) describes custom screens and their hooks.

## Keeping games up to date with the template

`.github/workflows/sync-launcher.yml` runs daily in each game, pulls
`addons/launcher/` and `ci/` from this repo, and opens a pull request if
anything changed. It runs none of that code. Your CI on the pull request, which
exports the game as a release would, waits for you: GitHub holds it until
someone with write access selects **Approve workflows to run**.

**It opens a pull request and stops there. It never merges.** Merging `main` in
a consuming game publishes a release to players, so deciding that a launcher
change is safe to ship is the game developer's call, not the robot's. The
workflow contains no merge step, and nothing in this template asks you to turn
on auto-merge.

Review the diff, approve its workflows to run, wait for its checks, then merge
it yourself. A sync run updates the pull request only when the template has
moved, and its checks then wait for approval again.

The synced revision is recorded in `addons/launcher/.launcher-sync.json`.

Two of the launcher's files, `build_info.gd` and `launcher_config.gd`, are built
into the app, so a sync that changes them reaches players only with a new app
build. The sync's pull request says when it does, and so does every release until
you raise `binary_version`; when to ask players for that download is yours to
decide. See [Launcher files that need a new app
build](docs/UPDATES.md#launcher-files-that-need-a-new-app-build).

A token scoped to `contents` is not allowed to write `.github/workflows/`, so the
starter workflows are **not** synced. When one changes upstream, or the template
adds one you do not have, or drops or renames one you still have, the sync says
so in the run summary and in the pull request body when one is opened, and you
bring it across by hand. The sync reads the template's history to tell which
side changed. A copy that is an older version of the template's file, never
edited, is reported on every run until you update it. A copy with an edit of
your own, such as a branch you added to `release.yml`, is reported only when
the template's file has changed since the commit you last synced; bring the
change into yours then, as copying the template's file over it would drop your
branch. Before a game's first sync is merged there is no such commit, and an
edited copy is reported only as differing. See [The sync says my workflows have
drifted](docs/TROUBLESHOOTING.md#the-sync-says-my-workflows-have-drifted).

> A pull request opened with `GITHUB_TOKEN` gets its workflow runs in an
> approval-required state: nothing runs on the sync's pull request until someone
> with write access approves them. That is deliberate (#100): the template's code
> runs only once someone has looked at it.
>
> A game whose workflows predate #100 has the older `sync-launcher.yml`, which
> imports and boots the synced project before opening the pull request. The
> sync's pull request lists it as changed upstream, on every run until it is
> updated: copy it, and `ci.yml`, across by hand to stop the template's code running before you review it.

### What a sync trusts

Syncing brings this repository's code into your game. The sync itself runs
none of it: it copies the files with your own copy of `ci/sync_launcher.sh` and
opens the pull request. The new `ci/` scripts, the Godot they install and the
launcher first run when someone with write access approves that pull request's
workflow runs: in its CI run, which can read your repository but holds none of
your secrets, and whose cache your releases never restore (#100). Once you merge, the same code runs in your
releases with your signing key and `RELEASE_TOKEN`, and the launcher runs on
every player's device.

So hold the template to the bar you set for any dependency:

- **Review** `ci/` and `addons/launcher/` in each sync pull request before you
  merge it.
- **Move when you choose:** set the `LAUNCHER_TEMPLATE_REF` repository variable
  to one of this repository's tags, and the sync stays on that tag until you
  change the variable. Unset, it follows `main`.
- **Own the code:** fork the template, as below.

## Layout

| Path | |
|---|---|
| `addons/launcher/` | **The launcher.** Synced into games; never edit downstream |
| `addons/launcher/launcher.tscn` | The launcher, and every game's main scene; its path never changes |
| `addons/launcher/screen/` | The default screen the launcher shows: its scene, its dialog, and the script that builds it from your config |
| `addons/launcher/launcher_config.gd` | Every knob, documented inline |
| `addons/launcher/launcher_version.gd` | The launcher's own version; CI fails a launcher change that does not bump `VERSION`. In a game, that check turns itself off once `.launcher-sync.json` exists |
| `addons/launcher/launcher.pot` | The launcher's strings, to translate |
| `ci/` | Build and release scripts. Also synced |
| `template/` | The one starter file a game copies **once**: `export_presets.cfg` |
| `.github/workflows/` | The template's own CI — and exactly what a game gets |
| `docs/GETTING-STARTED.md` | **Start here.** Zero to a self-updating release |
| `docs/CUSTOMIZATION.md` | Config fields, themes, input, translations and hooks |
| `docs/TROUBLESHOOTING.md` | Symptoms, and what each one means |
| `docs/UPDATES.md` | How updating actually works, in depth |
| `docs/SCREEN.md` | A launcher screen of the game's own: the parts, the hooks, the CI check |
| `version.json` | Game name, `version_name` and `binary_version` |
| `launcher_config.tres` | The demo's config; your game's after setup |
| `build_version.gd` | The build stamp, at the path the launcher reads it from. CI overwrites it before each export; never edit it |
| `project.godot`, `export_presets.cfg`, `icon.svg` | The demo project; `ci/new_game.sh` swaps in `template/`'s presets |
| `.gitattributes` | Keeps text files on LF line endings, so scripts written on Windows still run in CI |
| `.gitignore` | Keeps build output, Godot's import cache and signing keys out of git |
| `AGENTS.md`, `.claude/` | Contribution guidance and optional tool-specific notes; a game can delete them |
| `LICENSE` | MIT. Copies also live in `addons/launcher/` and `ci/`, so the terms travel with the synced code |

## Does this need anything from me?

No. The template is public, and a game syncs from it with an anonymous clone —
no token, no account, no permission. To stay on one version, set the
`LAUNCHER_TEMPLATE_REF` variable to a tag ([what a sync
trusts](#what-a-sync-trusts)). Fork it if you would rather not depend on this
repo at all, and point `LAUNCHER_TEMPLATE_REPO` in the sync workflow at your
fork. In the fork itself, change the `if:` line beside it too,
or the fork opens sync pull requests against itself.

Nothing is shared between games that use it: each one has its own repository,
its own releases, its own Android package id and its own signing key.

## Documentation

| | |
|---|---|
| [Getting started](docs/GETTING-STARTED.md) | The walkthrough, with what you should see at each step |
| [Customize the launcher](docs/CUSTOMIZATION.md) | Config fields, themes, input, translations and hooks |
| [Troubleshooting](docs/TROUBLESHOOTING.md) | "App not installed", no pull request, updates not detected… |
| [Your own launcher screen](docs/SCREEN.md) | Every part the launcher drives, the hooks for animating it, and checking it in CI |
| [How updates work](docs/UPDATES.md) | The two version numbers, the manifest, signing, per-platform behaviour, trying a change on a device before it ships, publishing from a private repository, running the workflows on your own machine |

## Requirements

Godot **4.7**, no C# or third-party addons. Android builds need the SDK in CI (the supplied
workflow sets it up) and a signing keystore for real self-update. Running
`ci/new_game.sh` needs bash, git and a `python3` command: on Windows, Git Bash
and a Python that answers to `python3` there, which the python.org installer
may not provide (it installs `python` and `py`).

## AI-assisted development

AI tools assist with code, tests, documentation and review. Contributions go
through pull requests and CI checks.

## License

MIT — see [LICENSE](LICENSE). Copy it into a game, ship the result commercially,
relicense your own game however you like.

Because the sync replaces `addons/launcher/` and `ci/` wholesale, each carries
its own copy of the licence, so the terms arrive with the code rather than being
left behind in a repository the game never sees. Any sync that actually runs
restores them; one that finds the template unchanged exits early and does not,
so do not delete them.

A game made from this template inherits that root `LICENSE`, which covers the
launcher and not the game. Replace it with your own. `ci/new_game.sh` says so
when it runs, and takes `--delete-licence` if you would rather start from
nothing — it will not decide for you, because no rule for telling "still the
template's" from "the developer already replaced this" is right in every case,
and guessing wrong deletes somebody's licence.

That flag applies **only while setting a game up**. Run the script in a
repository that has already been set up, or that was never a template copy at
all, and it deletes nothing and tells you to `rm LICENSE` yourself — a setup
script should not be able to remove a licence from a repository it did not
create.

MIT asks that the notice ship with substantial portions of the software, and a
built `.pck` or APK contains none of these files — the export presets ship an
empty `include_filter`, which includes only what Godot imports as a resource,
and a licence is not one. So every release carries it beside the apps:
`ci/publish_release.sh` copies `addons/launcher/LICENSE` into the release as
`LAUNCHER-LICENSE.txt`, and the release notes point at it. A game gets this with
its next launcher sync, with no change to its workflows. It covers the launcher,
not your game, and only the builds that go out through Releases. If you hand
builds out any other way, or want players to find it inside the game, put the
attribution somewhere they can reach: a credits screen, wired up through
`extra_buttons`, is the usual place.
