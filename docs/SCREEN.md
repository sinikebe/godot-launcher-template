# Your own launcher screen

The launcher's screen is a scene. Unless your game has one of its own, it is
`addons/launcher/screen/default_screen.tscn`, which builds itself from your
`LauncherConfig`: title, background, menu, layout and theme. That covers a lot,
but only what the config has a field for.

For anything else, such as buttons placed by hand, your own fonts and art, animations,
or a layout no field describes, give the launcher a screen of your own:
**`res://launcher_screen.tscn`**. When that file exists, the launcher shows it
instead of the default. Everything on it is yours. The launcher drives only the
handful of nodes it finds by name, the **parts** below. Nothing in
`addons/launcher/` needs editing, so a sync never undoes your screen.

## Start from the default

```bash
bash ci/new_launcher_screen.sh
```

This copies the default screen to `launcher_screen.tscn`, and its script to
`launcher_screen.gd`, the copy pointing at the copied script. It looks exactly
like the default and is now yours to change in any way: move nodes, replace
them, delete the script, add an `AnimationPlayer`. It never overwrites a screen
you already have.

Two things in the copy still come from the launcher, and keep receiving its
changes:

- **The dialog** is an instance of `addons/launcher/screen/default_dialog.tscn`.
  To own it too, right-click it in the scene tree and choose **Make Local**.
  Change it only after that. An override made through **Editable Children**
  names nodes inside a launcher file, and a sync that rearranges that file drops
  it.
- **The theme** on its root is `addons/launcher/theme/launcher_theme.tres`.
  When the config sets `theme_override`, the copied script replaces it with that
  in `_ready()`. To restyle everything at once, point the root at a theme of
  your own and leave `theme_override` empty, or take those two lines out of the
  script.

The copied script reads the config's Identity, Background, Layout and Buttons
fields, and builds Play, Quit and the extra buttons in code. To place the menu
in the editor instead, take `_build_menu()` out of the script and put your own
buttons in the scene, Play named `%PlayButton`. Delete a node the script reaches
with `%` and the script fails as it starts, so change both together.

You can also start from an empty scene. Any scene with a `Control` at its root
will do.

## Parts

A part is a node with the part's name, marked **Access as Unique Name** (the `%`
in the scene tree). The launcher finds it anywhere in your screen, including
inside scenes your screen instances. That is further than `%` reaches from
GDScript, so a menu can be a scene of its own. Each name may be used once.

Every part is optional. Leave one out, and what it is for is not shown. Nothing
else changes.

| Part | Class | What the launcher does with it | Without it |
|---|---|---|---|
| `PlayButton` | any `BaseButton` | Plays when pressed: emits `play_requested`, then fades into `play_scene` | No Play, unless your own code starts the game |
| `QuitButton` | any `BaseButton` | Quits when pressed | No Quit. On desktop the window still closes |
| `UpdateBar` | any `CanvasItem` | Shows or hides it with `show_update_bar`, and turns it off when updates are off | The update parts are shown whatever those settings say |
| `StatusLabel` | `Label` | Sets the update status: "Checking for updates…", "Downloading… 3.0 MB of 9.0 MB" | No status line |
| `UpdateButton` | `Button` | Sets its text for each state ("Check for updates", "Download update", "Restart", "Cancel"…). When pressed, it does what that text says | Players cannot start an update from the launcher. `check_on_launch` still checks, but nothing can download what it finds |
| `NotesButton` | any `BaseButton` | Shown when there are patch notes. Opens them when pressed. Its text, if it has one, is set to "What's new" | No patch notes |
| `BuildsButton` | any `BaseButton` | Shown when testers can choose a build. Opens the Builds dialog when pressed. Its text, if it has one, is set to "Builds" | No Builds dialog |
| `UpdateProgress` | any `Range` | Shown while downloading. `max_value` and `value` follow the download | Only the status line shows progress |
| `VersionLabel` | `Label` | Sets the version stamp | No version stamp |
| `Dialog` | `Control` | Shows it when a dialog opens, and hides it when the dialog closes. Must hold the five parts marked **Required** below | The launcher's default dialog, added on top of your screen |
| `DialogFrame` | `Control` | Reads its `custom_minimum_size.x` as the dialog's width. Widens it for the Builds dialog's list, up to 560 pixels where the screen has room | The dialog keeps whatever width it has |
| `DialogTitle` | `Label` | The dialog's title | **Required** in `%Dialog` |
| `DialogScroll` | `ScrollContainer` | Holds the text. Its height is capped so that the dialog's buttons stay on screen. Scrolled back to the top for each new dialog, and its `panel` style removed | Long text pushes the buttons off a short screen |
| `DialogBody` | `Label` | The dialog's text | **Required** in `%Dialog` |
| `DialogList` | any `Container` | Emptied, and filled with a row for each item of a list, such as the builds. Hidden when there is none | **Required** in `%Dialog` |
| `DialogPrimary` | `Button` | The dialog's main button: its text, and what it does. It takes focus when a dialog opens | **Required** in `%Dialog` |
| `DialogSecondary` | `Button` | The second button, such as "Later": shown only when a dialog has one | **Required** in `%Dialog` |
| `DialogRow` | `Button` | A pattern for the list's rows. The launcher takes it out of the tree and copies it for each row, keeping its look, its script and the signals connected to it in the editor. It sets each copy's `text`, `disabled` and `mouse_filter`, and connects it. Put it in `%DialogList`, so you see it there while editing | Rows are plain buttons of the theme's `OverlayListButton` variation |

Some notes on these:

- **`%Dialog` is the whole layer, not just the box.** It is shown over the rest
  of your screen while a dialog is open, and it must stop taps from reaching
  what is underneath. The default dialog does this with a full-screen root
  whose `mouse_filter` is **Stop**, holding a dim and a centred `%DialogFrame`.
  If `%Dialog` is only the box, Play stays tappable during an update prompt.
- **Put `%DialogBody` and `%DialogList` inside `%DialogScroll`**, which belongs
  between the title and the buttons. The cap is worked out from the size of
  everything around the scroll inside `%Dialog`, however that is arranged.
- **The launcher's texts overwrite yours.** It fills the texts above, the
  visibility of the bar, the progress, the two buttons and the dialog's parts,
  and nothing else. To show something different on the update parts, change it
  in `_launcher_refreshed()` below, which runs after every fill of them. The
  dialog's parts are refilled on every page of a dialog, and
  `_launcher_dialog_opening()` follows only the first. To reword one of
  its strings everywhere, add it to a translation catalog of yours, an English one
  included. The strings are in `addons/launcher/launcher.pot`.
- **The launcher sizes your screen's root to fill the window**, whatever its
  anchors say.
- **Focus starts on the first control in your scene's order that takes focus**:
  one with `focus_mode` All, showing, outside `%Dialog`, and not a disabled
  button. Order your scene so that is Play, or call `grab_focus()` yourself: in
  your screen's `_ready()`, and the launcher leaves it there, or in
  `_launcher_ready()`. When a dialog closes, focus goes back to what had it
  before, or here when that is no longer showing.
- **Back and `ui_cancel` close dialogs**, as on the default screen. Outside one,
  Back does what the README's [Back on Android](../README.md#back-on-android)
  says.

## Hooks

Your screen's root script can define any of these methods. Each one is optional.

| Method | Called |
|---|---|
| `_launcher_ready(launcher: Node)` | Once, after the launcher has found and filled the parts and given focus. `launcher` has the signals and methods listed in the README's [What your code can use](../README.md#what-your-code-can-use) |
| `_launcher_refreshed()` | After every time the launcher fills the parts: once after `_launcher_ready()`, on each change of update state, on each step of a download, and on a change of language. Your screen has the last word |
| `_launcher_dialog_opening(dialog: Control)` | When a dialog opens, just after `%Dialog` is shown. Not when an open dialog changes page. Start an animation here |
| `_launcher_dialog_closing(dialog: Control)` | When a dialog closes. If it `await`s, the launcher hides `%Dialog` once it returns, or after one second at most. Until then the dialog is closed and nothing in it answers, and focus is already back on the screen. A dialog that opens meanwhile stays open |
| `_launcher_leaving()` | When Play is pressed and `play_scene` is set, before the fade into the game. If it `await`s, the launcher waits for it, for two seconds at most. Back does nothing in the meantime |

```gdscript
# res://launcher_screen.gd
extends Control

@onready var _anim: AnimationPlayer = $AnimationPlayer


func _launcher_ready(launcher: Node) -> void:
    _anim.play("intro")
    launcher.custom_button_pressed.connect(_on_custom_button)


func _on_custom_button(label: String) -> void:
    print("Pressed ", label)


func _launcher_dialog_opening(_dialog: Control) -> void:
    _anim.play("dialog_in")


func _launcher_dialog_closing(_dialog: Control) -> void:
    _anim.play("dialog_out")
    await _anim.animation_finished


func _launcher_leaving() -> void:
    _anim.play("menu_out")
    await _anim.animation_finished
```

Other buttons on your screen are yours to connect in your own script. The
config's `extra_buttons` are built only by the default screen's script, and by
the copy of it that `ci/new_launcher_screen.sh` makes. A screen of your
own can emit `launcher.custom_button_pressed` from its own buttons, so that code
of yours already connected to it keeps working.

`launcher_hooks.gd` still runs, before your screen is built: see the README's
[Your own code on the launcher's screen](../README.md#your-own-code-on-the-launchers-screen).
What it adds to the launcher shows above your screen.

## What the config still does

With a screen of your own, the config's Identity, Background, Layout and Buttons
groups mean only what your screen's script makes of them. The Game, Updates and
Theme groups still apply: `play_scene` and the fade into it, every update
setting, `show_update_bar`, and `theme_override`. The override is set on the launcher
itself, so it styles a screen that sets no theme of its own.

## Its version

The parts and hooks above are version **1** of the launcher's screen parts. Say
which version your screen was made for, in a metadata entry on its root: select
the root, then in the Inspector choose **Add Metadata**, with the name
`launcher_screen_version`, type `int` and value `1`. A screen copied with
`ci/new_launcher_screen.sh` already has it.

When a launcher update renames or removes a part, narrows a part's class, or
changes when a hook is called or with what, the version moves. A screen made for
another version is still shown, and every part that still fits still works. The
launcher reports it, though, and CI fails on it until you have read
[what changed](#what-changed), adapted your screen and set the new number.
Adding a part or a hook does not move the version: a screen without the new part
simply does not show what it is for.

## When something does not fit

The launcher never lets a broken screen cost a player their updates. It logs
each problem as an error that starts `[Launcher] Screen:`, and carries on:

| Problem | What the launcher does |
|---|---|
| `launcher_screen.tscn` cannot be loaded, its root is not a `Control`, or its root's script fails to load | Shows the default screen instead |
| A part is not the class the table says, or its name is used twice | Does not drive it. With a name used twice, it drives none of them |
| `%Dialog` lacks one of the five required parts | Hides your `%Dialog`, adds its default dialog on top of your screen and uses that |
| `launcher_screen_version` is missing or another number | Shows your screen all the same |

A tester who chooses a build in the Builds dialog that has no screen of its own
gets the default screen.

## Check it in CI

`ci/check_launcher_screen.sh` opens the launcher headless and fails on each
problem above, and on any `SCRIPT ERROR` logged as the launcher opens, your
`launcher_hooks.gd`'s included. Without a screen of your own it checks the
default one. Run it yourself after
a launcher sync:

```bash
bash ci/check_launcher_screen.sh      # Godot at $GODOT, else ~/godot/godot
```

The script reaches you with every sync. The step in `ci.yml` that runs it does
not, because workflows are never synced. Copy it into your `ci.yml` after
*Check that Play's scene runs*:

```yaml
      - name: Check the launcher's screen
        run: bash ci/check_launcher_screen.sh
```

## Shipping it

Your screen ships in content packs like any other scene. Every player who
receives the pack sees it, whichever app build they have installed.

- **Its scripts run against every app build your players still have.**
  `BuildInfo` and its `config` belong to the installed app, so a member newer
  than your oldest build is missing on older devices. Test for it by name, as the
  README says for hooks. `ci/check_binary_skew.py` checks the scripts
  `launcher_screen.tscn` names directly. Scripts of the scenes it instances are
  not checked.
- **Once an app build has shipped the file, keep it.** A content update can
  replace the file, but never remove it. To go back to the default screen, make
  `launcher_screen.tscn` an inherited scene of
  `addons/launcher/screen/default_screen.tscn` (Scene → New Inherited Scene) and
  change nothing.
- **A copied screen names three launcher files by path**:
  `addons/launcher/screen/default_dialog.tscn`, until you make it local;
  `addons/launcher/theme/launcher_theme.tres`; and, for an inherited screen,
  `default_screen.tscn`. The template moves or renames them only with a new
  version of the screen parts, recorded below.

## What changed

Each version of the launcher's screen parts, and each part or hook added
within one, with the launcher version that brought it.

### Version 1 (launcher 2.14.0)

The first. A game can give the launcher its own screen. The parts and hooks
above are all new.
