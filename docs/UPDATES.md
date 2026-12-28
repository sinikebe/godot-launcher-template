# How updating works

## The two version numbers

Everything follows from splitting "what changed" into two questions.

| | Bumped | Delivered as | Lives in |
|---|---|---|---|
| `binary_version` | By hand, in [`version.json`](../version.json) | A new app build: APK, `.exe`, Linux build | `version.json` |
| `content_version` | Automatically, every release | A `.pck` content pack | Commit count on `main` |

**Bump `binary_version`** when the change cannot possibly ride inside a `.pck`:

- upgrading Godot, or changing the export templates
- adding or removing an Android permission
- adding a native/GDExtension plugin
- changing the app icon, package name, or anything in `export_presets.cfg`
- changing project settings (a pack cannot re-apply `project.godot`)
- syncing a launcher whose `build_info.gd` or `launcher_config.gd` changed, once
  you want players to have the new ones
  ([below](#launcher-files-that-need-a-new-app-build))

**Leave it alone** for everything else — scenes, scripts, shaders, art, audio,
balance. Those ship as a content pack: your game's resources without the engine,
so far smaller than the APK (the demo's is about 80 KB, against about 50 MB), and
it applies with a restart instead of a reinstall. A pack carries all of your
resources each time, not only what changed, so it grows with your art and audio.

`content_version` is the commit count on `main` (`git rev-list --count HEAD`).
It is monotonic, moves on every merge, and needs no bookkeeping.

### Launcher files that need a new app build

`addons/launcher/build_info.gd` mounts the content update, so it is running
before there is one, and always as it was built into the app. The same goes for
`launcher_config.gd`, which it uses. A content update carries newer copies of
both, and the app never runs them. The rest of the launcher does update that
way, and works with the older two; a setting new in `launcher_config.gd` does
nothing in an app from before it.

So after a sync that changes either, a content release leaves players with the
old ones, for as long as `binary_version` stays the same. Raising it by one
offers the next release to every player as a whole new app, which is a much
larger download, so nothing here does it for you. You are told instead:

- **The sync's pull request** says so when the two files are not those of the
  oldest app a player can have without being offered a new one: the oldest
  release whose `binary_version` is not below your current one. The sync's run
  summary says it too.
- **Every release** says it in its run summary and as a warning, until the
  number goes up. The release itself is not affected.

Raise the number in the pull request that brings the files, or after it is merged,
not before: everyone would download an app without them, and need another. A sync
that finds the template has moved replaces its branch, an edit of yours included,
so make that edit last.

Changes to comments alone do not count, and a game that has not released yet is
told nothing. With `RELEASE_REPO`, releases made in this repository before you set
it count too; if no player has one of those, delete their `v<name>+<n>` tags here.
Several changes can wait for one app build: a fix in the launcher
you need players to have is a reason to raise the number now, and an engine
upgrade you have planned is a reason to wait for that.

A `sync-launcher.yml` from before this keeps its pull request as it was, and
puts the message in the sync's run summary. It checks out no history, so the
message is about that sync's own changes only, and comes whether or not you have
released. The sync lists the workflow as changed upstream; copy it across.

## What happens at launch

1. `BuildInfo` (first autoload) captures the binary's own versions from the
   generated [`build_version.gd`](../build_version.gd). This
   happens via `preload`, which resolves before any pack is mounted — so it
   always describes the APK/EXE itself, never a pack that later shadows it.
2. If `user://update_state.json` points at a staged pack whose version is
   *strictly greater* than the binary's own content version, the pack is mounted
   with `ProjectSettings.load_resource_pack()`. Anything at or below is stale —
   it was superseded by a binary update — and gets deleted. Before it is
   mounted the pack's size and its `sha256` (recorded in that file when it was
   downloaded) are checked again; a pack that no longer matches is discarded, not
   mounted. Hashing costs about 2 ms per MB on a desktop, so it is cheap next to
   starting the engine. State written before `sha256` was recorded has nothing to
   compare and mounts as before. The files the app ships and the pack does not stay in
   sight, unless you turn `hide_deleted_files` on: see [Files a content update
   deletes](#files-a-content-update-deletes).
   A build a tester chose in the launcher's
   **Builds** dialog comes before all of this, and mounts instead: see
   [Choosing a build](#choosing-a-build).
3. The main scene loads, already seeing the pack's content. Before the
   launcher builds its screen it runs `_launcher_opening()` from the game's
   `res://launcher_hooks.gd`, when there is one, then shows the game's own
   `res://launcher_screen.tscn` if it has one ([docs/SCREEN.md](SCREEN.md)).
   Both ship in the pack too, so catalogs and a language the hooks register,
   and the screen itself, are the pack's from the first frame.
4. With `check_on_launch` on, the menu fetches the manifest about 0.4 s after
   it opens and decides what, if anything, to offer. It skips the check when an
   update is already downloaded or waiting on the installer. A check that stops
   partway, on a script error, is given up on 45 seconds after it started: the
   bar says so and the button works again
   ([why](TROUBLESHOOTING.md#the-bar-says-the-update-check-did-not-finish)). A
   server that accepts the connection and then goes silent ends sooner, at the
   request's own 30-second timeout. While the bar checks or downloads, its
   button reads **Cancel**, which stops the transfer at once.

Packs are stored per-version (`user://content/content-<n>.pck`) rather than
under one name. A mounted pack stays locked for the life of the process on
Windows, so a new download must never try to overwrite the one in use.

Downloads are staged in `user://staging/` first, and a launch clears out what is
provably dead there rather than emptying it. A second copy of the app may be
downloading into it, an APK may be open in the system installer, and the Windows
helper waits up to a minute for the app to exit before it swaps the new build in.
So two rules apply: `update-<n>.apk`, `update-<n>.exe`, `update-<n>.zip` and
`update-<n>.x86_64` with *n* at or below this binary's own `binary_version` are
removed (that update is installed), and any other file of that kind (`*.part`,
`apply_update.ps1`, an update for a newer binary) is removed once more than 24 hours
have passed since it was last written. A good APK left by backing out of the
installer therefore stays long enough to be reused. Files the launcher did not
write are left alone. The `.zip` and `.x86_64` names are swept by `UpdateService`,
which ships in content packs, rather than by `BuildInfo`, so apps built before
launcher 2.18.0 sweep them too.

## The manifest

Published as a release asset and fetched from a single fixed URL:

```
https://github.com/<owner>/<game>/releases/latest/download/manifest.json
```

A [branch build](#trying-a-change-on-a-device-before-it-ships) polls
`…/releases/download/branch-<name>/manifest.json` instead.

`<owner>/<game>` is `update_repo` in `launcher_config.tres`: the game's own
repository, or the public releases repository a private game publishes to (see
[Publishing from a private repository](#publishing-from-a-private-repository)).

`/releases/latest/download/<name>` always redirects to the newest release, so a
shipped build never has to know a tag, call the GitHub API, or worry about rate
limits. That is also why every asset name is version-free — `<game>.apk`, not
`<game>-0.1.0.apk`.

The artifact URLs *inside* the manifest are different: they are pinned to that
release's own tag, not to `latest`. GitHub's CDN caches the two paths
independently, so for a while after a release goes out,
`latest/download/manifest.json` can still serve the previous manifest while
`latest/download/<game>.apk` already serves the new binary — observed in
practice, not theoretical. Pinning makes each manifest internally consistent: a
client handed a stale manifest installs that slightly older release and catches
up on its next check, instead of pairing one release's checksum with another
release's bytes and refusing the update.

For the same reason the app appends a unique `?ts=` to its manifest request —
GitHub ignores `Cache-Control` on that path, and a cache-buster is what actually
gets a fresh answer.

```jsonc
{
  "schema": 1,
  "version_name": "0.1.0",
  "binary_version": 1,
  "content_version": 12,
  "commit": "a1b2c3d4",
  "release_tag": "v0.1.0+12",
  "released_at": "2026-09-13T12:00:00Z",
  "artifacts": {
    "binary":  { "android": { "file": "…", "url": "…", "size": 0, "sha256": "…" },
                 "windows": { "file": "…", "url": "…", "size": 0, "sha256": "…",
                              "files": [ { "path": "…", "size": 0, "sha256": "…" } ],
                              "package": { "file": "…", "url": "…", "size": 0, "sha256": "…" } },
                 "linux":   { … } },
    "content": { "android": { … }, "windows": { … }, "linux": { … }, "macos": { … } }
  },
  "changelog": [
    { "content_version": 12, "binary_version": 1, "version_name": "0.1.0",
      "released_at": "…", "changes": ["Add the spore bloom", "Fix menu focus"] },
    { "content_version": 11, … }
  ]
}
```

The client compares `binary_version` first. A new binary wins over a pending
content pack, because the binary carries its own content anyway.

A desktop app build (`windows`, and `linux` when the game has a `Linux` preset) also
lists `files`: what its export put beside the executable, such as a GDExtension's
libraries, each with its path, size and SHA-256. It is `[]` for an executable alone.
When the list is not empty, `package` is the zip of the executable and those files,
which is what the app downloads instead of `url`. Apps built before launcher 2.18.0
read only `url`; see [Native libraries](#native-libraries-gdextension).

Every download is hashed and compared against `sha256` before it is installed.
A mismatch is deleted, not installed. An artifact with no checksum is refused
outright — an unauthenticated binary is worse than no update.

## Patch notes

Every release carries its own notes, and the menu shows them *before* the
download starts — so nobody is asked to spend 50 MB on an unexplained update.

They are generated, not hand-written. [`ci/collect_changes.sh`](../ci/collect_changes.sh)
takes the commit subjects since the commit the latest release was built from,
which that release's `manifest.json` records, and drops the housekeeping ones
(merge commits, and subjects starting, in any case, with `chore`, `ci:`, `bump `,
`wip`, `merge ` or `revert `). Without a manifest to read, it starts at the
newest `v<name>+<n>` tag, and with neither, at the first commit.

Running the release again on the commit the latest release was built from — a
re-run — repeats that release's notes rather than finding nothing. If the
recorded commit is no longer in the history, after a force-push, the notes fall
back to the tags, never to one on the commit being built. With `RELEASE_REPO` the
tags are created in the releases repository, so the only tags here are from before
a move to it, if any.

The game shows at most 20 lines of a release's notes. Past that, the 19 newest are
kept and the last line says how many were left out, as in `…and 6 more changes.`
That list is what the manifest carries, which every launch downloads, and what the
build has baked in. The GitHub release page shows the same 20 lines, and there the
last one opens to list the changes it counts.

The repository variable `FULL_RELEASE_NOTES` (*Settings → Secrets and variables →
Actions → Variables*) decides that last part. `off` leaves the release page with the
20 lines alone. A game that publishes to a [separate public
repository](#publishing-from-a-private-repository) has to ask for it with `on`: its
code may be private, and the page would publish more of its commit subjects. The
variable needs this version of `release.yml`; without it the page goes by where the
game publishes.

GitHub refuses a release page over 125,000 characters, so past 100 KB the list stops,
ending in a count of its own. That takes a first release on top of a long history, or
well over a thousand commits since the last one. With `RELEASE_REPO`, two pages show
the 20 lines alone even with `on`: that of a release with no earlier one in its
history to start from, since its list could be every commit there has been, as for a
first release or after you rewrite the history, and that of a release run again when
the one before it has no tag here.

**Write commit subjects on `main` as if a player will read them, because one
will.** Squash-merging a PR with a tidy subject is the easiest way to get this
right.

The manifest carries a rolling `changelog` of the last 20 releases rather than
just the newest entry, and the update prompt lists every entry above the running
build's `content_version`, newest first, about twelve lines of release headings,
changes and the blank lines between releases. Past that it ends "…and N more
changes.", and **What's new** has the rest. Someone who has not launched the
game in six releases sees what they missed in one prompt, not one line about the
latest. Each release carries the previous manifest's changelog forward, so the
history accumulates without anyone maintaining a file.

If a release has no notes at all, the dialog is skipped entirely and the update
applies directly — an empty dialog is worse than no dialog.

However long the notes, the dialog's buttons stay on screen: once the notes are
taller than the screen leaves room for, they scroll inside the dialog.

### Players on a launcher before 2.4.1

Before 2.4.1, the update prompt grew with its notes. On a screen 720 pixels
tall, which is what any landscape phone gets with the template's project
settings, notes that wrap to more than about 20 lines start to push the
prompt's buttons past the bottom edge, and by about 25 they are off it
entirely. Nothing else on screen answers a tap while the prompt is open, and a
phone has no Enter key.

The prompt is drawn by the launcher a player already has, so 2.4.1 only helps
from the update after the one that delivers it. While a new app build is on
offer, no content update installs either, so that build's prompt comes from
the old launcher too.

Until your players are on 2.4.1, keep each release's notes short. Nine commit
subjects of 60-odd characters are the most the old prompt holds whole: each
wraps to two lines, and a tenth starts to clip its buttons. A player several
releases behind sees every release they missed in one prompt: about twelve
lines of release headings, changes and the blank lines between releases, then
"…and N more changes.", and any of those lines can wrap. Releasing often and
squash-merging both help.

A player who is already stuck can close the app (Back does it on Android) and
open it again: the prompt only appears when they tap the update button, so
they can still play. Installing the latest build by hand gets them the update.

### Reading them at any time

**What's new** in the update bar opens the full history, whether or not an
update is pending, with the running build marked. It is hidden when neither
source below has anything to show — a button that only opens "nothing recorded
yet" is worse than no button, and a release of nothing but chore commits ships
an entry with an empty `changes` list. It works with no network, from two
sources:

- the changelog of each successful check, cached at `user://changelog.json`. It
  continues what is cached already: a release that could not read the previous
  manifest publishes a changelog of its own notes only, and players keep the
  older ones they had, up to 20 releases with notes. So to take a note back,
  publish other text for that release: an empty list, or a changelog that no longer
  reaches back to it, reads as notes that got lost. A branch build lists none of its
  earlier builds, whose notes its own already hold;
- the running build's *own* notes, baked into `build_version.gd` at
  build time, so a fresh install can describe itself before it has ever reached
  the network.

The history scrolls sooner than the update prompt does, at 300 pixels, so even
a long one opens as a compact dialog.

## Per-platform behaviour

### Android — in-place self-update

The APK is downloaded to private storage, verified, then handed to the system
installer via `OS.shell_open()`. Godot's Android implementation routes a file
path through its bundled `FileProvider` (authority `<package>.fileprovider`),
resolves the MIME type to `application/vnd.android.package-archive`, and attaches
a read-URI grant so the installer can open a file in our private `files` dir.

This needs `REQUEST_INSTALL_PACKAGES`, which is declared in the export preset.
The app pre-checks `canRequestPackageInstalls()` and sends the user to the
relevant settings screen if it is off; if that check cannot run, the install
intent is attempted anyway, since the system installer prompts on its own.

> **Note.** With the prebuilt (non-Gradle) Android export, Godot rewrites *every*
> `<provider>` authority to `<package>.fileprovider`, which collides with
> androidx-startup's provider. `FileProvider` is declared first and wins the
> authority registration; the duplicate is skipped with a warning, disabling
> androidx `ProfileInstaller` — a startup optimisation, not a correctness issue.
> If a future change needs androidx-startup, switch the preset to
> `gradle_build/use_gradle_build=true` and bump `binary_version`.

### Windows and Linux — the new build beside the old one, then a swap

The pack is embedded in the executable at export time, so an app build is the
executable plus whatever the export put beside it: nothing, or a GDExtension's
libraries. The app downloads the executable alone, or the `package` zip when the
manifest lists `files`, and checks it against its SHA-256.

It then writes every file beside the running executable as `<name>.launcher-new`,
checking each against the size and SHA-256 the manifest lists, and reading it back
once written, so neither a damaged download nor a disk that fills up replaces
anything. If the folder cannot be written to, such as Program Files, nothing is
replaced: the bar says so, and the button reads **Open releases page**, as the
player has to download the new build by hand. On Linux the executable, and any
other file that is a program (an ELF file or a `#!` script, such as a crash
handler a GDExtension ships), is marked executable.

Only then are the files swapped in, each by two renames, with the executable last:
the file in place becomes `<name>.launcher-old`, and `<name>.launcher-new` takes its
name. If a rename fails, every file already swapped is put back, so an executable
never starts beside another build's libraries. The `.launcher-old` files are removed
once all are in place.

- **Linux** renames the files from the running game, which the system allows, then
  starts the new executable and quits. It installs only a build whose executable's
  extension names its own architecture: the pipeline publishes `<Game>.x86_64`, so a
  player on a build you exported for arm64 is sent to the releases page instead.
- **Windows** does not let a running `.exe`, or a library it has loaded, be
  replaced or deleted, so the app writes a small PowerShell helper, `user://staging/apply_update.ps1`, and quits. The helper waits up to a
  minute for the game to exit, does the same renames, and starts the game again, on
  the new build or, when the swap failed, on the old one.

### Content updates, everywhere

Downloaded, verified, moved into `user://content/`, recorded in
`user://update_state.json`, then the app offers to restart. On Android the
restart goes through `ProcessPhoenix`, the restart helper already inside Godot's
Android library; on desktop it relaunches `OS.get_executable_path()`. If neither
works the user is simply asked to reopen the app.

"Everywhere" means the manifest carries a content pack under every platform key
this pipeline builds for — `android`, `windows`, `linux` and `macos` — because the
launcher looks the pack up by that exact key and has no fallback. Two packs cover
the four: mobile and desktop need different texture compression, but the Windows,
Linux and macOS presets all produce a byte-identical pack, so one desktop pack is
published under all three desktop keys. That holds while the presets share their
`custom_features`, the `Linux` preset its `texture_format/*` flags too, and the
`macOS` preset's `binary_format/architecture` is `universal` or `x86_64`: on a
macOS preset the `texture_format/*` flags change nothing, and `arm64` adds an
ETC2/ASTC copy of every VRAM-compressed texture.

That is the set this pipeline builds, not the set the launcher can ask for.
`platform_key()` ends in `_: return OS.get_name().to_lower()`, so a target nobody
here exports — `ios`, `visionos`, or `web` — produces a key with no entry in the
manifest, and the update check settles on `UNAVAILABLE` with
`No content pack published for <key>.`

A Web export needs no pack, since it updates by being re-served — but the launcher
does not know that, and shows that message whenever a newer release exists. After a
`binary_version` bump it says instead `Version <x> needs a new app build, but none
is published for web yet.`
There is one config for every platform, so turn `show_update_bar` and
`check_on_launch` off for a web build from `_launcher_opening()`, which runs
before the launcher reads them, until the launcher learns to skip the check
there:

```gdscript
if OS.has_feature("web"):
    BuildInfo.config.check_on_launch = false
    BuildInfo.config.show_update_bar = false
```

### Files a content update deletes

A pack carries all of your game's files, and Godot mounts it over the app's own,
which it cannot unmount. So the installed app's copy of a file you deleted stays in
sight until its next app build: a deleted `launcher_hooks.gd` goes on running, and a
removed level or translation is still listed in its folder. To retire a script without
more, ship one that does nothing.

**To make deleted files disappear, set `hide_deleted_files = true`** in your launcher
config. `BuildInfo` then compares the pack's file table with what `res://` holds, at
each launch, and mounts a second, small pack that removes the app's own copy of every
file the update does not ship. That pack is `user://content/mask.pck`, written afresh
at each launch, and only when there is something to hide. All of it takes about 50 ms
for 8,000 files on a desktop.

- **You can turn it on in the update that deletes the file.** `BuildInfo` reads the
  config with the pack mounted: the pack's own, or the app's when the pack has none.
- **It needs an app built with launcher 2.26.0 or later.** Hiding is the installed
  app's job, and an older one ignores the field. After syncing the launcher, ship a
  `binary_version` bump.
- **Try the update on an installed app before you publish it**, not only as a fresh
  install. This is the one part of an update that a later update cannot repair: an
  update that still uses a file it deleted runs on the app's copy with the field off,
  and fails with it on.
- **Not with packs that leave files out on purpose.** The pipeline here never makes
  one, but a pipeline of your own may, for large assets the app already has. Those
  files would be hidden too.

The limits are those of [a chosen build](#following-and-pinning): on Android a
hidden file can still be opened by its path, so ask
`BuildInfo.active_build_has(path)`, and a folder whose every file was hidden is
still listed, empty. What Godot loads before `BuildInfo` runs, such as a
translation listed in Project Settings, is the app's own whatever the update holds.
A build chosen in **Builds** hides the app's other files whatever the field says.

When in doubt, nothing is hidden. The app's files stay in sight, with a warning in the
log, when:

- the pack's file table cannot be read, because it is encrypted;
- the pack has no `project.binary`, or lacks the script of a `class_name`, so it holds
  only the files that changed, as one from Godot's `--export-patch` does;
- the pack lacks something the engine still loads by the installed app's own project
  settings: the main scene, an autoload's script or the
  `network/tls/certificate_bundle_override` file. You then moved it, which the app
  learns with its next app build, or removed it without a `binary_version` bump;
- the second pack cannot be written, on a full disk for one;
- the app did not start the last time. The first launch under each update is a trial,
  recorded in `user://launcher_hidden_files.json`. It passes once every autoload is in
  the tree under its own name, and the main scene and the launcher's have all their
  parts, scripts that compile included. When it does not pass, or the app is closed
  before that, the files stay in sight until the next update. So most apps that a
  hidden file keeps from starting are back at the second launch. What breaks later,
  in a scene of the game's own for one, is not noticed.

### What a binary update cannot do on macOS

`_apply_binary()` installs the APK on Android and swaps the app build in on Windows
and Linux. There is no equivalent for macOS, and CI publishes no macOS binary. Nor
does it publish a Linux one for a game without a `Linux` export preset.

A release that raises `binary_version` therefore ends on `UNAVAILABLE` on macOS, and
on Linux when the manifest has no `linux` binary or has one built for another
processor (a player on arm64, for an x86_64 build), but the app does not pretend CI is
behind. `UpdateService.manual_download_needed` is set, the status bar reads "Version
X needs a new build for macos. Open the releases page to download it.", and the
button reads **"Open releases page"** and opens it
(`UpdateService.open_releases_page()`). If the config cannot name a release page,
the button falls back to re-checking.

The releases page only helps if there is something on it: a game that ships on macOS,
or on Linux without a `Linux` preset, has to attach its own build to the release by
hand.

Which platforms get this treatment is `UpdateService.MANUAL_BINARY_PLATFORMS`, `linux`
and `macos`: it decides only what a missing `binary` entry means. On Android and
Windows a missing entry still means CI has not built it yet, and keeps the "none is
published for <platform> yet" wording.

`apply_pending_update()` still returns immediately while `pending_artifact` is empty, and the
`shell_open` fallback at the end of `_apply_binary()` stays reachable only when a manifest
carries an entry for the platform: that guard protects the "no artifact, no
install" invariant, so the release-page path does not go through it.

Most releases do not need a new binary: `binary_version` is bumped by hand and
only for a change a content pack cannot deliver, such as an engine upgrade, a new
permission, or a new plugin.

### Native libraries (GDExtension)

Godot cannot load a GDExtension's library from a pack: the export writes it beside
the executable (`libfoo.windows.x86_64.dll`, or a `[dependencies]` target in its own
subfolder), and the game fails to start without it. So the release publishes, for
each desktop build that has anything beside its executable, a zip of the executable
and those files, `<Game>-windows.zip` or `<Game>-linux.zip`
(`ci/package_app_build.py`). The bare executable is still published under its usual
name. The manifest lists the files and the zip (see [The manifest](#the-manifest)),
and the release notes link the zip, which a player downloading by hand should unpack
into a folder of its own.

Installed apps get a library only with a new app build. A release that changes or
adds a file beside the executable while `binary_version` stays the same would leave
every installed app with the old files, so `ci/make_manifest.py` stops it: *the
files beside the executable changed … Raise binary_version in version.json.* It
compares with the previous release's list, and says nothing when that release had
none, or had no app build for that platform. A file removed does not stop it:
installed apps keep theirs, unused. A `<Game>.pck` beside the executable, from a
build exported with `binary_format/embed_pck` off, is left out of the comparison:
it changes with the content on every release.

The check is skipped on a [branch build](#trying-a-change-on-a-device-before-it-ships),
whose previous manifest is the default branch's latest release rather than its own.
A game whose libraries are rebuilt in CI and differ on every release turns it off
with a repository variable, `APP_BUILD_FILES_CHECK` set to `off` (*Settings →
Secrets and variables → Actions → Variables*), and then raises `binary_version`
itself whenever installed apps need the new libraries.

What the export puts beside the executable goes into the zip as it is, with two
exceptions. A symbolic link, such as a library's soname link, goes in as a copy of
the file it points to, which must be inside the export. And the `Linux` preset must
export for x86_64 (`binary_format/architecture`): its build is published as
`<Game>.x86_64`, which is the architecture the launcher checks, so a build for
another one stops the release. `ci.yml` compares the content pack of a preset named
`Linux` or `macOS` with the desktop one byte for byte (`ci/check_desktop_packs.sh`),
since the desktop pack is the one published for all three; with PCK encryption on it
cannot, and only notes it.

To adopt this in a game that already ships:

1. Let the launcher sync bring in `addons/launcher/` and `ci/`, and copy the
   template's `release.yml` and `ci.yml` into `.github/workflows/`, as the sync's
   pull request says to.
2. Optionally add a `Linux` export preset, with the same filters as `Windows Desktop`
   and `binary_format/embed_pck=true`, to have CI build and publish Linux too. A
   preset already named `Linux`, Godot's default name, turns this on by itself;
   rename it to keep Linux off.
3. Release without raising `binary_version`. Players get the new launcher in that
   release's content pack.
4. Once it has reached them, raise `binary_version` in a later release. The new
   launcher installs that app build with its libraries. An older one installs the
   Windows executable alone, as it always did, and sends a Linux player to the
   releases page.

A game that publishes with the synced `ci/` but its old workflows lists `"files": []`
for the executable alone, and its pull requests warn that the files beside the
executable would not ship. When it then switches to the new workflows, the first
release that lists libraries is stopped until `binary_version` is raised, which is
the release that installs them.

## Signing

**Android will not install an update over an app signed with a different key.**
Stable signing is therefore what makes self-update work at all, not a detail.

The release workflow uses, in order of preference:

1. **A release keystore from repository secrets.** The intended setup.
2. **A CI-generated debug key**, kept alive in the Actions cache under a fixed
   key so the signature stays stable between runs. This exists so the pipeline
   produces an installable APK before anyone configures signing. Actions caches
   are evicted after 7 days without a hit; if that happens a new key is generated
   and already-installed copies can no longer be updated in place. Its password
   is the public string `android`, and a cache on the default branch can be restored by
   workflows that run for pull requests from forks. On a public repository, where
   anyone can open such a pull request, treat that key as readable by anyone.
   (`ci.yml` does not restore this cache; the exposure is a pull request that adds a
   step doing so, which is separate from the release keystore below.) That is
   acceptable for a throwaway fallback, but not for an app you cannot afford to
   have an attacker update in place: set a release keystore before you publish one.

### Setting up a release keystore

Create one (any machine with a JDK):

```bash
keytool -genkeypair -v \
  -keystore release.keystore \
  -alias release \
  -keyalg RSA -keysize 4096 -validity 10950 \
  -dname "CN=YourGame, O=<owner>, C=FR"
```

Then add three repository secrets:

```bash
base64 < release.keystore | tr -d '\n' | gh secret set ANDROID_KEYSTORE_BASE64
gh secret set ANDROID_KEYSTORE_PASSWORD  # the store password you chose
gh secret set ANDROID_KEY_ALIAS          # release
```

**Back the keystore file up somewhere you control, outside this repository.**
Lose it and you can never ship an in-place update to anyone who installed a
build signed with it — they would have to uninstall and reinstall.

Switching from the debug fallback to a real keystore changes the signature, so
anyone already running a debug-signed build has to reinstall once. Do it before
sharing builds, not after.

### How the secret is kept out of reach

- The workflow only runs on `push` to `main` or `dev` and manual dispatch. Pull requests
  go through `ci.yml`, which has no secrets and publishes nothing — so a fork PR
  can never reach the key. It does rehearse the end of the release: `ci/release_dry_run.sh`
  runs the assemble and manifest steps of `release.yml` itself, checks the manifest against the
  files, and runs `publish_release.sh` against a stand-in for `gh`, so a broken release path
  fails the pull request rather than the first merge. Whether GitHub accepts the upload is
  the one thing it cannot show.
  The rehearsal finds the release steps by name ("Assemble release directory", "Build update
  manifest") and expects the release directory to be `build/release`; it runs them with `bash -euo
  pipefail` and the `steps.version.outputs.*` values as environment variables, and ignores a step's own `env:`,
  `working-directory:`, `shell:` and `if:`; a `run: >` block, or any `${{ }}` other than
  `steps.version.outputs.*`, in those two steps is refused with an error. A game that renames those
  steps, moves the directory or needs more should remove the "Rehearse the release assembly and
  publish script" step from its own `ci.yml` (workflows are the
  game's, `ci/` is overwritten by the sync). The unit tests that read the workflows only apply
  to the template itself and are skipped in a game.
- `contents: write` is granted to the release job only; the workflow default is
  `contents: read`.
- `RELEASE_TOKEN` reaches only the three steps that talk to the releases
  repository — the setup check, the patch-note collection and the publish — as
  `GH_TOKEN`, and the checkout leaves no credentials in `.git/config`.
- The keystore is written under `$RUNNER_TEMP`, outside the workspace, so no
  release or artifact glob can sweep it up. It is deleted in an `always()` step.
- The base64 blob is piped through stdin, never passed as an argument (arguments
  are visible in the process table).
- Passwords are injected straight from the `secrets` context into the export
  step's `env`, where Actions masks them. They never reach a file, a step output,
  or `$GITHUB_ENV` (which is *not* masked).
- Godot redacts the keystore path and password from its own `apksigner` log line.

## Releasing a change

Merge to `main`. The workflow exports, hashes, writes the manifest, and publishes
the release tagged `v<version_name>+<content_version>`, here or in the
[releases repository](#publishing-from-a-private-repository) `RELEASE_REPO` names.
Its title is `<game name> <version_name> (build <content_version>)`, or
`(<branch>, build <content_version>)` for a branch's prerelease. `content_version` goes
up with every commit, while `version_name`, the game's own version, stays the same until
you change it in `version.json`.

The launcher template is the exception. It releases the launcher, not its demo game, so its
`version.json` has `"release_version": "launcher"`, and the tags and titles of its releases
have the launcher's version: `v2.26.0+147`. The app, and a branch's prerelease, still have
the demo's own `version_name`.

`version_name` has to start with an ASCII letter or digit and use only ASCII letters, digits, `.`, `_` and `-`,
with no `..`. It ends up in the tag, in `export_presets.cfg`, in a GDScript constant and in a shell
step, so `ci/prepare_build.sh` refuses anything else before it writes a file, rather than corrupting one or
failing at the publish step. The list is stricter than git requires: some refused names (an accent, `@`, `#`)
would make a valid tag. A `+` is refused because it separates the name from the content version in
the tag, and the patch-note collection splits tags on it.

Bump `binary_version` in `version.json` in the same commit if the change needs a
new binary. If you forget, players on the old binary will download a content pack
that cannot actually deliver the change — bump it and merge again to correct.

A `binary_version` bump is the one change worth putting on a device first, since
installing over the top is the part no local test covers. See
[Trying a change on a device before it ships](#trying-a-change-on-a-device-before-it-ships).

## Publishing from a private repository

The app downloads its updates with no token, so the releases it reads have to be
public. A token in the app is not an answer: anyone can pull it out of the APK, a
token that can read a private repository's releases can read all of its code,
and when it expires every installed copy stops updating for good.

So a game whose code is private publishes its releases to a second, **public
repository that holds only releases**. The code stays private, players need
nothing, and the token that publishes lives only in the game's Actions secrets.

First, bring the game's `.github/workflows/` up to date with the template's (see
[the sync's drift note](TROUBLESHOOTING.md#the-sync-says-my-workflows-have-drifted)):
a `release.yml` from before this existed ignores `RELEASE_REPO` and goes on
publishing here. A build that checks one repository for updates but is published
to another says so in a warning.

1. **Create the releases repository**, public, for example `you/your-game-releases`.
   Tick *Add a README*: GitHub cannot create a release tag in a repository with no
   commits.
2. **Create a token** that can publish there: a fine-grained personal access
   token, with *Repository access* set to that one repository and *Contents* set to
   *Read and write*. A classic token is refused: it reaches every repository you
   can, your private source included. Treat this one like the signing key, since
   it can ship code to every player: give it an expiry, and replace it when
   someone with access to the secrets leaves. When it expires, releases stop
   publishing until you replace it; installed copies are not affected.
3. **In the game's repository**, under *Settings → Secrets and variables →
   Actions*: add the token as the secret `RELEASE_TOKEN`, and the releases
   repository's `owner/name` as the variable `RELEASE_REPO`.
4. **Point the app at it:** set `update_repo` in `launcher_config.tres` to the
   releases repository.

The release workflow then publishes there: the release, its tag, its assets and
every link in its notes. Its first step checks the setup before anything is built,
and fails in seconds with the fix when the token is missing or classic, or the
releases repository does not exist, is private or is empty. It cannot tell
whether the token may write there, since any token can read a public repository:
a token given the wrong repository fails at the publish step. Pull-request
checks read `RELEASE_REPO` too, and need no token for a public repository.

What becomes public is what a release carries: the version numbers; the patch
notes, which are the commit subjects of the branch the release ran on, at most
20 lines a release unless you set [`FULL_RELEASE_NOTES`](#patch-notes) to `on`; the
subject of the commit each release was built from, shown in the release notes
even when it is a `chore` or `wip` one the patch notes leave out; that branch's
name for a branch build; and the short commit hash each build came from. The
exported game is published too, and a Godot pack decompiles back to its
scripts, so nothing secret belongs in the project.

### Moving a game that has already shipped

Installed copies poll the `update_repo` they were built with, so they have to be
told about the new repository while the old one is still public. A content update
is enough: the launcher reads its config after mounting the content pack.

1. Set up the releases repository and `RELEASE_TOKEN` as above, but do not set
   `RELEASE_REPO` yet.
2. Set `update_repo` to the releases repository and merge. That release is still
   published here, where every installed copy looks, and once a copy has it, it
   polls the releases repository. Its build warns that it checks one repository
   and is published to another: for this one release, that is the point.
3. Straight away, set `RELEASE_REPO`, then run the release again on the same
   commit (*Actions → Release → Run workflow*), so the releases repository holds
   that release too, with the changelog players already have. Until it has run, a
   copy that took step 2's release finds no release to check. It reads that
   changelog from this repository's latest release, so run it while this
   repository is still public.
4. Make the code repository private only once players have had time to update.
   A copy that never fetched step 2's release keeps polling here, and stops
   updating the moment this repository goes private.

## Running the workflows on your own machine

Actions minutes are charged on a private repository, so a game may run its jobs
on a [self-hosted runner](https://docs.github.com/en/actions/hosting-your-own-runners)
instead. Two repository variables pick the runner, with no edit to the workflows,
which you would otherwise have to carry across whenever the template changes them:

| Variable | Jobs | Unset |
|---|---|---|
| `CI_RUNNER` | the pull-request checks (`ci.yml`, `launcher-version.yml`) | `ubuntu-latest` |
| `RELEASE_RUNNER` | the release (`release.yml`) | `ubuntu-latest` |

Each takes one runner label, and both are ignored on a public repository.
**Never register a self-hosted runner on a public repository.** A pull request
runs the workflow file from the pull request, so anyone who can open one can
name your runner's label in it and run code there. The workflows send a fork's
pull request to `ubuntu-latest`, but that only keeps an unmodified workflow off
your runner; it is not a security boundary. On a private repository, keep
*Run workflows from fork pull requests* turned off.

The launcher sync, and the checks of the pull request it opens, always run on
`ubuntu-latest`, as does `ci.yml` run by hand on the sync's branch: the sync
handles code just pulled from the template, and its checks run that code, once
its workflow runs are approved but before you merge it.

The machine needs Linux on x86_64, bash 4, git, Python 3, curl, unzip and `gh`. The
workflows install Java, the Android SDK and Godot themselves, and keep Godot in
the runner's home between jobs. The boot check, the check on Play's scene and the
GDScript tests run with a scratch home, so `user://` starts empty on every run,
as it does on GitHub's machines. `shellcheck` is installed with `sudo apt-get` only when it is missing.

A pull request's code runs on `CI_RUNNER` before anyone reviews it, and
anything it leaves on the machine runs in the next job there: in the Godot
install, the JDK or Android SDK, the workspace's `.git`, or a process still
running. So:

- **Keep the release off the CI machine.** The safest `RELEASE_RUNNER` is none.
  If you set one, give it a different machine, or at least a different OS user
  with its own home and its own runner registration, and give each runner a
  label of its own rather than just `self-hosted`. A release job holds the
  signing keystore, its password and `RELEASE_TOKEN`, and its *Check the release
  repository* step warns when it runs on a self-hosted runner.
- **Run the runner as a dedicated user**, never your own account. The workflows
  replace `~/godot` and Godot's export templates, and overwrite Godot's editor
  settings, in that user's home.
- **Do not give that user sudo.** Install `shellcheck` yourself.
- **Prefer ephemeral runners**, which start clean for every job
  (`./config.sh --ephemeral`, or a VM or container reset after each one).

Uploading to GitHub's release storage can also be far slower from your machine
than from GitHub's. Measured once from one self-hosted runner, a 245 MB release
took 22 minutes to upload, against 8 seconds from GitHub's machines.

## Trying a change on a device before it ships

Merging to `main` publishes to everyone, and a pull request's CI artifact is no
substitute: it is signed with a key made fresh for each run and carries the real
app's package id, so Android will neither install it over the real app nor
beside it, and installed in its place it could never take an app update
(content packs would still apply).

A **branch build** fixes that. It follows one branch's rolling prerelease instead
of `/releases/latest/`, so a change reaches a real device — over the real update
path, binary updates included — before any player sees it.

### Setting one up

1. **Add the branch to the release workflow.** `.github/workflows/release.yml`
   already lists `dev`; rename it or add your own:

   ```yaml
   on:
     push:
       branches: [main, dev]
   ```

   A push to any branch that is not the repository's **default** branch publishes
   a **prerelease** tagged `branch-<name>`, refreshed in place on every push.
   GitHub defines the latest release as the newest one that is neither a
   prerelease nor a draft, so `/releases/latest/` never returns it.

   The workflow compares against the repository's real default branch, not the
   literal `main`, so renaming your release branch needs no second edit here.

   Workflows are not synced from the template, so this step is yours to copy —
   everything below comes from `ci/` and `addons/launcher/`, which are.

2. **That is the whole setup.** There is no launcher setting to turn on. A build
   follows a branch because it was *exported* for that branch: CI passes
   `RELEASE_BRANCH` to `ci/prepare_build.sh`, which stamps it into the binary, and
   that one value decides the Android package id, the `user://` directory, the
   menu stamp, and which release the app polls.

   Building one by hand is the same thing:

   ```bash
   RELEASE_BRANCH=dev bash ci/prepare_build.sh
   ```

   It rewrites `build_version.gd`, `export_presets.cfg` and `project.godot` in
   your checkout. Export, then put them back with `git checkout --
   build_version.gd export_presets.cfg project.godot` before you commit
   anything; committed, `export_presets.cfg` and `project.godot` would give
   every release the branch build's package id, name and `user://` directory.

   Deliberately *not* a field on `LauncherConfig`. A setting there would travel
   with the merge that ships the change — the last step below — and point every
   player's app at the prerelease. It would also be overridable by a content
   pack, since the config is loaded after a pack is mounted, while the build
   stamp is fixed before any pack exists.

The branch name is used verbatim as the tag suffix and as one URL path segment,
so it must be letters, digits, dot, underscore and hyphen, starting with a letter
or digit, with no `..` and not ending in `.` or `.lock`. `prepare_build.sh` refuses
anything else rather than building something
that cannot poll itself, and the launcher applies the same rule.

### What makes it a separate app

A branch build has to sit *next to* the released app, not replace it. Three things
give it its own identity, all applied by `prepare_build.sh` and only when
`RELEASE_BRANCH` is set, from the branch's name unless the config names its app
([Branches that are one app](#branches-that-are-one-app),
[A whole catalog that is one app](#a-whole-catalog-that-is-one-app)):

| | |
|---|---|
| Android package id | gains a `.<branch>` segment, so Android treats it as a different app — without this the branch APK replaces the player's app, and the next release APK, signed with the same key, replaces it straight back |
| App name | gains a `(<branch>)` label, so two icons on one home screen are tellable apart |
| `user://` | a custom user dir, so neither app reads the other's saves, settings, or `update_state.json` — which names the content pack to mount, and would otherwise have the released app boot the branch's content |

On Android the package id already separates private storage; the custom user dir
is what separates everything else. As a second line of defence, the launcher
records which stream staged a content pack and refuses to mount one staged by a
differently-stamped binary — so two builds that somehow *did* share a `user://`
still would not boot each other's content.

The menu stamp leads with `branch dev · …` so a build on a device says which one
it is.

### Branches that are one app

Some games ship several test branches as one installed app: one Android package
id, signed with one key, and one save directory, while the release app stays
apart. The config's `app_identities` says which (#148):

```
app_identities = {"qa": "test", "beta": "test"}
```

Each branch named maps to the name of the app its builds are. Branches mapped
to one name are one app: `prepare_build.sh` gives their builds that name's
package segment (`.test`), app label (`(test)`) and user dir, instead of each
branch's own. A branch not named is an app of its own, named after itself, so a
branch joins another's app by being mapped to that branch's name. The release
app, built from the default branch, shares with no branch. Every name follows
the rule for branch names, and `prepare_build.sh` refuses a mapping it cannot
read before writing anything.

The launcher reads the same field to tell whether a build it switches to is
this app or another
([A build that needs another app build](#a-build-that-needs-another-app-build)):
from a `qa` build, a `beta` build that needs another app build is this same
app, which it replaces with its saves. The safety net above still holds:
`beta`'s build discards a content pack `qa`'s staged, as it is another stream's.
Names that `prepare_build.sh` makes one package segment or one directory name,
`Test` and `test`, or `test.app` and `test-app`, are one app to the launcher
too. An app built before launcher 2.22.0 cannot read the field, and treats every
branch as an app of its own.

- **Keep the config a `.tres`.** `prepare_build.sh` reads the field from a text
  config only, and so does the launcher: with a binary `.res` one, every branch
  is an app of its own, and the launcher warns once when the field is set.
- **Keep the field the same on every branch.** It is in the config, which each
  branch builds from its own copy: a build of `beta` is the `test` app only if
  `beta`'s copy says so, whatever `qa`'s says.
- **Changing a branch's app makes its next build a new app.** Each build has
  the name it was built with stamped into it, as its package id and save
  directory are, and the launcher reads it from there rather than from a config
  a content update can change. So mapping a branch that already has builds on
  devices, or mapping it elsewhere, needs a `binary_version` bump: the next
  build is the new app, which Android installs beside the old one, and its
  saves start apart from the old one's.
- **Android orders one app's builds by `versionCode`,** which the template's
  pipeline makes each build's `content_version`, its branch's commit count. The
  branches of one app count apart, so a build of one may have a lower
  `versionCode` than the installed build of another: Android then refuses to
  install it over, and it can only be installed once the app is uninstalled,
  which deletes its saves. The **Builds** dialog warns when the build's
  content version is below the installed app's.

### A whole catalog that is one app

A test edition can have a catalog of its own, whose every build installs over
one Android package and keeps one save directory, while the production edition
is distributed apart. `catalog_is_one_app = true` in its config says so (#159):

- **Every build in the catalog is this app:** the default branch's, every other
  branch's, and those of branches made after an app was built, so a new branch
  needs no app rebuilt to be one with it. A build that needs another app build
  replaces this app and keeps its saves, and the **Builds** dialog says so.
  **Return to default build** still goes to `build_catalog_default_branch`,
  which may be a test branch, its builds branch builds.
- **`prepare_build.sh` gives every branch build that one app's identity.** In a
  repository that also ships the production app from its default branch, name
  the test edition in `app_identities`, as `{"preview": "test", "beta": "test"}`:
  every branch build, a branch not listed too, is then the `test` app, its
  package segment, label and user dir. Every name it gives must be the same one.
  In a repository whose every build is the test edition, leave `app_identities`
  empty: every branch build then has the release build's own package id, name
  and save directory. Each still polls its own branch's tag, and BuildInfo's
  check still discards a content pack another branch's build staged. Release
  builds keep the release identity either way, so leave them out of the
  edition's catalog.
- **Every build in the catalog is that one app, to every app.** An app built
  as it is the same app as all of them. One built otherwise, as the production
  app in such a repository, or a branch's own app from before, sees them all as
  that other app, beside it: the name stamped into each app decides. Turning
  the field on or off changes every branch's app, so it needs a
  `binary_version` bump, as changing a branch's app does.
- It is read from a `.tres` config only, like `app_identities`, and needs an app
  built with launcher 2.23.0 or later for the launcher to read it. Off, the
  default, every app is as `app_identities` makes it.

### Using it

Merge the change into the branch. The workflow publishes, and the branch build
picks it up on its next launch — including a `binary_version` bump, which
exercises the real install-over-the-top update that only a device can prove
works. Once it plays right, merge to `main` and it ships.

Versions stay monotonic as long as the branch only moves forward: `content_version`
is `git rev-list --count HEAD`, so merging into the branch always raises it.
Resetting or force-pushing the branch can lower it, and a build will then refuse
to "update" backwards.

## Choosing a build

A game can let testers switch the installed app to another build: the newest on
a feature branch, or an older release to see when something broke. The launcher
shows a **Builds** button for it once the game publishes a **build catalog** and
sets `build_catalog_url` to it.

### What turning it on means

**It lets the release app run unreleased builds.** A branch build keeps
unreleased work off players' devices by being a separate app (see
[above](#trying-a-change-on-a-device-before-it-ships)). With a catalog set, the
app players have can choose any build the catalog lists, so that guarantee
becomes your choice. Turn it on for an app only testers have, or list only
builds you are happy for anyone to run. The version stamp leads with
`chosen <branch> · <tag>` while a chosen build runs, so a screenshot says which
build it came from.

**It needs a new app build.** Mounting a chosen build is the installed app's
job, so the button appears only on an app built with launcher 2.11.0 or later.
After syncing the launcher, ship a `binary_version` bump; installations from
before it keep working as they are, with no button.

**What can be switched to:** any listed build, newer or older, on any branch.
One for the same `binary_version` as the installed app is switched to by its
content pack. One for another app build brings that app build with it, on
Windows, Linux and Android: see
[A build that needs another app build](#a-build-that-needs-another-app-build).

### The catalog

The catalog is a JSON file your game publishes, wherever it likes; the
template's pipeline does not write one. A raw file on a branch of your
repository works:

```json
{
  "schema": 1,
  "titles": {
    "feature/new-enemies": "New enemies"
  },
  "branches": {
    "main": [
      {
        "tag": "v0.1.0+112",
        "manifest_url": "https://github.com/owner/game/releases/download/v0.1.0%2B112/manifest.json",
        "content_version": 112,
        "version_name": "0.1.0",
        "released_at": "2026-12-01T10:00:00Z"
      }
    ],
    "feature/new-enemies": [
      {
        "tag": "feature-new-enemies-3",
        "manifest_url": "https://github.com/owner/game/releases/download/feature-new-enemies-3/manifest.json",
        "content_version": 118
      }
    ]
  }
}
```

- **Each branch lists its builds newest first.** The key is shown as it is, and
  is never part of a path, so a name with a slash is fine.
- **Each build needs `tag`, `manifest_url` and `content_version`.**
  `version_name` and `released_at` are shown when given; other keys are ignored.
  The `content_version` must be the one in the build's own manifest: a build
  whose manifest gives another `content_version` is refused before anything is
  downloaded, since it would run under this tag as that other build. A catalog
  entry pointing at a release that is replaced, such as the rolling
  `branch-<name>` prerelease, is refused once that release moves on.
- **A build is its tag.** Give every build its own release: a branch whose newest
  entry keeps the same tag is never offered as newer, so the template's rolling
  `branch-<name>` prerelease, replaced on every push, cannot be followed this way.
  Keep a build's release published for as long as the catalog lists it.
- **The trust root does not move.** `manifest_url` must be a release download of
  `update_repo`: `https://github.com/<update_repo>/releases/download/`, then the
  tag and the file, escaped as the pipeline escapes them (`+` as `%2B`). An entry
  pointing anywhere else is left out. The manifest and the content pack are then
  fetched and checked against their `sha256` exactly as an update is.
- **The default branch** is `build_catalog_default_branch` (`main` by default),
  on every app, a branch build's too. It is listed first and marked *default*,
  and **Return to default build** follows it. A release app's own builds are
  filed under it.
- **Only what the catalog lists is shown.** A branch build's own branch is
  listed only while the catalog has it.
- **A branch can have a title.** `titles` is optional: it gives a branch a
  readable name. The dialog lists the branch by its title, with its name on
  the line under it, and heads the branch's page with it. Whatever acts on the
  branch still names it by its name: **Follow the latest on …**, the
  confirmations, the bar and the version stamp. A title on several lines is
  put on one, invisible characters that reorder or hide text are dropped, and
  only its first 200 characters are read. One that is empty, not text, or the
  branch's name itself is ignored, as is one for a branch the catalog does not
  list. A launcher older
  than 2.20.0 reads only `schema` and `branches`, so it reads a catalog with
  titles as before: it is still schema 1.

The launcher fetches the catalog each time the dialog opens, adding a query to
get past caches, and keeps the last copy in `user://launcher_catalog.json` for
when it is offline. A file served from `raw.githubusercontent.com` can still be
up to five minutes old: that cache ignores the query.

### What the dialog lists

Each branch is a row: its title or name, marked *default* or *running*, and on
a second line its name, when it has a title, then its newest build and when it
was released: *v0.3.1 · 15 Dec, 14:02*. A branch's page lists its builds the
same way: *v0.3.1 (build 108)  ·  15 Dec, 15:35  —  latest*. The **Kept on
this device** row comes last, set apart from the branches by a line where the
screen's dialog has a `%DialogDivider`, as the launcher's own does
([your own screen](SCREEN.md#parts) may not).

- **When** is `released_at` in the device's time zone, as a 24-hour time, with
  the year only when it is more than half a year away, so in January last
  December's builds still read *15 Dec*. A `released_at` with no time is that
  day, in any zone, *15 Dec*; one with a time and no zone is UTC. One the
  launcher cannot read is shown as before, its first ten characters. The zone
  is the device's offset now, so across a daylight-saving change a build's
  time can read an hour off. The pattern, `{day} {month}, {time}`, and the
  months' short names (context `month`) are strings in `launcher.pot`, so a
  language can reorder and rename them.
- **Three switches in the config** turn this off, each on by default.
  `builds_show_newest = false` leaves each branch's row as before launcher
  2.20.0: the branch alone, with its name under a title.
  `builds_local_time = false` says the catalog's date, *2026-12-15*, as before.
  `builds_divider = false` draws no line.
- **They need a new app build.** The config is compiled into the app, so an app
  built before launcher 2.20.0 has none of these fields: it shows the branch
  alone, the catalog's date and no line, even once a content update brings it
  this launcher's code. Titles need no new app build. After syncing the
  launcher, ship a `binary_version` bump.

### Installing a branch's latest build

A tester mostly wants a branch's newest build. **Install latest**, beside each
branch, installs it without opening the branch (#143):

- **It asks first**, on the page **Follow the latest** opens, *Install the
  latest on …?*: what is downloaded, read from the build's manifest, a warning
  for a build older than the one running, and the app build it needs. **Back**
  returns to the list, on the button.
- **It follows the branch**, as **Follow the latest** does, rather than pinning
  the build: later update checks offer each newer build there. On a branch
  already followed, it installs the newer build there now, rather than waiting
  for the next check. It switches as choosing any build does, with the same
  checks, a build kept on the device used rather than downloaded again, and the
  restart prompt.
- **On the app's own stream, with nothing chosen,** it is the usual update. The
  page runs an update check first, waits for one under way, or takes the offer
  the bar has already, and says what it found: a content update and its size,
  or an app build, its size, and that it replaces this app or goes to Android's
  installer. Its notes are in **What's new**. **Install** downloads that update,
  at the version the page named, and no other. A check that offers nothing says
  so, and when the list names a newer build than the check offers, a
  prerelease say, that it is not offered to this app as an update yet. A check
  that fails says why, with **Try again**. Where the app build must come from
  the release page, the page offers it. A download under way is not stopped to
  check until the player says so.
- **On the app's own stream, with a build chosen,** it ends the choice, as
  **Return to default build** does on a release app: the game restarts on its
  own stream, whose update checks then offer what is newer. With a switch chosen
  for the next launch but nothing chosen running, it drops that switch, and when
  the stream's check then offers an update, opens that update's page. With an
  update of the stream downloaded already, it asks to restart instead: the
  restart runs that update, and nothing is checked for, or downloaded, again
  before it.
- **Nothing to install** is said on the button, which cannot be pressed:
  - *Latest running*: the branch's newest build runs now, or for the app's own
    stream, the catalog lists nothing newer than what it runs.
  - *After restart*: the restart due runs it, as an update downloaded for the
    app's own stream can.
  - *Restart first*: nothing can be installed before the restart due, which
    does not run it: a choice ending on the own stream, or an update of it
    downloaded already that is older than the newest, after which the stream's
    checks offer the newest; or an app build installed already. An update
    downloaded is never checked for again before the restart, which would offer
    it once more.
  - *Downloading…*: it is downloading now.

`builds_install_latest = false` in the config shows no button: a branch is its
row alone, as before launcher 2.21.0. **It needs a new app build:** an app built
before launcher 2.21.0 has no such field, and shows no button.

### Following and pinning

In the dialog a branch opens on its builds. **Follow the latest** switches to
its newest build, and from then on each update check offers the build at the top
of that branch, as an update with its own notes. Picking a build **pins** the
game to it: checks still run, but only say what is newer (*Pinned to … · latest
is …*) and offer nothing. An update on its own never moves a chosen build
backwards or sideways; only a tester's choice does.

Before anything changes, the dialog reads the build's manifest and says how
much will be downloaded. A build the manifest rules out (removed from the
releases, no content pack for this platform, made for another app build this app
cannot install) is not offered. For a build older than the one running, or than the one the app was
installed with, it says the build may not read saves a newer build made, and a
return to a default build older than the one running says the same. Its button
stays off for half a second once the page opens, so a double-click on a row
cannot confirm a page nobody read. Saves are never touched. The switch downloads and verifies
the build's content pack into
`user://launcher_builds/<first 16 hex digits of sha256(tag)>/`, unless it is
[kept on the device](#keeping-builds-on-the-device) already, records the
choice in `user://build_selection.json` once the pack is in place, and asks to
restart. Choosing the build that is already running only changes whether it
follows or is pinned.

A chosen build runs its own files, nearly. Godot cannot unmount what the app
ships, so in an exported game the files the app ships and the chosen build does
not are hidden, with three limits:

- **On Android** a hidden file can still be opened by its path.
- **A folder** whose every file was hidden is still listed, empty.
- **An encrypted pack** is mounted without hiding anything, since its file table
  cannot be read.

So code of your own that looks for an optional file by its path should ask
`BuildInfo.active_build_has(path)`, which answers from the chosen build's own
file table, as the launcher does for `launcher_hooks.gd` and
`launcher_screen.tscn`. With nothing chosen it answers from the [content
update's](#files-a-content-update-deletes), or, when there is none or it hides
nothing, whether `res://` has the file.

A chosen build must ship the main scene, every autoload script and the game's own TLS
certificates (`network/tls/certificate_bundle_override`), if it has any, and its pack
must still match the size and checksum it was downloaded with. When it cannot be
started, the app's own build runs instead and the launcher says why, once.

### A build that needs another app build

A build made for another `binary_version` runs only on its own app build. On
Windows, Linux and Android the launcher installs that app build for it (#137):

- **One confirmation.** The dialog says which app build the build needs and how
  much it downloads. Confirmed, the switch downloads that app build from the
  build's own release, checks it against the build's manifest (size and
  SHA-256), and installs it as an app update does: on Windows and Linux it
  replaces the installed app, with the files beside it, and the game restarts on
  it; on Android it goes to the system installer. That app build carries the
  build's own content, so it runs that build. A download that does not match is
  never installed. It installs only the app build the dialog named: when the
  dialog could not read the build's manifest, or the build's manifest names
  another app build by the time the switch starts, the switch stops before
  downloading anything and says to choose the build again. An offer of a
  followed branch's content that turns out to need another app build stops the
  same way.
- **It is not pinned.** The app is then an ordinary install of that app build,
  and its update checks offer the newest build of its own stream: for a build of
  a branch, that branch's. To pin it, pin it in **Builds** again, which
  downloads its content pack.
- **A branch's build comes with the branch's app.** A
  [branch build](#trying-a-change-on-a-device-before-it-ships) is an app of its
  own. On Windows and Linux it keeps its own saves and settings; the release
  app's stay on the device, and are there again when **Return to default build**
  brings the release app back. On Android it is installed beside the release
  app, which stays as it is: the player opens it to play that build. The dialog
  says so before anything is downloaded, naming the app as its icon does. A
  branch the config's `app_identities` makes this same app
  ([Branches that are one app](#branches-that-are-one-app)) is not another app:
  its app build replaces this one, as an app build of this app's own stream does,
  and keeps this app's saves and settings, which the dialog says instead.
- **An older app build on Android** installs over the app only when its
  `versionCode` is not lower than the installed one's. The template's pipeline
  gives every build its `content_version` as its `versionCode`
  (`ci/prepare_build.sh`), so with it Android refuses an older app build, and
  the build can only be installed once the app is uninstalled, which deletes its
  saves. A game whose pipeline gives every build the same `versionCode` is not
  refused. The dialog warns when the build needs an older app build than this
  app's. It cannot see what a branch's app has installed, and Android refuses
  just the same to install an older app build over a branch's app installed
  already with a newer one.
- **What the app leaves.** The app build switched to runs its own build, and a
  staged pack or a chosen build of this app build must never mount on it. So
  before it goes in, the launcher deals with the app's staged content update
  (`user://update_state.json`) and its chosen build (`user://build_selection.json`):
  - The **staged update stays where it is** when the app build switched to ships
    content at or above it, as a newer build's does: that app build discards it
    at launch as stale, and this app, should it start again instead, still runs
    it (#149). So does the **chosen build**, then, when that app build is newer
    than this one: it drops a choice made on an older app build without a word,
    and this app, started again, runs it still. Whatever is not left in place is
    dropped.
  - **On Windows** the helper that swaps the app build in drops them only once
    the swap has worked. When it fails, the game starts again on the build it
    had, as it was. One the helper cannot delete undoes the swap: the old build
    is safe with it, the new one is not. It deletes the chosen build's first, so
    that a failure partway leaves the staged update.
  - **On Linux** they are put back when the swap fails; on Windows and Android,
    when the helper or the installer cannot be started.
  - **On Android**, when the player declines the installer or Android refuses
    the app build, the app's next launch puts back what it set aside, for an app
    build of this same app: its own stream's, or a branch's the config makes
    this app ([Branches that are one app](#branches-that-are-one-app)). The next
    update check (at launch, with
    `check_on_launch`) asks for a restart to run it, and downloads nothing. A
    staged update that was dropped is copied beside its file first
    (`update_state.json.launcher-left-<N>`, N being the app build left), and its
    pack goes to `user://launcher_left/`, out of the content directory a launch
    without a staged update empties: copied there while it is the pack the game
    runs, as Godot reads a mounted pack from its path, else moved. It comes back
    however long after, unless the app has staged or chosen anything since: set
    aside for this app build, it can only be this app build's, and the launch
    checks it again. Putting it back is done by launcher 2.21.5 or later: when
    the code that next launch runs, the app build's own content then, is older,
    the next check offers that update again, and the pack set aside stays until
    a launch of launcher 2.21.5 or later drops it, as the app build switched to
    does once installed, if it was built with one. An older launcher that put a
    staged update's record back without its pack leaves it named: a later launch
    of 2.21.5 or later puts the pack back under it.
  - **A chosen build** that is dropped is copied beside its file
    (`build_selection.json.launcher-left-<N>`) and comes back with the staged
    update its record was made against: the one set aside with it, or the one
    left in place. Its pack is kept on the device within the player's
    `kept_builds` limit, ahead of the build running now. A choice set aside a day
    ago or more, one whose pack is gone, or one whose staged update is not there
    to come back with it, is dropped instead, and the staged update comes back
    without it. So is one the player replaced or ended later in that session: a
    build of this app build chosen, **Return to default build**, or a content
    update downloaded. Once that app build is installed, its first launch (on
    Android, once the player opens it) drops the choice too, if it was built
    with launcher 2.10.0 or later. An older one, which never cleans up chosen
    builds, leaves it, and coming back to this app within the day then brings it
    back.
  - A switch to **another app**, which keeps its own saves, sets nothing aside,
    and an Android app installed beside this one leaves both files as they are.
- **Following a branch** that moves to another app build: the next check offers
  it as an app update, *New build on <branch> available*, with **Update app**.
  When it is another app, the bar asks first, saying so, even with no notes to
  show.

Each build in the catalog needs its own release with its app builds published,
as the template's pipeline does: the switch reads them from
`artifacts.binary.<platform>` in the build's manifest. A build whose manifest has
none this app can install (none for this platform or processor, no checksum, or
files the launcher refuses), and every build on macOS, the web and iOS, gets its
release page instead, as before launcher 2.19.0.

`switch_app_builds = false` in the config turns this off: the dialog then says
which app build the build needs and offers its release page. **It needs a new app
build.** An app built before launcher 2.19.0 has no such field to read, so it
offers the release page, as before, even once a content update brings it this
launcher's code. After syncing the launcher, ship a `binary_version` bump.

### Keeping builds on the device

A build the game switches away from stays on the device, so switching back to
it needs no download: the switch finds its pack, checks it against the build's
manifest (size and SHA-256), and uses it. A pack that does not match is
downloaded again. The switch still reads the build's manifest first, so it needs
a connection all the same. The dialog marks a kept build *kept*, and the
confirmation of any build whose pack is on the device, kept or chosen and left
this session, says it is checked rather than downloaded.

- **How many:** `kept_builds` in the config, 1 by default, from 0 to 10, counted
  across all branches. Players change it in the dialog's **Kept on this device**
  row, and their choice wins over the game's; the rows there wait half a second
  once the page opens, as a confirmation's button does. Past the limit, the build
  used longest ago goes first. 0 keeps none, as before launcher 2.17.0.
- **When space is freed:** at the next launch, never while the game runs, so a
  limit lowered in the dialog can be raised again until then and nothing goes. A
  lower `kept_builds` in a content update frees space from the launch after the
  one that brings it. The list is `user://launcher_kept_builds.json`, most
  recently used first. A launch removes every build directory that is neither
  mounted nor listed, and listed ones made for another `binary_version`, which no
  switch can go back to: an app update frees them.
- **Never removed while in use:** the build running, and a build chosen and
  waiting for a restart, which the next launch mounts. The one the next launch
  mounts is not among those kept: it counts neither toward the limit nor in the
  number and size the dialog shows. Saves are not kept in
  these directories, and are never touched.
- **Nothing else depends on it:** the branch a build follows, or whether it is
  pinned, is the choice's, not the list's. A kept build of a branch the catalog
  no longer lists is not offered: the dialog lists only what the catalog lists.
- **It needs a new app build.** Removing builds at launch is the installed app's
  job, so an app built before launcher 2.17.0 still removes every chosen build
  but the running one, and shows no **Kept on this device** row. After syncing
  the launcher, ship a `binary_version` bump.

### The way back

- **Return to default build**, in the dialog, follows the default branch. On a
  release app that ends the choice, and needs neither the catalog nor a
  download: following the default branch is the same thing. An update of the
  app's own stream downloaded already is what the restart then runs, and is not
  checked for again before it. On a branch build it
  switches to the default branch's newest build, following it, as **Follow the
  latest** there does. When the catalog has no build of that branch, the dialog
  says so instead and the build running stays. Either way, it is not offered
  where the default branch is followed already.
- **An ordinary update ends it too.** A choice is dropped once the app stages an
  update from its own stream, or is updated to a newer app build. That is the way
  back from a build older than this feature, which has no **Builds** button: its
  own update offer, once the app's stream has a build newer than it.
- **A branch removed from the catalog** keeps running, offline too; its bar says
  so, and the dialog offers the way back, unless a branch build's catalog has no
  build of the default branch either: then the way on is another build.
- **A branch build's own branch**, while the catalog lists it, is the way back
  to that app's own stream: following it ends the choice, as **Return to default
  build** does on a release app, so a new app build published on that branch is
  offered in the app again.

## Testing the update path

The fastest loop, without touching a phone:

1. Run the project from the editor. It reports version `0`/`0`, so any published
   release looks newer — as a new *app* build, since `binary_version` is
   compared first. On Windows, and on Linux when the release has a Linux build,
   the menu offers **Update app**, downloads and verifies the executable or its
   zip, and stops at "Running from the editor — the new build was saved to …".
   On macOS, and on Linux without a Linux build, it reads "Version X needs a new
   build for macos. Open the releases page to download it." (`linux` on Linux),
   which exercises only the check. None of these exercises a content update.
2. To test content updates, run a build whose `binary_version` matches the
   published release's and whose `content_version` is lower: install the
   release before the latest, or export one after `bash ci/prepare_build.sh` on
   an older commit.
3. `user://` is `%APPDATA%\Godot\app_userdata\<project name>` on Windows, the
   `config/name` in `project.godot` (your game's name after `ci/new_game.sh`).
   A branch build uses `%APPDATA%\<game>-<branch>`, such as `deep-cavern-dev`.
   Delete `update_state.json` and `content/` there to reset a machine to stock
   content, with `launcher_left/` and any `*.launcher-left-*` beside them, which
   an app build switch that never went in left (#149), and `changelog.json` to
   forget cached patch notes.
