extends SceneTree
## Opens the launcher as a player would see it, and fails on what is wrong with its
## screen: a game's res://launcher_screen.tscn made for another version of the
## launcher's screen parts, a part of the wrong class or named twice, a dialog missing
## a part, a method the launcher calls that takes the wrong arguments, a file the
## screen needs that is not there, or a screen that could not be used at all. The
## launcher logs each of these and carries on, so a player never sees it; this is
## where a developer does.
##
## Then it does what a player does: an update step, and a long dialog opened and
## closed, so that the screen's own methods run, and a dialog whose text or buttons
## would be out of sight is caught.
##
## Run by ci/check_launcher_screen.sh, which also fails on any SCRIPT ERROR the
## screen's own scripts log. See docs/SCREEN.md.
##
## Compiled with the game's settings: every declaration has its type, and nothing is left
## for GDScript to warn about, as a game may have Godot refuse a script it warns about (#175).

## Frames the screen runs for before it is judged, so its own _ready() and first
## frames have run.
const FRAMES: int = 30
## Time a dialog has to lay itself out and play its opening animation, in real
## time: a frame of a headless run takes next to none.
const DIALOG_OPENING_MSEC: int = 1500


func _initialize() -> void:
	# A game starts on a scene, and its autoloads may ask for the one running (#175). It is
	# not the launcher: a game that goes on to another scene would free it under this check.
	var start: Control = Control.new()
	root.add_child(start)
	current_scene = start
	_run.call_deferred()


func _run() -> void:
	# The tree is only ready once _initialize() has returned.
	await process_frame
	var build_info: Node = root.get_node_or_null("BuildInfo")
	if build_info == null:
		print("FAIL  the BuildInfo autoload is missing: run with --path at the project root")
		quit(2)
		return
	# No update check: this judges the screen, not the network.
	var config: LauncherConfig = build_info.get("config")
	config.check_on_launch = false
	# In the window the game opens in. A headless run's is 64×64, which would judge the
	# screen at a size no player sees it.
	root.size = _window_size()
	await process_frame
	var scene: PackedScene = load("res://addons/launcher/launcher.tscn")
	var launcher: Node = scene.instantiate()
	root.add_child(launcher)
	for _frame: int in FRAMES:
		await process_frame
	var screen: Node = launcher.get("_screen")
	var found: PackedStringArray = launcher.get("_screen_problems")
	var problems: Array[String] = []
	problems.assign(found)
	problems.append_array(_missing_files(screen.scene_file_path, {}))

	# What the update bar goes through, which the screen has the last word on.
	launcher.call("_on_progress_changed", 1024, 2048)
	launcher.call("_refresh_update_ui")

	# A dialog with more text than fits, and a list and the widest buttons, as the Builds
	# dialog has: a row of two lines with a button beside it, and a line between rows, as its
	# branches have.
	var body: String = "A line of a long dialog.\n".repeat(60)
	launcher.call("_show_overlay", "A long dialog", body, "Close", Callable(launcher, "_hide_overlay"),
		"Return to default build", Callable())
	launcher.call("_fill_overlay_list", [{"id": "a", "text": "A row\nwith a second line",
		"aside": {"id": "a-install", "text": "Install latest"}}, {"divider": true}, {"id": "b", "text": "Another row"}])
	await create_timer(DIALOG_OPENING_MSEC / 1000.0, true, false, true).timeout
	var view: Rect2 = Rect2(Vector2.ZERO, launcher.get_viewport().get_visible_rect().size)
	var scroll: Control = launcher.get("_overlay_scroll")
	if not scroll.is_inside_tree():
		problems.append("%Dialog has no %DialogScroll, so a dialog with more text than fits puts its buttons outside the window: see %DialogScroll in docs/SCREEN.md.")
	elif scroll.size.y < 1.0:
		problems.append("%DialogScroll has no height, so a dialog shows none of its text: see its row in docs/SCREEN.md.")
	else:
		for part: String in ["_overlay_primary", "_overlay_secondary"]:
			var control: Control = launcher.get(part)
			var button: Rect2 = control.get_global_rect().grow(-0.5)
			var part_name: String = "DialogPrimary" if part == "_overlay_primary" else "DialogSecondary"
			if button.position.x < view.position.x or button.end.x > view.end.x:
				problems.append("%%%s is beside the window when a dialog's buttons are as wide as the Builds dialog's: see %%DialogFrame in docs/SCREEN.md." % part_name)
			elif not view.encloses(button):
				problems.append("%%%s is outside the window when a dialog has more text than fits: see %%DialogScroll in docs/SCREEN.md." % part_name)

	launcher.call("_on_overlay_primary")
	var closing_msec: int = launcher.get("DIALOG_CLOSING_WAIT_MSEC")
	await create_timer((closing_msec + 500) / 1000.0, true, false, true).timeout
	var overlay: CanvasItem = launcher.get("_overlay")
	if overlay.visible:
		problems.append("%Dialog was still showing after its closing animation.")

	print("Launcher screen: %s, in a %d×%d window" % [screen.scene_file_path, root.size.x, root.size.y])
	for problem: String in problems:
		print("FAIL  " + problem)
	if problems.is_empty():
		print("Launcher screen: no problems")
	quit(1 if not problems.is_empty() else 0)


## The size of the window the project opens in on a desktop: its window size
## override, where it sets one, else its viewport's.
func _window_size() -> Vector2i:
	var size: Vector2i = Vector2i(_pixels("viewport_width"), _pixels("viewport_height"))
	var override: Vector2i = Vector2i(_pixels("window_width_override"), _pixels("window_height_override"))
	if override.x > 0:
		size.x = override.x
	if override.y > 0:
		size.y = override.y
	return size


func _pixels(setting: String) -> int:
	var pixels: int = ProjectSettings.get_setting("display/window/size/" + setting, 0)
	return pixels


## The files [param path] needs that are not there, and those they need in turn, each
## once: Godot loads a scene without them, logging an error that is no SCRIPT ERROR.
## A theme missing its font is lost whole.
func _missing_files(path: String, seen: Dictionary) -> Array[String]:
	var missing: Array[String] = []
	for dependency: String in ResourceLoader.get_dependencies(path):
		# "uid://…::Type::res://…", or the path alone. Godot goes by the uid when it
		# knows it: the file may have moved since the scene was saved.
		var file: String = dependency.get_slice("::", 2)
		if file.is_empty():
			file = dependency.get_slice("::", 0)
		if dependency.begins_with("uid://"):
			var id: int = ResourceUID.text_to_id(dependency.get_slice("::", 0))
			if ResourceUID.has_id(id):
				file = ResourceUID.get_id_path(id)
		if seen.has(file):
			continue
		seen[file] = true
		if not ResourceLoader.exists(file):
			missing.append("%s needs %s, which is not there." % [path, file])
		else:
			missing.append_array(_missing_files(file, seen))
	return missing
