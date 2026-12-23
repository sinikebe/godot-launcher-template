# Godot Launcher Template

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
  with no engine inside, so it is far smaller than the app (the demo's is about
  80 KB, against a 50 MB APK), and it applies on restart. Only genuine binary
  changes — engine version, permissions, plugins, the icon, any `project.godot`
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
included; see [Screen orientation](#screen-orientation).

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
  their zips and the release are all named from it.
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
  `binary_version` and `version_name` live in `version.json`. `version_name`
  goes into the release tag, so it takes ASCII letters, digits, `.`, `_` and
  `-` only, starts with a letter or digit, and has no `..`.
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

Most of what follows is a field on your `LauncherConfig`. Past what those
fields cover, the launcher's whole screen can be a scene of your own. The rest is code of
your own, in your game's scenes or in one optional script that runs on the
launcher's screen; your translation catalogs in `res://locale/`; two
`project.godot` settings; and the version stamp, which the launcher fills in
itself. The two settings, whether Back quits from the launcher's screen and
screen orientation, change only with a new app build, though code of yours can
override either while the app runs. **Nothing in `addons/launcher/` should
ever need editing** — that directory is replaced wholesale on every sync, so
local edits there are silently reverted.

Config changes ship in content updates: the launcher reads its config after
mounting the pack. A field that a newer launcher adds is unknown to app builds
made before it, which use its default until their next app build.

### Identity

| Field | |
|---|---|
| `game_title` | The big text |
| `tagline` | Line underneath. `{build}` becomes the content version and `{version}` the installed app build's `version_name`, which a content update does not change; empty hides it |

### Background

| Field | |
|---|---|
| `background_texture` | Your image. Wins over the shader when set |
| `background_shader` | Used when there is no texture. The template's config uses `addons/launcher/shaders/organic_background.gdshader`; a new config has none |
| `background_color` | Flat fill behind both, and the whole background if neither is set |
| `background_stretch` | Scale / Tile / Keep Centered / **Cover** / Contain |
| `background_dim` | 0–1 black veil. Raise it when a busy photo fights the text |

### Placement

The *Layout* group in the Inspector. The title block and the menu are
positioned independently, each by a horizontal and a vertical alignment, so
either can go in any of nine spots.

| Field | |
|---|---|
| `title_h_align` / `title_v_align` | Left·Center·Right × Top·Center·Bottom |
| `menu_h_align` / `menu_v_align` | Same, for the buttons |
| `menu_orientation` | Vertical or Horizontal |
| `menu_width` | Button column width (vertical only) |
| `menu_separation` | Gap between buttons, and the room the title and the menu keep from the update bar and from each other |
| `edge_margin` | Distance from the screen edge, for everything |

The title and the menu keep out of the update bar's way. One placed where it
would reach into the bar, because the screen is small or the bar's status wraps
onto more lines, is moved up until it clears the bar by `menu_separation`. The
other then clears it too, where the two share any width. Neither goes closer than
`edge_margin` to the top, so a block taller than the room above the bar still
reaches into it. A block at least `menu_separation` clear of the bar stays where
its alignment puts it, and nothing moves while the bar is hidden.

### Buttons

`show_play` / `play_text`, `show_quit` / `quit_text`, and `extra_buttons` — a
list of labels inserted between them. Pressing one emits
`custom_button_pressed(label)`, with the label as written in `extra_buttons`
rather than its translation, so a game adds Settings or Credits without
touching the launcher. Connect it from `_launcher_opening()` in
`res://launcher_hooks.gd` — see
[Your own code on the launcher's screen](#your-own-code-on-the-launchers-screen):

```gdscript
func _launcher_opening(launcher: Control) -> void:
    launcher.custom_button_pressed.connect(func(label: String) -> void:
        if label == "Settings":
            launcher.get_tree().change_scene_to_file("res://settings.tscn"))
```

`play_scene` is what Play loads. Leave it empty and Play says so instead of
failing silently — unless you connect `play_requested` the same way, which with
`play_scene` empty takes the Play action over entirely. `play_requested` is
emitted on every press of Play, before the fade and the scene change when
`play_scene` is set; once Play is on its way into the game, further presses,
and Back, are ignored.

Play fades the launcher out to `background_color`, loads `play_scene` under
that colour, and fades your game in, over `play_fade_seconds` each way (0.3 by
default). Set it to `0` for a straight cut. A game that takes Play over runs its
own transition instead. An app build from before this setting existed fades
for 0.3 s whatever you set.

CI runs `play_scene` too, so a mistake in it is found before a player presses
Play. The **Check that Play's scene runs** step in `ci.yml` runs
`ci/check_play_scene.sh`, which starts the scene headless for about a second and
fails the pull request when it logs an error: a null `@onready`, a bad
`preload`, a type that does not fit, or a `push_error()` of your own. Godot
exits 0 after all of these, so the script reads what the scene printed. It does
nothing while `play_scene` is empty, including for a game that takes Play over
with `play_requested`, so that game's scenes are still unchecked. An error
behind a long timer is not seen either, and because it runs headless, code that
reads a save file that does not exist yet, or asks for the clipboard, logs
errors here that a device would not: the
[troubleshooting entry](docs/TROUBLESHOOTING.md#the-ci-check-on-plays-scene-fails)
lists them. The script arrives with every sync, but
the step does not, because the sync cannot write `.github/workflows/`: copy the
step across from the template's `ci.yml` once
([how](#keeping-games-up-to-date-with-the-template)).

To come back to the launcher from your game, for a Leave or Main menu button,
change scene to it:

```gdscript
get_tree().change_scene_to_file("res://addons/launcher/launcher.tscn")
```

That path is safe to write into your game. It is the main scene of every game
set up from the template or by the steps above, and the sync never touches
your `project.godot`, so moving it would break every such game at once. The
template will not move it. If your main scene is a scene of your own around
the launcher, change to that instead. Your `_launcher_opening()` runs again
each time the launcher opens.

A pause menu can do this with the tree still paused, or with
`Engine.time_scale` at 0. The launcher works all the same, and leaves both as
it finds them, so the game it starts again starts paused, or with time
stopped, unless your scene sets them back. Its root runs with `process_mode`
set to Always, and so does a screen of your own, except for nodes you set
otherwise. Always also wins over a parent's Disabled or Pausable, so a scene
of yours that holds the launcher and turns it off that way, or wants it to
stop with the pause, sets
`launcher.process_mode = Node.PROCESS_MODE_INHERIT` from `_launcher_opening()`.

### Updates

| Field | |
|---|---|
| `update_repo` | `owner/name` whose releases the app checks: your game's repository, or the public one a private game [publishes to](docs/UPDATES.md#publishing-from-a-private-repository). `ci/new_game.sh` sets it. Empty turns the updater off and hides the bar |
| `check_on_launch` | Check each time the launcher opens, including each time your game returns to it, unless an update is already downloaded or waiting on the installer |
| `show_update_bar` | The status line and its buttons along the bottom. Off hides them, not the version stamp, and a check on launch still runs, so turn `check_on_launch` off with it, unless your own screens read `UpdateService` |
| `hide_deleted_files` | On, the default: a file your content update no longer ships is gone once the update runs, though the installed app still has its own copy. Off: the app's copy stays in sight until the next app build, as before launcher 2.26.0, for a game whose own content packs leave out files the app already has. Read from the content update's own config, so an update can turn it off for itself. Needs an app built with launcher 2.26.0 or later; an older one hides nothing. See [Files a content update deletes](docs/UPDATES.md#files-a-content-update-deletes) |
| `build_catalog_url` | Where your game publishes its build catalog: a JSON list of builds by branch. Set, the bar gets a **Builds** button, where testers switch the app to another branch's build or an older one, on an app built with launcher 2.11.0 or later. Empty, the default, means no button. The button sits on the update bar, so `show_update_bar` must be on. See [Choosing a build](docs/UPDATES.md#choosing-a-build) before you turn it on: it lets a release app run unreleased builds |
| `build_catalog_default_branch` | The branch **Builds** calls default and **Return to default build** follows, `main` by default, on a [branch build](docs/UPDATES.md#trying-a-change-on-a-device-before-it-ships) too. A release app's own builds are filed under it |
| `kept_builds` | How many builds chosen in **Builds** stay on the device once the game switches away from them, so switching back needs no download: 1 by default, 0 to 10, across all branches. Players can change it in the dialog, and their choice wins. Needs an app built with launcher 2.17.0 or later. See [Keeping builds on the device](docs/UPDATES.md#keeping-builds-on-the-device) |
| `catalog_is_one_app` | Off, the default. On, for a test edition whose catalog is its own: every build in it, the default branch's and new branches' included, is one installed app. `ci/prepare_build.sh` gives every branch build that app's identity: the single name `app_identities` gives, in a repository that also ships the production app, or with none, the app's own package id, name and save directory. Read from a `.tres` config only; turning it on or off needs a `binary_version` bump. Needs an app built with launcher 2.23.0 or later. See [A whole catalog that is one app](docs/UPDATES.md#a-whole-catalog-that-is-one-app) |
| `app_identities` | Empty, the default: every branch build is an app of its own. Maps branch names to the name of the app their builds are, as `{"qa": "test", "beta": "test"}`: branches mapped to one name share one Android package id, one app name and one save directory, so a build of one installs over a build of another (unless Android refuses its lower `versionCode`, which **Builds** warns of), and **Builds** says so. Keep it the same on every branch. Read from a `.tres` config only: with a `.res` one, every branch is an app of its own. `ci/prepare_build.sh` reads it too. The release app shares with no branch. Needs an app built with launcher 2.22.0 or later for the launcher to read it. See [Branches that are one app](docs/UPDATES.md#branches-that-are-one-app) |
| `switch_app_builds` | On, the default: a build chosen in **Builds** that needs another app build brings it, on Windows, Linux and Android. The switch downloads and checks that app build and installs it as an app update does. Off: the dialog offers that build's release page instead. Needs an app built with launcher 2.19.0 or later; an older one offers the release page. See [A build that needs another app build](docs/UPDATES.md#a-build-that-needs-another-app-build) |
| `builds_show_newest` | On, the default: each branch in **Builds** says on a second line which build is its newest and when it was released, *v0.3.1 · 15 Dec, 14:02*. Off: the branch alone, as before launcher 2.20.0, with its name under a [title](docs/UPDATES.md#the-catalog) the catalog gives it. Needs an app built with launcher 2.20.0 or later; an older one shows the branch alone. See [What the dialog lists](docs/UPDATES.md#what-the-dialog-lists) |
| `builds_local_time` | On, the default: **Builds** says when a build was released as a date and time in the device's time zone, *15 Dec, 15:35*, with the year when it is more than half a year away. Off: the catalog's date, *2026-12-15*, as before launcher 2.20.0. Needs an app built with launcher 2.20.0 or later; an older one shows the catalog's date. See [What the dialog lists](docs/UPDATES.md#what-the-dialog-lists) |
| `builds_divider` | On, the default: a line in **Builds** sets the **Kept on this device** row apart from the branches, where the screen's dialog has a `%DialogDivider` to draw it with, as the launcher's own does. Off: no line, as before launcher 2.20.0. Needs an app built with launcher 2.20.0 or later; an older one draws none. See [What the dialog lists](docs/UPDATES.md#what-the-dialog-lists) |
| `builds_install_latest` | On, the default: each branch in **Builds** has an **Install latest** button beside it, which installs the branch's newest build, following the branch, after the confirmation choosing a build has, without opening the branch. On the app's own stream, with nothing chosen, it checks for the usual update and offers what the check finds. Off: a branch is its row alone, as before launcher 2.21.0. Needs an app built with launcher 2.21.0 or later; an older one shows no button. See [Installing a branch's latest build](docs/UPDATES.md#installing-a-branchs-latest-build) |

What a player sees, with `check_on_launch` on: the bar checks each time the
launcher opens. A content update reads *Content update available*; **Download
update** shows its notes, downloads, verifies and offers **Restart**. A
release that needs a new app build reads *New app version available*, with
**Update app**, which shows its notes and downloads it. On Android the APK goes
to the system installer; the first time, Android sends the player to allow
installs from your game, and the button becomes **Install**. On Windows the
game downloads the new build, closes, and reopens on it; on Linux it swaps the
new build in and restarts on it. Either way the folder the game sits in has to
be one the player can write to: anywhere else, such as Program Files, the bar
says so and offers **Open releases page**. On macOS, and on Linux when the
release has no Linux build for the player's processor, the bar says the release
needs a new build and the button reads **Open releases page** instead of **Update app**. While the
bar checks or downloads, its button reads **Cancel**: a cancelled check says so,
and a cancelled download goes back to its offer, to be taken up later. A press
does what the button read when it began: should the check end while it is held,
releasing it does nothing, and the update waits for a press of its own. Play
works throughout, and a download carries on into the game unless cancelled. It
moves only while the app runs, though: in the background it waits, and if the
server gives up on the connection meanwhile, the download fails and starts
again from the beginning when the player retries. Once a content update is downloaded,
nothing is checked for until the restart, even when the launcher opens again
meanwhile: the bar keeps offering **Restart**.
**What's new** shows the notes of the last 20 releases, offline too. Errors
show in the bar, and the button checks again.

With `build_catalog_url` set, **Builds** lists the branches in your catalog,
the default branch first, each by the title the catalog gives it or its name,
with its newest build and when it was released, in the device's time. A line
sets the **Kept on this device** row apart from them. **Install latest**, beside
each branch, installs its newest build without opening it. Each of these can be
turned off. A branch opens on its builds, newest first: **Follow the
latest** takes each new build there as an update, and picking a build pins the
game to it. Either asks first, saying what is downloaded and, for a build older
than the app, that it may not read newer saves. The switch downloads and
verifies like an update, then restarts; the last build the game left, or as many
as `kept_builds` says, stays on the device, so switching back to it needs no
download, only a check. A pinned build's bar says what it is
pinned to, and what is newer on its branch, and offers nothing; **Return to default build**, in the same
dialog, follows the default branch again, from a branch build too. A build made
for another app build brings that app build, on Windows, Linux and Android: the
dialog says which and how much it downloads, and the switch installs it as an app
update does, then runs the build as that app's own. The version stamp leads with
`chosen <branch> · <tag>` while a chosen build runs.

A web or iOS build has nothing to fetch, and says `No content pack published
for <platform>.` whenever a newer release exists, or, after a `binary_version`
bump, that no app build is published for it. There is one config for every
platform, so turn both fields off for it from `_launcher_opening()`, which runs
before the launcher reads them:

```gdscript
if OS.has_feature("web"):
    BuildInfo.config.check_on_launch = false
    BuildInfo.config.show_update_bar = false
```

[How updates work](docs/UPDATES.md) has the detail.

### Back on Android

By default, Godot quits the app whenever Back is pressed. The launcher changes
that in two places only:

- **On the launcher's screen**, Back closes an open launcher dialog, and
  otherwise quits, as `application/config/quit_on_go_back` in your
  `project.godot` says (on unless you turned it off). While an update check or
  download is under way, the Back that would quit cancels it instead. If your
  `_launcher_opening()` adds a panel of its own, or your main scene is a scene
  of yours around the launcher, turn the quit off —
  `launcher.get_tree().quit_on_go_back = false` from `_launcher_opening()`, or
  `get_tree().quit_on_go_back = false` from that scene's `_ready()`, which runs
  after the launcher's — and handle Back by connecting the launcher's
  `back_requested` signal. With the quit off, it is emitted for every Back that
  did not close a launcher dialog, one during an update included, which may be
  meant for your panel; the Back that closes a dialog never reaches your code as
  well. `UpdateService.cancel()` stops the update if you want Back to.
  Nothing then quits on Back unless your code does. Turn it off once,
  as above, rather than switching it as your panels open and close: for the frame
  in which Back closes one of its dialogs or cancels an update, the launcher
  turns the quit off and then on again, which undoes a switch your code makes in
  that same frame.
- **In your game**, Back does nothing until you handle it, so one stray tap no
  longer ends a run. The launcher turns the quit off as it leaves the scene
  tree. To pause, open a menu or return to the launcher, handle the
  notification in your scene:

  ```gdscript
  func _notification(what: int) -> void:
      if what == NOTIFICATION_WM_GO_BACK_REQUEST:
          get_tree().change_scene_to_file("res://addons/launcher/launcher.tscn")
  ```

  To have Back quit from your game again, set
  `get_tree().quit_on_go_back = true` from your scene's `_ready()`. The
  launcher turns the quit off as it leaves the tree, which a scene change does
  after your scene is created and before its `_ready()`, so setting it any
  earlier, such as in `_init()`, is undone. A game that keeps the launcher in
  the tree, hidden, while it runs is still on the launcher's screen as far as
  Back goes: Back quits as the project setting says, and `back_requested` is
  emitted.

This is code, so a content update can change it. The project setting is not:
a content update cannot change it, and it only ever decides the launcher's
screen.

### Screen orientation

The template's `project.godot` sets `window/handheld/orientation=4`. That is
**Sensor Landscape**, not Sensor: full screen on a phone, the app turns between
the two landscape directions and never into portrait. Android's manifest gets
`userLandscape`. Full sensor, landscape or portrait, is `6` (`fullUser` in the
manifest).

Landscape is what the launcher is laid out for. With the template's
`[display]` settings it lays out on a 1280×720 base, scaled evenly until it
fills the screen one way, with any extra length the other way added to the
layout. With `6`, it still fits a portrait screen, but the 1280-wide base has
to fit the narrow side, so everything is drawn at about half the size it has
in landscape on the same phone.

Like Back, the setting is read once, at startup, so a content update cannot
change it. Code can change the orientation itself:
`DisplayServer.screen_set_orientation()`, called from your game's scenes or
from `_launcher_opening()`, changes it while the app runs, and that code ships
in a content pack like any other script. The change lasts until code changes
it again or the app restarts, so a game that turns to portrait for its own
scenes brings players back to a portrait launcher unless `_launcher_opening()`
turns it back with
`DisplayServer.screen_set_orientation(DisplayServer.SCREEN_SENSOR_LANDSCAPE)`.
Desktop builds have no orientation and log a warning for the call; guard it
with `DisplayServer.has_feature(DisplayServer.FEATURE_ORIENTATION)`.

### Version stamp

The corner of the launcher shows two lines. On top, the game:
`v<version_name> · bin <binary_version> · content <content_version> · <commit>`
([the two version numbers](docs/UPDATES.md#the-two-version-numbers)). A
[branch build](docs/UPDATES.md#trying-a-change-on-a-device-before-it-ships)
starts it with `branch <name>`. Underneath, the launcher that is running: its
semver, from the template, and the template commit the game synced.

```
v0.2.0  ·  bin 2  ·  content 13  ·  6721df5d
launcher 2.7.1  ·  b0f419d7
```

On the first line, only `content` moves with a content update: the version name
and the commit stay the installed app build's. The second line follows the
update, which brings a launcher of its own. When that is another version than
the one the app was built with, the line ends with the app's:

```
v0.2.0  ·  bin 2  ·  content 14  ·  6721df5d
launcher 2.25.0  ·  6a3796da  (app 2.7.1)
```

Both matter in a bug report. The updater, the screen and the dialogs run from
the update; `BuildInfo`, which mounts it, and the config's script stay the
app's until the next app build. A launcher older than 2.25.0 names only the
app's there, whatever an update brought. `launcher unknown` means that the
update's `launcher_version.gd` has a mistake in it, and `(app unknown)` that the app
was built before launchers had a version.

Inside the template and in a hand-vendored copy there is no synced commit, so
the second line is only `launcher` and its version, such as `launcher 2.7.2`.
It is the first thing worth asking for
in a launcher bug report.

The sync writes the hash into `addons/launcher/launcher_version.gd` from its
record, `addons/launcher/.launcher-sync.json`, on every run. A synced game
that shows no hash on the second line runs a launcher built without that stamp.
Once the game's `ci/` includes this, the next sync run opens a pull request
that adds it, even when there is nothing new to sync.

`VERSION` is hand-maintained, and `ci/check_launcher_version.sh` fails a pull
request that changes `addons/launcher/` without moving it — label the pull
request `no-launcher-bump` for a change that genuinely does not warrant one.

### Look

`theme_override` replaces the bundled theme, except for the first seven text
styles below where it does not define them. Leave it empty to keep the default dark-green one. One thing it cannot style is a panel around the
update dialog's text: the dialog's own `PanelContainer` panel is its frame, so
the text area ignores the theme's `ScrollContainer` panel.

The screen's text is styled through theme type variations, which your theme can
define to restyle that text:

| Variation | Base type | Styles |
|---|---|---|
| `LauncherTitle` | `Label` | The title |
| `LauncherTagline` | `Label` | The tagline |
| `LauncherStatus` | `Label` | The update bar's status line |
| `LauncherBarButton` | `Button` | The update bar's buttons |
| `LauncherVersion` | `Label` | The version stamp |
| `OverlayTitle` | `Label` | A dialog's title |
| `OverlayBody` | `Label` | A dialog's text |
| `OverlayListButton` | `Button` | The rows of the **Builds** dialog |
| `OverlayDivider` | `HSeparator` | The line in **Builds** between the branches and the **Kept on this device** row |
| `OverlayRowAction` | `Button` | The **Install latest** button beside each branch in **Builds** |

Add one to your theme with its base type; one without is given the base type in
the table. A theme without one of the first seven gets the launcher's colour and
size for that text, so a theme made before they existed looks as it did. One
that defines a variation styles that text its own way, and what the variation
leaves out comes from its base type in your theme. A light theme keeps the
launcher's pale text until it says otherwise: define at least `OverlayTitle`,
`OverlayBody` and `LauncherStatus` with a dark `font_color`. A theme without `OverlayListButton` styles the
rows as its other buttons, one without `OverlayRowAction` the **Install latest** buttons, and one without `OverlayDivider` draws the line as its `HSeparator`. Where your theme lacks a style, the launcher and its
screen use a copy of it with theirs added, made again whenever your theme
changes: to restyle at run time, change your own theme, not theirs. The colour of the veil behind a dialog is fixed: pick
a background the screen's text reads against, raise `background_dim`, or make
the screen [your own](#your-own-screen).
In every dialog, `ui_cancel` goes back as Android's Back does. Godot binds only
Escape to it; bind a gamepad's B as well if your game is played with one. While
a dialog is open, the arrows, the d-pad and Tab stay in it, and Up and Down,
Page Up and Page Down, Home and End scroll its text when it is longer than its
box. A press of a dialog's button that another page replaces before the release
does nothing.

#### Sliders, tick boxes and fields of your own

The bundled theme styles what the launcher shows: buttons, text, panels and the
progress bar. For the other controls a game adds, there is a second theme in the
same look, `addons/launcher/theme/launcher_controls.tres`. It styles `HSlider`,
`VSlider`, `CheckBox`, `CheckButton`, `LineEdit` and the scroll bars. Nothing
uses it until you do:

- **In one place**, such as a settings panel or a pause menu: set it as the
  **Theme** of the container that holds the controls. For the buttons and text
  around them, set `launcher_theme.tres` on a container outside that one.
- **In the whole project**: set it as **GUI > Theme > Custom** in the Project
  Settings. That styles these controls alone: a panel whose buttons, text and
  background should match still needs both themes, set as above. The scroll bar
  of the launcher's dialogs takes it too. Set this way, Godot loads the file from
  the installed app before any content update, so players get it, and any later
  change to it, with an app build.

A slider is only as tall as its knob. For a touch screen, raise the `y` of its
`custom_minimum_size`, or the `x` for a `VSlider`, to 56 for the height of the
launcher's buttons: the track stays as thin, and more of the slider can be touched.

To change part of this look, put a theme of your own on a container inside. It
styles what it sets, and the rest still comes from the launcher's. Both files belong to
the launcher and a sync replaces them, so edit neither.

For anything else you draw, read the colours from the bundled theme instead of
copying them, and they follow it through a sync:

```gdscript
var look: Theme = load("res://addons/launcher/theme/launcher_theme.tres")
var accent: Color = (look.get_stylebox("fill", "ProgressBar") as StyleBoxFlat).bg_color
```

| Colour | Where it is |
|---|---|
| Text | `Label`, `font_color` |
| Text of a control pointed at, pressed or disabled | `Button`, `font_hover_color`, `font_pressed_color`, `font_disabled_color` |
| Accent: what is filled, on or pressed | `ProgressBar`, `fill`, its `bg_color` |
| Focus ring | `Button`, `focus`, its `border_color` |
| A button and its edge | `Button`, `normal`, its `bg_color` and `border_color` |
| A panel and its edge | `PanelContainer`, `panel`, its `bg_color` and `border_color` |

### Your own screen

For anything the fields above cannot do, such as buttons placed by hand, your own art and
fonts, animations, or a layout of your own, give the launcher a screen of your own:
**`res://launcher_screen.tscn`**. When it exists, the launcher shows it instead of
its default screen. Start from a copy of the default:

```bash
bash ci/new_launcher_screen.sh
```

Everything on that scene is yours. The launcher drives only the nodes it finds by
name: `%PlayButton`, `%UpdateButton`, `%Dialog` and a few more, each optional. Your
screen's script can animate a dialog in and out, or the menu away when Play is
pressed. [docs/SCREEN.md](docs/SCREEN.md) lists every part and hook, what happens
when one does not fit, and the CI step that checks your screen after each
launcher sync.

### Your own code on the launcher's screen

The launcher is the main scene, so unless you have added an autoload, none of
your code runs while it is showing. To run some, create
**`res://launcher_hooks.gd`** with a `_launcher_opening()` function. The
launcher looks for that file and calls the function each time it opens: at
launch, and again whenever your game returns to it. That happens after any
content pack has been mounted and before the launcher builds anything, so
whatever it sets up is in force on the first frame.

```gdscript
# res://launcher_hooks.gd
func _launcher_opening(launcher: Control) -> void:
    launcher.register_translations(["res://locale/"])

    var settings := ConfigFile.new()
    if settings.load("user://settings.cfg") == OK:
        TranslationServer.set_locale(settings.get_value("game", "language", OS.get_locale()))

    launcher.custom_button_pressed.connect(func(label: String) -> void:
        if label == "Settings":
            launcher.get_tree().change_scene_to_file("res://settings.tscn"))
```

**Content updates can change it.** The file is yours and lives outside the
directories the sync replaces. It ships in content packs like any other script,
and the launcher that runs it is the content pack's own, so changing it never
needs a new app build — even on app builds made before this file existed.
Adding an autoload, or a scene of yours around the launcher, means changing
project settings, which a content pack cannot do.

Things to watch:

- **It runs against every app build your players still have.** `BuildInfo`
  and its `config` belong to the installed app, so a member newer than your
  oldest build is not there on older devices: test for it by name
  (`"field" in BuildInfo.config`, `has_method()`) instead of reading it outright.
- **Don't `await` in it.** The launcher builds its screen as soon as the
  function returns.
- **The screen is not there yet.** Its nodes are built once the function
  returns, so the function cannot reach them. A node it adds to the launcher is
  shown above the screen, in the launcher's theme (`theme_override` when you set
  one).
- **It runs again each time your game comes back to the launcher.**
  Connections to the launcher's own signals go away with it. For an
  autoload's signal, connect a method of your hooks script, not a lambda. The
  method's connection is dropped when the launcher closes. The lambda's stays
  connected, so one more piles up each time the player comes back.
- **A broken file costs what it sets up, and nothing more.** If it fails to
  parse, the launcher logs `launcher_hooks.gd could not be loaded; carrying on
  without it` and runs without it: no catalogs registered, no buttons wired,
  and with `play_scene` empty no Play. Updates keep working, so the next content
  update can repair it. The CI boot check (`ci/check_boot.sh`) fails on the
  parse error, if your `ci.yml` has the step that runs it. An error while the
  function runs stops the rest of the function, and nothing else.
- **To retire the file, ship one that does nothing.** Deleting it from the
  project is enough only on app builds made with launcher 2.26.0 or later, where a
  [file a content update deletes](docs/UPDATES.md#files-a-content-update-deletes)
  is gone. Older ones carry on running the copy they shipped.
- **It lives as long as the launcher.** The script is created each time the
  launcher opens and kept until it closes. If it `extends Node`, it is added as
  the launcher's child before `_launcher_opening()` runs, so `_ready()`,
  `_process()` and input callbacks work, and nodes it adds under itself or the
  launcher are freed with it. Its `_init()` must need no arguments (defaults
  are fine), or the file is skipped with a warning.

### What your code can use

- **The launcher**, the `launcher` your hook receives, as your own screen's
  `_launcher_ready()` does: the signals
  `custom_button_pressed(label)`, `play_requested()` and `back_requested()`,
  and `register_translations(paths)`.
- **`UpdateService`**, an autoload. It ships in content packs, so it is always
  the current one: `state` (an `UpdateService.State`) and `state_changed`,
  `check_completed`, `progress_changed`, `check_for_updates()`,
  `apply_pending_update()`, `retry_install()`, `is_busy()`, `cancel()`,
  `restart_app()`, `open_releases_page()`, `status_text()` and
  `history_text()`, for a game that drives updates from its own screens, and
  `display_version()`, the [version stamp](#version-stamp) as the launcher
  shows it (launcher 2.25.0 or later).
- **`BuildInfo`**, an autoload whose code stays at the installed app build's
  version, so it has only the members that build had: `version_name`,
  `binary_version`, `content_version` (the mounted content pack's),
  `platform_key()`, `display_version()` (the stamp with the launcher the app was
  built with, not the one a content update brought) and `config` (whose values
  come from the content pack). Test a newer member by name before using it, as
  above.

A change that would stop a game's existing code compiling against any of
these — removing or renaming one, or changing a method's arguments — moves the
launcher's major version (`VERSION` in `addons/launcher/launcher_version.gd`).

### Language

The launcher's own screens translate through Godot's usual gettext support. It
ships a template of its strings at
[`addons/launcher/launcher.pot`](addons/launcher/launcher.pot), generated by
`ci/make_pot.py`.

1. Copy the `.pot` to a `.po` per language, translate the `msgstr` lines, and
   **set the `Language:` header** to that language's code (`Language: fr`).
   Godot reads the locale from that header, not from the filename: a `.po` that
   leaves it empty translates nothing, and one that drops the line altogether is
   loaded under your project's own locale and then shown to *every* player,
   English included. Set `Plural-Forms:` to the language's rule too — the
   template ships the English one.
2. Put them in **`res://locale/`**, not in `addons/launcher/` and not in `ci/`.
   Those two directories are replaced wholesale on every launcher sync, so a
   `.po` left inside either is deleted without warning.
3. **Register them from `_launcher_opening()` in `res://launcher_hooks.gd`**,
   with `launcher.register_translations(["res://locale/"])` — see
   [Your own code on the launcher's screen](#your-own-code-on-the-launchers-screen).
   It reads the `.po`, `.mo` and imported `.translation` files directly inside
   each folder you pass, not those in subfolders.
   Don't use Project Settings → Localization. Godot reads that list from the
   installed app at startup, before the launcher mounts a content pack, so a
   catalog listed there only changes with a new app build. A corrected string,
   or a whole new language, shipped as a content update would never be read.
   `register_translations()` reads what `res://` holds right now, content pack
   included. A catalog the app already loaded from Project Settings **at the
   same path** is replaced by the pack's copy, so a game that registered its
   catalogs there before gets content updates to them too.

   **Keep each catalog's path and file name the same from release to
   release.** A catalog that is moved, renamed or converted to another format
   leaves its old copy in the installed app. That copy is still registered, from
   Project Settings, or, on an app build made before launcher 2.26.0, because you
   passed its folder, and its old strings can win over the new ones. If you must
   rename a catalog, pass the files by name instead of the folder, and drop the
   old path from Project Settings in your next app build.

Godot picks the language from the device. To let players choose their own,
call `TranslationServer.set_locale()` from `_launcher_opening()` as well, with
the language they saved, so the first screen is already in it. The launcher's
screen also follows a language change while it is showing, such as one made
in a settings panel drawn over it. An update error already on screen keeps its
language until the next update check, which runs each time the launcher opens
while `check_on_launch` is on.

Two limits worth knowing before you translate. The bundled theme uses Godot's
built-in font, which covers Latin, Latin-Extended, Cyrillic, Greek and Hebrew —
Arabic, CJK, Korean, Thai and Indic text renders as blank boxes. For those,
supply a theme through `theme_override` whose `default_font` has the glyphs, or
add a `SystemFont` to that font's `fallbacks`. And `game_title` is drawn on one
line without wrapping: a title around 28 capitals wide reaches the screen edge
at the default size, so check a long translation rather than assuming it fits.

Your own strings — `game_title`, `play_text`, `quit_text`, `tagline` and each
entry of `extra_buttons` — belong in your `.po` alongside the launcher's, keyed
on the English text you wrote. A `tagline` is keyed on the value **as written**,
`{build}` and `{version}` placeholders included: the launcher translates the
template and fills the placeholders afterwards.

> Two cautions worth passing to a translator. A `msgid` with more than one
> placeholder carries a note in the `.pot`: reorder with indexed forms
> (`%1$s`, `%2$d`), because swapping a bare `%s` and `%d` is a runtime error
> rather than a typo. And because a content update can ship new launcher code,
> rewording an English string upstream retires its `msgid` — re-merge the `.pot`
> after a launcher update, the same as for any gettext project.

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
| `docs/TROUBLESHOOTING.md` | Symptoms, and what each one means |
| `docs/UPDATES.md` | How updating actually works, in depth |
| `docs/SCREEN.md` | A launcher screen of the game's own: the parts, the hooks, the CI check |
| `version.json` | Game name, `version_name` and `binary_version` |
| `launcher_config.tres` | The demo's config; your game's after setup |
| `build_version.gd` | The build stamp, at the path the launcher reads it from. CI overwrites it before each export; never edit it |
| `project.godot`, `export_presets.cfg`, `icon.svg` | The demo project; `ci/new_game.sh` swaps in `template/`'s presets |
| `.gitattributes` | Keeps text files on LF line endings, so scripts written on Windows still run in CI |
| `.gitignore` | Keeps build output, Godot's import cache and signing keys out of git |
| `.claude/`, `CLAUDE.md` | Tooling for working on this repository; a game can delete them |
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
| [Troubleshooting](docs/TROUBLESHOOTING.md) | "App not installed", no pull request, updates not detected… |
| [Your own launcher screen](docs/SCREEN.md) | Every part the launcher drives, the hooks for animating it, and checking it in CI |
| [How updates work](docs/UPDATES.md) | The two version numbers, the manifest, signing, per-platform behaviour, trying a change on a device before it ships, publishing from a private repository, running the workflows on your own machine |

## Requirements

Godot **4.7**, no C#, no addons. Android builds need the SDK in CI (the supplied
workflow sets it up) and a signing keystore for real self-update. Running
`ci/new_game.sh` needs bash, git and a `python3` command: on Windows, Git Bash
and a Python that answers to `python3` there, which the python.org installer
may not provide (it installs `python` and `py`).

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
