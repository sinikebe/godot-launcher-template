# Troubleshooting

Symptoms first. Each one is something that has actually happened.

---

## Installing and updating

### Android says "App not installed"

The new APK is signed with a different key than the installed copy, and Android
will not replace an app across a signature change.

Usually it means one of:

- You had no signing secrets, so CI used a throwaway debug key — and the build
  cache holding it expired (7 days without a release run — pull-request builds
  do not touch it), so a new one was generated.
- You added a real keystore after already installing a debug-signed build.
- You replaced your keystore with a different one.

**Fix:** uninstall the old copy, install the new one. Then
[set up a real keystore](GETTING-STARTED.md#android-set-up-signing-before-you-share-it)
so it cannot happen again, and back it up.

It also happens when the APK is *older* than the installed copy, such as an
earlier release installed by hand: Android refuses a lower `versionCode`, which
is the content version. Install the newest one instead.

### The update downloads, but nothing changed

Your change needed a new binary and shipped as a content pack instead.

A `.pck` can carry scenes, scripts, art and audio. It **cannot** carry project
settings, permissions, a new engine version, a native plugin or a new icon —
those live outside `res://` content.

**Fix:** bump `binary_version` in `version.json` and push again. Players get a
new APK/EXE that actually contains the change.

Or what you changed belongs to the installed app even with a pack mounted:
`version_name` (the corner stamp and a tagline's `{version}` keep the app
build's; on that line only `content` moves), or a `LauncherConfig` field newer
than that app build. See [Version stamp](CUSTOMIZATION.md#version-stamp).

### After a content update, a file it deleted is still there, or one it left out is gone

The installed app keeps its own copy of every file, and hides those the mounted update
does not ship only when `hide_deleted_files` is on.

- **Still there:** the field is off, which is the default, or the app was built with a
  launcher older than 2.26.0, so ship a `binary_version` bump. Or hiding was not
  possible or not safe, and a `[BuildInfo]` warning in the game's log says why. On
  Android a hidden file can still be opened by its path.
- **Gone, from a pack of your own that leaves files out on purpose:** turn the field
  off in the launcher config that pack ships.

See [Files a content update deletes](UPDATES.md#files-a-content-update-deletes).

### The app never notices an update

Check, in order:

1. `update_repo` in `launcher_config.tres` is your game's repo, `owner/name`,
   or the releases repository it publishes to with `RELEASE_REPO`. Not the
   launcher template's.
2. A release actually exists, and is marked **Latest** on the Releases page.
3. The installed build is genuinely older. A build reports its versions bottom
   right; compare with the release.
4. Open `https://github.com/<owner>/<repo>/releases/latest/download/manifest.json`
   in a browser. If that 404s, the app cannot see anything either; the bar then
   says `No release has been published yet.` A private repository 404s too.

A branch build polls `…/releases/download/branch-<name>/manifest.json` instead,
and its release is a prerelease, never **Latest**. With `check_on_launch` off,
nothing checks until the player presses **Check for updates**.

### It offers an update forever, even right after updating

You are running from the Godot editor, or a locally exported build. Those report
version `0`, so every release looks newer. That is deliberate — it makes the
update path easy to exercise. Installed CI builds behave correctly. On macOS, and
on Linux when the release has no Linux build for the player's processor, the bar
says instead `Version <x> needs a new build for macos. Open the releases page to
download it.` (`linux` on Linux), for the same reason: the editor's
`binary_version` is 0.

### A player cannot reach "Update now" or "Download"

Their launcher is older than 2.4.1, and the update's notes are too long for its
prompt, which pushes the buttons off the bottom of the screen. Updating the
launcher only helps from the update after the one that delivers it. See
[Players on a launcher before 2.4.1](UPDATES.md#players-on-a-launcher-before-241).

### "Allow … to install unknown apps" keeps coming back

Android requires that permission per installing app, and grants it to the
*installer*, not the file. Grant it to the game itself when the game offers the
update. Granting it to your browser only covers APKs your browser downloads.

### Download fails with a checksum mismatch

The app refuses anything whose SHA-256 does not match the manifest, and discards
it. Press **Check for updates**, then download it again — a truncated download
fixes itself on retry.

If it repeats, the release is genuinely inconsistent: re-run the Release
workflow so the manifest and the artifacts are rebuilt together.

### On Windows the game closes for an update and does not come back

The helper that swaps the new build in once the game has exited did not run, or
could not start the game again: PowerShell may be blocked on that machine. Open the
game: it is on the old build or the new one, never a mix of the two. If it is still
the old one, update again, and if that keeps happening, download the new build from
the releases page.

With a launcher before 2.18.0 this also happened when the `.exe` sat in a folder
the player cannot write to, such as Program Files. **Fix:** keep the game somewhere
the player owns.

### The bar says "This game's folder cannot be written to"

The new app build could not be written beside the running game, so nothing was
replaced: the folder is one the player cannot write to, such as Program Files, or a
disk is full. The button opens the releases page. **Fix:** download the new build
there, or move the game somewhere the player owns and update again.

### The bar says "The update manifest lists files this app cannot install."

The manifest's `files` for this platform name a path the launcher refuses to write
(outside the game's folder, or one Windows reads differently), or list files with no
`package` to bring them. `ci/make_manifest.py` never writes such a manifest, so it
was edited by hand or by another tool. **Fix:** re-run the Release workflow.

### The bar says "The connection timed out." or "Secure connection failed."

The manifest has 30 seconds to arrive and a download 30 minutes, with no resume.
A slow connection can run out of either; press **Check for updates** to try
again. "Secure connection failed." is often a device clock that is far off,
which makes every certificate look invalid.

### The bar says "update_repo still points at the launcher template"

The game's `launcher_config.tres` still has the template's `update_repo`. Set it
to your game's own repository, or to the releases repository it publishes to.

### The bar says "The update check did not finish."

The check stopped partway on a script error, so the launcher gave up on it
after 45 seconds, and the button checks again. The usual cause is that the
installed app is older than the content pack it is running, and the pack's
launcher code calls something that app build does not have; trying again then
ends the same way every time. In a debug build, a manifest this launcher cannot
read does it too. Either way a debug build's log names the line in a
`SCRIPT ERROR`. The updater cannot fetch its own fix from there: reinstall the
app from the releases page, whose newest build carries matching code.

To keep it from reaching players, keep the CI step *Check launcher code still
runs on older binaries* passing; `ci/check_binary_skew.py` lists what it cannot
follow.

### There is no Builds button

The button shows only when all of these hold:

- `build_catalog_url` is set in `launcher_config.tres`.
- The installed app was built with launcher 2.11.0 or later. Mounting a chosen
  build, and the config field itself, are the app's, so a content update cannot
  add them: ship a `binary_version` bump.
- The updater is on and can check: `update_repo` is set and is not the
  template's own.
- `show_update_bar` is on. The button sits on the bar.

A build older than choosing has no button either. Its update offer is the way
back ([The way back](UPDATES.md#the-way-back)).

### The bar says "Pinned to …"

Not an error. A build chosen by picking it in **Builds** stays put: the check
only says what is newer on its branch. To move, open **Builds** and pick
**Follow the latest**, another build, or **Return to default build**.

### The bar says "… is no longer in the build catalog."

The branch of the running chosen build was removed from the catalog. It keeps
running, offline too, but nothing on that branch can be offered. Open **Builds**
and choose **Return to default build**, or another branch. On a branch build
whose catalog no longer lists the default branch either, there is no **Return to
default build**, and the bar says to choose another build instead.

### The Builds dialog says "The build catalog has no build of …, the default branch, to return to."

On a branch build, **Return to default build** switches to the newest build of
the default branch, and the catalog lists none. The default branch is
`build_catalog_default_branch` (`main` when unset): if the game releases from
another branch, set it to that branch's name. Otherwise publish a build of the
default branch to the catalog; a catalog whose every build was left out (see
[A build is missing from the Builds dialog](#a-build-is-missing-from-the-builds-dialog))
has none either. "Returning to …, the default branch, needs the list of builds."
means the dialog could not load the catalog and has no copy from before, offline
for instance: it tries again each time it opens.

### The bar says "… needs app build N, and this is app build M."

The build was made for another `binary_version`, and a content pack runs only on
the app build it was made for. On Windows, Linux and Android the launcher installs
that app build for it ([A build that needs another app build](UPDATES.md#a-build-that-needs-another-app-build)),
unless one of these holds, and then the button reads **Open releases page**, which
leads to that build's release:

- `switch_app_builds` is off in the config, or the installed app was built
  before launcher 2.19.0.
- The game runs on macOS, the web or iOS.
- The build's manifest has no app build this app can install: none for this
  platform, a Linux build for another processor, one without a checksum, or one
  listing files the launcher refuses.
- Installing it failed: the folder the game sits in cannot be written to (see
  [The bar says "This game's folder cannot be written to"](#the-bar-says-this-games-folder-cannot-be-written-to)),
  or the swap could not replace the game's files. The dialog then says why.

"… Choose it again in Builds to switch to it." means the switch did start, but
the app build the build's manifest names is not the one the confirmation said
it would install: the confirmation could not read the manifest, the manifest
changed since, or the build came from the bar's offer of a followed branch.
Nothing was downloaded or changed. Choosing the build again in **Builds** reads
its manifest afresh and says what installing it involves.

### Android says "App not installed" after a switch to another build

The build needs an older app build than the one installed, and Android refuses to
install an app over one with a higher `versionCode`. The template's pipeline gives
every build its `content_version` as its `versionCode`, so an older app build is
always refused unless the game's pipeline gives every build the same one. The
build can then only be installed once the app is uninstalled, which deletes its
saves. A branch's app is a separate app and installs beside the release app, but
the same holds when that branch's app is installed already with a newer build.

### The bar says "… has been removed from the releases."

The catalog lists a build whose release, or its content pack, is gone. Nothing
was changed. Remove the build from the catalog, or publish its release again.

### The Builds dialog says "Build not available"

The dialog read the build's manifest before offering it, and the switch would
fail: the line under the title says why. It is one of the messages in this
section, or one of these: "No content pack published for …" (the release has
no pack for this platform), "The manifest is missing a checksum for this
download.", "The update manifest is malformed.", or "This build is too old to
understand the update feed." (its manifest is a newer schema than this launcher
reads).
Nothing was changed. A connection problem is not this: then the dialog says
"This build could not be checked" and still offers the switch, which tries again.

### The bar says "The build catalog was not found." or "The build catalog is malformed."

The app fetched `build_catalog_url` and got a 404, or a file that is not a
catalog ([the format](UPDATES.md#the-catalog)). "This build is too old to
understand the build catalog." means its `schema` is newer than this launcher
reads. While offline, or while the catalog is broken, the dialog shows the last
copy it loaded and says so.

### "The build catalog lists … as build N, but its release is build M"

Said in the Builds dialog, or in the bar for a branch the game follows. The
catalog entry's `content_version` is not the one in the manifest its
`manifest_url` points at, so the release is another build's than the catalog
says. Nothing was downloaded or changed. Correct the entry, or point it at the
right release (see [The catalog](UPDATES.md#the-catalog)). An entry pointing at
a release that is replaced on every push, such as the rolling `branch-<name>`
prerelease, does this as soon as the branch is pushed again: give each build
its own release.

### A build is missing from the Builds dialog

The catalog lists it, but its `manifest_url` is not a release download of
`update_repo` -- `https://github.com/<update_repo>/releases/download/<tag>/<file>`
-- so the launcher left it out. So does an entry with no `tag`, `manifest_url` or
`content_version`, and a second entry with the same tag on one branch. A catalog served from
`raw.githubusercontent.com` can also be up to five minutes old.

### The Builds dialog shows no newest build, no time, no line, or no title

A branch's row says its newest build, a build when it was released in the
device's time, and a line sets the **Kept on this device** row apart, only on an
app built with launcher 2.20.0 or later, with `builds_show_newest`,
`builds_local_time` and `builds_divider` on (see
[What the dialog lists](UPDATES.md#what-the-dialog-lists)). An older app shows
the branch alone, the catalog's date and no line until a `binary_version` bump
reaches it. A screen of your own draws the line only if its dialog has a
`%DialogDivider`. A time an hour off is a daylight-saving change since the build was
released: the device's offset now is used. On an app that shows times, a
`released_at` shown as its first ten characters is one the launcher could not
read: write it as `2026-12-15T15:35:00Z`, or `2026-12-15`. A title is shown
only when `titles` is beside `branches` at the top of the catalog, and is text
other than the branch's name.

### There is no Install latest button beside the branches

**Install latest** shows only on an app built with launcher 2.21.0 or later, with
`builds_install_latest` on (see
[Installing a branch's latest build](UPDATES.md#installing-a-branchs-latest-build)).
An older app shows the rows alone until a `binary_version` bump reaches it. A
button that reads *Latest running*, *After restart*, *Restart first* or
*Downloading…* cannot be pressed; see
[Installing a branch's latest build](UPDATES.md#installing-a-branchs-latest-build)
for what each means. *Restart first* clears once the game restarts.

On the app's own stream the page says *Nothing to install* when the update check
offers nothing newer, and *Update check failed* with the reason, and **Try
again**, when it could not check. When the list names a newer build there, it is one the
stream's releases do not offer as an update, such as a prerelease of the
default branch.

### The launcher says "Chosen build not started"

The build chosen in **Builds** could not be mounted, so the app's own build runs,
and the record of the choice is gone. The reason follows the message:

- "The chosen build's content pack is missing.", "… is truncated or
  unreadable." or "… does not match its checksum.": something changed the file
  under `user://launcher_builds/`. Choose the build again.
- "The chosen build was made for app build N, and this is app build M.": the
  record names a build for another app build.
- "The chosen build does not ship …, which this app starts from.": the build
  lacks the project's main scene or one of its autoload scripts, which a build
  for the same app build should never do. Check how it was exported.
- "The chosen build's content pack failed to mount.": Godot refused the pack,
  though its checksum matched. Choose the build again; if it fails again, the
  pack itself is broken.
- "The chosen build's record …": `user://build_selection.json` was edited or
  damaged. Choose the build again.

Taking an ordinary update, or installing a newer app build, also ends a choice,
but on purpose, and says nothing.

---

## Builds

### An export fails with "Invalid export preset name"

The workflows export by preset name. They need one preset called exactly
`Android` and one called exactly `Windows Desktop`. The error lists the
presets your `export_presets.cfg` does have, so rename those, or add the
missing one. A renamed preset of your own also needs the settings listed under
*Export presets* in the README's
[existing-game section](../README.md#add-it-to-an-existing-game). Without them
the build still succeeds, but the APK cannot update itself and the `.exe` is
published without its game data.

If it says instead that the project "doesn't have an `export_presets.cfg` file
at its root", the file never reached the repository. Commit it, and check that
`.gitignore` does not exclude it.

### The CI check on Play's scene fails

The **Check that Play's scene runs** step in `ci.yml` boots the scene
`play_scene` names in `launcher_config.tres`, headless, for about a second, and
fails when the scene logs an error. The log above the red line is the scene's own
output, with the error and the script line it came from:

```
SCRIPT ERROR: Invalid assignment of property or key 'text' … on a base object of type 'null instance'.
          at: _ready (res://game/play.gd:4)
```

Fix that, and push. The usual causes are a node path that does not exist (a null
`@onready`), a `preload` of a file that is not there, and a typed variable given
a value that does not fit. A `push_error()` of your own counts as an error too.
If the line reads `Godot exited with status 1` instead, the scene could not be
loaded at all: check the path in `play_scene`. A path that does not end in
`.tscn`, `.scn`, `.escn` or `.res` is refused outright, because Godot would
quietly boot the launcher in its place and the check would pass without ever
running your scene. And a scene that never lets go of the main loop, a `while`
that does not end in `_ready()`, is stopped after two minutes and fails
(`PLAY_SCENE_TIMEOUT`, in seconds, under `env:` on the step, changes the limit).

It runs the scene directly, so you can reproduce it on your machine:

```bash
~/godot/godot --headless --path . res://game/play.tscn --quit-after 120
```

Godot exits 0 even when that prints an error, so read the output rather than the
exit status. The check runs the one scene Play opens, so a level that scene opens
later is not run, and it does not see an error that only happens later than about
a second in. It does nothing while `play_scene` is empty: a game that takes Play
over with `play_requested` has no scene for it to boot.

**It runs headless, with no window, no display and no save data**, so a few
things that are fine on a player's device log an error here. They are real in the
sense that the code does run into them, and a guard fixes each:

- Reading a save file that does not exist yet. `load()`, `Image.load_from_file()`
  and `DirAccess.get_files_at()` of a missing `user://` path log an error, and so
  does `JSON.parse_string()` of the empty string that
  `FileAccess.get_file_as_string()` quietly gives back for one. Check
  `FileAccess.file_exists()` first.
- `DisplayServer.clipboard_get()` and `clipboard_set()`, and a viewport's
  `get_texture().get_image()`, which a headless display cannot serve.
- Dividing integers by `DisplayServer.screen_get_size()`, which is `(0, 0)` here:
  `size.x / size.y` logs a division by zero, where a float division quietly gives
  `inf` or `nan`.
- `Engine.get_singleton()` for a platform plugin that is not there, an Android one
  on this Linux machine. Ask `Engine.has_singleton()` first.
- A GDExtension with no library for Linux, one built only for Android or Windows.
  Godot logs `No GDExtension library found for current OS and architecture
  (linux.x86_64)` as it starts, before your scene, so every scene fails. The
  earlier boot in `ci.yml` prints it too, but only its exit status counts there.
  Ship a Linux build of the library and list it under `linux.x86_64` in the
  extension's `.gdextension` file.
- A `print("ERROR: ...")` or `printerr("ERROR: ...")` of your own, which is read as
  an error whatever it meant. `push_warning()` and a message that starts any
  other way are not.
- An addon that calls `push_error()` where it only means to warn. That one is the
  addon's to fix; until it is, the check cannot tell it from yours.

`DisplayServer.get_name() == "headless"` tells your code which it is in. Lines
Godot prints as the process exits, about objects and RIDs a scene left behind,
are not counted: no player sees them. A message that starts partway along a line,
because something printed text without a newline first, is not seen either, and
neither is code behind `await RenderingServer.frame_post_draw`, which never
completes headless.

If your `ci.yml` has no such step, copy it from the template's. The sync keeps
`ci/check_play_scene.sh` current but cannot write workflows, and names `ci.yml`
when the template's changes
([The sync says my workflows have drifted](#the-sync-says-my-workflows-have-drifted)).

### The CI boot check fails

The **Check for script and scene errors** step in `ci.yml` runs
`ci/check_boot.sh`, which boots the project headless for about a second, every
autoload and the main scene, as a player's launch does, and fails when anything
logs an error. Godot exits 0 after a parse error, a `preload` of a missing file
or a scene that names a missing resource, so the step reads what was printed.
The log above the red line has the error and where it came from:

```
SCRIPT ERROR: Parse Error: Cannot find member "RELEASE_BRANCH" in base "res://build_version.gd".
ERROR: Failed to load script "res://addons/launcher/build_info.gd" with error "Parse error".
```

Fix that, and push. A `push_error()` of your own in an autoload or in
`launcher_hooks.gd` counts as an error too, as it does for Play's scene, and the
same lines are left out: warnings, and what Godot reports leaving behind as it
exits. It runs with no window or display, so see the list above for code that
needs one. A boot that never ends is stopped after two minutes (`BOOT_TIMEOUT`,
in seconds, under `env:` on the step, changes the limit). The launcher's GDScript
tests start it too, in a project of their own, and read the same variable on theirs.

An error that only the CI machine has can be left out with `BOOT_IGNORE`, an
extended regular expression set under `env:` on the step: an error line it
matches is listed and not counted. A game that ships a GDExtension for Windows
alone, for one, gets `ERROR: No GDExtension library found for current OS and
architecture (linux.x86_64)` on every headless boot:

```yaml
      - name: Check for script and scene errors
        env:
          BOOT_IGNORE: 'No GDExtension library found for current OS and architecture'
        run: bash ci/check_boot.sh
```

Keep it as narrow as the line allows: whatever it matches is no longer checked.
It is empty unless you set it. Write it on one line. An expression that matches
an empty line would match every error, so the step refuses it: an empty
alternative (`steam|`), a blank line in a block of several, or `.*`. A newline at
the very end, which a YAML block (`BOOT_IGNORE: |`) adds, is dropped.

The check reads everything the boot prints, as the check on Play's scene does. A
`print()` of your own that begins a line with `ERROR:` counts, and an error that
follows text printed without a newline (`printraw()`) is not seen.

To reproduce it:

```bash
bash ci/check_boot.sh      # Godot at $GODOT, else ~/godot/godot
```

A `ci.yml` copied before this step ran the script boots the project with
`godot --headless --path . --quit-after 120` and passes whatever is logged. Copy
the step from the template's.

### The CI check on the launcher's screen fails

The **Check the launcher's screen** step in `ci.yml` opens the launcher headless
and fails on what does not fit in your `res://launcher_screen.tscn`. Each
problem is a line of its own, starting `FAIL`:

```
FAIL  res://launcher_screen.tscn was made for version 1 of the launcher's screen parts, and this launcher drives version 2. …
```

Usually it follows a launcher sync that changed the parts. Read that version's
entry under [What changed](SCREEN.md#what-changed), adapt your screen, then set
its `launcher_screen_version` to the new number. A part of the wrong class, a
name used twice, a `%Dialog` missing a part, or a hook declared with the wrong
arguments is named in its line; the [parts table](SCREEN.md#parts) says what
each must be. So is a file the screen needs that is not there, and a dialog
whose text or buttons would be out of sight in the window your project opens
in. A screen that could not be used
at all, because it fails to load, its root is not a `Control`, or its root's
script has an error, says so. Players are shown the default screen instead
until it is fixed.

A `SCRIPT ERROR` above the red line is a script failing as the launcher opens,
or as the check opens and closes a dialog: your screen's, or your
`launcher_hooks.gd`'s, which runs first. Fix it as you would any other. To
reproduce on your machine, in a project Godot has imported:

```bash
bash ci/check_launcher_screen.sh
```

A screen that never lets the launcher finish opening is stopped after two
minutes (`LAUNCHER_SCREEN_TIMEOUT`, in seconds, under `env:` on the step, changes
the limit).

### The Release workflow fails at "Check the release repository"

`RELEASE_REPO` names a separate releases repository, and something about it
would make the publish fail at the end. The error says which:

- **No `RELEASE_TOKEN` secret.** The workflow's own token can write only to the
  repository it runs in.
- **A classic personal access token.** It reaches every repository you can.
  Use a fine-grained token limited to the releases repository.
- **Not an `owner/name`.** `RELEASE_REPO` holds something else, such as a URL
  or a stray space.
- **It does not exist, or is not visible.** Usually a typo in `RELEASE_REPO`.
- **It is private.** Players' apps download with no token. Make it public; it
  holds only releases.
- **It has no commits.** GitHub cannot create a release tag in an empty
  repository. Add a README.

See [Publishing from a private repository](UPDATES.md#publishing-from-a-private-repository).

### The Release workflow fails on the Android export

Almost always the Android SDK step. The supplied workflow installs it; if you
edited the workflow, check it still has `android-actions/setup-android` **and**
the step that writes `~/.config/godot/editor_settings-4.7.tres`.

Godot reads the SDK path only from its editor settings — there is no environment
variable fallback — and refuses to export for Android without it.

If the log instead says `ETC2/ASTC texture compression is required for Android
export`, the project is missing this from `project.godot`:

```ini
[rendering]
textures/vram_compression/import_etc2_astc=true
```

A game made from the template has it. A game that added the launcher by hand
gets it from the README's existing-game steps.

If it fails while signing (the log mentions `apksigner`), the keystore did not
open with your secrets: `ANDROID_KEYSTORE_PASSWORD` is not its password, or
`ANDROID_KEY_ALIAS` is not its alias, or is unset, in which case CI asks for
`androiddebugkey`. Or `ANDROID_KEYSTORE_BASE64` is not set while those two are,
so CI opened its own debug keystore with your password and alias.
`keytool -list -keystore release.keystore` shows the alias.

### The Release workflow fails at "Resolve signing key"

The log says `ANDROID_KEYSTORE_BASE64 did not decode to a usable keystore.` The
secret is not valid base64: it was cut short, or holds something else, such as
the file's path or a stray character. (An empty secret does not fail here; CI
signs with its debug key. One encoded twice decodes here and fails later, at the
Android export.) Set it again from the file:

```bash
base64 < release.keystore | tr -d '\n' | gh secret set ANDROID_KEYSTORE_BASE64
```

### A workflow fails at "Install Godot" with "The cached …"

The cached editor or export templates no longer match what was installed. The
check stops on purpose, and since a cache is never saved over a key it matched,
it fails the same way on every run until the cache is cleared.

**Fix:** delete the `godot-4.7-stable-linux-verified-v1` entry under *Actions →
Caches* (or `gh cache delete godot-4.7-stable-linux-verified-v1`), then run it
again. On a self-hosted runner, delete `~/godot` and
`~/.local/share/godot/export_templates/4.7.stable` as well.

### A branch push fails at "Stamp build version"

The log says `RELEASE_BRANCH is not a usable branch name for a rolling release.`
A branch that publishes a prerelease becomes a tag suffix and a URL segment, so
its name takes only letters, digits, `.`, `_` and `-`, starting with a letter or
digit, with no `..`, and not ending in `.` or `.lock`. A name like `feature/x`
cannot. Rename the branch, or take it out of the list in `release.yml`.

### A build warns that it "checks … for updates, but is published to …"

The build's `update_repo` names one repository and the release goes to another,
so whoever installs it never sees the releases after it. Usually the
`RELEASE_REPO` variable is not set, or names another repository than
`update_repo`; or a `release.yml` from before `RELEASE_REPO` existed ignores it,
so copy the current workflows. It is expected once, while moving a shipped game to a releases
repository; see [Publishing from a private
repository](UPDATES.md#publishing-from-a-private-repository).

### The release says the APK is signed with a CI debug key

No `ANDROID_KEYSTORE_BASE64` secret was set, so CI signed with its cached debug
key; the job summary and the release notes both say so. It installs and updates
until that cache is evicted. [Set up a real
keystore](GETTING-STARTED.md#android-set-up-signing-before-you-share-it) before
anyone else installs it.

### The Release workflow fails with "the files beside the executable changed"

The export put different files beside the executable than in the previous release,
such as a new or updated GDExtension library, while `binary_version` stayed the
same. Installed apps get those files only with a new app build, so the release
stops rather than leave them on the old ones. **Fix:** raise `binary_version` in
`version.json`. If your libraries differ on every build (rebuilt in CI, with a
timestamp in them), set the repository variable `APP_BUILD_FILES_CHECK` to `off`
instead, and raise `binary_version` yourself when players need new ones. See
[Native libraries](UPDATES.md#native-libraries-gdextension).

### The Release workflow fails with "is not an x86_64 build"

The `Linux` export preset is set to another architecture, but its build is
published as `<Game>.x86_64`, and launchers on x86_64 machines would install it.
**Fix:** set `binary_format/architecture` to `x86_64` in the `Linux` preset.

### The patch-notes step says "No previous release found"

Expected on your first release: the *Collect patch notes* step found neither a
latest release whose manifest names a commit in this history nor a
`v<name>+<n>` tag, so the notes describe the whole history, capped at 20 lines in
the game.
On a later release the line above it says why: `No previous manifest to carry
forward.` (the latest release's `manifest.json` could not be downloaded) or
`…which is not in this history` (the history was rewritten, as by a
force-push). Without `RELEASE_REPO` the `v<name>+<n>` tags here catch either
case; with it, tags are created in the releases repository, so nothing does.

### My change is missing from the patch notes

Merge commits are dropped, and so are subjects starting, in any case, with
`chore`, `ci:`, `bump `, `wip`, `merge ` or `revert ` — so *Wipe old saves* and
*Merge the two inventory screens* go too. The game also lists at most 20 lines of a
release: past that, the oldest are folded into "…and N more changes.", which
opens to list them on the GitHub release page if [`FULL_RELEASE_NOTES`
allows it](UPDATES.md#patch-notes); by default it does, except with `RELEASE_REPO`.
Write commit subjects on `main` as if a player will read them — one will.

---

## The launcher sync

### The sync ran green but there is no pull request

Two possibilities:

1. **Nothing changed.** The job is a no-op when your launcher already matches
   the template. The log says `Already on <sha>; nothing to do.`
2. **Your repository forbids it.** PR creation needs
   *Settings → Actions → General → Allow GitHub Actions to create and approve
   pull requests*. The run stays green and warns `launcher-sync is pushed, but
   this repository does not allow Actions to open pull requests. Open it by
   hand.`; the run summary links a compare URL so you can open the PR yourself.
   A run that ends red with `launcher-sync is pushed, but opening the pull
   request failed. See the run summary.` failed for another reason, which the
   summary quotes.

### The sync PR has no CI checks on it

Expected until you approve them. GitHub holds the workflow runs of a pull
request opened with the built-in `GITHUB_TOKEN` until someone with write access
selects **Approve workflows to run** in the pull request: review the template's
changes first, as nothing of them has run yet (#100). Where no such button
appears, close the pull request and reopen it to run your CI. A personal access
token would run it unasked, but only by editing `sync-launcher.yml`, and it
would run the template's code before anyone reviews it.

### The sync says my workflows have drifted

Workflow files are the one thing that cannot be synced: a token scoped to
`contents` is not allowed to write `.github/workflows/`. The sync names which
ones, in the run summary and in the PR body when one is opened. It reads the
template's history to say which side changed, so nothing about your workflows
is kept in your repository:

- *Changed upstream, out of date here.* Either your copy is byte for byte an
  older version of the template's file, never edited: it is named on every run
  until you bring it up to date, and the run summary gives the `cp` line for
  it. Or your copy has edits of your own, such as a branch added to
  `release.yml`, and the template's file has changed since the commit you last
  synced: it is named until that sync's pull request is merged, and not again
  until the template next changes it.
- *Differ from the template's, with nothing to show which side changed.* Your
  copy has edits of your own and there is no synced commit to go by: before a
  first sync is merged, or when the record names a commit the template's
  history does not hold. It stops once a sync's pull request is merged.
- *New upstream, not present here.* The template has a workflow you do not have
  at all. This is said on every run, also of one you deleted on purpose.
- *Here under one of `.yml` and `.yaml`, in the template under the other.* You
  have `ci.yaml` where the template has `ci.yml`, say, and the template never
  had it under your name. It may be your own; compare the two.
- *No longer in the template under these names, still here.* The template
  dropped the workflow, or renamed it between `.yml` and `.yaml`, and your copy
  still runs. An unedited copy is named until you delete it; one with edits of
  your own, until that sync's pull request is merged, and the run summary does
  not tell you to delete it. A workflow the template never had is never listed.
- *Could not be read here, so not compared.* Check the file's permissions.

A file that differs only by your own edit, with the template's unchanged since
your last sync, is not reported at all. A copy you put back to an older version
of the template's on purpose, by taking out a step the template added, say, is
byte for byte that older version, and so is reported on every run as never
edited. Any edit of your own in it, a comment saying why, stops that.

A game whose `sync-launcher.yml` predates these lists puts only the first and
the third into its pull request. The rest are in the sync run's summary and its
warnings. That older `sync-launcher.yml` is itself named under the first, on
every run, as long as you have not edited it. One you have edited is named only
until the sync that brings the template's change to it is merged, so bring the
change across before you merge.

**Fix:** look at what changed, then bring it across. Copying the template's
file over yours replaces any edit of your own in it, and a `release.yml` copied
over one with your branch in it stops that branch's releases with no failing
run: copy a file only if you have not edited it, and otherwise make the
template's change in yours. The runner each job uses and the repository releases
go to are repository variables, not edits; see [Running the workflows on your
own machine](UPDATES.md#running-the-workflows-on-your-own-machine).

```bash
rm -rf /tmp/lt && git clone --depth 1 https://github.com/sinikebe/godot-launcher-template /tmp/lt
git diff --no-index .github/workflows/ci.yml /tmp/lt/.github/workflows/ci.yml   # what differs
cp /tmp/lt/.github/workflows/ci.yml .github/workflows/                          # only if yours has no edit of your own
```

If the run also warns that upstream workflow filenames "are not plain names",
copy nothing: the template repository may have been tampered with.

### The sync or a release says launcher files need a new app build

`addons/launcher/build_info.gd` or `launcher_config.gd` has changed since the app
your players have was built, and a content update cannot replace either. Nothing
is broken: the rest of the launcher works with the older ones.

**Fix:** raise `binary_version` by one in `version.json` when you want players to
have them, in the sync's pull request or after it is merged, not before. That
release is then offered to everyone as a whole new app. Until
you do, every release says this again. See [Launcher files that need a new app
build](UPDATES.md#launcher-files-that-need-a-new-app-build).

### My change to the launcher disappeared

`addons/launcher/` and `ci/` are replaced wholesale on every sync, so edits
there are reverted without warning.

**Fix:** make the change in the template repository, or — if it is specific to
your game — see whether `launcher_config.tres` already exposes it, or whether
`_launcher_opening()` in `res://launcher_hooks.gd` can do it. If the
launcher genuinely cannot express what you need, that is worth raising upstream
rather than patching locally.

---

## Still stuck

Include the bottom-right stamp from your launcher in any report:

```
v0.2.0  ·  bin 2  ·  content 13  ·  6721df5d
launcher 2.7.1  ·  b0f419d7
```

It says which app build and content version you are on, and which launcher is
running. When the second line ends with another version, `(app 2.7.1)`, the app
was built with that one and still runs part of it, so include the whole line. A
launcher older than 2.25.0 names only the one the app was built with, even when
a content update brought a newer one.
