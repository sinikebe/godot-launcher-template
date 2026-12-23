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
like the default and is now yours to change in any way: replace nodes, delete
the script, add an `AnimationPlayer`. It never overwrites a screen you already
have.

Two things in the copy still come from the launcher, and keep receiving its
changes:

- **The dialog** is an instance of `addons/launcher/screen/default_dialog.tscn`.
  To own it too, right-click it in the scene tree and choose **Make Local**.
  Change it only after that. An override made through **Editable Children**
  names nodes inside a launcher file, and a sync that rearranges that file drops
  it.
- **The theme** on its root is `addons/launcher/theme/launcher_theme.tres`.
  When the config sets `theme_override`, the copied script's `_ready()` styles
  the screen from that instead. To restyle everything at once, point the root
  at a theme of your own and leave `theme_override` empty. Either way the
  script adds the launcher's text styles where your theme has none, on a copy
  it makes again whenever your theme changes. The launcher's text is styled by
  the theme's type variations, `LauncherTitle`, `OverlayBody` and the rest,
  which the README's [Look](../README.md#look) lists. Each one your theme does
  not define keeps the launcher's look.
  For sliders, tick boxes and text fields you add, the launcher has
  [a second theme](../README.md#sliders-tick-boxes-and-fields-of-your-own) to
  set on the container that holds them.

The copied script still does what the default screen does with the config's
Identity, Background, Layout and Buttons fields, in four functions:

| Function | What it sets, over whatever the scene says |
|---|---|
| `_apply_identity()` | The title's and tagline's texts |
| `_apply_background()` | The background's colour, shader or texture, and its dim |
| `_build_menu()` | Play, Quit and the extra buttons, built in code |
| `_apply_layout()` | Where the title, the menu and the bar are, and their spacing |

Each runs as the screen starts. `_apply_layout()` runs again whenever the
screen, the menu or the bottom stack changes size, or the update bar is shown or
hidden, and `_apply_identity()` whenever the language changes. So the
editor shows the title as "YOUR GAME", the background's colour alone and an
empty menu, and a title or menu you move there goes back to its place when the
screen runs. To place or word one of these in the editor instead, make the
function do nothing: replace its body with `pass`. For the menu, put your own
buttons in the scene, Play named `%PlayButton`. Delete a node the script reaches
with `%` and the script fails as it starts, so change both together.

You can also start from an empty scene. Any scene with a `Control` at its root
will do. Give its root the version entry that [Its version](#its-version)
describes, or the CI check fails on it.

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
| `UpdateButton` | any `BaseButton` | Sets its text, if it has one, for each state ("Check for updates", "Download update", "Restart", "Cancel"…). When pressed, it does what that text said as the press began: should the bar change while the button is held, as when a check ends during the click, releasing it does nothing, and so does any other press until that one ends. The launcher connects its `button_down` and `button_up` for that. A press made by code, `pressed.emit()` with no press under way, does what the text says then. A button with no text, such as a `TextureButton`, can show the state from `_launcher_refreshed()`, reading `UpdateService.state` | Players cannot start an update from the launcher. `check_on_launch` still checks, but nothing can download what it finds |
| `NotesButton` | any `BaseButton` | Shown when there are patch notes. Opens them when pressed. Its text, if it has one, is set to "What's new" | No patch notes |
| `BuildsButton` | any `BaseButton` | Shown when testers can choose a build. Opens the Builds dialog when pressed. Its text, if it has one, is set to "Builds" | No Builds dialog |
| `UpdateProgress` | any `Range` | Shown while downloading. `max_value` and `value` follow the download | Only the status line shows progress |
| `VersionLabel` | `Label` | Sets the [version stamp](../README.md#version-stamp), two lines | No version stamp |
| `Dialog` | `Control` | Shows it when a dialog opens, and hides it when the dialog closes. Must hold the five parts marked **Required** below | The launcher's default dialog, on a layer above your screen, in your screen's theme and then the launcher's, as if it were inside your screen. Where your screen's theme has no dialog text styles, it keeps the launcher's, a `theme_override`'s included |
| `DialogFrame` | `Control` | Reads its `custom_minimum_size.x` as the dialog's width. Widens it for the Builds dialog's list, up to 560 pixels, and narrows it for a window too narrow for it, leaving 24 pixels either side. What it holds can still make it wider: the default dialog puts its buttons in an `HFlowContainer`, which takes them onto a second row when they do not fit side by side | The dialog keeps whatever width it has |
| `DialogTitle` | `Label` | The dialog's title | **Required** in `%Dialog` |
| `DialogScroll` | `ScrollContainer` | Holds the text. Set to the vertical scroll mode **Maximize First**: it grows with its text up to a height that keeps the dialog's buttons on screen, and scrolls past it. Scrolled back to the top for each new dialog, and its `panel` style removed | Long text pushes the buttons off a short screen, and the [CI check](#check-it-in-ci) fails on it |
| `DialogBody` | `Label` | The dialog's text | **Required** in `%Dialog` |
| `DialogList` | any `Container` | Emptied, and filled with a row for each item of a list, such as the builds, and a copy of `%DialogDivider` where the list has a line. A row with a button beside it, as each branch in the Builds dialog has, is an `HBoxContainer` holding the two, with the meta `overlay_pair`. Hidden when there is none. A script that walks its children, to animate the rows say, meets those lines and boxes among them: do not type the loop's variable as `Button`. A row, and a button beside one, is a `Button` with the meta `overlay_item`, its item's id, which a line never has, even one that is a `Button` | **Required** in `%Dialog` |
| `DialogPrimary` | `Button` | The dialog's main button: its text, and what it does. It takes focus when a dialog opens. A press does what it read, under the title it was under, as it began: should another page come up while it is held, as the restart prompt does when a download ends, the release does nothing. The launcher connects its `button_down` and `button_up` for that | **Required** in `%Dialog` |
| `DialogSecondary` | `Button` | The second button, such as "Later": shown only when a dialog has one. A press does what it read as it began, whatever the title, since Back or Later means the same on any page: a page said again under another title while it is held keeps the press | **Required** in `%Dialog` |
| `DialogRow` | `Button` | A pattern for the list's rows. The launcher takes it out of the tree and copies it for each row, keeping its look, its script, its children and the signals connected to it in the editor, to nodes inside the row or outside it. It shows each copy, sets its `text`, `disabled`, `mouse_filter` and `auto_translate_mode`, and connects its `pressed`. In a `%DialogList` of one column, a `VBoxContainer` or a `GridContainer` of one column, its `focus_neighbor_left`, and its `focus_neighbor_right` unless a button is beside it, lead nowhere where unset, rather than out of the dialog. Beside a `%DialogRowAction` it sets its `size_flags_horizontal` to Expand Fill. Put it in `%DialogList`, so you see it there while editing. A copy's children are not your scene's, so `%` does not reach them: a script on the row finds them with `$`, or make the row the root of a scene of its own. A row's `text` can run to more than one line, separated by line breaks: a branch in the Builds dialog can have a second line saying its newest build. A script on the row can split it in its `_ready()`, which runs once the text is set | Rows are plain buttons of the theme's `OverlayListButton` variation |
| `DialogDivider` | any `Control` | A pattern for a line between a list's rows, such as the one in the Builds dialog that sets the **Kept on this device** row apart from the branches. The launcher takes it out of the tree and copies it wherever a list has a line, keeping its look, its script and the signals connected to it in the editor, as it does `%DialogRow`'s. It shows each copy, with `focus_mode` None and `mouse_filter` Pass, so that focus moves past it and a swipe on it scrolls the list. Put it in `%DialogList`, so you see it there while editing. `builds_divider = false` in the config draws no line, whatever the screen has | No line. The launcher's own dialog has one, an `HSeparator` of the theme's `OverlayDivider` variation |
| `DialogRowAction` | `Button` | A pattern for a button beside a row, such as **Install latest** beside each branch in the Builds dialog. The launcher takes it out of the tree and copies it for each such button, as it does `%DialogRow`, keeping its look, its script, its children and the signals connected to it in the editor, and sets each copy's `text`, `disabled`, `mouse_filter` and `auto_translate_mode`, and connects its `pressed`. It also sets each copy's `custom_minimum_size.x`, so that every such button in a list is as wide as the widest needs: its text on one line, or with `autowrap_mode` on, on two lines, a word never split. In a `%DialogList` of one column, its `focus_neighbor_right` leads nowhere where unset, rather than out of the dialog. The row beside it takes the width it leaves. Put it in `%DialogList`, so you see it there while editing. `builds_install_latest = false` in the config shows none, whatever the screen has | A button of the theme's `OverlayRowAction` variation, whose label wraps beside rows of two lines |

Some notes on these:

- **`%Dialog` is the whole layer, not just the box.** It is shown over the rest
  of your screen while a dialog is open, and it must stop taps from reaching
  what is underneath. The default dialog does this with a full-screen root
  whose `mouse_filter` is **Stop**, holding a dim and a centred `%DialogFrame`.
  While a dialog is open the launcher ignores its own parts being pressed:
  Play, Quit, Update, What's new and Builds. Nothing outside `%Dialog` keeps
  the keyboard's or a gamepad's focus either, so arrows, the d-pad and Tab stay
  in the dialog. The launcher sets its own `focus_behavior_recursive` to
  Disabled while a dialog is open, and `%Dialog`'s to Enabled, and puts back
  what the launcher had as it closes. What that cannot reach, a control on a
  CanvasLayer of your screen or of a game scene around the launcher, is
  caught as it takes the focus, when it is drawn behind the dialog: on a lower
  canvas layer, or on the dialog's and before it. The focus goes back into the
  dialog, at most once a frame. A control of yours drawn above the dialog, a
  console say, keeps the focus it takes. Your own buttons still answer the mouse
  and their shortcuts, if `%Dialog` is only the box.
  Until `%Dialog` is hidden, after its closing animation, it still takes the
  taps it covers.
- **Put `%DialogBody` and `%DialogList` inside `%DialogScroll`**, which belongs
  between the title and the buttons. The cap is worked out from the size of
  everything around the scroll inside `%Dialog`, however that is arranged.
- **The launcher's texts overwrite yours.** It sets the texts the table names,
  and shows or hides the update bar, the progress bar, What's new, Builds and
  the dialog's parts. Nothing else. To show something different on the update parts, change it
  in `_launcher_refreshed()` below, which runs after every fill of them. The
  dialog's parts are refilled on every page of a dialog, and
  `_launcher_dialog_opening()` follows only the first. To reword one of
  its strings everywhere, add it to a translation catalog of yours, an English one
  included. The strings are in `addons/launcher/launcher.pot`.
- **What sits beside a part is yours to show and hide.** A caption next to a
  `%NotesButton` that is a `TextureButton` stays when the launcher hides the
  button. Follow it in `_launcher_refreshed()`:
  `$NotesCaption.visible = %NotesButton.visible`.
- **Hide a part, never free it.** A part your screen frees in its `_ready()`
  counts as left out. One freed later leaves the launcher driving a node that
  is gone.
- **The launcher sizes your screen's root to fill the window**, whatever its
  anchors say.
- **Focus starts on `%PlayButton`** when it is showing and takes focus. Without
  one, it starts on the first control in your scene's order that does: one with
  `focus_mode` All, showing, outside `%Dialog`, and not a disabled button. Call
  `grab_focus()` yourself to start it elsewhere: in your screen's `_ready()`,
  and the launcher leaves it there, or in `_launcher_ready()`. When a dialog
  closes, focus goes back to what had it before, or here when that is no longer
  showing. A `TextureButton` shows focus only with a `texture_focused`: without
  one, a keyboard or gamepad player cannot see where they are.
- **Back and `ui_cancel` close dialogs**, as on the default screen. Outside one,
  Back does what the README's [Back on Android](../README.md#back-on-android)
  says.
- **The keyboard and a gamepad scroll a dialog's text**: Up and Down three lines,
  Page Up and Page Down a boxful, Home and End to either end, when the text is
  longer than `%DialogScroll` and the dialog has no list, whose rows keep Up and
  Down. At either end of the text the keys are the buttons' again, so a second
  button above or below the first can be reached. A stick held over scrolls
  once, as Godot's focus moves take it.

## Hooks

Your screen's root script can define any of these methods. Each one is optional.

| Method | Called |
|---|---|
| `_launcher_ready(launcher: Node)` | Once, after the launcher has found and filled the parts and given focus. `launcher` has the signals and methods listed in the README's [What your code can use](../README.md#what-your-code-can-use) |
| `_launcher_refreshed()` | After every time the launcher fills the parts: once after `_launcher_ready()`, on each change of update state, on each step of a download, and on a change of language. Your screen has the last word |
| `_launcher_dialog_opening(dialog: Control)` | When a dialog opens, just after `%Dialog` is shown. Not when an open dialog changes page. Start an animation here |
| `_launcher_dialog_closing(dialog: Control)` | When a dialog closes. If it `await`s, the launcher hides `%Dialog` in the frame it returns, or after one second at most. Until then the dialog is closed and nothing in it answers, and focus is already back on the screen. A dialog that opens meanwhile stays open |
| `_launcher_leaving()` | When Play is pressed and `play_scene` is set, before the fade into the game. If it `await`s, the launcher waits for it, for two seconds at most. In the meantime a clear veil covers the screen and takes the focus, so nothing on it answers a tap or a key, and Back does nothing. The launcher ignores its parts being pressed, by a shortcut too, and opens no dialog, not even the restart prompt of a download that finishes meanwhile. A shortcut on a button of your own still fires |

Declare each as the table shows: the same number of arguments, each untyped or of
a type the launcher's value is. `dialog: Control` takes any `%Dialog`;
`dialog: PanelContainer` takes only one that is a `PanelContainer`. One that
cannot take what the launcher passes it is reported, and never called.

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
groups mean only what your screen's script makes of them, with one exception:
`background_color` is still the colour Play fades through into the game. The
Game, Updates and Theme groups still apply: `play_scene` and the fade into it,
every update setting, `show_update_bar`, and `theme_override`. The override is
set on the launcher itself, so it styles a screen that sets no theme of its own.

## Its version

The parts and hooks above are version **1** of the launcher's screen parts. Say
which version your screen was made for, in a metadata entry on its root: select
the root, then in the Inspector choose **Add Metadata**, with the name
`launcher_screen_version`, type `int` and value `1`. An entry of another type,
such as a `String`, is reported too. A screen copied with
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
| `%Dialog` lacks one of the five required parts, is not a `Control`, or its name is used twice | Hides every `%Dialog` of yours, and uses its default dialog instead, on a layer above your screen |
| A hook does not take the arguments the launcher passes it | Never calls it |
| `launcher_screen_version` is missing, not an `int`, or another number | Shows your screen all the same |

A tester who chooses a build in the Builds dialog that has no screen of its own
gets the default screen.

## Check it in CI

`ci/check_launcher_screen.sh` opens the launcher headless, in the window your
project opens in on a desktop: its window size override where it sets one, else
its viewport size. Then it does what a player does: an update step, and a long
dialog with a list and the Builds dialog's buttons, opened and closed. It fails on:

- each problem above;
- a file your screen needs that is not there, or one those files need in turn,
  such as a theme's font. Godot loads the scene without it, or without the
  whole theme;
- a dialog whose text has no height, or whose buttons are outside the window
  once its opening animation has had a second and a half: below it, for text
  that does not scroll, or beside it, for a dialog wider than the window;
- a dialog still showing after its closing animation;
- any `SCRIPT ERROR` logged meanwhile, your `launcher_hooks.gd`'s included.

Without a screen of your own it checks the default one. Run it yourself after
a launcher sync, in a project Godot has imported:

```bash
godot --headless --path . --import    # once, as ci.yml does before it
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
- **To go back to the default screen, keep the file:** make
  `launcher_screen.tscn` an inherited scene of
  `addons/launcher/screen/default_screen.tscn` (Scene → New Inherited Scene) and
  change nothing. Deleting it is enough only on app builds made with launcher
  2.26.0 or later, where a [file a content update
  deletes](UPDATES.md#files-a-content-update-deletes) is gone. Older ones go on
  showing the copy they shipped.
- **A copied screen names three launcher files by path**:
  `addons/launcher/screen/default_dialog.tscn`, until you make it local;
  `addons/launcher/theme/launcher_theme.tres`; and, for an inherited screen,
  `default_screen.tscn`. The template moves or renames them only with a new
  version of the screen parts, recorded below.

## What changed

Each version of the launcher's screen parts, and each part or hook added
within one, with the launcher version that brought it.

### Launcher 2.25.0, still version 1

No part or hook changed. The second line of `%VersionLabel` names the launcher
that is running, and gets longer when the app was built with another version,
by that version: `launcher 2.25.0  ·  6a3796da  (app 2.7.1)` (#44). That is
about as long as the first line.

### Launcher 2.24.0, still version 1

No part or hook changed. `addons/launcher/theme/launcher_controls.tres` is new:
the launcher's look for sliders, tick boxes, switches, text fields and scroll
bars, which no screen uses until its game sets it (#41). Like the files above, it
moves or is renamed only with a new version.

### Launcher 2.21.4, still version 1

No part or hook changed. The launcher's root has `process_mode` set to Always,
so it works on a tree a game paused before coming back to it (#106). Your
screen inherits it: set `process_mode` on a node of yours for it to stop with
the pause. When the dialog's text cap changes, as the dialog opens or the
window is resized, every container from `%DialogScroll`'s parent up to
`%Dialog`, `%Dialog` included, lays its children out again (#130). As any
layout of them does, that resets the position, size, scale and rotation of
what they hold, `%DialogFrame` included: animate its `modulate`, or a node
outside them.

### Launcher 2.21.3, still version 1

No part or hook changed. While a dialog is open, nothing outside `%Dialog`
keeps the focus (#124, #77, #106): the launcher sets `focus_behavior_recursive`
on itself and on `%Dialog`, puts its own back as the dialog closes, and returns
to the dialog any focus taken behind it, on a CanvasLayer of yours say; a control
drawn above the dialog keeps its focus. A
press of `%DialogPrimary` does nothing when the page has changed under it, nor
one of `%DialogSecondary` whose text has (#153): the launcher connects their
`button_down` and `button_up` as well as their `pressed`. Up, Down, Page Up,
Page Down, Home and End scroll a dialog's text (#77).

### Launcher 2.21.1, still version 1

No part or hook changed. `%UpdateButton` does what it read when a press of it
began, and nothing when that changed before the release (#144): the launcher
now connects its `button_down` and `button_up` as well as its `pressed`.

### Launcher 2.21.0, still version 1

One part added: `%DialogRowAction`, the button beside a row of a dialog's list,
used for **Install latest** beside each branch in the Builds dialog. Without it,
the launcher makes a button of the theme's `OverlayRowAction` variation, so every
screen has the button with no change, on an app built with launcher 2.21.0 or
later: `builds_install_latest` is compiled into the app, and an older one shows
none.

So a branch's row in `%DialogList` is no longer a child of it: it is inside an
`HBoxContainer`, with the meta `overlay_pair`, beside its button. A screen
script that walks the list's children expecting the rows there finds the boxes
instead, and one that keeps the children with `overlay_item`, as 2.20.0 advised
below, now passes over every branch with no error: look inside a box with
`overlay_pair` for its row, the first child, and its button. Until the screen
is adapted, `builds_install_latest = false` in the config keeps the list as it
was.

A `%DialogRow` copy in such a box has the box as its parent and its
`size_flags_horizontal` set to Expand Fill, whatever the pattern says, so that it
takes the width its button leaves. A pattern with a minimum width wider than
that pushes the dialog wider than the launcher means it to be: give it none, or
a narrow one.

In a `%DialogList` of one column, a `VBoxContainer` or a `GridContainer` of one
column, a row's `focus_neighbor_left`, its `focus_neighbor_right` unless a button is beside it,
and that button's `focus_neighbor_right`, where the pattern leaves them unset,
now lead nowhere: Godot would otherwise move focus out of the dialog, to
whatever is nearest on the screen behind it. In any other list, a grid of more
columns or a container of your own, they are left to Godot, which finds the row
beside.

### Launcher 2.20.0, still version 1

One part added: `%DialogDivider`, the line the Builds dialog draws between its
branches and its **Kept on this device** row. A screen whose dialog is still an
instance of the launcher's `default_dialog.tscn`, as a copied one is until you
make it local, has the line with no change on an app built with launcher 2.20.0
or later, and so does a screen with no `%Dialog`: `builds_divider` is compiled
into the app, and an older one draws no line. A dialog of your own, or one made local before 2.20.0, has no line
until you add a `%DialogDivider` to its `%DialogList`. `builds_divider = false`
in the config turns the line off.

So `%DialogList` can now hold children that are not buttons. A screen script
that walks them typed as `Button`, `for row: Button in %DialogList.get_children()`,
stops with an error at the first line. Check `row.has_meta(&"overlay_item")`
instead, which every row has and no line does.

A branch's row in the Builds dialog can now have two lines: its title or name,
then its newest build and when it was released, with a line break between
them in the row's `text`. A `%DialogRow` made for one line, or with a label of
its own that shows the text, may need room for the second.

### Launcher 2.15.0, still version 1

No part or hook changed. The default screen's and dialog's text are styled by
theme type variations now, rather than by colours and sizes fixed on the nodes,
and the default screen keeps its menu and title clear of the update bar.

A screen copied from 2.14.0 keeps the colours and sizes fixed on its own nodes,
but its dialog is still the launcher's `default_dialog.tscn`, which no longer
fixes them, and its script puts `theme_override` on its root as it is. Where
your theme sets `Label`'s colour or size, the dialog's title and text take
them. Define `OverlayTitle` and `OverlayBody` in your theme, or bring the
script up to date:

- If you never changed `launcher_screen.gd`, copy
  `addons/launcher/screen/default_screen.gd` over it.
- Otherwise, copy into it from `default_screen.gd`: the `_game_theme` and
  `_restyle_queued` variables, the start of `_ready()` up to its first blank
  line in place of yours, and `_queue_follow_game_theme()` and
  `_follow_game_theme()`. In `_follow_game_theme()`, call the launcher's
  function rather than copying it, so its list of styles stays current:
  `theme = preload("res://addons/launcher/screen/default_screen.gd").with_look_variations(_game_theme)`.

A whole copy of `default_screen.gd` keeps clear of the bar too. Otherwise, to
keep a screen with the default's layout clear of the bar as well, copy
`_keep_clear_of_bar()` and `_shift_up()`, the call to `_keep_clear_of_bar()` at
the end of `_apply_layout()`, and the end of `_ready()` from
`resized.connect(_apply_layout)` on. Those lines lay the screen out again as it,
the bottom stack or the bar changes: without them, the menu moves up as the
screen starts and stays there.

### Version 1 (launcher 2.14.0)

The first. A game can give the launcher its own screen. The parts and hooks
above are all new.
