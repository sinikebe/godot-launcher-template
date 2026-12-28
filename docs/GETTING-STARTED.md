# Getting started

From nothing to a game people can install, that updates itself, in about
fifteen minutes. No prior GitHub Actions knowledge needed.

**What you need:** [Godot 4.7](https://godotengine.org/download), a GitHub
account, git, bash and a `python3` command — on Windows, Git Bash and a Python
that answers to `python3` there (the python.org installer may provide only
`python` and `py`) — and [`gh`](https://cli.github.com) for the signing step.

**Want to see it first?** Install the
[demo build](https://github.com/sinikebe/godot-launcher-template/releases/latest)
— it is this template, shipped by the same workflows your game will use.

---

## 1. Make your repository

Open [the template](https://github.com/sinikebe/godot-launcher-template) and
click **Use this template → Create a new repository**. Name it after your game.

Make it **public** unless you have a reason not to — the updater downloads from
your releases, and private releases need a token the app will not have. A
private game publishes to a separate public repository instead; see
[Publishing from a private repository](UPDATES.md#publishing-from-a-private-repository).

Then clone it:

```bash
git clone https://github.com/you/your-game
cd your-game
```

## 2. Name your game

One command sets the name, the package id and the repository the app checks
for updates:

```bash
bash ci/new_game.sh "Deep Cavern" com.yourname.deepcavern
```

- **"Deep Cavern"** — shown on the launcher. Release files derive from it
  (`deep-cavern.apk`, `DeepCavern.exe`), so pick it before your first release.
- **com.yourname.deepcavern** — your Android package id. It must be unique
  across every app on a phone. Two apps sharing one collide, and then neither
  can update the other. Use your own name or domain; never leave the example.
- A private game passes its public releases repository as a third argument —
  `bash ci/new_game.sh "Deep Cavern" com.yourname.deepcavern you/deep-cavern-releases`
  — and sets up `RELEASE_REPO` and `RELEASE_TOKEN`
  ([how](UPDATES.md#publishing-from-a-private-repository)) before pushing.
  Otherwise its first release is published to the private repository, where no
  player can read it.
- Put `--delete-licence` before the name if you want the template's root
  `LICENSE` deleted; it only works until setup has finished.
- If it stops with an error instead, fix what the error names and run the same
  command again. It deletes `template/` only once everything else has worked,
  and until then a run starts over from the starter files.

> **You should see** `Done. Changed:` and a short list of files ending with
> `template/` removed (and `LICENSE` deleted, if you passed `--delete-licence`),
> then a **Next:** list whose step 0 is about the root `LICENSE` — see [Where
> things live](#where-things-live).

It does not touch the rest of the demo. In `launcher_config.tres`, set
`play_scene` to your first scene, change `tagline` (it still says *template
demo*), and clear `extra_buttons` unless you will wire up its Settings button.
Replace `icon.svg` too: it is your app's icon, and changing it later needs a new
app build.

Commit it:

```bash
git add -A
git commit -m "Set up Deep Cavern"
git push
```

## 3. Let the robot open pull requests

In your repository: **Settings → Actions → General → Workflow permissions** →
tick **Allow GitHub Actions to create and approve pull requests** → Save.

This is what lets the daily launcher sync open a PR for you later. Without it
the sync still runs, it just cannot open the PR.

## 4. Watch it build

Your push already started a build. Open the **Actions** tab.

> **You should see** a *Release* run go green in a few minutes, and a new
> release appear under **Releases** containing `deep-cavern.apk`,
> `DeepCavern.exe`, `DeepCavern.x86_64` (the Linux build), two `.pck` files,
> `manifest.json`, `SHA256SUMS` and `LAUNCHER-LICENSE.txt`, the launcher's
> licence. A game whose export puts libraries beside the executable also gets
> `DeepCavern-windows.zip` and `DeepCavern-linux.zip`.

If it failed, see [TROUBLESHOOTING.md](TROUBLESHOOTING.md).

## 5. Install it

Download the `.exe` and run it, or the `.x86_64` on Linux after `chmod +x`, or
put the `.apk` on an Android phone.

> **You should see** your game's name, a Play button, and along the bottom
> `Up to date.` with a **Check for updates** button. Bottom right shows your
> version and which launcher build you are on.

Android will ask to allow installs from whichever app opened the APK. That is
normal for anything outside the Play Store. On Windows, the `.exe` is not
code-signed, so SmartScreen may warn: *More info → Run anyway*. Keep it in a
folder you can write to, not Program Files: it replaces itself when it updates.

## 6. Watch it update itself

This is the part worth seeing work.

```bash
# change something visible, e.g. the title in launcher_config.tres
git commit -am "Rename the title"
git push
```

Wait for the build, then open the copy you installed. It checks by itself as
it opens; if it is still open from step 5, press **Check for updates**.

> **You should see** `Content update available (v0.1.0).` and a **Download
> update** button. Press it: the patch notes, taken from your commit message,
> come first, then **Download**, then an *Update ready* prompt with **Restart
> now**. After the restart, your change is there — no reinstall.

That was a *content* update: far smaller than the app, since it carries no
engine. Read
[UPDATES.md](UPDATES.md#the-two-version-numbers) for when you need to bump
`binary_version` instead and ship a whole new APK.

---

## Android: set up signing before you share it

Skip this while you are the only one installing. Do it **before anyone else
does**, because changing the key later forces everyone to uninstall first.

Android refuses to update an app when the new file is signed with a different
key. Without your own keystore, CI signs with a throwaway debug key that only
survives in the build cache — so in-place updates eventually break.

Create a key (any machine with a JDK — Android Studio ships one):

```bash
keytool -genkeypair -v \
  -keystore release.keystore \
  -alias release \
  -keyalg RSA -keysize 4096 -validity 10950 \
  -dname "CN=Deep Cavern, O=YourName, C=FR"
```

Add it to your repository as three secrets:

```bash
base64 < release.keystore | tr -d '\n' | gh secret set ANDROID_KEYSTORE_BASE64
gh secret set ANDROID_KEYSTORE_PASSWORD   # the password you just chose
gh secret set ANDROID_KEY_ALIAS           # release
```

> **Back up `release.keystore` and its password somewhere safe**, outside the
> repository. Lose them and you can never update anyone's installed copy again.

The next build picks them up automatically. Your copy from step 5 was signed
with the debug key, so uninstall it and install the next build fresh: Android
will refuse to update it in place.

---

## Where things live

| You edit | |
|---|---|
| `launcher_config.tres` | Title, background, button placement, buttons — [full list](CUSTOMIZATION.md#making-it-yours) |
| `version.json` | Game name and version numbers |
| `export_presets.cfg` | Android package id, icons, architectures |
| `launcher_hooks.gd` (optional) | Your own code on the launcher's screen — [how](CUSTOMIZATION.md#your-own-code-on-the-launchers-screen) |
| `launcher_screen.tscn`, `launcher_screen.gd` (optional) | A launcher screen of your own, to place and style anything the config cannot — [how](SCREEN.md) |
| `locale/` | Your translations, `.po` per language — [how](CUSTOMIZATION.md#language) |
| `project.godot` | Whether Back quits, and screen orientation — [Back](CUSTOMIZATION.md#back-on-android), [orientation](CUSTOMIZATION.md#screen-orientation) |
| your own scenes | The actual game |

| Leave alone | |
|---|---|
| `addons/launcher/` | The launcher. Replaced wholesale on every sync |
| `ci/` | Build scripts. Also replaced |

Editing those two is the most common mistake: it works until the next sync
quietly reverts it. Everything you legitimately need is in the config,
`launcher_hooks.gd`, `launcher_screen.tscn`, `locale/`, or the two
`project.godot` settings in [Making it yours](CUSTOMIZATION.md#making-it-yours).

Each of them carries a copy of the launcher's MIT `LICENSE`, which is how the
terms reach you at all — the sync only ever copies those two directories. Leave
those copies where they are. Your own game's licence goes in the repository
root, replacing the template's — `ci/new_game.sh` tells you so and leaves the
file for you to overwrite, or deletes it if you pass `--delete-licence` during
setup. Afterwards it will not delete it for you — `rm LICENSE` yourself.

## Adding your game to the Play button

In `launcher_config.tres`, set **`play_scene`** to your first scene. Until then
Play explains itself rather than failing silently. Play fades through
`background_color` into it; `play_fade_seconds` sets how long, and `0` cuts
straight to it. CI boots that scene on every pull request and fails when it
logs an error, so one that breaks in `_ready()` is caught before a player
presses Play. A game made from the template has the **Check that Play's scene
runs** step already; an older one copies it from the template's `ci.yml`. See
[The CI check on Play's scene
fails](TROUBLESHOOTING.md#the-ci-check-on-plays-scene-fails).

For more control, leave `play_scene` empty and connect the launcher's
`play_requested` signal, then do whatever you like instead. Connect it from
`_launcher_opening()` in `res://launcher_hooks.gd`
([Your own code on the launcher's screen](CUSTOMIZATION.md#your-own-code-on-the-launchers-screen)),
which is also where your translations and a player's chosen language go.

To get back to the launcher from your game, change scene to
`res://addons/launcher/launcher.tscn`. That path is promised not to move; see
[Buttons](CUSTOMIZATION.md#buttons).

On Android, Back inside your game does nothing until your game handles it;
see [Back on Android](CUSTOMIZATION.md#back-on-android).

On Android, the template runs in landscape only
(`window/handheld/orientation=4` in `project.godot`). To allow portrait, see
[Screen orientation](CUSTOMIZATION.md#screen-orientation).

## Staying up to date

Once a day a workflow pulls launcher improvements from the template, checks your
project still loads, and **opens a pull request**. It never merges — reviewing
and merging is your call, because merging publishes a release to your players.

To check right now: **Actions → Sync launcher → Run workflow**.

That check runs the template's new code before you review it, in a job that
cannot write to your repository or read your secrets. See [What a sync
trusts](../README.md#what-a-sync-trusts), including how to stay on one
version.

The sync cannot update `.github/workflows/`. When the template changes one, the
run summary says which, and so does the pull request when there is one; copy
them across by hand — see
[The sync says my workflows have
drifted](TROUBLESHOOTING.md#the-sync-says-my-workflows-have-drifted).
