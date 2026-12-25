extends SceneTree
## Runs the launcher's GDScript tests, launcher_tests.gd, in a project of their own.
##
## Run from the root of the project, once it is imported:
##
##     godot --headless --path . --import
##     godot --headless --path . --script ci/tests/run_gd_tests.gd
##
## It exits 0 when they passed: none failed, and none logged a SCRIPT ERROR, which ends the
## test it is in, so that the checks after it never run.
##
## The tests expect a launcher with its default settings and nothing else in the project.
## In a game's own project its Play scene, its autoloads, its screen or any setting changed
## made them fail (#175), and a game cannot fix them: a launcher sync replaces ci/. So they
## run on this project's addons/launcher/ in a copy of ci/tests/project/, in a temporary
## folder with a home of its own, so user:// starts empty. It is deleted as the run ends.
##
## This script alone runs in the game's project. Every declaration has its type, as a game
## may have Godot refuse a script that leaves one out.

const TESTS: String = "ci/tests/launcher_tests.gd"
const PROJECT: String = "res://ci/tests/project"
const LAUNCHER: String = "res://addons/launcher"
## Where Godot keeps user:// and its own settings, on Linux, macOS and Windows.
const HOME_VARIABLES: Array[String] = ["HOME", "XDG_DATA_HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME",
		"APPDATA", "LOCALAPPDATA"]
## Frames the game's autoloads run for once the tests are done, as many as in ci/check_boot.sh.
const FRAMES: int = 120


## The exit code: 2 until the tests have run, then theirs.
var _status: int = 2
## The temporary folder, deleted with everything in it once nothing holds this.
var _scratch: DirAccess = null
var _frames: int = 0


func _initialize() -> void:
	# The game's autoloads are here already, and Godot starts them once this returns. One
	# freed before that may not expect it, and one stopped at once may have a thread running.
	# So they run as in ci/check_boot.sh, which judges what they log: a scene is there for
	# one that asks for it, and errors are not printed.
	var start: Control = Control.new()
	root.add_child(start)
	current_scene = start
	_run_tests()
	Engine.print_error_messages = false


func _process(_delta: float) -> bool:
	_frames += 1
	return _frames >= FRAMES


func _finalize() -> void:
	# Here, as an autoload that quits would otherwise have the last word.
	quit(_status)
	_scratch = null


func _run_tests() -> void:
	_scratch = DirAccess.create_temp("launcher-tests")
	if _scratch == null:
		print("FAIL  no temporary folder: %s" % error_string(DirAccess.get_open_error()))
		return
	var project: String = _scratch.get_current_dir().path_join("project")
	var home: String = _scratch.get_current_dir().path_join("home")
	var error: Error = DirAccess.make_dir_recursive_absolute(home)
	if error == OK:
		error = _copy(PROJECT, project)
	if error == OK:
		error = _copy(LAUNCHER, project.path_join("addons/launcher"))
	if error == OK:
		error = DirAccess.make_dir_recursive_absolute(project.path_join(TESTS).get_base_dir())
	if error == OK:
		error = DirAccess.copy_absolute("res://" + TESTS, project.path_join(TESTS))
	for variable: String in HOME_VARIABLES:
		OS.set_environment(variable, home)
	# The user:// the game's autoloads find there, which Godot makes only as it starts.
	if error == OK:
		error = DirAccess.make_dir_recursive_absolute(OS.get_user_data_dir())
	if error != OK:
		print("FAIL  the tests' project could not be made in %s: %s" % [project, error_string(error)])
		return

	var output: Array[String] = []
	var status: int = _godot(project, ["--import"], output)
	if status != 0 or output[0].contains("SCRIPT ERROR"):
		printraw(output[0])
		print("FAIL  the tests' project could not be imported")
		return
	status = _godot(project, ["--script", TESTS], output)
	printraw(output[1])
	if status == 0 and output[1].contains("SCRIPT ERROR"):
		print("FAIL  a SCRIPT ERROR was logged, above: the checks after it in its test did not run")
		status = 1
	_status = status


## Runs Godot in [param project], adds all it printed to [param output] and returns its exit
## code, -1 when it could not be started.
func _godot(project: String, arguments: Array[String], output: Array[String]) -> int:
	var all: PackedStringArray = PackedStringArray(["--headless", "--path", project])
	all.append_array(PackedStringArray(arguments))
	var printed: Array = []
	var status: int = OS.execute(OS.get_executable_path(), all, printed, true)
	output.append("".join(PackedStringArray(printed)))
	return status


func _copy(from: String, to: String) -> Error:
	var error: Error = DirAccess.make_dir_recursive_absolute(to)
	for file: String in DirAccess.get_files_at(from):
		if error == OK:
			error = DirAccess.copy_absolute(from.path_join(file), to.path_join(file))
	for folder: String in DirAccess.get_directories_at(from):
		if error == OK:
			error = _copy(from.path_join(folder), to.path_join(folder))
	return error
