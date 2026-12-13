extends Control
## The launcher screen. Everything it shows comes from [LauncherConfig]; nothing
## in this file should need editing to reskin a game's launcher.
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

## What [method register_translations] accepts inside a folder: gettext catalogs,
## and the .translation files Godot imports from a CSV.
const CATALOG_EXTENSIONS: PackedStringArray = ["po", "mo", "translation"]

## Catalogs [method register_translations] has already read in this process. A
## content pack cannot change until the next launch, so reading one again each
## time the launcher reopens would only repeat work.
static var _registered_catalogs: Dictionary = {}

@onready var _bg_color: ColorRect = %BackgroundColor
@onready var _bg_texture: TextureRect = %BackgroundTexture
@onready var _bg_shader: ColorRect = %BackgroundShader
@onready var _bg_dim: ColorRect = %BackgroundDim

@onready var _title_block: VBoxContainer = %TitleBlock
@onready var _title: Label = %Title
@onready var _tagline: Label = %Tagline

@onready var _menu_block: VBoxContainer = %MenuBlock
@onready var _version_label: Label = %VersionLabel

@onready var _bottom_stack: VBoxContainer = %BottomStack
@onready var _update_bar: PanelContainer = %UpdateBar
@onready var _status_label: Label = %StatusLabel
@onready var _update_button: Button = %UpdateButton
@onready var _notes_button: Button = %NotesButton
@onready var _progress: ProgressBar = %UpdateProgress

@onready var _overlay: Control = %UpdateOverlay
@onready var _overlay_dialog: PanelContainer = %Dialog
@onready var _overlay_box: VBoxContainer = %Box
@onready var _overlay_actions: HBoxContainer = %Actions
@onready var _overlay_title: Label = %OverlayTitle
@onready var _overlay_scroll: ScrollContainer = %OverlayScroll
@onready var _overlay_body: Label = %OverlayBody
@onready var _overlay_primary: Button = %OverlayPrimary
@onready var _overlay_secondary: Button = %OverlaySecondary

## LauncherConfig.play_fade_seconds on an app build whose config predates it.
## Keep it the same as that field's default.
const DEFAULT_PLAY_FADE_SECONDS := 0.3
const LauncherVeil := preload("res://addons/launcher/launcher_veil.gd")

var _config: LauncherConfig
var _menu_box: BoxContainer
## Set once Play has started to leave for the game, so a second press, from the
## keyboard or a gamepad during the fade, does not start it again.
var _leaving := false
var _first_button: Button = null
## Guards the re-entrancy between _apply_layout() and minimum_size_changed.
var _laying_out := false
## What the overlay's primary button should do when pressed.
var _overlay_action: Callable = Callable()
## Shows the open overlay again from scratch, so a language change can re-say it.
var _overlay_resay: Callable = Callable()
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

	if _config.theme_override != null:
		theme = _config.theme_override

	_apply_identity()
	_apply_background()
	_build_menu()
	_apply_layout()

	_overlay.hide()
	_progress.hide()
	_version_label.text = BuildInfo.display_version()

	_notes_button.pressed.connect(_show_history)
	_update_button.pressed.connect(_on_update_pressed)
	_overlay_primary.pressed.connect(_on_overlay_primary)
	_overlay_secondary.pressed.connect(_hide_overlay)
	_overlay.resized.connect(_fit_overlay)
	# The dialog's own panel is its frame, so the text area draws none of its
	# own, whatever a game's theme gives ScrollContainer. Margins there would also
	# undo _fit_overlay(): Godot 4.7 holds the scroll to its cap but reports the
	# cap plus those margins as its minimum height, and the dialog stacks its
	# buttons after the larger figure -- below its own frame, and off screen.
	_overlay_scroll.add_theme_stylebox_override("panel", StyleBoxEmpty.new())

	UpdateService.state_changed.connect(_on_update_state_changed)
	UpdateService.progress_changed.connect(_on_progress_changed)

	if not BuildInfo.pack_error.is_empty():
		push_warning("[Launcher] " + BuildInfo.pack_error)

	# Only the bar is conditional; the version stamp shares the stack and should
	# survive a project that has the updater turned off.
	_update_bar.visible = _config.show_update_bar and _config.updates_enabled()
	_refresh_update_ui()
	_screen_built = true

	if _first_button != null:
		_first_button.grab_focus()
	_apply_layout.call_deferred()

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
		# Let the launcher paint before touching the network.
		await get_tree().create_timer(0.4).timeout
		await UpdateService.check_for_updates()


## Handles Back, and follows a language change made while the launcher is
## showing. The menu and the title translate themselves; the nodes refilled here
## are filled with tr() instead -- so a placeholder can be filled after
## translating -- and nothing else would ever refill them.
func _notification(what: int) -> void:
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
		if _overlay.is_visible_in_tree():
			_hide_overlay()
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
		return
	if what != NOTIFICATION_TRANSLATION_CHANGED or not _screen_built:
		return
	_apply_identity()
	_refresh_update_ui()
	if _overlay.visible and _overlay_resay.is_valid():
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
	# app's own copy. BuildInfo hides that copy, but on Android a path looked up directly
	# still reaches it; BuildInfo knows which files the running build ships. By name: an
	# older binary has no such method, and nothing chosen.
	if BuildInfo.has_method("active_build_has") and not BuildInfo.call("active_build_has", HOOKS_PATH):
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
# Appearance
# ---------------------------------------------------------------------------

func _apply_identity() -> void:
	_title.text = _config.game_title
	var tagline := _resolved_tagline()
	_tagline.text = tagline
	_tagline.visible = not tagline.is_empty()


## The tagline translated as written, then its placeholders filled -- the same
## result as LauncherConfig.resolved_tagline() on a current binary. Done here
## because that method runs at the installed binary's version, and one built
## before launcher 2.3.0 fills the placeholders without translating at all.
func _resolved_tagline() -> String:
	if _config.tagline.is_empty():
		return ""
	return tr(_config.tagline) \
		.replace("{build}", str(BuildInfo.content_version)) \
		.replace("{version}", BuildInfo.version_name)


func _apply_background() -> void:
	_bg_color.color = _config.background_color

	# A texture wins over the shader: an explicit image is always the more
	# deliberate choice than the bundled default.
	if _config.background_texture != null:
		_bg_texture.texture = _config.background_texture
		_bg_texture.stretch_mode = _stretch_mode_for(_config.background_stretch)
		_bg_texture.show()
		_bg_shader.hide()
	elif _config.background_shader != null:
		var material := ShaderMaterial.new()
		material.shader = _config.background_shader
		_bg_shader.material = material
		_bg_shader.show()
		_bg_texture.hide()
	else:
		_bg_texture.hide()
		_bg_shader.hide()

	_bg_dim.color = Color(0, 0, 0, _config.background_dim)
	_bg_dim.visible = _config.background_dim > 0.0


func _stretch_mode_for(index: int) -> int:
	match index:
		0: return TextureRect.STRETCH_SCALE
		1: return TextureRect.STRETCH_TILE
		2: return TextureRect.STRETCH_KEEP_CENTERED
		4: return TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		_: return TextureRect.STRETCH_KEEP_ASPECT_COVERED


# ---------------------------------------------------------------------------
# Menu
# ---------------------------------------------------------------------------

func _build_menu() -> void:
	_menu_box = VBoxContainer.new() if _config.menu_orientation == 0 else HBoxContainer.new()
	_menu_box.add_theme_constant_override("separation", _config.menu_separation)
	if _config.menu_orientation == 0:
		_menu_box.custom_minimum_size.x = _config.menu_width
	# MenuBlock is a container so it reports the button box's minimum size and
	# lays it out; anchoring it with PRESET_MODE_MINSIZE then has a real size to
	# work from, which a bare Control would not have provided.
	_menu_block.add_child(_menu_box)
	_menu_block.minimum_size_changed.connect(_apply_layout)

	if _config.show_play:
		_add_button(_config.play_text, _on_play_pressed)
	for label in _config.extra_buttons:
		var text := str(label)
		if text.is_empty():
			continue
		_add_button(text, func() -> void: custom_button_pressed.emit(text))
	if _config.show_quit:
		_add_button(_config.quit_text, _on_quit_pressed)


func _add_button(text: String, action: Callable) -> void:
	var button := Button.new()
	button.text = text
	button.pressed.connect(action)
	_menu_box.add_child(button)
	if _first_button == null:
		_first_button = button


## Positions the title and menu blocks from the config's alignment settings.
##
## Anchors rather than containers, so the two blocks can be placed independently
## anywhere on screen and still follow a resize.
func _apply_layout() -> void:
	if _laying_out:
		return
	_laying_out = true

	var margin := float(_config.edge_margin)
	_title_block.set_anchors_and_offsets_preset(
		_preset_for(_config.title_h_align, _config.title_v_align),
		Control.PRESET_MODE_MINSIZE, int(margin))
	_menu_block.set_anchors_and_offsets_preset(
		_preset_for(_config.menu_h_align, _config.menu_v_align),
		Control.PRESET_MODE_MINSIZE, int(margin))

	_title.horizontal_alignment = _text_align_for(_config.title_h_align)
	_tagline.horizontal_alignment = _text_align_for(_config.title_h_align)

	_bottom_stack.offset_left = margin
	_bottom_stack.offset_right = -margin
	_bottom_stack.offset_bottom = -margin

	_laying_out = false


func _preset_for(h_align: int, v_align: int) -> Control.LayoutPreset:
	match [h_align, v_align]:
		[0, 0]: return Control.PRESET_TOP_LEFT
		[1, 0]: return Control.PRESET_CENTER_TOP
		[2, 0]: return Control.PRESET_TOP_RIGHT
		[0, 1]: return Control.PRESET_CENTER_LEFT
		[2, 1]: return Control.PRESET_CENTER_RIGHT
		[0, 2]: return Control.PRESET_BOTTOM_LEFT
		[1, 2]: return Control.PRESET_CENTER_BOTTOM
		[2, 2]: return Control.PRESET_BOTTOM_RIGHT
		_: return Control.PRESET_CENTER


func _text_align_for(h_align: int) -> HorizontalAlignment:
	match h_align:
		1: return HORIZONTAL_ALIGNMENT_CENTER
		2: return HORIZONTAL_ALIGNMENT_RIGHT
		_: return HORIZONTAL_ALIGNMENT_LEFT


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
	await _fade_into(_config.play_scene, _play_fade_seconds())


## LauncherConfig.play_fade_seconds, read by name: the config is the installed
## app build's, and one from before the field has no such member.
func _play_fade_seconds() -> float:
	if "play_fade_seconds" in _config:
		return maxf(0.0, float(_config.get("play_fade_seconds")))
	return DEFAULT_PLAY_FADE_SECONDS


## Fades the launcher out to background_color, loads [param scene] under that
## colour, then fades the colour away over the game (#27). A cut from the
## launcher's moving background straight to the game's first frame is the first
## thing a player sees of the game proper.
##
## The veil is the launcher's own child while it fades in, so a game that changes
## scene later, during the fade, takes it down with the launcher; one that changes
## scene straight from play_requested never gets one (see _on_play_pressed()).
## Only once the fade is done does it move to the root, where it outlives the
## scene change: the frame between the two scenes then shows the veil rather than
## the project's clear colour, which is the game's own setting and may be any
## colour.
func _fade_into(scene: String, seconds: float) -> void:
	if seconds <= 0.0:
		_change_to(scene)
		return
	var layer := CanvasLayer.new()
	layer.layer = 128
	# A game that pauses its tree as it starts must not leave the veil up.
	layer.process_mode = Node.PROCESS_MODE_ALWAYS
	var veil := LauncherVeil.new()
	veil.color = Color(_config.background_color, 0.0)
	veil.set_anchors_preset(Control.PRESET_FULL_RECT)
	# The veil takes the mouse, and the keyboard's focus with nowhere to move it:
	# with nothing focused, Tab would focus the menu again for Enter to press.
	veil.mouse_filter = Control.MOUSE_FILTER_STOP
	veil.focus_mode = Control.FOCUS_ALL
	for side: Side in [SIDE_LEFT, SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]:
		veil.set_focus_neighbor(side, ^".")
	veil.focus_next = ^"."
	veil.focus_previous = ^"."
	layer.add_child(veil)
	add_child(layer)
	veil.grab_focus()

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
		if _first_button != null:
			_first_button.grab_focus()


func _explain_play() -> void:
	_show_overlay(
		tr("Not wired up yet"),
		tr("This is where the game starts. Set play_scene in the launcher config, or connect the launcher's play_requested signal to take over."),
		tr("OK"), Callable(self, "_hide_overlay"), "", _explain_play)


func _on_quit_pressed() -> void:
	get_tree().quit()


## The update button is the single entry point: it checks, then downloads, then
## restarts, depending on where the updater currently is -- and while it is busy,
## cancels.
func _on_update_pressed() -> void:
	if UpdateService.is_busy():
		UpdateService.cancel()
		return
	match UpdateService.state:
		UpdateService.State.CONTENT_READY, UpdateService.State.BINARY_READY:
			await _prompt_update()
		UpdateService.State.NEEDS_PERMISSION:
			await UpdateService.retry_install()
		UpdateService.State.RESTART_REQUIRED:
			_prompt_restart()
		UpdateService.State.UNAVAILABLE when UpdateService.manual_download_needed:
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
	_show_overlay(
		tr("Installing"),
		tr("Confirm the update in the system installer. The game will reopen on the new version once the install finishes."),
		tr("OK"), Callable(self, "_hide_overlay"), "", _explain_install_handoff)


func _refresh_update_ui() -> void:
	_status_label.text = UpdateService.status_text()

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
	_notes_button.text = tr("What's new")

	if UpdateService.is_busy():
		# Never a disabled button with no way out: busy, it stops the check or
		# download (#25). The status line says what is under way.
		_update_button.text = tr("Cancel")
		return

	match UpdateService.state:
		UpdateService.State.BINARY_READY:
			_update_button.text = tr("Update app")
		UpdateService.State.CONTENT_READY:
			_update_button.text = tr("Download update")
		UpdateService.State.NEEDS_PERMISSION:
			_update_button.text = tr("Install")
		UpdateService.State.RESTART_REQUIRED:
			_update_button.text = tr("Restart")
		UpdateService.State.UNAVAILABLE when UpdateService.manual_download_needed:
			_update_button.text = tr("Open releases page")
		_:
			_update_button.text = tr("Check for updates")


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


## Shows what the update actually contains before spending a download on it.
func _prompt_update() -> void:
	if UpdateService.pending_notes_text().is_empty():
		# Nothing worth reading; don't make anyone dismiss an empty dialog.
		await UpdateService.apply_pending_update()
		return
	_say_update_prompt()


## Apart from _prompt_update() so that saying it again in another language can
## never take the branch above, which starts the download.
func _say_update_prompt() -> void:
	var notes := UpdateService.pending_notes_text()
	var is_binary := UpdateService.state == UpdateService.State.BINARY_READY
	var size := _format_bytes(int(UpdateService.pending_artifact.get("size", 0)))
	var summary := (tr("New app build · %s") if is_binary else tr("Content update · %s")) % size

	_show_overlay(
		tr("What's new in v%s") % UpdateService.manifest.get("version_name", "?"),
		"%s\n\n%s" % [summary, notes],
		tr("Update now") if is_binary else tr("Download"),
		Callable(self, "_do_apply"),
		tr("Later"), _say_update_prompt)


func _do_apply() -> void:
	await UpdateService.apply_pending_update()


func _prompt_restart() -> void:
	var body := tr("The update is downloaded. The game needs to restart to finish applying it.")
	if OS.has_feature("editor"):
		# The separator stays out of the msgid: a translator should not have to
		# carry leading newlines through their file to keep the layout.
		body += "\n\n" + tr("Running from the editor: stop and play the project again.")
	_show_overlay(tr("Update ready"), body, tr("Restart now"), Callable(self, "_do_restart"),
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
func _show_overlay(title: String, body: String, primary_text: String,
		primary_action: Callable, secondary_text: String, resay: Callable,
		scroll_height: float = 0.0) -> void:
	_overlay_resay = resay
	_overlay_title.text = title
	_overlay_body.text = body
	# Saying the same overlay again in another language keeps the reader's place
	# and focus; only a new overlay starts from the top, on its primary button.
	if not _resaying:
		_overlay_scroll.scroll_vertical = 0

	_overlay_primary.text = primary_text
	_overlay_action = primary_action
	_overlay_secondary.text = secondary_text
	_overlay_secondary.visible = not secondary_text.is_empty()
	_overlay_text_cap = scroll_height
	_fit_overlay()
	_overlay.show()
	if not _resaying:
		_overlay_primary.grab_focus()


## Caps the overlay's text at the height the screen has left once the rest of
## the dialog and OVERLAY_MARGIN above and below it are taken out, so the
## dialog's buttons always stay on screen. Nothing else could reach them: the
## overlay takes every tap outside the dialog, and a phone has no Enter key.
##
## OverlayScroll is in SCROLL_MODE_MAXIMIZE_FIRST, which grows with its text up
## to custom_maximum_size and scrolls only past it, so short text still gets a
## dialog that fits around it. Its scroll hints fade the text out at an edge
## with more beyond it. Otherwise the cap, which falls between two lines, would
## make a cut-off list look finished.
##
## Runs again whenever the screen changes size: a desktop window resized, or a
## phone turning in a game that allows both orientations.
func _fit_overlay() -> void:
	var rest_of_dialog := _overlay_dialog.get_theme_stylebox("panel").get_minimum_size().y \
		+ _overlay_title.get_combined_minimum_size().y \
		+ _overlay_actions.get_combined_minimum_size().y \
		+ 2 * _overlay_box.get_theme_constant("separation")
	var room := _overlay.size.y - 2.0 * OVERLAY_MARGIN - rest_of_dialog
	if _overlay_text_cap > 0.0:
		room = minf(room, _overlay_text_cap)
	_overlay_scroll.custom_maximum_size.y = maxf(room, 0.0)
	# Godot 4.7 applies a lowered maximum at once but not a raised one: until
	# something recalculates the scroll's minimum size, it keeps its old height.
	# A window made taller would otherwise leave the text in its old, smaller box.
	_overlay_scroll.update_minimum_size()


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


func _hide_overlay() -> void:
	_overlay.hide()
	_overlay_action = Callable()
	_overlay_resay = Callable()
	if _first_button != null:
		_first_button.grab_focus()


func _on_overlay_primary() -> void:
	var action := _overlay_action
	_hide_overlay()
	if action.is_valid():
		action.call()


func _format_bytes(count: int) -> String:
	if count < 1024:
		return tr("%d B") % count
	if count < 1024 * 1024:
		return tr("%.1f KB") % (count / 1024.0)
	return tr("%.1f MB") % (count / (1024.0 * 1024.0))
