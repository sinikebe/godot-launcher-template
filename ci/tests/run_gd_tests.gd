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
## run on this project's addons/launcher/ in a copy of ci/tests/project/, in a folder of its
## own with a home of its own, so that nothing is left behind and user:// starts empty.
##
## This script alone is compiled with the game's settings. Every declaration has its type,
## as a game may have Godot refuse a script that leaves one out.

const TESTS: String = "res://ci/tests/launcher_tests.gd"
const PROJECT: String = "res://ci/tests/project"
const LAUNCHER: String = "res://addons/launcher"
## Where Godot keeps user:// and its own settings, on Linux, macOS and Windows.
const HOME_VARIABLES: Array[String] = ["HOME", "XDG_DATA_HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME",
		"APPDATA", "LOCALAPPDATA"]


func _initialize() -> void:
	# The game's autoloads are not started: one may need the game around it.
	for autoload: Node in root.get_children():
		autoload.free()
	quit(_run_tests())


## The exit code of the tests, or 2 when they could not be run.
func _run_tests() -> int:
	# Deleted with everything in it once this script is done with it.
	var scratch: DirAccess = DirAccess.create_temp("launcher-tests")
	if scratch == null:
		print("FAIL  no temporary folder: %s" % error_string(DirAccess.get_open_error()))
		return 2
	var project: String = scratch.get_current_dir().path_join("project")
	var home: String = scratch.get_current_dir().path_join("home")
	var error: Error = DirAccess.make_dir_recursive_absolute(home)
	if error == OK:
		error = _copy(PROJECT, project)
	if error == OK:
		error = _copy(LAUNCHER, project.path_join("addons/launcher"))
	if error != OK:
		print("FAIL  the tests' project could not be made in %s: %s" % [project, error_string(error)])
		return 2
	for variable: String in HOME_VARIABLES:
		OS.set_environment(variable, home)

	var output: Array[String] = []
	var status: int = _godot(project, ["--import"], output)
	if status != 0 or output[0].contains("SCRIPT ERROR"):
		printraw(output[0])
		print("FAIL  the tests' project could not be imported")
		return 2
	status = _godot(project, ["--script", ProjectSettings.globalize_path(TESTS)], output)
	printraw(output[1])
	if status == 0 and output[1].contains("SCRIPT ERROR"):
		print("FAIL  a SCRIPT ERROR was logged, above: the checks after it in its test did not run")
		return 1
	return status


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
