extends SceneTree
## Opens the launcher as a player would see it, and fails on what is wrong with its
## screen: a game's res://launcher_screen.tscn made for another version of the
## launcher's screen parts, a part of the wrong class or named twice, a dialog missing
## a part, or a screen that could not be used at all. The launcher logs each of these
## and carries on, so a player never sees it; this is where a developer does.
##
## Run by ci/check_launcher_screen.sh, which also fails on any SCRIPT ERROR the
## screen's own scripts log. See docs/SCREEN.md.

## Frames the screen runs for before it is judged, so its own _ready() and first
## frames have run.
const FRAMES := 30


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	# The tree is only ready once _initialize() has returned.
	await process_frame
	var build_info := root.get_node_or_null("BuildInfo")
	if build_info == null:
		print("FAIL  the BuildInfo autoload is missing: run with --path at the project root")
		quit(2)
		return
	# No update check: this judges the screen, not the network.
	build_info.config.check_on_launch = false
	var launcher: Node = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	root.add_child(launcher)
	for i in FRAMES:
		await process_frame
	var screen: Node = launcher.get("_screen")
	var problems: PackedStringArray = launcher.get("_screen_problems")
	print("Launcher screen: %s" % screen.scene_file_path)
	for problem in problems:
		print("FAIL  " + problem)
	if problems.is_empty():
		print("Launcher screen: no problems")
	quit(1 if not problems.is_empty() else 0)
