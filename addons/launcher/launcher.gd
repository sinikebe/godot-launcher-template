extends Control
## The launcher. It shows a screen -- a scene of its own, [constant DEFAULT_SCREEN],
## whose look comes from [LauncherConfig] -- and drives the parts of it that it finds
## by name: see _take_parts(). Nothing in this file should need editing to reskin a
## game's launcher.
##
## Update logic lives in UpdateService; this file only drives the UI.
##
## Never move or rename this scene, res://addons/launcher/launcher.tscn. It is
## every game's main scene, the sync cannot change a game's project.godot, and
## the README tells games to return here by that path.

## Emitted when one of [member LauncherConfig.extra_buttons] is pressed, with
## that button's label. Connect it from [constant HOOKS_PATH]'s
## _launcher_opening() to add Settings, Credits or anything else without
## modifying the launcher.
signal custom_button_pressed(label: String)

## Emitted when Play is pressed, before it fades out and changes scene. With no
## play scene configured, connecting this takes the Play action over entirely.
signal play_requested()

## Emitted when Back reaches the launcher's screen and the launcher did not take
## it to close one of its dialogs or, with the quit on, to cancel an update. A
## game that turns get_tree().quit_on_go_back off to handle Back itself here --
## a panel of its own, a scene around the launcher -- connects this rather than
## handling NOTIFICATION_WM_GO_BACK_REQUEST, which also arrives for a Back the
## launcher took. Such a game gets a Back during an update too, and can call
## UpdateService.cancel() itself.
signal back_requested()

## The game's own script for the launcher's screen, run before it builds
## anything when the file exists. See _run_opening_hook().
const HOOKS_PATH := "res://launcher_hooks.gd"

## A game's own screen, shown instead of [constant DEFAULT_SCREEN] when the file
## exists. See docs/SCREEN.md, and _load_screen().
const GAME_SCREEN := "res://launcher_screen.tscn"

## The screen shown when the game has none of its own, built from its config.
const DEFAULT_SCREEN := "res://addons/launcher/screen/default_screen.tscn"

## The dialog a screen gets when it has none of its own, or one missing a part.
const DEFAULT_DIALOG := "res://addons/launcher/screen/default_dialog.tscn"

## Which version of the screen's parts this launcher drives. A screen says which it
## was made for in the metadata launcher_screen_version on its root, and one made for
## another is reported (see _check_screen_version()).
##
## Move it when a part is renamed or removed, a part's class narrows, or a hook
## changes what it is called with or when: a screen made for the old version can
## then go wrong without saying so. Moving or renaming the default screen, its dialog,
## launcher_theme.tres or launcher_controls.tres moves it too: a game's scenes name
## them by path. Adding a part or a hook does not move it -- a
## screen without the new part just does not show what it is for -- and
## docs/SCREEN.md records both kinds of change.
const SCREEN_VERSION := 1

## Every part the launcher drives, and the class it must be.
const PARTS := {
	"PlayButton": "BaseButton",
	"QuitButton": "BaseButton",
	"UpdateBar": "CanvasItem",
	"StatusLabel": "Label",
	"UpdateButton": "BaseButton",
	"NotesButton": "BaseButton",
	"BuildsButton": "BaseButton",
	"UpdateProgress": "Range",
	"VersionLabel": "Label",
	"Dialog": "Control",
	"DialogFrame": "Control",
	"DialogTitle": "Label",
	"DialogScroll": "ScrollContainer",
	"DialogBody": "Label",
	"DialogList": "Container",
	"DialogPrimary": "Button",
	"DialogSecondary": "Button",
	"DialogRow": "Button",
	"DialogDivider": "Control",
	"DialogRowAction": "Button",
}

## The methods a screen's script can have for the launcher to call, as it calls them.
const SCREEN_HOOKS := {
	"_launcher_ready": "_launcher_ready(launcher: Node)",
	"_launcher_refreshed": "_launcher_refreshed()",
	"_launcher_dialog_opening": "_launcher_dialog_opening(dialog: Control)",
	"_launcher_dialog_closing": "_launcher_dialog_closing(dialog: Control)",
	"_launcher_leaving": "_launcher_leaving()",
}

## The parts a screen's own %Dialog needs all of. Without any one, a dialog could
## not say what it is for or be answered, so the launcher uses DEFAULT_DIALOG.
const DIALOG_PARTS: PackedStringArray = [
	"DialogTitle", "DialogBody", "DialogList", "DialogPrimary", "DialogSecondary"]

## Longest the launcher waits for a screen's _launcher_dialog_closing(), and for its
## _launcher_leaving(), before carrying on: a screen whose animation never ends must
## not keep the dialog up, or the player out of the game.
const DIALOG_CLOSING_WAIT_MSEC := 1000
const LEAVING_WAIT_MSEC := 2000

## Height the patch-note history is capped at before it starts scrolling.
const HISTORY_VIEW_HEIGHT := 300.0

## Space kept above and below an overlay's dialog once its text is long enough
## to fill the screen. Past that, the text scrolls inside the dialog.
##
## Deliberately not LauncherConfig.edge_margin, which frames the launcher's own
## screen -- the part the overlay dims. Across that setting's 0 to 200 range the
## dialog would sit flush against the screen's edges, or keep room for only six
## lines of text on a screen 720 pixels tall.
const OVERLAY_MARGIN := 24.0

## How wide the dialog grows while it shows a list, as the Builds dialog does, so a
## build's name, date and marks fit on one line -- where the screen has the room, with
## OVERLAY_MARGIN either side. A game's own window settings may leave it less.
const OVERLAY_LIST_WIDTH := 560.0

## The Builds dialog's branch list, focused on its "Return to default build" button
## rather than on a row: where Back from that confirmation lands.
const FOCUS_RETURN := "@return"

## The Builds dialog's branch list, focused on its row for the builds kept on the device
## (#133): where Back from that page lands.
const FOCUS_KEPT_BUILDS := "@kept"

## The id of the Install latest button beside a branch in the Builds dialog (#143), before
## the branch's name: where Back from its confirmation lands. No branch name has a colon.
const FOCUS_INSTALL := "@install:"

## The limits the Builds dialog offers for the builds kept on the device (#133), besides the
## one in force, should the game have set another.
const KEPT_BUILDS_CHOICES: Array[int] = [0, 1, 2, 3, 5, 10]

## What [method register_translations] accepts inside a folder: gettext catalogs,
## and the .translation files Godot imports from a CSV.
const CATALOG_EXTENSIONS: PackedStringArray = ["po", "mo", "translation"]

## Catalogs [method register_translations] has already read in this process. A
## content pack cannot change until the next launch, so reading one again each
## time the launcher reopens would only repeat work.
static var _registered_catalogs: Dictionary = {}

## Where a game's own screen is looked for; tests point it elsewhere.
var _screen_path := GAME_SCREEN
## The screen shown, and the parts of it the launcher drives; see _take_parts().
## A part the screen does not have is a stand-in, kept out of the tree, so nothing
## here needs to ask whether it is there -- except Play, Quit and the row template,
## which are null and must be checked.
var _screen: Control
var _play_button: BaseButton
var _quit_button: BaseButton
var _update_bar: CanvasItem
var _status_label: Label
var _update_button: BaseButton
var _notes_button: BaseButton
var _builds_button: BaseButton
var _progress: Range
var _version_label: Label
## %Dialog, shown and hidden around every dialog: everything a dialog shows is
## inside it, and so is whatever takes the taps outside its frame.
var _overlay: Control
## %DialogFrame, the dialog's box, which the Builds dialog widens for its list.
var _overlay_dialog: Control
var _overlay_title: Label
var _overlay_scroll: ScrollContainer
var _overlay_body: Label
var _overlay_list: Container
var _overlay_primary: Button
var _overlay_secondary: Button
## %DialogRow, the button each row of a dialog's list is made from, or null.
var _row_template: Button = null
## %DialogDivider, the line between the Builds dialog's branches and its settings row
## (#138), or null: then there is none.
var _divider_template: Control = null
## The connections made in the editor from %DialogRow, or from inside it, to nodes
## outside it: [path in the row, signal, callable, flags]. duplicate() cannot carry
## those over once the template is out of the tree, so each row is given them.
var _row_connections: Array = []
## The same, from %DialogDivider.
var _divider_connections: Array = []
## %DialogRowAction, the button beside a row of a dialog's list, such as Install latest beside
## each branch in the Builds dialog (#143), or null: then a button of the theme's
## OverlayRowAction variation.
var _action_template: Button = null
## The same as [member _row_connections], from %DialogRowAction.
var _action_connections: Array = []
## What the update button offered when a press of it began, as _update_action() says it,
## or "" (#144).
var _update_press_action := ""
## What each of the dialog's buttons read, with the page's title, as a press of it began:
## {button: "<title>\n<text>"} (#153).
var _dialog_presses := {}
## The launcher's focus_behavior_recursive before a dialog opened, put back as it closes.
var _focus_behavior_before := Control.FOCUS_BEHAVIOR_INHERITED
## The control in the open dialog that last had the focus, which focus that strays returns to.
var _dialog_focus: Control = null
## Whether _hold_focus_in_dialog() holds the focus now.
var _overlay_held := false
## The frame focus was last put back into the dialog in: once a frame at most, so a game's own
## control that takes the focus back as well cannot make the two trade it for ever.
var _bounced_frame := -1
## What is wrong with the screen, as logged. See _screen_problem().
var _screen_problems := PackedStringArray()
## The SCREEN_HOOKS the screen has, and that take what the launcher passes them.
var _screen_hooks := {}
## Stand-ins for the parts a screen does not have, and the row template: nodes out
## of the tree, freed with the launcher.
var _detached: Array[Node] = []
## What holds the launcher's own dialog, on a screen of the game's whose %Dialog it
## cannot use: given the launcher's theme, which does not reach past its layer.
var _dialog_holder: Control = null
## The config's theme_override as the launcher opened, which it is styled from, and
## follows as the game changes it.
var _game_theme: Theme = null
## True while a restyle of the launcher, or of its own dialog, waits for the end of
## the frame. See _queue_restyle().
var _restyle_queued := false
var _dialog_restyle_queued := false
## True while a dialog is open. Not _overlay.visible: a screen's closing animation
## keeps %Dialog visible after the dialog has closed.
var _overlay_open := false
## Numbers each opening of a dialog, so a closing animation that finishes after the
## next one opened does not hide it.
var _overlay_serial := 0
## Set once the screen's _launcher_ready() has run: _launcher_refreshed() follows it.
var _screen_told := false

## LauncherConfig.play_fade_seconds on an app build whose config predates it.
## Keep it the same as that field's default.
const DEFAULT_PLAY_FADE_SECONDS := 0.3
const LauncherVeil := preload("res://addons/launcher/launcher_veil.gd")
const DefaultScreenScript := preload("res://addons/launcher/screen/default_screen.gd")

## The CanvasLayer Play's veil is drawn on, over everything of the launcher's and,
## once the scene changes, over the game's first frames.
const VEIL_LAYER := 128
## The layer the launcher's own dialog is drawn on when a screen's %Dialog cannot be
## used: over whatever layers the screen has, under the veil.
const DIALOG_LAYER := 100

var _config: LauncherConfig
## Set once Play has started to leave for the game, so a second press, from the
## keyboard or a gamepad during the fade, does not start it again.
var _leaving := false
## What the overlay's primary button should do when pressed.
var _overlay_action: Callable = Callable()
## Shows the open overlay again from scratch, so a language change can re-say it.
var _overlay_resay: Callable = Callable()
## What the overlay's secondary button does instead of closing it, and what Back does.
## Set after _show_overlay(), which clears them: only the Builds dialog uses them, to
## move between its pages.
var _overlay_secondary_action: Callable = Callable()
var _overlay_back: Callable = Callable()
## The open overlay's own cap on its text's height, or 0 for none. The screen
## caps it as well; see _fit_overlay().
var _overlay_text_cap := 0.0
## True while a language change re-says the overlay, which must leave the
## player's focus and scroll position where they were.
var _resaying := false
## Set once _ready() has built the screen. Before then there is nothing to
## retranslate -- and a language change can arrive earlier than that, from the
## game's own hook calling TranslationServer.set_locale().
var _screen_built := false

## Where the Builds dialog is: {page: "fetching", "branches", "builds" or "confirm",
## branch, build, kind}. Kept so a language change can say the same page again.
var _builds_view: Dictionary = {}
## What UpdateService.fetch_catalog() said when the dialog opened.
var _builds_fetch: Dictionary = {}
## Numbers each opening of the Builds dialog, so a catalog fetched for an earlier one
## never fills a later one.
var _builds_serial := 0
## True while the overlay shows the Builds dialog.
var _builds_showing := false
## The dialog's width from the scene, which the Builds dialog widens.
var _overlay_width := 0.0
## The width the dialog showing asks for: [member _overlay_width], or the Builds
## dialog's. _fit_overlay() gives it no more than the window has room for.
var _overlay_wanted_width := 0.0
## What had focus when the overlay opened, to have it back when it closes.
var _focus_before_overlay: Control = null
## Reads a build's manifest for the Builds dialog's confirmation; UpdateService's, unless
## a test stands in for the network.
var _inspector: Callable = Callable()
## Runs the update check Install latest on the app's own stream reads before it offers
## anything (#143); UpdateService's, unless a test stands in for the network.
var _stream_checker: Callable = Callable()
## How long a confirmation's button stays off once its page opens. A page is shorter
## than the list it came from, so the second click of a double-click on a row lands
## where the button now is, and must not confirm a page nobody has read. Tests set 0.
var _confirm_delay_msec := 500
## Why the build chosen for this launch could not be started, kept to say it again in
## another language.
var _selection_error := ""
## The place in the overlay's list that had focus before the same page was said again
## in another language, or -1, and that row's id.
var _kept_list_focus := -1
var _kept_list_focus_id := ""
## The game's hooks object, held for as long as the launcher is up so that
## signals it connected to its own methods keep working.
var _hooks: Object = null


func _ready() -> void:
	_config = BuildInfo.config
	# On this screen Back quits as the game's project settings say, whatever the
	# scene before left it at. The launcher only closes its own dialogs on Back
	# and turns the quit off when it leaves for the game; see _notification().
	# Before the hook, so a game that handles Back here itself -- a panel of its
	# own, a scene around the launcher -- can turn it off and is not quit from
	# under. With the override, as Godot read it at startup: a game may have set
	# it for Android alone, as quit_on_go_back.android.
	get_tree().quit_on_go_back = bool(ProjectSettings.get_setting_with_override("application/config/quit_on_go_back"))
	# First, so whatever the game sets up -- its catalogs, a language the player
	# chose -- is already in force when the screen below is built.
	_run_opening_hook()

	# Here as well as on the default screen: whatever the game adds to the launcher,
	# from the hooks or later, is in the launcher's theme, and so is a screen of the
	# game's own that sets none. After the hooks, as a config's theme always was.
	if _config.theme_override != null:
		# With the launcher's text styles kept where the game's theme has none: its
		# own dialog, on a screen of the game's that has none, is styled from here.
		_game_theme = _config.theme_override
		_follow_theme_override()
		# A copy would not see a change the game makes to its theme as the launcher shows.
		_game_theme.changed.connect(_queue_restyle)

	# The screen builds itself as it enters the tree, after the hooks. Beneath what
	# they added -- a panel of the game's own -- which would otherwise be under it,
	# behind its background and out of reach of every tap.
	_screen = _load_screen()
	_screen.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_screen)
	move_child(_screen, 0)
	_take_parts()

	_overlay.hide()
	_progress.hide()
	_overlay_width = _overlay_dialog.custom_minimum_size.x
	_overlay_wanted_width = _overlay_width
	_inspector = UpdateService.inspect_build
	_stream_checker = UpdateService.check_for_updates
	_version_label.text = UpdateService.display_version()

	# A part pressed while a dialog is open, or on the way into the game, does nothing:
	# a screen's own %Dialog need not cover the screen, arrow keys can leave one
	# (#124), and a button's shortcut reaches it through Play's veil.
	if _play_button != null:
		_play_button.pressed.connect(_unless_busy.bind(_on_play_pressed))
	if _quit_button != null:
		_quit_button.pressed.connect(_unless_busy.bind(_on_quit_pressed))
	_notes_button.pressed.connect(_unless_busy.bind(_show_history))
	_builds_button.pressed.connect(_unless_busy.bind(_show_builds))
	_update_button.button_down.connect(_on_update_button_down)
	_update_button.pressed.connect(_on_update_button_pressed)
	_update_button.button_up.connect(_on_update_button_up)
	# A press of a dialog's button does what it read on the page it began on (#153).
	for button: Button in [_overlay_primary, _overlay_secondary]:
		button.button_down.connect(_on_dialog_button_down.bind(button))
		button.button_up.connect(_on_dialog_button_up.bind(button))
	_overlay_primary.pressed.connect(_on_dialog_button_pressed.bind(_overlay_primary, _on_overlay_primary))
	# What focus_behavior_recursive cannot reach, a screen's CanvasLayer or a game scene around
	# the launcher, focus that leaves an open dialog is put back into it (#124).
	get_viewport().gui_focus_changed.connect(_on_focus_changed)
	_overlay_secondary.pressed.connect(_on_dialog_button_pressed.bind(_overlay_secondary, _on_overlay_secondary))
	# The launcher's own size is the screen's: _fit_overlay() measures against it.
	resized.connect(_fit_overlay)
	# A title that wraps, as a long branch name does, is only as tall as its width makes
	# it once the dialog has laid it out, and so are buttons that wrap onto a second row
	# in a narrow window. Its height alone: the width follows only the window and the
	# page, and a screen's opening animation may be playing with it.
	_overlay_title.resized.connect(_fit_overlay_height)
	_overlay_dialog.resized.connect(_fit_overlay_height, CONNECT_DEFERRED)
	# The dialog's own panel is its frame, so the text area draws none of its
	# own, whatever a game's theme gives ScrollContainer. Margins there would also
	# undo _fit_overlay(): Godot 4.7 holds the scroll to its cap but reports the
	# cap plus those margins as its minimum height, and the dialog stacks its
	# buttons after the larger figure -- below its own frame, and off screen.
	_overlay_scroll.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	# Grows with its text up to the cap _fit_overlay() sets, which only this mode
	# keeps to. A screen's own %DialogScroll, left in the default mode, would be no
	# height at all: a dialog with no text in it, and a list no one can see.
	_overlay_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_MAXIMIZE_FIRST

	UpdateService.state_changed.connect(_on_update_state_changed)
	UpdateService.progress_changed.connect(_on_progress_changed)

	if not BuildInfo.pack_error.is_empty():
		push_warning("[Launcher] " + BuildInfo.pack_error)

	# Only the bar is conditional; the version stamp shares the stack and should
	# survive a project that has the updater turned off.
	_update_bar.visible = _config.show_update_bar and _config.updates_enabled()
	_refresh_update_ui()
	_screen_built = true

	# Before the screen's own _launcher_ready(), which may move it. Not when the game's
	# hooks have given focus to something of their own: a menu they built, say.
	if get_viewport().gui_get_focus_owner() == null:
		_grab_home_focus()
	if _screen_has("_launcher_ready"):
		_screen.call("_launcher_ready", self)
	_screen_told = true
	_tell_screen_refreshed()

	# Said once per run: a tester who chose a build must not take the app's own build
	# they are looking at for the one they chose. After the menu's focus, which the
	# dialog takes for itself.
	_selection_error = UpdateService.take_selection_error()
	if not _selection_error.is_empty():
		_explain_selection_error()

	# Not when an update has already got past checking. The launcher opens again
	# each time a game returns to it, and a check from RESTART_REQUIRED compares
	# against the build still mounted, so it would offer an update that is already
	# downloaded and staged as one to download again. The update button is not
	# guarded: from INSTALL_HANDOFF it still checks, after a cancelled installer.
	var past_checking := UpdateService.state in [
		UpdateService.State.RESTART_REQUIRED,
		UpdateService.State.INSTALL_HANDOFF,
		UpdateService.State.NEEDS_PERMISSION,
	]
	if _config.check_on_launch and _config.updates_enabled() and not past_checking:
		# Let the launcher paint before touching the network. In real time: a game that came
		# back here with Engine.time_scale at 0 would otherwise never check (#106).
		await get_tree().create_timer(0.4, true, false, true).timeout
		# The updater may have moved on meanwhile: a download that was under way as the
		# launcher opened, finished now, has staged an update that a check would offer to
		# download again (#145).
		if is_inside_tree() and not UpdateService.state in [UpdateService.State.RESTART_REQUIRED,
				UpdateService.State.INSTALL_HANDOFF, UpdateService.State.NEEDS_PERMISSION]:
			await UpdateService.check_for_updates()


## Handles Back, and follows a language change made while the launcher is
## showing. A screen's own nodes translate themselves, or are refilled by the
## screen; the parts refilled here are filled with tr() instead -- so a placeholder
## can be filled after translating -- and nothing else would ever refill them.
func _notification(what: int) -> void:
	# A press the window lost the focus during is let go of here, as Godot does a mouse's but
	# not a key's: its release must not act on a page put up meanwhile, and the next press
	# must not be held back. Disabling a button ends its press, sending button_up.
	if (what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT) and _screen_built:
		for button: BaseButton in [_overlay_primary, _overlay_secondary, _update_button]:
			if is_instance_valid(button) and not button.disabled:
				button.disabled = true
				button.disabled = false
		_dialog_presses.clear()
		_update_press_action = ""
	if what == NOTIFICATION_WM_GO_BACK_REQUEST:
		# Before _ready() there is no dialog to close, and _overlay is not set yet.
		if not _screen_built:
			return
		if _leaving:
			# Play is already on its way into the game; Back neither quits nor stops it.
			_hold_quit_for_this_back()
			return
		# In the tree, not just visible: a launcher kept hidden beside the game
		# can hold a dialog the player cannot see, which must not eat their Back.
		if _overlay_open and _overlay.is_visible_in_tree():
			_go_back_in_overlay()
			_hold_quit_for_this_back()
		elif get_tree().quit_on_go_back and _update_button.is_visible_in_tree() and UpdateService.is_busy():
			# Back would quit: a check or download under way is stopped first, as the
			# bar's Cancel does (#25), and the next Back quits. With the quit off,
			# the game handles Back, and may have a panel of its own to close.
			UpdateService.cancel()
			_hold_quit_for_this_back()
		else:
			back_requested.emit()
		return
	if what == NOTIFICATION_EXIT_TREE:
		# Leaving for the game, whose run must not end on one stray Back. Switched
		# off at runtime, not in project.godot: a content pack cannot change a
		# project setting. The game turns it back on in its own scene if it wants.
		get_tree().quit_on_go_back = false
		return
	if what == NOTIFICATION_PREDELETE:
		# A hooks script that extends Object is neither reference-counted nor in
		# the tree, so nothing else would ever free it.
		if is_instance_valid(_hooks) and not (_hooks is RefCounted) and not (_hooks is Node):
			_hooks.free()
		for node in _detached:
			if is_instance_valid(node) and not node.is_inside_tree():
				node.free()
		return
	if what != NOTIFICATION_TRANSLATION_CHANGED or not _screen_built:
		return
	_refresh_update_ui()
	if _overlay_open and _overlay_resay.is_valid():
		_resaying = true
		_overlay_resay.call()
		_resaying = false


# ---------------------------------------------------------------------------
# The game's own code, and its languages
# ---------------------------------------------------------------------------

## Runs _launcher_opening(launcher) from [constant HOOKS_PATH], if the game has
## that file, before anything is built.
##
## Its own file rather than a method on the config. A script that fails to parse
## cannot be loaded, and as the config's script that would cost the whole config:
## BuildInfo falls back to defaults with no update_repo, the updater turns off,
## and players who installed the broken content could never receive its fix.
## Here a broken file costs only the hooks, and the next content update can
## repair it.
##
## The file ships in content packs like any other game script, and it is this
## launcher -- the pack's -- that runs it, so it works the same on every binary.
func _run_opening_hook() -> void:
	if not ResourceLoader.exists(HOOKS_PATH):
		return
	# A build chosen in the launcher (#118, #119) that has no hooks file must not run the
	# app's own copy, nor must a content update that deleted the file, in a game that turns
	# LauncherConfig.hide_deleted_files on (#120). BuildInfo hides
	# that copy, but on Android a path looked up directly still reaches it; BuildInfo knows
	# which files the running build ships. By name: an older binary has no such method. One
	# from before launcher 2.26.0 has, but answers for a chosen build only: after an update
	# that deleted the file, it goes on running the app's copy.
	if not _active_build_has(HOOKS_PATH):
		return
	var script := load(HOOKS_PATH) as Script
	if script == null or not script.can_instantiate():
		push_warning("[Launcher] %s could not be loaded; carrying on without it." % HOOKS_PATH)
		return
	# Godot 4.7 can crash a debug build outright on new() when _init() needs
	# arguments, rather than reporting it, so it is checked rather than tried.
	for method: Dictionary in script.get_script_method_list():
		if method.name == "_init" and method.args.size() > method.default_args.size():
			push_warning("[Launcher] %s could not be instantiated: its _init() needs arguments; carrying on without it." % HOOKS_PATH)
			return
	_hooks = script.new()
	if _hooks == null:
		push_warning("[Launcher] %s could not be instantiated; carrying on without it." % HOOKS_PATH)
		return
	if _hooks is Node:
		# Freed with the launcher, instead of leaking once the scene changes.
		add_child(_hooks)
	if _hooks.has_method("_launcher_opening"):
		_hooks.call("_launcher_opening", self)


## Registers a game's translation catalogs -- .po, .mo or imported .translation
## files, or folders holding them directly -- as res:// has them now, a mounted
## content pack included. Call it from _launcher_opening() in [constant HOOKS_PATH].
##
## Project Settings → Localization cannot do this. The engine reads that list
## from the installed binary before any pack is mounted, so a corrected string
## or a new language shipped as a content update never takes effect there. A
## catalog already registered that way at the same path is replaced by the copy
## read here. One left at another path is not, and which of the two Godot then
## uses depends on the order they were registered in and on how closely each
## matches the locale, so the stale one can win.
func register_translations(paths: PackedStringArray) -> void:
	for path in _catalog_files(paths):
		if _registered_catalogs.has(path):
			continue
		# CACHE_MODE_IGNORE because a catalog the engine registered at startup is
		# cached under this same path, and a plain load() hands back that copy --
		# the binary's -- instead of reading the pack's.
		var catalog := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as Translation
		if catalog == null:
			push_warning("[Launcher] %s is not a translation catalog; skipped." % path)
			continue
		for registered in TranslationServer.get_translations():
			if registered.resource_path == path:
				TranslationServer.remove_translation(registered)
		TranslationServer.add_translation(catalog)
		_registered_catalogs[path] = true


## [param paths] with each folder replaced by the catalogs directly inside it.
static func _catalog_files(paths: PackedStringArray) -> PackedStringArray:
	var files := PackedStringArray()
	for path in paths:
		if not DirAccess.dir_exists_absolute(path):
			files.append(path)
			continue
		# ResourceLoader rather than DirAccess, which in an exported game lists
		# the .remap and .import stand-ins instead of the files behind them.
		var entries := ResourceLoader.list_directory(path)
		entries.sort()
		var found := 0
		for entry in entries:
			if entry.get_extension().to_lower() in CATALOG_EXTENSIONS:
				files.append(path.path_join(entry))
				found += 1
		if found == 0:
			push_warning("[Launcher] %s holds no translation catalogs (subfolders are not searched)." % path)
	return files


# ---------------------------------------------------------------------------
# The screen
# ---------------------------------------------------------------------------

## The game's own screen, [member _screen_path], when it has one; otherwise the
## default. A game screen that cannot be used is reported, and the default shown in
## its place: whatever is wrong with it, the players still get their updates, so the
## next content update can put it right.
##
## A file rather than a config field, for the reason the hooks are: the config is
## the installed app build's, and one built before the field would ignore it. The
## file is read by the content pack's launcher, so a new screen reaches every player.
func _load_screen() -> Control:
	if ResourceLoader.exists(_screen_path) and _active_build_has(_screen_path):
		var screen := _instantiate_screen(_screen_path)
		if screen != null:
			return screen
	return (load(DEFAULT_SCREEN) as PackedScene).instantiate()


## Whether the build running ships [param path]. A build chosen in the launcher, or a
## content update, that has no screen of its own must not show the app's: BuildInfo hides
## that copy, but on Android a path looked up directly still reaches it. By name: an older
## binary has no such method, and hides nothing. See _run_opening_hook().
func _active_build_has(path: String) -> bool:
	return not BuildInfo.has_method("active_build_has") or BuildInfo.call("active_build_has", path)


func _instantiate_screen(path: String) -> Control:
	var packed := load(path) as PackedScene
	if packed == null or not packed.can_instantiate():
		_screen_problem("%s could not be loaded; showing the default screen." % path)
		return null
	var node := packed.instantiate()
	if not (node is Control):
		_screen_problem("%s has a %s at its root, which must be a Control; showing the default screen." % [path, node.get_class()])
		node.free()
		return null
	# A script that fails to parse leaves the root without one, and the screen with
	# none of what it does: Godot loads the scene all the same.
	var state := packed.get_state()
	for i in state.get_node_property_count(0):
		if state.get_node_property_name(0, i) == &"script" and node.get_script() == null:
			_screen_problem("%s: the script on its root could not be loaded; showing the default screen." % path)
			node.free()
			return null
	return node


## Finds the parts of the screen the launcher drives. A part is a node with the
## part's name marked Access as Unique Name (%), anywhere in the screen: in a scene
## the screen instances too, as the default screen's dialog is. Each is optional;
## see docs/SCREEN.md.
##
## Everything else on the screen is the screen's own business.
func _take_parts() -> void:
	_check_screen_version()
	_play_button = _part(_screen, "PlayButton")
	_quit_button = _part(_screen, "QuitButton")
	_update_bar = _part_or_stand_in(_screen, "UpdateBar", Control)
	_status_label = _part_or_stand_in(_screen, "StatusLabel", Label)
	_update_button = _part_or_stand_in(_screen, "UpdateButton", Button)
	_notes_button = _part_or_stand_in(_screen, "NotesButton", Button)
	_builds_button = _part_or_stand_in(_screen, "BuildsButton", Button)
	_progress = _part_or_stand_in(_screen, "UpdateProgress", ProgressBar)
	_version_label = _part_or_stand_in(_screen, "VersionLabel", Label)
	_take_dialog()
	# Once the dialog is known: it is what two of them are passed.
	_check_screen_hooks()


## The dialog's parts, from the screen's own %Dialog when it has all it needs, or
## from the launcher's default dialog added on top of the screen.
func _take_dialog() -> void:
	var dialog := _part(_screen, "Dialog") as Control
	if dialog != null:
		for part_name in DIALOG_PARTS:
			if _part(dialog, part_name) == null:
				_screen_problem("%%Dialog has no %%%s inside it, so the launcher's own dialog is shown instead." % part_name)
				dialog = null
				break
	if dialog == null:
		# Every %Dialog the screen has is out of sight, as the launcher would keep its
		# own between dialogs: one it does not use -- missing a part, of the wrong
		# class, or one of two -- left showing would sit over the screen and take
		# every tap.
		for rejected in _screen.find_children("Dialog", "", true, false):
			if rejected.is_unique_name_in_owner() and rejected.has_method("hide"):
				rejected.call("hide")
		dialog = _add_default_dialog()
	_overlay = dialog
	_overlay_title = _part(dialog, "DialogTitle")
	_overlay_body = _part(dialog, "DialogBody")
	_overlay_list = _part(dialog, "DialogList")
	_overlay_primary = _part(dialog, "DialogPrimary")
	_overlay_secondary = _part(dialog, "DialogSecondary")
	_overlay_dialog = _part_or_stand_in(dialog, "DialogFrame", Control)
	_overlay_scroll = _part_or_stand_in(dialog, "DialogScroll", ScrollContainer)
	# Out of the tree, so it is neither shown nor cleared away with the list's rows: in
	# the list is where a screen's author sees it in the editor.
	_row_template = _part(_screen, "DialogRow")
	if _row_template != null:
		_row_connections = _take_connections(_row_template)
		_row_template.get_parent().remove_child(_row_template)
		_row_template.unique_name_in_owner = false
		_detached.append(_row_template)
	# The screen's, as its row is, or the launcher's own dialog's when that is the one shown.
	_divider_template = _part(_screen, "DialogDivider")
	if _divider_template == null and not _screen.is_ancestor_of(dialog):
		_divider_template = _part(dialog, "DialogDivider")
	if _divider_template != null:
		_divider_connections = _take_connections(_divider_template)
		_divider_template.get_parent().remove_child(_divider_template)
		_divider_template.unique_name_in_owner = false
		_detached.append(_divider_template)
	_action_template = _part(_screen, "DialogRowAction")
	if _action_template != null:
		_action_connections = _take_connections(_action_template)
		_action_template.get_parent().remove_child(_action_template)
		_action_template.unique_name_in_owner = false
		_detached.append(_action_template)


## The launcher's own dialog, for a screen whose %Dialog it cannot use. On a layer of
## its own, above the screen: the screen neither lays it out, as a container at its
## root would, nor draws over it, as a CanvasLayer of its own would.
func _add_default_dialog() -> Control:
	var layer := CanvasLayer.new()
	layer.layer = DIALOG_LAYER
	# Hidden with the launcher, as it would be inside it: a CanvasLayer is drawn
	# whatever the visibility of the node it is under. Set now as well as on each
	# change, for a launcher that comes into the tree hidden.
	layer.visible = is_visible_in_tree()
	add_child(layer)
	visibility_changed.connect(func() -> void: layer.visible = is_visible_in_tree())
	# No theme reaches past a CanvasLayer, so the dialog is given the two it would have
	# had inside the screen, asked in the same order: the screen's own, then the
	# launcher's. Merged into one theme, an item the launcher's sets for a type would
	# win over one the screen's sets for all of them, such as its default font size.
	var holder := Control.new()
	holder.set_anchors_preset(Control.PRESET_FULL_RECT)
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(holder)
	_dialog_holder = holder
	var dialog := (load(DEFAULT_DIALOG) as PackedScene).instantiate() as Control
	holder.add_child(dialog)
	_style_default_dialog()
	# Again whenever the screen's theme changes, edited or replaced, or the launcher's,
	# which reaches the screen: the dialog's is made from both.
	_screen.theme_changed.connect(_queue_dialog_restyle)
	return dialog


## Themes the launcher's own dialog, made by _add_default_dialog(): under the
## launcher's theme, with the screen's own, to which the dialog's text styles are
## added where it has none. Asked first, its Label would otherwise answer for the
## title and the text. They are the launcher's, a theme_override's included.
func _style_default_dialog() -> void:
	_dialog_restyle_queued = false
	_dialog_holder.theme = theme
	var dialog := _dialog_holder.get_child(0) as Control
	dialog.theme = DefaultScreenScript.with_look_variations(_screen.theme, theme)


func _follow_theme_override() -> void:
	_restyle_queued = false
	theme = DefaultScreenScript.with_look_variations(_game_theme)


## Restyles the launcher once, at the end of the frame, however many changes the game
## makes to its theme in it: each restyle may copy the whole theme. Its own dialog
## follows, as the change reaches the screen.
func _queue_restyle() -> void:
	if not _restyle_queued:
		_restyle_queued = true
		_follow_theme_override.call_deferred()


## The same for the launcher's own dialog. Apart from _queue_restyle(): the
## launcher's restyle is what tells the screen, and so this, of a change.
func _queue_dialog_restyle() -> void:
	if not _dialog_restyle_queued:
		_dialog_restyle_queued = true
		_style_default_dialog.call_deferred()


## Takes the connections made in the editor from [param template], or from inside it,
## to nodes outside it off it, while it is still in the tree, and returns them, as
## [member _row_connections] holds them. Left on it, each duplicate() would log an error
## for every one, failing to find a path to a node outside the template.
func _take_connections(template: Node) -> Array:
	var taken: Array = []
	var nodes: Array[Node] = [template]
	nodes.append_array(template.find_children("*", "", true, false))
	for node in nodes:
		for found: Dictionary in node.get_signal_list():
			for connection: Dictionary in node.get_signal_connection_list(found.name):
				var target := (connection.callable as Callable).get_object() as Node
				if connection.flags & CONNECT_PERSIST and target != null \
						and target != template and not template.is_ancestor_of(target):
					taken.append([template.get_path_to(node), found.name, connection.callable, connection.flags])
	for connection: Array in taken:
		template.get_node(connection[0]).disconnect(connection[1], connection[2])
	return taken


## Gives [param copy] of a template the [param connections] taken off it.
func _give_connections(copy: Node, connections: Array) -> void:
	for connection: Array in connections:
		var node := copy.get_node_or_null(connection[0])
		if node != null and not node.is_connected(connection[1], connection[2]):
			node.connect(connection[1], connection[2], connection[3])


## The node in [param root] named [param part_name] and marked Access as Unique
## Name, or null; null too, reported, when it is not the class the part must be or
## the name is used twice. find_children() rather than %: a % path reaches only the
## unique names of the scene it is asked from, not those of the scenes inside it.
func _part(root: Node, part_name: String) -> Node:
	var found: Array[Node] = []
	for node in root.find_children(part_name, "", true, false):
		# Not one the screen has already freed, in its _ready(): it would be gone by
		# the next frame, and the launcher left driving nothing.
		if node.is_unique_name_in_owner() and not _is_going(node, root):
			found.append(node)
	if found.size() > 1:
		_screen_problem("%d nodes are called %%%s; the launcher drives none of them." % [found.size(), part_name])
		return null
	if found.is_empty():
		return null
	var wanted: String = PARTS[part_name]
	if not found[0].is_class(wanted):
		_screen_problem("%%%s is a %s, and must be a %s; the launcher does not drive it." % [part_name, found[0].get_class(), wanted])
		return null
	return found[0]


## Whether [param node], or what holds it below [param root], is queued for deletion.
func _is_going(node: Node, root: Node) -> bool:
	while node != null and node != root:
		if node.is_queued_for_deletion():
			return true
		node = node.get_parent()
	return false


## [method _part], or, when the screen has no such part, a node of class [param kind]
## kept out of the tree: filled like the part, never seen.
func _part_or_stand_in(root: Node, part_name: String, kind: Variant) -> Node:
	var node := _part(root, part_name)
	if node == null:
		node = kind.new()
		_detached.append(node)
	return node


## Reports a screen made for another version of its parts than this launcher drives.
## The screen is still shown, and every part that still fits still works: the report
## is for the game's developer, who reviews a launcher update before shipping it, and
## for CI, which fails on it (ci/check_launcher_screen.sh).
func _check_screen_version() -> void:
	if not _screen.has_meta(&"launcher_screen_version"):
		_screen_problem("%s does not say which version of the launcher's screen parts it was made for. Once it fits this launcher, set the metadata launcher_screen_version = %d on its root; see docs/SCREEN.md." % [_screen.scene_file_path, SCREEN_VERSION])
		return
	var meta: Variant = _screen.get_meta(&"launcher_screen_version")
	if typeof(meta) != TYPE_INT:
		_screen_problem("%s has a launcher_screen_version that is a %s, and must be an int: %d, once the screen fits this launcher. See docs/SCREEN.md." % [_screen.scene_file_path, type_string(typeof(meta)), SCREEN_VERSION])
		return
	var made_for: int = meta
	if made_for != SCREEN_VERSION:
		_screen_problem("%s was made for version %d of the launcher's screen parts, and this launcher drives version %d. See what changed in docs/SCREEN.md, adapt the screen, then set its launcher_screen_version to %d." % [_screen.scene_file_path, made_for, SCREEN_VERSION, SCREEN_VERSION])


## Takes note of the SCREEN_HOOKS the screen has. One that cannot take what the
## launcher passes it is reported and never called: called, it would only log a
## SCRIPT ERROR each time, and do nothing.
func _check_screen_hooks() -> void:
	for method: Dictionary in _screen.get_method_list():
		var hook: String = method.name
		if not SCREEN_HOOKS.has(hook) or _screen_hooks.has(hook):
			continue
		var passed: Array = []
		if not (SCREEN_HOOKS[hook] as String).ends_with("()"):
			passed.append(self if hook == "_launcher_ready" else _overlay)
		var most: int = method.args.size()
		var least: int = most - method.default_args.size()
		var takes: bool = passed.size() >= least and (passed.size() <= most or method.flags & METHOD_FLAG_VARARG)
		for i in mini(passed.size(), most):
			takes = takes and _takes(method.args[i], passed[i])
		_screen_hooks[hook] = takes
		if not takes:
			_screen_problem("%s() on the screen does not take what the launcher passes it, so the launcher does not call it: declare it as func %s. See docs/SCREEN.md." % [hook, SCREEN_HOOKS[hook]])


## Whether an argument declared as [param arg], from a method list, takes [param value].
func _takes(arg: Dictionary, value: Object) -> bool:
	if int(arg.type) == TYPE_NIL:
		return true
	if int(arg.type) != TYPE_OBJECT:
		return false
	var wanted := String(arg.class_name)
	if wanted.is_empty() or value.is_class(wanted):
		return true
	# A class of a script: by its class_name, or by its path when preloaded.
	var script := value.get_script() as Script
	while script != null:
		if wanted in [String(script.get_global_name()), script.resource_path]:
			return true
		script = script.get_base_script()
	return false


## Whether the screen has [param hook], one of SCREEN_HOOKS, for the launcher to call.
func _screen_has(hook: String) -> bool:
	return _screen_hooks.get(hook, false)


func _screen_problem(text: String) -> void:
	_screen_problems.append(text)
	push_error("[Launcher] Screen: " + text)


## Calls the screen's _launcher_refreshed(), if it has one: the parts have just been
## filled, and the screen has the last word on them.
func _tell_screen_refreshed() -> void:
	if _screen_told and _screen_has("_launcher_refreshed"):
		_screen.call("_launcher_refreshed")


## Runs the screen's [param method] and returns once it has finished, or after
## [param wait_msec] at the most, in real time. A method that does not await returns
## at once.
## [param then], if given, is called the moment the method returns, in the same frame.
## That is so even after the wait has given up on it: a [param then] that must not
## run late checks for itself, as _hide_closed_overlay() does.
func _wait_for_screen(method: String, args: Array, wait_msec: int, then := Callable()) -> void:
	if not _screen_has(method):
		return
	var finished := [false]
	_run_screen_method(method, args, finished, then)
	var deadline := Time.get_ticks_msec() + wait_msec
	while not finished[0] and Time.get_ticks_msec() < deadline and is_inside_tree():
		await get_tree().process_frame


func _run_screen_method(method: String, args: Array, finished: Array, then: Callable) -> void:
	await _screen.callv(method, args)
	finished[0] = true
	if then.is_valid():
		then.call()


## Runs [param action] for a part of the screen pressed, unless a dialog is open or
## Play is on its way into the game.
func _unless_busy(action: Callable) -> void:
	if not _overlay_open and not _leaving:
		action.call()


## Gives the keyboard's and gamepad's focus to where the screen starts: %PlayButton
## when it is shown and can take it, else the first control that can, in the scene's
## order, outside the dialog. On the default screen that is the menu's first button.
func _grab_home_focus() -> void:
	var home: Control = _play_button
	if home == null or not home.is_visible_in_tree() or home.focus_mode != Control.FOCUS_ALL \
			or _play_button.disabled:
		home = _home_focus(_screen)
	if home != null:
		home.grab_focus()


func _home_focus(node: Node) -> Control:
	for child in node.get_children():
		if child == _overlay or (child is CanvasItem and not (child as CanvasItem).visible) \
				or (child is CanvasLayer and not (child as CanvasLayer).visible):
			continue
		if child is Control and (child as Control).focus_mode == Control.FOCUS_ALL \
				and not (child is BaseButton and (child as BaseButton).disabled):
			return child
		var inside := _home_focus(child)
		if inside != null:
			return inside
	return null


# ---------------------------------------------------------------------------
# Menu actions
# ---------------------------------------------------------------------------

func _on_play_pressed() -> void:
	if _leaving:
		return
	# Asked before emitting: a one-shot connection -- which is what
	# `await launcher.play_requested` makes -- is dropped during the emission.
	var answered := not play_requested.get_connections().is_empty()
	play_requested.emit()
	if not is_inside_tree():
		# A listener has already left for the game itself, changing scene from
		# play_requested; there is no launcher left to fade or to change from.
		return
	if _config.play_scene.is_empty():
		# A game listening to play_requested has taken Play over; only Play that
		# nothing answers explains itself.
		if not answered:
			_explain_play()
		return
	_leaving = true
	# Up before the screen's way out, clear until the fade: from here nothing on the
	# screen answers a tap or a key, which could open a dialog or start a download
	# on the way into the game.
	var layer := _put_up_veil()
	# The screen's own way out first -- the menu sliding away, a logo shrinking --
	# then the fade, which covers whatever it leaves on screen.
	await _wait_for_screen("_launcher_leaving", [], LEAVING_WAIT_MSEC)
	if not is_inside_tree():
		return
	await _fade_into(layer, _config.play_scene, _play_fade_seconds())


## LauncherConfig.play_fade_seconds, read by name: the config is the installed
## app build's, and one from before the field has no such member.
func _play_fade_seconds() -> float:
	if "play_fade_seconds" in _config:
		return maxf(0.0, float(_config.get("play_fade_seconds")))
	return DEFAULT_PLAY_FADE_SECONDS


## A veil over the whole launcher, clear, on a [CanvasLayer] of its own: it takes
## the mouse, and the keyboard's focus with nowhere to move it. With nothing
## focused, Tab would focus the menu again for Enter to press.
func _put_up_veil() -> CanvasLayer:
	var layer := CanvasLayer.new()
	layer.layer = VEIL_LAYER
	# A game that pauses its tree as it starts must not leave the veil up.
	layer.process_mode = Node.PROCESS_MODE_ALWAYS
	var veil := LauncherVeil.new()
	veil.color = Color(_config.background_color, 0.0)
	veil.set_anchors_preset(Control.PRESET_FULL_RECT)
	veil.mouse_filter = Control.MOUSE_FILTER_STOP
	veil.focus_mode = Control.FOCUS_ALL
	for side: Side in [SIDE_LEFT, SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]:
		veil.set_focus_neighbor(side, ^".")
	veil.focus_next = ^"."
	veil.focus_previous = ^"."
	layer.add_child(veil)
	add_child(layer)
	veil.grab_focus()
	return layer


## Fades the launcher out to background_color under the veil on [param layer], loads
## [param scene] under that colour, then fades the colour away over the game (#27).
## A cut from the launcher's moving background straight to the game's first frame
## is the first thing a player sees of the game proper.
##
## The veil is the launcher's own child while it fades in, so a game that changes
## scene later, during the fade, takes it down with the launcher; one that changes
## scene straight from play_requested never gets one (see _on_play_pressed()).
## Only once the fade is done does it move to the root, where it outlives the
## scene change: the frame between the two scenes then shows the veil rather than
## the project's clear colour, which is the game's own setting and may be any
## colour.
func _fade_into(layer: CanvasLayer, scene: String, seconds: float) -> void:
	var veil := layer.get_child(0) as LauncherVeil
	if seconds <= 0.0:
		_change_to(scene)
		if not _leaving:
			# Not loaded: the launcher is the player's again.
			layer.free()
		return

	# In real time: a game that came back here with Engine.time_scale at 0 would
	# otherwise never get past the fade.
	var fade_out := create_tween().set_ignore_time_scale()
	fade_out.tween_property(veil, "color:a", 1.0, seconds)
	await fade_out.finished

	layer.reparent(get_tree().root)
	veil.mouse_filter = Control.MOUSE_FILTER_IGNORE
	veil.focus_mode = Control.FOCUS_NONE
	veil.lift(seconds)
	_change_to(scene)


## Loads [param scene], or, when it cannot be loaded, leaves the launcher usable:
## the error is in the log, and Play can be pressed again.
func _change_to(scene: String) -> void:
	if get_tree().change_scene_to_file(scene) != OK:
		_leaving = false
		# Focus left with the veil; a keyboard or gamepad needs somewhere to start.
		_grab_home_focus()


func _explain_play() -> void:
	_show_overlay(
		tr("Not wired up yet"),
		tr("This is where the game starts. Set play_scene in the launcher config, or connect the launcher's play_requested signal to take over."),
		tr("OK"), Callable(self, "_hide_overlay"), "", _explain_play)


func _on_quit_pressed() -> void:
	get_tree().quit()


## Notes what the update button offers as a press of it begins (#144).
func _on_update_button_down() -> void:
	_update_press_action = _update_action()


## A press of the update button does what the button offered when the press under way went
## down, or nothing: a check that ends while it is held must not turn Cancel, or Check for
## updates, into a download nobody asked for (#144). Nor a shortcut pressed meanwhile, which
## Godot sends as a press of its own: the gesture's release would come after it. With no
## press under way, as for one made by code, it does what the button offers now.
func _on_update_button_pressed() -> void:
	if not _update_press_action.is_empty() and _update_press_action != _update_action():
		return
	_unless_busy(_on_update_pressed)


## Ends the press under way, released, slid off or interrupted: Godot sends button_up after
## the release's pressed, and alone for one that never presses.
func _on_update_button_up() -> void:
	_update_press_action = ""


## What a press of the update button does with the updater as it is now: "cancel",
## "check", "restart", "install", "releases", or "download:<state>:<version>", saying which
## update. _on_update_pressed() acts on it.
func _update_action() -> String:
	if UpdateService.is_busy():
		return "cancel"
	match UpdateService.state:
		UpdateService.State.CONTENT_READY, UpdateService.State.BINARY_READY:
			return "download:%d:%d" % [UpdateService.state, UpdateService.pending_version]
		UpdateService.State.NEEDS_PERMISSION:
			return "install"
		UpdateService.State.RESTART_REQUIRED:
			return "restart"
		UpdateService.State.UNAVAILABLE when UpdateService.manual_download_needed:
			return "releases"
	return "check"


## The update button is the single entry point: it checks, then downloads, then
## restarts, depending on where the updater currently is -- and while it is busy,
## cancels.
func _on_update_pressed() -> void:
	match _update_action().get_slice(":", 0):
		"cancel":
			UpdateService.cancel()
		"download":
			await _prompt_update()
		"install":
			await UpdateService.retry_install()
		"restart":
			_prompt_restart()
		"releases":
			if not UpdateService.open_releases_page():
				await UpdateService.check_for_updates()
		_:
			await UpdateService.check_for_updates()


# ---------------------------------------------------------------------------
# Update UI
# ---------------------------------------------------------------------------

func _on_update_state_changed(_new_state: int) -> void:
	_refresh_update_ui()

	match UpdateService.state:
		UpdateService.State.RESTART_REQUIRED:
			_prompt_restart()
		UpdateService.State.INSTALL_HANDOFF:
			_explain_install_handoff()
		_:
			pass


func _explain_install_handoff() -> void:
	_show_overlay(tr("Installing"), _install_handoff_text(BuildInfo.is_android()), tr("OK"),
		Callable(self, "_hide_overlay"), "", _explain_install_handoff)


## What the system installer is about to do. On Android a branch's app is installed beside
## this one (#137), and the player opens it.
func _install_handoff_text(android: bool) -> String:
	var app_switch := UpdateService.pending_app_switch()
	if android and bool(app_switch.get("other_app", false)):
		return tr("Confirm the install in the system installer. It installs the %s app beside this one: open it once the install finishes to play that build.") % _app_name(str(app_switch["branch"]))
	return tr("Confirm the update in the system installer. The game will reopen on the new version once the install finishes.")


## Fills the update bar's parts in from where the updater is, then gives the screen
## the last word on them.
func _refresh_update_ui() -> void:
	_fill_update_parts()
	_tell_screen_refreshed()


func _fill_update_parts() -> void:
	_status_label.text = UpdateService.status_text()
	# Pinning or following the running build changes how it is described.
	_version_label.text = UpdateService.display_version()

	_progress.visible = UpdateService.state == UpdateService.State.DOWNLOADING

	# A fresh install that has never reached the network has no notes to show,
	# and a button that only opens "nothing recorded yet" is worse than no button.
	#
	# has_notes(), not full_changelog().is_empty(): the latter counts entries the
	# dialog then skips for having no changes, which is exactly what a release of
	# nothing but chore commits produces.
	_notes_button.visible = UpdateService.has_notes()
	# Set from code, not left to the scene's own literal, so that every string the
	# launcher owns reaches a translator through a tr() call -- which is what lets
	# ci/make_pot.py find them all by reading the scripts alone, with no list of
	# scene properties to keep in step.
	_set_text(_notes_button, tr("What's new"))
	# Only where the game publishes a catalog and this app build can mount what is
	# chosen from it. Shown while busy too: switching stops a check or download first,
	# and a button that came and went with every check would only confuse.
	_builds_button.visible = UpdateService.can_choose_builds()
	_set_text(_builds_button, tr("Builds"))

	if UpdateService.is_busy():
		# Never a disabled button with no way out: busy, it stops the check or
		# download (#25). The status line says what is under way.
		_set_text(_update_button, tr("Cancel"))
		return

	match UpdateService.state:
		UpdateService.State.BINARY_READY:
			_set_text(_update_button, tr("Update app"))
		UpdateService.State.CONTENT_READY:
			_set_text(_update_button, tr("Download update"))
		UpdateService.State.NEEDS_PERMISSION:
			_set_text(_update_button, tr("Install"))
		UpdateService.State.RESTART_REQUIRED:
			_set_text(_update_button, tr("Restart"))
		UpdateService.State.UNAVAILABLE when UpdateService.manual_download_needed:
			_set_text(_update_button, tr("Open releases page"))
		_:
			_set_text(_update_button, tr("Check for updates"))


func _on_progress_changed(downloaded: int, total: int) -> void:
	if total > 0:
		_progress.max_value = total
		_progress.value = downloaded
		_status_label.text = tr("Downloading… %s of %s") % [
			_format_bytes(downloaded), _format_bytes(total)]
	else:
		# No Content-Length: show motion without a bogus percentage.
		_progress.max_value = 1
		_progress.value = 0
		_status_label.text = tr("Downloading… %s") % _format_bytes(downloaded)
	_tell_screen_refreshed()


## Sets the text of a button part that has one: a TextureButton has none, and keeps
## what its screen gave it.
func _set_text(button: BaseButton, text: String) -> void:
	if "text" in button:
		button.set("text", text)


## Shows what the update actually contains before spending a download on it.
func _prompt_update() -> void:
	# Nothing worth reading; don't make anyone dismiss an empty dialog. Unless the update
	# is another app, with saves of its own, which is never installed unsaid (#137).
	if UpdateService.pending_notes_text().is_empty() \
			and not bool(UpdateService.pending_app_switch().get("other_app", false)):
		await UpdateService.apply_pending_update()
		return
	_say_update_prompt()


## Apart from _prompt_update() so that saying it again in another language can
## never take the branch above, which starts the download.
func _say_update_prompt() -> void:
	var notes := UpdateService.pending_notes_text()
	var is_binary := UpdateService.state == UpdateService.State.BINARY_READY
	var size := _format_bytes(UpdateService.pending_download_size())
	var summary := (tr("New app build · %s") if is_binary else tr("Content update · %s")) % size
	if not UpdateService.pending_branch().is_empty():
		summary = tr("Build on %s · %s") % [UpdateService.pending_branch(), size]
	var lines := PackedStringArray([summary])
	# The branch's newest build needs another app build, which is another app (#137).
	var app_switch := UpdateService.pending_app_switch()
	if bool(app_switch.get("other_app", false)):
		lines.append(_other_app_line(str(app_switch["branch"])))
	if not notes.is_empty():
		lines.append(notes)

	_show_overlay(
		tr("What's new in v%s") % UpdateService.manifest.get("version_name", "?"),
		"\n\n".join(lines),
		tr("Update now") if is_binary else tr("Download"),
		Callable(self, "_do_apply"),
		tr("Later"), _say_update_prompt)


func _do_apply() -> void:
	await UpdateService.apply_pending_update()


func _prompt_restart() -> void:
	var title := tr("Update ready")
	var body := tr("The update is downloaded. The game needs to restart to finish applying it.")
	match UpdateService.pending_switch():
		"switch":
			title = tr("Build ready")
			body = tr("%s is downloaded. The game needs to restart to run it.") % UpdateService.next_launch_label()
		"return":
			if UpdateService.default_is_own_stream():
				title = tr("Default build ready")
				body = tr("The game runs its default build again once it restarts.")
			else:
				# A branch build that followed its own branch: its own build, not the default.
				title = tr("Build ready")
				body = tr("The game runs this app's own build again once it restarts.")
	if OS.has_feature("editor"):
		# The separator stays out of the msgid: a translator should not have to
		# carry leading newlines through their file to keep the layout.
		body += "\n\n" + tr("Running from the editor: stop and play the project again.")
	_show_overlay(title, body, tr("Restart now"), Callable(self, "_do_restart"),
		tr("Later"), _prompt_restart)


func _do_restart() -> void:
	if UpdateService.restart_app():
		return
	_explain_manual_restart()


func _explain_manual_restart() -> void:
	_show_overlay(
		tr("Restart needed"),
		tr("Close the game and open it again to finish the update."),
		tr("OK"), Callable(self, "_hide_overlay"), "", _explain_manual_restart)


# ---------------------------------------------------------------------------
# Builds
# ---------------------------------------------------------------------------

## Opens the Builds dialog, where a tester switches the build this app runs to another
## from the game's build catalog: another branch's, or an older one (#118, #119).
## Fetches the catalog each time it opens, so the list is current; offline,
## UpdateService falls back to the copy it kept.
func _show_builds() -> void:
	_builds_serial += 1
	var serial := _builds_serial
	_builds_fetch = {}
	_builds_view = {"page": "fetching"}
	_say_builds()
	var fetched: Dictionary = await UpdateService.fetch_catalog()
	# Closed, or opened again, while the catalog was on its way.
	if serial != _builds_serial or not _builds_showing:
		return
	_builds_fetch = fetched
	_go_builds({"page": "branches"})


## Says the Builds dialog's current page: on opening, on each move between pages, and
## again on a language change.
func _say_builds() -> void:
	match str(_builds_view.get("page", "")):
		"fetching":
			_show_overlay(tr("Builds"), tr("Loading the list of builds…"), tr("Close"),
				Callable(self, "_hide_overlay"), "", _say_builds)
		"branches":
			_say_branches()
		"builds":
			_say_branch_builds()
		"confirm":
			_say_confirm()
		"kept":
			_say_kept_builds()
	_builds_showing = true
	# One width for every page, so Back stays where it was from one page to the next.
	_overlay_wanted_width = maxf(_overlay_width, OVERLAY_LIST_WIDTH)
	_fit_overlay()


## Moves the Builds dialog to [param view]. A confirmation of a switch starts reading
## the build's manifest, to say what it downloads, and whether it can run here at all.
func _go_builds(view: Dictionary) -> void:
	_builds_view = view
	var kind := str(view.get("kind", ""))
	if view.get("page") == "confirm" and kind in ["follow", "pin"] and not view.has("inspect") \
			and str((view["build"] as Dictionary).get("tag", "")) != UpdateService.chosen_tag():
		view["inspect"] = {}
		_inspect_build(view)
	# Install latest on the app's own stream offers what an update check finds (#143).
	if view.get("page") == "confirm" and kind == "update" and not view.has("check"):
		view["check"] = {}
		_check_stream(view)
	# The kept builds' page acts on one press, so it waits as a confirmation does: a
	# double-click on its row must not land on a limit.
	if view.get("page") in ["confirm", "kept"] and not view.has("armed"):
		_delay_confirm(view)
	_say_builds()


func _inspect_build(view: Dictionary) -> void:
	var result: Dictionary = await _inspector.call(view["build"])
	view["inspect"] = result
	if not _still_showing(view):
		return
	# For another app build the button becomes Open release page: a new page, which waits
	# its moment as a new page does, and a press meant for Switch must not open a browser
	# instead. Back says nothing new.
	var other_app := bool(result.get("ok", false)) and int(result.get("app_build", 0)) != BuildInfo.binary_version \
			and not bool(result.get("app_switch", false))
	var on_primary := get_viewport().gui_get_focus_owner() == _overlay_primary
	if other_app:
		_delay_confirm(view)
	_resay_builds(view)
	if other_app and on_primary and _overlay_secondary.visible:
		_overlay_secondary.grab_focus()


## Runs the update check the confirmation of Install latest on the app's own stream offers
## what it finds from (#143), unless the last one offers an update still: the bar's own,
## which the page then offers. A check under way already is waited for; a download under
## way is not stopped to check, which the page asks first.
func _check_stream(view: Dictionary) -> void:
	var outcome := "busy"
	if not UpdateService.is_busy() or UpdateService.is_checking_stream():
		if UpdateService.is_checking_stream():
			await UpdateService.check_completed
		# Never from a restart due: a check would offer what is downloaded already once more.
		elif not UpdateService.stream_update_offered() and UpdateService.state != UpdateService.State.RESTART_REQUIRED:
			await _stream_checker.call()
		outcome = _stream_outcome()
	view["check"] = {"outcome": outcome,
		"version": UpdateService.pending_version if outcome == "offer" else 0}
	if not _still_showing(view):
		return
	# The page says something else now: it waits its moment, as a new page does, and a
	# press meant for Install must not open a browser, nor try again, instead.
	var on_primary := get_viewport().gui_get_focus_owner() == _overlay_primary
	_delay_confirm(view)
	_resay_builds(view)
	if outcome != "offer" and on_primary and _overlay_secondary.visible:
		_overlay_secondary.grab_focus()


## What the update check of the app's own stream came to, as its confirmation says it.
func _stream_outcome() -> String:
	if UpdateService.stream_update_offered():
		return "offer"
	match UpdateService.state:
		UpdateService.State.UP_TO_DATE:
			return "current"
		UpdateService.State.FAILED:
			return "failed"
		UpdateService.State.UNAVAILABLE:
			return "manual" if UpdateService.manual_download_needed else "other"
	return "other"


## Keeps [param view], a confirmation, from being confirmed until it has been in front of
## the player for a moment. Real time: a game's time scale does not stretch it.
func _delay_confirm(view: Dictionary) -> void:
	view["armed"] = _confirm_delay_msec <= 0
	# A timer for an earlier delay of the same page must not end this one.
	view["arm_token"] = int(view.get("arm_token", 0)) + 1
	if not view["armed"]:
		get_tree().create_timer(_confirm_delay_msec / 1000.0, true, false, true).timeout.connect(
			_arm_confirm.bind(view, int(view["arm_token"])))


## Lets [param view] be confirmed, if [param token] is still its latest delay.
func _arm_confirm(view: Dictionary, token: int) -> void:
	if int(view.get("arm_token", 0)) != token:
		return
	view["armed"] = true
	_resay_builds(view)


## Whether the Builds dialog still shows [param view]: not left, closed or opened again
## since, nor the launcher gone from the screen.
func _still_showing(view: Dictionary) -> bool:
	return is_same(view, _builds_view) and _builds_showing and is_inside_tree()


## Says the Builds dialog's page again as for a language change, so the player keeps
## their place, if it still shows [param view].
func _resay_builds(view: Dictionary) -> void:
	if not _still_showing(view):
		return
	_resaying = true
	_say_builds()
	_resaying = false


## The catalog's branches, the default first, and what is running now.
func _say_branches() -> void:
	var lines := PackedStringArray()
	var listed := bool(_builds_fetch.get("ok", false))
	var error := str(_builds_fetch.get("error", ""))
	if not listed:
		lines.append(tr("The list of builds could not be loaded: %s") % error)
	elif bool(_builds_fetch.get("cached", false)):
		lines.append(tr("Showing the list from the last time it loaded. It could not be refreshed: %s") % error)
	lines.append(_running_text(listed))
	# Not offered where it changes nothing; where it cannot be done, said instead (#132).
	var can_return := UpdateService.can_return_to_default()
	if can_return and not UpdateService.default_unavailable_reason().is_empty():
		can_return = false
		lines.append(UpdateService.default_unavailable_reason())
	var items: Array = []
	if listed:
		for branch: Dictionary in UpdateService.catalog_branches:
			var branch_name := str(branch["name"])
			var marks := PackedStringArray()
			if bool(branch.get("default", false)):
				marks.append(tr("default"))
			if UpdateService.is_running_branch(branch):
				marks.append(tr("running"))
			# Its title or name, then on a line of its own what is in it (#138).
			var text := _with_marks(UpdateService.branch_title(branch), marks)
			var detail := UpdateService.branch_detail(branch)
			var item := {
				"id": branch_name,
				"text": text if detail.is_empty() else text + "\n" + detail,
				"action": _go_builds.bind({"page": "builds", "branch": branch_name}),
			}
			if UpdateService.shows_install_latest():
				item["aside"] = _install_latest_item(branch)
			items.append(item)
	# Offline too: the limit needs no list.
	if UpdateService.can_keep_builds():
		# A setting, set apart from the branches (#138).
		if not items.is_empty() and UpdateService.shows_builds_divider():
			items.append({"divider": true})
		items.append({
			"id": FOCUS_KEPT_BUILDS,
			"text": _with_marks(tr("Kept on this device"),
				PackedStringArray([_kept_limit_text(UpdateService.kept_builds_limit())])),
			"action": _go_builds.bind({"page": "kept"}),
		})
	_show_overlay(tr("Builds"), "\n\n".join(lines), tr("Close"), Callable(self, "_hide_overlay"),
		tr("Return to default build") if can_return else "", _say_builds)
	if can_return:
		_overlay_secondary_action = _go_builds.bind(_return_view("branches"))
	var focus := str(_builds_view.get("focus", ""))
	_fill_overlay_list(items, focus)
	if focus == FOCUS_RETURN and can_return and not _resaying:
		_overlay_secondary.grab_focus()


## The confirmation of a return to the default branch, opened from the page [param from]:
## on an app whose own stream that branch is, ending the choice; on a branch build,
## following the branch's newest build, which is read, and downloaded unless kept on the
## device, as any is (#132).
func _return_view(from: String) -> Dictionary:
	if UpdateService.default_is_own_stream():
		return {"page": "confirm", "kind": "return", "from": from}
	return {"page": "confirm", "kind": "follow", "return": true, "from": from, "row": "follow",
		"branch": UpdateService.default_branch(), "build": UpdateService.default_build()}


## The Install latest button beside [param branch]'s row (#143), or what keeps it from
## being pressed: its newest build running, or the restart due running it.
func _install_latest_item(branch: Dictionary) -> Dictionary:
	var text := tr("Install latest")
	var state := UpdateService.install_latest_state(branch)
	match state:
		"running":
			text = tr("Latest running")
		"next":
			# TRANSLATORS: on the Install latest button, when the restart due runs that build.
			text = tr("After restart")
		"restart":
			# TRANSLATORS: on the Install latest button, when nothing can be installed before the restart due.
			text = tr("Restart first")
		"busy":
			# TRANSLATORS: on the Install latest button, while that build downloads.
			text = tr("Downloading…")
	return {
		"id": FOCUS_INSTALL + str(branch["name"]),
		"text": text,
		"disabled": not state.is_empty(),
		"action": _go_builds.bind(_install_latest_view(branch)),
	}


## The confirmation Install latest opens for [param branch] (#143), whose Back lands on that
## button again. Its newest build, followed as Follow the latest on its page does. On the
## app's own stream that is going back to it, or with nothing chosen, its usual update.
func _install_latest_view(branch: Dictionary) -> Dictionary:
	var branch_name := str(branch["name"])
	var back := FOCUS_INSTALL + branch_name
	var builds: Array = branch.get("builds", [])
	if branch_name == UpdateService.own_stream_branch():
		if UpdateService.chosen_tag().is_empty() and UpdateService.pending_switch().is_empty():
			return {"page": "confirm", "kind": "update", "from": "branches", "back_focus": back,
				"branch": branch_name, "build": builds[0] if not builds.is_empty() else {}}
		return {"page": "confirm", "kind": "return", "install": true, "from": "branches", "back_focus": back,
			"branch": branch_name}
	return {"page": "confirm", "kind": "follow", "install": true, "from": "branches", "back_focus": back,
		"branch": branch_name, "build": builds[0] if not builds.is_empty() else {}, "row": "follow"}


## What runs now, and what a restart that is due will change.
func _running_text(listed: bool) -> String:
	var running := UpdateService.running_build_label()
	var branch := UpdateService.running_branch()
	var text := ""
	# With nothing chosen, the app follows its own stream.
	if UpdateService.chosen_tag().is_empty() or UpdateService.chosen_follows_latest():
		text = tr("Running %s from %s, following its latest build.") % [running, branch]
	else:
		text = tr("Running %s from %s, pinned to it.") % [running, branch]
	# Not of a release app's own stream, which updates without the catalog.
	if listed and not UpdateService.running_branch_listed() \
			and not (UpdateService.chosen_tag().is_empty() and UpdateService.default_is_own_stream()):
		text += " " + tr("%s is not in the build catalog.") % branch
	match UpdateService.pending_switch():
		"switch":
			text += "\n" + tr("After a restart: %s.") % UpdateService.next_launch_label()
		"return":
			text += "\n" + (tr("After a restart: the default build.") if UpdateService.default_is_own_stream()
				else tr("After a restart: this app's own build."))
	return text


## One branch's builds, newest first, after the choice to follow whichever is newest.
func _say_branch_builds() -> void:
	var branch_name := str(_builds_view.get("branch", ""))
	var branch := _listed_branch(branch_name)
	var builds: Array = branch.get("builds", [])
	# Following the app's own stream, the default branch on a release app and its own branch
	# on a branch build, is returning to that stream, not a choice of build.
	var own := branch_name == UpdateService.own_stream_branch()
	# Titled by the catalog, with its name under the title (#138).
	var title := UpdateService.branch_title(branch) if not branch.is_empty() else branch_name
	var lines := PackedStringArray()
	if title != branch_name:
		# TRANSLATORS: under a branch's title in the Builds dialog: its name in the repository.
		lines.append(tr("Branch %s.") % branch_name)
	if own:
		lines.append(tr("The builds this app updates to by itself."))
	if builds.is_empty():
		# A page opened from a list read since.
		lines.append(tr("Nothing is published here yet."))
	else:
		lines.append(tr("Following the latest takes each new build as an update. Choosing a build pins the game to it."))
	var items: Array = []
	if not builds.is_empty():
		var state := UpdateService.follow_state(branch)
		var text := tr("Follow the latest on %s") % branch_name
		if state == "current":
			text = tr("Following the latest on %s") % branch_name
		elif state == "next":
			text = _with_marks(text, PackedStringArray([tr("after restart")]))
		items.append({
			"id": "follow",
			"text": text,
			"disabled": not state.is_empty(),
			"action": _go_builds.bind(
				{"page": "confirm", "kind": "return", "from": "builds", "branch": branch_name} if own
				else {"page": "confirm", "kind": "follow", "branch": branch_name, "build": builds[0], "row": "follow"}),
		})
	for index in builds.size():
		var build: Dictionary = builds[index]
		var tag := str(build["tag"])
		items.append({
			"id": tag,
			"text": _with_marks(UpdateService.build_label(build, builds),
				UpdateService.build_markers(branch, build, index)),
			"disabled": not UpdateService.pinned_state(branch, build).is_empty(),
			"action": _go_builds.bind({"page": "confirm", "kind": "pin", "branch": branch_name, "build": build, "row": tag}),
		})
	_show_overlay(title, "\n\n".join(lines), tr("Close"), Callable(self, "_hide_overlay"),
		tr("Back"), _say_builds)
	_overlay_secondary_action = _go_builds.bind({"page": "branches", "focus": branch_name})
	_overlay_back = _overlay_secondary_action
	_fill_overlay_list(items, str(_builds_view.get("focus", "")))


## How many builds the game keeps on this device once it has switched away from them, so
## switching back needs no download (#133). A choice applies at once and stays on the page:
## nothing goes before the next launch, so another press undoes it. Its rows wait a moment
## once the page opens, as a confirmation's button does.
func _say_kept_builds() -> void:
	var limit := UpdateService.kept_builds_limit()
	var armed := bool(_builds_view.get("armed", true))
	var kept := UpdateService.kept_builds()
	var lines := PackedStringArray()
	lines.append(tr("Builds the game switches away from can stay on this device, so switching back to one needs no download. Past the limit, the one used longest ago goes first."))
	if kept.is_empty():
		lines.append(tr("None is kept now."))
	else:
		lines.append(tr_n("Kept now: %d build, %s.", "Kept now: %d builds, %s.", kept.size())
				% [kept.size(), _format_bytes(UpdateService.kept_builds_size())])
	lines.append(tr("A lower limit frees the space at the next launch. Your saves are not touched."))
	var choices: Array[int] = KEPT_BUILDS_CHOICES.duplicate()
	if not choices.has(limit):
		choices.append(limit)
		choices.sort()
	var items: Array = []
	for count in choices:
		items.append({
			"id": "keep-%d" % count,
			"text": _with_marks(_kept_choice_text(count),
				PackedStringArray([tr("current")]) if count == limit else PackedStringArray()),
			"disabled": count == limit or not armed,
			"action": _choose_kept_limit.bind(count),
		})
	_show_overlay(tr("Kept builds"), "\n\n".join(lines), tr("Close"), Callable(self, "_hide_overlay"),
		tr("Back"), _say_builds)
	_overlay_secondary_action = _go_builds.bind({"page": "branches", "focus": FOCUS_KEPT_BUILDS})
	_overlay_back = _overlay_secondary_action
	_fill_overlay_list(items, str(_builds_view.get("focus", "keep-%d" % limit)))


func _choose_kept_limit(count: int) -> void:
	UpdateService.set_kept_builds_limit(count)
	_go_builds({"page": "kept", "focus": "keep-%d" % count})


## [param limit], the builds kept on this device, as the branch list marks its row.
func _kept_limit_text(limit: int) -> String:
	if limit <= 0:
		return tr("none")
	return tr_n("up to %d build", "up to %d builds", limit) % limit


## A row of the kept builds' page: keeping [param count] builds.
func _kept_choice_text(count: int) -> String:
	if count <= 0:
		return tr("Keep none")
	return tr_n("Keep %d build", "Keep %d builds", count) % count


## What a switch, or a return to the default build, will do, before it does it.
func _say_confirm() -> void:
	var kind := str(_builds_view.get("kind", ""))
	var branch_name := str(_builds_view.get("branch", ""))
	var lines := PackedStringArray()
	var title := ""
	var primary := ""
	var action := Callable()
	# Back to the row this came from.
	var back := {"page": "builds", "branch": branch_name, "focus": str(_builds_view.get("row", "follow"))}
	if str(_builds_view.get("from", "")) == "branches":
		back = {"page": "branches", "focus": str(_builds_view.get("back_focus", FOCUS_RETURN))}
	if kind == "update":
		_say_stream_update(back)
		return
	if kind == "return":
		# Ending the choice: on a release app that is the default build; on a branch build,
		# reached by following its own branch, the app's own build, which is not (#132).
		var to_default := UpdateService.default_is_own_stream()
		title = tr("Return to the default build?") if to_default \
			else tr("Follow %s?") % UpdateService.own_stream_branch()
		lines.append(tr("The game goes back to the builds this app updates to by itself, and takes their updates again."))
		if not UpdateService.chosen_tag().is_empty():
			if UpdateService.is_default_older_than_running():
				lines.append(tr("It restarts to finish. The default build is older than the one running now. Your saves are not touched, but it may not read saves that a newer build made.") if to_default
					else tr("It restarts to finish. This app's own build is older than the one running now. Your saves are not touched, but it may not read saves that a newer build made."))
			else:
				lines.append(tr("It restarts to finish. Your saves are not touched."))
		primary = tr("Return") if to_default else tr("Follow")
		# Not _do_return() on a branch build: its Return to default build is a switch to the
		# default branch. Following its own branch is what choose_build() makes a return.
		action = Callable(self, "_do_return") if to_default \
			else _do_choose.bind(UpdateService.own_stream_branch(), {}, true)
		# From Install latest, with no chosen build running: nothing restarts, and the update
		# the stream's check then finds is the latest, offered as any is (#143).
		if bool(_builds_view.get("install", false)) and UpdateService.chosen_tag().is_empty():
			action = _do_return_then_install.bind(action, branch_name)
	else:
		var build: Dictionary = _builds_view.get("build", {})
		var build_name := UpdateService.build_name(build, _listed_branch(branch_name).get("builds", []))
		var running := str(build.get("tag", "")) == UpdateService.chosen_tag()
		var inspect: Dictionary = _builds_view.get("inspect", {})
		# A build that needs another app build, which this app can install (#137).
		var app_switch := bool(inspect.get("ok", false)) and bool(inspect.get("app_switch", false)) \
				and int(inspect.get("app_build", 0)) != BuildInfo.binary_version
		var other_app := app_switch and UpdateService.is_other_app(branch_name)
		if bool(inspect.get("refused", false)):
			# Its manifest answered, and the switch would refuse it for the same reason.
			_show_overlay(tr("Build not available"), str(inspect.get("error", "")),
				tr("Back"), _go_builds.bind(back), "", _say_builds)
			_overlay_back = _go_builds.bind(back)
			return
		if bool(inspect.get("ok", false)) and int(inspect.get("app_build", 0)) != BuildInfo.binary_version \
				and not app_switch:
			# Nothing to confirm: it cannot run on this app build. Its release page has it.
			_show_overlay(tr("Another app build needed"),
				tr("%s needs app build %d, and this is app build %d. Open its release page to get it.") % [
					build_name, int(inspect["app_build"]), BuildInfo.binary_version],
				tr("Open release page"), UpdateService.open_build_release_page.bind(build), tr("Back"), _say_builds)
			_overlay_secondary_action = _go_builds.bind(back)
			_overlay_back = _overlay_secondary_action
			_overlay_primary.disabled = not bool(_builds_view.get("armed", true))
			return
		if kind == "follow" and bool(_builds_view.get("return", false)):
			title = tr("Return to the default build?")
			lines.append(tr("The game follows %s, the default branch: it runs %s, the latest build there, and each update check offers the newest one there.") % [branch_name, build_name])
			primary = tr("Return")
		elif kind == "follow":
			# Install latest asks as Follow the latest does, for what it does (#143).
			var install := bool(_builds_view.get("install", false))
			title = (tr("Install the latest on %s?") if install else tr("Follow %s?")) % branch_name
			lines.append(tr("The game runs %s, the latest build on %s, and each update check offers the newest one there.") % [build_name, branch_name])
			primary = tr("Install") if install else tr("Follow")
		else:
			title = (tr("Pin %s?") if running else tr("Switch to %s?")) % build_name
			if app_switch:
				# Its app build runs it as that app's own build, which updates as that app does.
				lines.append(tr("The game runs this build. It is not pinned: it comes with an app build of its own, whose update checks offer the newest build on %s.") % branch_name)
			else:
				lines.append(tr("The game runs this build until you choose another. Update checks only say when a newer one is out."))
			primary = tr("Pin") if running else tr("Switch")
		if running:
			lines.append(tr("It is running already, so nothing is downloaded."))
		elif app_switch:
			lines.append_array(_app_switch_lines(branch_name, int(inspect["app_build"]), int(inspect.get("size", 0)),
				int(inspect.get("content_version", -1))))
		elif bool(inspect.get("on_device", false)):
			lines.append(tr("It is on this device already: it is checked, then the game restarts to run it. Should the check fail, it is downloaded again."))
		elif inspect.is_empty():
			lines.append(tr("Checking this build…"))
		elif bool(inspect.get("ok", false)) and int(inspect.get("size", 0)) > 0:
			lines.append(tr("Its content, %s, is downloaded and checked, then the game restarts to run it.") % _format_bytes(int(inspect["size"])))
		else:
			if not bool(inspect.get("ok", false)):
				lines.append(tr("This build could not be checked: %s") % str(inspect.get("error", "")))
			lines.append(tr("Its content is downloaded and checked, then the game restarts to run it."))
		if other_app:
			pass  # Its saves are its own, as _app_switch_lines() says.
		elif running:
			lines.append(tr("Your saves are not touched."))
		elif UpdateService.is_older_than_running(build):
			lines.append(tr("This build is older than the one running now. Your saves are not touched, but it may not read saves that a newer build made."))
		elif UpdateService.is_older_than_app(build):
			lines.append(tr("This build is older than the one this app was installed with. Your saves are not touched, but it may not read saves that a newer build made."))
		else:
			lines.append(tr("Your saves are not touched."))
		# The running build has one: this is it.
		if UpdateService.is_older_than_app(build) and not running:
			lines.append(tr("A build older than the one this app was installed with may have no Builds button. Then the way back is the update it offers."))
		# The app build this page said the switch installs, and no other (#137).
		action = _do_choose.bind(branch_name, build, kind == "follow", int(inspect["app_build"]) if app_switch else -1)
	if UpdateService.is_busy():
		lines.append(tr("The update check or download under way stops first."))
	_show_overlay(title, "\n\n".join(lines), primary, action, tr("Back"), _say_builds)
	_overlay_secondary_action = _go_builds.bind(back)
	_overlay_back = _overlay_secondary_action
	# Not before the page has been in front of the player for a moment, nor before the
	# build's manifest says what confirming it means.
	_overlay_primary.disabled = not bool(_builds_view.get("armed", true)) \
		or (_builds_view.has("inspect") and (_builds_view["inspect"] as Dictionary).is_empty())


func _do_choose(branch: String, build: Dictionary, follow: bool, app_build := -1) -> void:
	if UpdateService.is_busy():
		UpdateService.cancel()
	await UpdateService.choose_build(branch, build, follow, app_build)
	# A build made for an app build this app cannot install: its release page is the way to
	# it. Unless the player has opened something else meanwhile.
	if UpdateService.state == UpdateService.State.UNAVAILABLE \
			and UpdateService.manual_download_needed and not _overlay_open:
		_say_other_app_build()


## What switching to a build of [param branch] that needs app build [param app_build] does
## (#137): that app build, [param size] bytes, is downloaded, checked and installed.
func _app_switch_lines(branch: String, app_build: int, size: int, content: int = -1) -> PackedStringArray:
	var lines := PackedStringArray()
	if BuildInfo.is_android():
		lines.append(tr("It needs app build %d, and this is app build %d. The app, %s, is downloaded and checked, then Android asks you to install it.") % [
			app_build, BuildInfo.binary_version, _format_bytes(size)])
		if UpdateService.app_build_may_be_refused(branch, app_build, content):
			lines.append(tr("Android may refuse to install an older app build over this one. It can then only be installed once this app is uninstalled, which deletes its saves."))
	else:
		lines.append(tr("It needs app build %d, and this is app build %d. The app, %s, is downloaded and checked, then it replaces this one and the game restarts on it.") % [
			app_build, BuildInfo.binary_version, _format_bytes(size)])
	if UpdateService.is_other_app(branch):
		lines.append(_other_app_line(branch))
	elif branch != UpdateService.own_stream_branch():
		# Another branch's build that the game makes this same app (#148).
		if BuildInfo.is_android():
			lines.append(tr("Builds of %s are this same app: Android installs it over this one, and it keeps this app's saves.") % branch)
		else:
			lines.append(tr("Builds of %s are this same app: it replaces this one, and keeps this app's saves and settings.") % branch)
	return lines


## What becomes of saves when the app build a build of [param branch] needs is another app,
## a branch's (#137): the app named as the game names it (#148), which is what its icon says.
func _other_app_line(branch: String) -> String:
	var app := _app_name(branch)
	if BuildInfo.is_android():
		return tr("It is the %s app, which Android installs beside this one. Open it to play this build.") % app
	return tr("It is the %s app, which keeps its own saves and settings. This app's saves stay on this device, for when you come back to it.") % app


## The name of the app the builds of [param branch] are, as their icon says it (#148): the
## branch's own for the default branch, whose app is the release app.
func _app_name(branch: String) -> String:
	var app := UpdateService.app_identity(branch)
	return app if not app.is_empty() else branch


func _say_other_app_build() -> void:
	_show_overlay(tr("Another app build needed"), UpdateService.last_error,
		tr("Open release page"), Callable(UpdateService, "open_releases_page"),
		tr("Close"), _say_other_app_build)


func _explain_selection_error() -> void:
	_show_overlay(tr("Chosen build not started"),
		tr("The build chosen in Builds could not be started, so the app runs its own build instead.")
			+ "\n\n" + _selection_error,
		tr("OK"), Callable(self, "_hide_overlay"), "", _explain_selection_error)


## The confirmation of Install latest on the app's own stream, with nothing chosen (#143):
## its usual update, said as the update check found it before anything is offered, with Back
## to [param back].
func _say_stream_update(back: Dictionary) -> void:
	var branch_name := str(_builds_view.get("branch", ""))
	var newest: Dictionary = _builds_view.get("build", {})
	var checked: Dictionary = _builds_view.get("check", {})
	var title := tr("Install the latest on %s?") % branch_name
	var go_back := _go_builds.bind(back)
	var armed := bool(_builds_view.get("armed", true))
	var lines := PackedStringArray()
	match str(checked.get("outcome", "")):
		"":
			_show_overlay(title, tr("Checking for updates…"), tr("Install"), Callable(), tr("Back"), _say_builds)
			_overlay_primary.disabled = true
		"offer":
			var size := UpdateService.pending_download_size()
			lines.append(tr("The update check offers v%s.") % str(UpdateService.manifest.get("version_name", UpdateService.pending_version)))
			if UpdateService.state == UpdateService.State.BINARY_READY:
				var app_build := int(UpdateService.manifest.get("binary_version", BuildInfo.binary_version))
				lines.append_array(_app_switch_lines(branch_name, app_build, size,
					int(UpdateService.manifest.get("content_version", -1))))
			else:
				lines.append(tr("Its content, %s, is downloaded and checked, then the game restarts to run it.") % _format_bytes(size))
			lines.append(tr("Your saves are not touched."))
			_show_overlay(title, "\n\n".join(lines), tr("Install"),
				_do_install_stream_update.bind(int(checked.get("version", 0))), tr("Back"), _say_builds)
			_overlay_primary.disabled = not armed or not UpdateService.stream_update_offered()
		"busy":
			_show_overlay(title, tr("A download is under way. Checking for the update stops it first."),
				tr("Check for updates"), _stop_then_check_stream.bind(branch_name), tr("Back"), _say_builds)
			_overlay_primary.disabled = not armed
		"failed":
			_show_overlay(tr("Update check failed"), UpdateService.last_error, tr("Try again"),
				_stop_then_check_stream.bind(branch_name), tr("Back"), _say_builds)
			_overlay_primary.disabled = not armed
		"manual":
			_show_overlay(tr("Another app build needed"), UpdateService.last_error, tr("Open release page"),
				Callable(UpdateService, "open_releases_page"), tr("Back"), _say_builds)
			_overlay_primary.disabled = not armed
		_:
			if UpdateService.state == UpdateService.State.UP_TO_DATE:
				lines.append(tr("The update check offers nothing newer than %s, which runs now.") % UpdateService.running_build_label())
				# A catalog ahead of what the stream releases, a prerelease say.
				if not newest.is_empty() and int(newest.get("content_version", 0)) > BuildInfo.content_version:
					lines.append(tr("%s, the latest build on %s in the list, is not offered to this app as an update yet.") % [
						UpdateService.build_name(newest, _listed_branch(branch_name).get("builds", [])), branch_name])
			else:
				lines.append(UpdateService.status_text())
			_show_overlay(tr("Nothing to install"), "\n\n".join(lines), tr("Back"), go_back, "", _say_builds)
			_overlay_back = go_back
			return
	_overlay_secondary_action = go_back
	_overlay_back = go_back


## Downloads the update of the app's own stream the confirmation offered (#143), if it is
## offered still, at [param version]: never another, which the page did not say.
func _do_install_stream_update(version: int) -> void:
	if UpdateService.stream_update_offered() and UpdateService.pending_version == version:
		await UpdateService.apply_pending_update()


## Stops the download under way, if any, and opens the confirmation of Install latest on
## [param branch_name] again, which checks for the update afresh (#143).
func _stop_then_check_stream(branch_name: String) -> void:
	if UpdateService.is_busy():
		UpdateService.cancel()
	var branch := _listed_branch(branch_name)
	_go_builds(_install_latest_view(branch) if not branch.is_empty() else {"page": "branches"})


## Ends a choice of build made this session for the next launch, by [param end], then offers
## what the app's own stream's update check finds, on the page Install latest on [param
## branch_name] opens (#143). Not when something else has been opened meanwhile.
func _do_return_then_install(end: Callable, branch_name: String) -> void:
	await end.call()
	var branch := _listed_branch(branch_name)
	if UpdateService.stream_update_offered() and not _overlay_open and not branch.is_empty():
		_go_builds(_install_latest_view(branch))


func _do_return() -> void:
	if UpdateService.is_busy():
		UpdateService.cancel()
	await UpdateService.return_to_default()


func _listed_branch(branch_name: String) -> Dictionary:
	for branch: Dictionary in UpdateService.catalog_branches:
		if str(branch["name"]) == branch_name:
			return branch
	return {}


func _with_marks(text: String, marks: PackedStringArray) -> String:
	if marks.is_empty():
		return text
	# TRANSLATORS: a row of the Builds dialog, then what marks it, e.g. "running, latest".
	return tr("%s  —  %s") % [text, tr(", ").join(marks)]


# ---------------------------------------------------------------------------
# Overlay
# ---------------------------------------------------------------------------

## The full history, available whether or not an update is pending.
func _show_history() -> void:
	var history := UpdateService.history_text()
	if history.is_empty():
		_show_overlay(
			tr("Patch notes"),
			tr("Nothing recorded yet. Notes arrive with the first successful update check — tap \"Check for updates\" once you're online."),
			tr("Close"), Callable(self, "_hide_overlay"), "", _show_history)
		return
	_show_overlay(tr("Patch notes"), history, tr("Close"),
		Callable(self, "_hide_overlay"), "", _show_history, HISTORY_VIEW_HEIGHT)


## [param resay] shows this same overlay again from scratch -- normally the
## function calling this one. A language change re-runs it, since the strings
## passed here were translated once, on the way in.
##
## The text is capped at the height the screen leaves for it, and at
## [param scroll_height] too when that is above 0 -- the long history uses it to
## stay compact. Text under its cap is shown whole; text over it scrolls.
##
## Nothing opens once Play is on its way into the game, such as a download that
## finishes meanwhile asking to restart: it would take the keyboard's focus from
## the veil, for Enter to press its button.
func _show_overlay(title: String, body: String, primary_text: String,
		primary_action: Callable, secondary_text: String, resay: Callable,
		scroll_height: float = 0.0) -> void:
	if _leaving:
		return
	var focused := get_viewport().gui_get_focus_owner()
	var opening := not _overlay_open
	if opening:
		_focus_before_overlay = focused if focused != null and not _overlay.is_ancestor_of(focused) else null
	_overlay_resay = resay
	_overlay_title.text = title
	_overlay_body.text = body
	# Saying the same overlay again in another language keeps the reader's place
	# and focus; only a new overlay starts from the top, on its primary button.
	if not _resaying:
		_overlay_scroll.scroll_vertical = 0

	_overlay_primary.text = primary_text
	_overlay_primary.disabled = false
	_overlay_action = primary_action
	_overlay_secondary.text = secondary_text
	_overlay_secondary.visible = not secondary_text.is_empty()
	_overlay_secondary_action = Callable()
	_overlay_back = Callable()
	_builds_showing = false
	_kept_list_focus = -1
	_kept_list_focus_id = ""
	if _resaying and focused != null and _overlay_list.is_ancestor_of(focused):
		_kept_list_focus = _list_rows().find(focused)
		_kept_list_focus_id = str(focused.get_meta(&"overlay_item", ""))
	_fill_overlay_list([])
	_overlay_wanted_width = _overlay_width
	_overlay_text_cap = scroll_height
	_fit_overlay()
	_overlay_open = true
	_overlay.show()
	_hold_focus_in_dialog(true)
	var owner_now := get_viewport().gui_get_focus_owner()
	# Said again, focus stays where it was, unless the page no longer has it, as a second
	# button the page said again has not. Not from a game while the launcher is hidden.
	if not _resaying or (_overlay.is_visible_in_tree()
			and (owner_now == null or (not _overlay.is_ancestor_of(owner_now) and _is_behind_dialog(owner_now)))):
		_overlay_primary.grab_focus()
	if opening:
		# Also stops a closing animation still under way from hiding this one.
		_overlay_serial += 1
		if _screen_has("_launcher_dialog_opening"):
			_screen.call("_launcher_dialog_opening", _overlay)


## Caps the overlay's text at the height the screen has left once the rest of
## the dialog and OVERLAY_MARGIN above and below it are taken out, so the
## dialog's buttons always stay on screen. Nothing else could reach them: the
## overlay takes every tap outside the dialog, and a phone has no Enter key.
##
## The rest of the dialog is measured, not added up from what the default dialog
## holds: the most that any container between %DialogScroll and %Dialog needs
## beyond the scroll's own height. That is the dialog's frame -- its panel's
## margins, the title and the buttons -- stacked above and below the text. Something
## beside the text that is taller than it counts as frame too, so the cap comes out
## lower than it could be, never higher.
##
## The default dialog's scroll is in SCROLL_MODE_MAXIMIZE_FIRST, which grows with
## its text up to custom_maximum_size and scrolls only past it, so short text still
## gets a dialog that fits around it. Its scroll hints fade the text out at an edge
## with more beyond it. Otherwise the cap, which falls between two lines, would
## make a cut-off list look finished.
##
## Runs again whenever the screen changes size: a desktop window resized, or a
## phone turning in a game that allows both orientations.
func _fit_overlay() -> void:
	# No wider than the window, less OVERLAY_MARGIN either side, which a game's own
	# window settings may make narrower than the dialog: first, as the text's height
	# depends on its width.
	_overlay_dialog.custom_minimum_size.x = minf(_overlay_wanted_width,
		maxf(size.x - 2.0 * OVERLAY_MARGIN, 0.0))
	_fit_overlay_height()


## The height half of _fit_overlay(), for when only the dialog's height can have
## changed. It leaves %DialogFrame's width alone: setting it here, on every resize of
## the title, would undo a screen's own animation of it as each frame of it played.
func _fit_overlay_height() -> void:
	var text_height := _overlay_scroll.get_combined_minimum_size().y
	var rest_of_dialog := 0.0
	var outer := _overlay_scroll.get_parent()
	while outer is Control:
		rest_of_dialog = maxf(rest_of_dialog, (outer as Control).get_combined_minimum_size().y - text_height)
		if outer == _overlay:
			break
		outer = outer.get_parent()
	var room := size.y - 2.0 * OVERLAY_MARGIN - rest_of_dialog
	if _overlay_text_cap > 0.0:
		room = minf(room, _overlay_text_cap)
	var cap := maxf(room, 0.0)
	var cap_changed := cap != _overlay_scroll.custom_maximum_size.y
	_overlay_scroll.custom_maximum_size.y = cap
	# Godot 4.7 applies a lowered maximum at once but not a raised one: until
	# something recalculates the scroll's minimum size, it keeps its old height.
	# A window made taller would otherwise leave the text in its old, smaller box.
	_overlay_scroll.update_minimum_size()
	if not cap_changed:
		return
	# Nor does a container lay its children out again when its minimum size comes back
	# to the last one it reported. The first dialog of a session is measured before its
	# title and text have their width, a title one pixel wide and hundreds tall, which
	# makes the frame's minimum about what it is once the cap is right; laid out in
	# between at a smaller height, it would stay there, its buttons below it and off
	# screen (#130). Only when the cap changes: a screen's animation of the frame,
	# which a sort would undo, changes its size but never the cap.
	outer = _overlay_scroll.get_parent()
	while outer is Control:
		if outer is Container:
			(outer as Container).queue_sort()
		if outer == _overlay:
			break
		outer = outer.get_parent()


## Keeps the Back that just closed a dialog, or cancelled an update, from
## quitting as well. Godot asks
## quit_on_go_back in root's go_back_requested, emitted straight after this
## notification, so the game's setting is put back only after that, deferred.
func _hold_quit_for_this_back() -> void:
	var tree := get_tree()
	if not tree.quit_on_go_back:
		return
	tree.quit_on_go_back = false
	_release_quit.call_deferred()


## Ends _hold_quit_for_this_back(), unless the launcher left the tree in between
## -- a tap on Play handled in the same frame as the Back. NOTIFICATION_EXIT_TREE
## has then already turned the quit off for the game, and turning it back on
## would let one stray Back end the run.
func _release_quit() -> void:
	if is_inside_tree():
		get_tree().quit_on_go_back = true


## Closes the dialog. Everything it held is let go of at once, and focus goes back;
## %Dialog itself is hidden once the screen's _launcher_dialog_closing() has played,
## if it has one. Until then it stays on screen, closed: nothing in it answers.
##
## Closing a closed dialog does nothing. OK and Close have this as their action too,
## after _on_overlay_primary() has closed the dialog: run again, it would cut the
## closing animation short and send focus home rather than back.
func _hide_overlay() -> void:
	if not _overlay_open:
		return
	_overlay_open = false
	_overlay_action = Callable()
	_overlay_resay = Callable()
	_overlay_secondary_action = Callable()
	_overlay_back = Callable()
	_builds_showing = false
	_fill_overlay_list([])
	_hold_focus_in_dialog(false)
	# Back where the player was: the Builds button, What's new, or the menu.
	if is_instance_valid(_focus_before_overlay) and _focus_before_overlay.is_visible_in_tree() \
			and _focus_before_overlay.focus_mode != Control.FOCUS_NONE:
		_focus_before_overlay.grab_focus()
	else:
		_grab_home_focus()
	_focus_before_overlay = null
	if _screen_has("_launcher_dialog_closing"):
		_hide_overlay_after_screen(_overlay_serial)
	else:
		_overlay.hide()


## Hides %Dialog as the screen's _launcher_dialog_closing() returns: in that same
## frame, so an animation that puts the dialog back as it found it, ready for the
## next one, is never seen doing so.
func _hide_overlay_after_screen(serial: int) -> void:
	await _wait_for_screen("_launcher_dialog_closing", [_overlay], DIALOG_CLOSING_WAIT_MSEC,
		_hide_closed_overlay.bind(serial))
	_hide_closed_overlay(serial)


## Hides %Dialog, unless another dialog has opened since the one numbered [param serial]
## closed.
func _hide_closed_overlay(serial: int) -> void:
	if serial == _overlay_serial and not _overlay_open and is_instance_valid(_overlay):
		_overlay.hide()


## While a dialog is open, nothing behind it can take the keyboard's or a gamepad's focus,
## so arrows, the d-pad and Tab stay in the dialog (#124, #77, #106): the launcher's whole
## tree is unfocusable, %Dialog excepted. A screen's own control set to take focus whatever
## its parents say keeps its own setting.
func _hold_focus_in_dialog(hold: bool) -> void:
	if hold:
		if focus_behavior_recursive != Control.FOCUS_BEHAVIOR_DISABLED or not _overlay_held:
			_focus_behavior_before = focus_behavior_recursive
		focus_behavior_recursive = Control.FOCUS_BEHAVIOR_DISABLED
		_overlay.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_ENABLED
	else:
		focus_behavior_recursive = _focus_behavior_before
		# Nor into the dialog while its closing animation plays.
		_overlay.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_DISABLED
		_dialog_focus = null
	_overlay_held = hold


## Puts focus that has gone behind the open dialog back into it: where it was in the dialog,
## or its main button. Focus the player cannot see, behind the dialog, would have Enter press
## Play. A game's own control above the dialog, a console say, keeps the focus it takes.
func _on_focus_changed(control: Control) -> void:
	if not _overlay_open or not _overlay.is_visible_in_tree():
		return
	if _overlay.is_ancestor_of(control):
		_dialog_focus = control
		return
	if not _is_behind_dialog(control) or _bounced_frame == Engine.get_process_frames():
		return
	_bounced_frame = Engine.get_process_frames()
	var back: Control = _dialog_focus if is_instance_valid(_dialog_focus) and _dialog_focus.is_visible_in_tree() \
		and _overlay.is_ancestor_of(_dialog_focus) else _overlay_primary
	back.grab_focus.call_deferred()


## Whether [param control], outside the dialog, is drawn under it: on a lower canvas layer, or
## on the dialog's and before it, as the launcher's own screen and a game scene the launcher
## is added after are.
func _is_behind_dialog(control: Control) -> bool:
	var dialog_layer := _canvas_layer_of(_overlay)
	var layer := _canvas_layer_of(control)
	if layer != dialog_layer:
		return layer < dialog_layer
	return is_ancestor_of(control) or not control.is_greater_than(self)


static func _canvas_layer_of(control: Control) -> int:
	var layer := control.get_canvas_layer_node()
	return layer.layer if layer != null else 0


## What a press of [param button], one of the dialog's, is checked against: the main button's
## text under the page's title; the second's text alone, Back or Later, which means the same on
## whatever page shows it, as a page read again after its manifest comes back (#153).
func _dialog_page(button: Button) -> String:
	if button == _overlay_secondary:
		return button.text
	return _overlay_title.text + "\n" + button.text


func _on_dialog_button_down(button: Button) -> void:
	_dialog_presses[button] = _dialog_page(button)


## Ends the press under way: Godot sends button_up after the release's pressed, and alone for
## a press that never presses.
func _on_dialog_button_up(button: Button) -> void:
	_dialog_presses.erase(button)


## A press of the dialog's [param button] does [param act] when the dialog shows the page the
## press began on, or nothing: a page put up while it is held, as the restart prompt is when a
## download ends, must not take a press of Close for Restart now (#153). With no press under
## way, as for one made by code, it acts.
func _on_dialog_button_pressed(button: Button, act: Callable) -> void:
	var at_down := str(_dialog_presses.get(button, ""))
	if not at_down.is_empty() and at_down != _dialog_page(button):
		return
	act.call()


## While a dialog with no list is open, Up and Down, from the arrows or a d-pad, scroll its text
## three lines; Page Up and Page Down a boxful; Home and End to either end (#77). Its focus is
## held in its buttons, which would otherwise take them and leave the text unread past the
## first screenful. Text that fits leaves them to the buttons, as a list's rows have them.
func _input(event: InputEvent) -> void:
	if _scroll_dialog_text(event):
		get_viewport().set_input_as_handled()


## Scrolls the open dialog's text for [param event], as _input() says, and whether it did.
func _scroll_dialog_text(event: InputEvent) -> bool:
	# A screen without %DialogScroll has a stand-in out of the tree, with nothing to scroll.
	if not _screen_built or not _overlay_open or not _overlay.is_visible_in_tree() or _overlay_list.visible \
			or not _overlay_scroll.is_visible_in_tree() or not event.is_pressed():
		return false
	# A stick held over is one press, as Godot's own focus moves take it, not one per motion.
	if event is InputEventJoypadMotion and not ["ui_down", "ui_up", "ui_page_down", "ui_page_up"].any(
			func(action: String) -> bool: return Input.is_action_just_pressed_by_event(action, event)):
		return false
	var bar := _overlay_scroll.get_v_scroll_bar()
	var most := maxf(bar.max_value - bar.page, 0.0)
	if most <= 0.0:
		return false
	var line := float(_overlay_body.get_line_height()) + _overlay_body.get_theme_constant("line_spacing")
	var page := maxf(_overlay_scroll.size.y - line, line)
	var by := 0.0
	if event.is_action_pressed("ui_down", true):
		by = 3.0 * line
	elif event.is_action_pressed("ui_up", true):
		by = -3.0 * line
	elif event.is_action_pressed("ui_page_down", true):
		by = page
	elif event.is_action_pressed("ui_page_up", true):
		by = -page
	elif event.is_action_pressed("ui_end"):
		by = most
	elif event.is_action_pressed("ui_home"):
		by = -most
	var to := int(clampf(_overlay_scroll.scroll_vertical + by, 0.0, most))
	# At either end the key is the buttons', which may sit one above the other.
	if by == 0.0 or to == _overlay_scroll.scroll_vertical:
		return false
	_overlay_scroll.scroll_vertical = to
	return true


func _on_overlay_primary() -> void:
	if _overlay_primary.disabled or not _overlay_open:
		return
	var action := _overlay_action
	_hide_overlay()
	if action.is_valid():
		action.call()


## The secondary button closes the overlay, unless the page set something else for it.
## That action keeps the overlay open: it moves to another page of the same dialog.
func _on_overlay_secondary() -> void:
	if not _overlay_open:
		return
	if _overlay_secondary_action.is_valid():
		_overlay_secondary_action.call()
	else:
		_hide_overlay()


## Fills the overlay's list, under its text, with a button for each of [param items]:
## {id, text, action, disabled}, and a copy of %DialogDivider for each {divider: true}
## (#138). Empty hides the list. Focus goes to the item whose id
## is [param focus], else to the first button that can be pressed -- or, saying the same
## page again in another language, stays on the one it was on.
func _fill_overlay_list(items: Array, focus := "") -> void:
	for child in _overlay_list.get_children():
		# Out of the tree at once, so the dialog is measured without it this frame.
		_overlay_list.remove_child(child)
		child.queue_free()
	for item: Dictionary in items:
		if bool(item.get("divider", false)):
			_add_list_divider()
			continue
		var button := _fill_list_button(_new_list_row(), item)
		if not item.has("aside"):
			_overlay_list.add_child(button)
			continue
		# A button beside the row, such as Install latest beside a branch (#143): the two in
		# a box of their own, the row taking what width the button leaves it.
		var pair := HBoxContainer.new()
		pair.set_meta(&"overlay_pair", true)
		pair.mouse_filter = Control.MOUSE_FILTER_PASS
		if _overlay_list is BoxContainer:
			pair.add_theme_constant_override("separation", _overlay_list.get_theme_constant("separation"))
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		pair.add_child(button)
		pair.add_child(_fill_list_button(_new_row_action(), item["aside"]))
		_overlay_list.add_child(pair)
	_overlay_list.visible = not items.is_empty()
	_lay_out_list_buttons()
	if items.is_empty():
		# The row that had focus is gone with the list: the dialog's button has it. Not
		# when the dialog closes, which gives focus back to what had it before.
		if _kept_list_focus >= 0 and _overlay_open:
			_overlay_primary.grab_focus()
		return
	if _kept_list_focus >= 0:
		# The same row, or the nearest one should the list have lost it.
		var row := _list_row(_kept_list_focus_id)
		var rows := _list_rows()
		if row == null and not rows.is_empty():
			row = rows[mini(_kept_list_focus, rows.size() - 1)]
		if row != null:
			row.grab_focus()
		return
	if _resaying:
		return
	var wanted := _list_row(focus)
	if wanted != null:
		wanted.grab_focus()
		return
	for button: Button in _list_rows():
		if not button.disabled:
			button.grab_focus()
			return


## Keeps left and right from the rows of a list of one column inside the dialog: past a
## row's edge there is only the screen behind it. Lines up the buttons beside rows (#143), each as wide as the
## widest; the launcher's own wraps its label beside rows of two lines, where two lines take
## no more height, and leave the rows the width.
func _lay_out_list_buttons() -> void:
	var asides: Array[Button] = []
	var rows_tall := true
	# A list of one column; in a grid, left and right are Godot's to find.
	var column := (_overlay_list is BoxContainer and (_overlay_list as BoxContainer).vertical) \
		or (_overlay_list is GridContainer and (_overlay_list as GridContainer).columns == 1)
	for child in _overlay_list.get_children():
		if child.has_meta(&"overlay_pair"):
			var row: Button = child.get_child(0)
			var aside: Button = child.get_child(1)
			asides.append(aside)
			rows_tall = rows_tall and row.text.contains("\n")
			if column:
				_keep_focus_at(row, SIDE_LEFT)
				_keep_focus_at(aside, SIDE_RIGHT)
		elif column and child is Button and child.has_meta(&"overlay_item"):
			_keep_focus_at(child, SIDE_LEFT)
			_keep_focus_at(child, SIDE_RIGHT)
	var widest := 0.0
	for aside in asides:
		if _action_template == null:
			aside.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART if rows_tall else TextServer.AUTOWRAP_OFF
		widest = maxf(widest, _label_width(aside))
	for aside in asides:
		aside.custom_minimum_size.x = widest


## Makes [param side] of [param control] lead nowhere, unless the screen's template led it
## somewhere: Godot would otherwise find the nearest control that way, behind the dialog.
func _keep_focus_at(control: Control, side: Side) -> void:
	if control.get_focus_neighbor(side).is_empty():
		control.set_focus_neighbor(side, ^".")


## The width [param button] needs to show its text: on one line, or, when it wraps, on two,
## split where the wider line is narrowest. A word is never split.
func _label_width(button: Button) -> float:
	var text := button.text
	var mode := button.autowrap_mode
	var words := text.split(" ", false)
	# Measured on one line: a wrapping button asks for no width of its own.
	button.autowrap_mode = TextServer.AUTOWRAP_OFF
	var width := _one_line_width(button, text)
	if mode != TextServer.AUTOWRAP_OFF and words.size() > 1:
		for split in range(1, words.size()):
			# The first line with the space it ends on, which Godot counts when it wraps.
			width = minf(width, maxf(_one_line_width(button, " ".join(words.slice(0, split)) + " "),
				_one_line_width(button, " ".join(words.slice(split)))))
	button.text = text
	button.autowrap_mode = mode
	return width


func _one_line_width(button: Button, text: String) -> float:
	button.text = text
	return button.get_combined_minimum_size().x


## The rows of the overlay's list, in order, without its dividers: those it gave an
## item's id, as a divider that is a Button has none. A button beside a row (#143) is one,
## after its row.
func _list_rows() -> Array[Button]:
	var rows: Array[Button] = []
	for child in _overlay_list.get_children():
		var row_and_aside: Array = child.get_children() if child.has_meta(&"overlay_pair") else [child]
		for node: Node in row_and_aside:
			if node is Button and node.has_meta(&"overlay_item"):
				rows.append(node)
	return rows


## [param button], a row of the overlay's list or a button beside one, filled in from
## [param item]: {id, text, action, disabled}.
func _fill_list_button(button: Button, item: Dictionary) -> Button:
	button.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	button.text = str(item["text"])
	button.disabled = bool(item.get("disabled", false))
	# A swipe that starts on a row must reach the dialog's scroll, or a touch screen could
	# not scroll a list made of rows. Past its deadzone the scroll cancels the press.
	button.mouse_filter = Control.MOUSE_FILTER_PASS
	button.focus_entered.connect(_reveal_list_item.bind(button))
	button.set_meta(&"overlay_item", str(item.get("id", "")))
	var action: Callable = item.get("action", Callable())
	if action.is_valid():
		button.pressed.connect(action)
	return button


## A button beside a row of the overlay's list (#143): a copy of the screen's
## %DialogRowAction, with its look, script and the connections made to it in the editor, or
## a button of the theme's OverlayRowAction variation. A game's own theme without that
## variation styles it as its other buttons.
func _new_row_action() -> Button:
	if _action_template != null:
		var action := _action_template.duplicate() as Button
		action.visible = true
		_give_connections(action, _action_connections)
		return action
	var button := Button.new()
	button.theme_type_variation = &"OverlayRowAction"
	return button


## A copy of the screen's %DialogDivider at the end of the overlay's list, or nothing when
## it has none (#138). Never focused, and a swipe on it scrolls the list as one on a row does.
func _add_list_divider() -> void:
	if _divider_template == null:
		return
	var divider := _divider_template.duplicate() as Control
	_give_connections(divider, _divider_connections)
	divider.visible = true
	divider.focus_mode = Control.FOCUS_NONE
	divider.mouse_filter = Control.MOUSE_FILTER_PASS
	divider.remove_meta(&"overlay_item")
	_overlay_list.add_child(divider)


## A row for the overlay's list: a copy of the screen's %DialogRow, with its look,
## script and the connections made to it in the editor, or a button of the theme's
## OverlayListButton. A game's own theme without that variation styles it as its
## other buttons.
func _new_list_row() -> Button:
	if _row_template != null:
		var row := _row_template.duplicate() as Button
		row.visible = true
		_give_connections(row, _row_connections)
		return row
	var button := Button.new()
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	button.theme_type_variation = &"OverlayListButton"
	return button


## The row of the overlay's list whose id is [param id], or null.
func _list_row(id: String) -> Button:
	if id.is_empty():
		return null
	for button: Button in _list_rows():
		if str(button.get_meta(&"overlay_item", "")) == id:
			return button
	return null


## Scrolls [param button], a row of the overlay's list that has just taken focus, clear of
## the fade at the scroll's edges. follow_focus stops as soon as the row touches the edge,
## under the fade, where a focused row can hardly be seen.
func _reveal_list_item(button: Control) -> void:
	# After follow_focus, which scrolls on the same focus change.
	await get_tree().process_frame
	# Only focus the player cannot see move. A row tapped or clicked has focus too, but
	# hidden, and scrolling under a finger would cancel the drag it may be starting.
	if not is_instance_valid(button) or not button.has_focus(true) or not _overlay_scroll.is_inside_tree():
		return
	# The first row brings the text above it back into view, as does the button beside it.
	var in_list: Node = button.get_parent() if button.get_parent() != _overlay_list else button
	if in_list.get_index() == 0:
		_overlay_scroll.scroll_vertical = 0
		return
	var hint := _overlay_scroll.get_theme_icon("scroll_hint_vertical")
	var pad := float(hint.get_height()) if hint != null else 0.0
	var top := button.global_position.y - _overlay_scroll.global_position.y
	var bottom := top + button.size.y
	var view := _overlay_scroll.size.y
	if bottom > view - pad:
		_overlay_scroll.scroll_vertical += ceili(bottom - (view - pad))
	elif top < pad:
		_overlay_scroll.scroll_vertical -= ceili(pad - top)


## Back in a dialog: a page of the Builds dialog goes to the one before, any other
## dialog closes.
func _go_back_in_overlay() -> void:
	if _overlay_back.is_valid():
		_overlay_back.call()
	else:
		_hide_overlay()


## ui_cancel (Escape, unless the game binds more to it, such as a gamepad's B) does in
## a dialog what Back does on Android.
func _unhandled_input(event: InputEvent) -> void:
	if _screen_built and _overlay_open and _overlay.is_visible_in_tree() and event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		_go_back_in_overlay()


func _format_bytes(count: int) -> String:
	if count < 1024:
		return tr("%d B") % count
	if count < 1024 * 1024:
		return tr("%.1f KB") % (count / 1024.0)
	return tr("%.1f MB") % (count / (1024.0 * 1024.0))
