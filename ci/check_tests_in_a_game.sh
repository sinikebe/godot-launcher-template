#!/usr/bin/env bash
# Runs the launcher's checks that open Godot in a game that is not the demo.
#
# A game cannot change ci/: a launcher sync replaces it. So a check in there that
# passes in this template and fails in a game leaves that game's pull requests red
# for good, and the demo project cannot show it. The GDScript tests did so in every
# game with a scene behind Play or an autoload of its own (#175).
#
# This makes such a game in a scratch copy of the project, with ci/new_game.sh and
# then with what a developer changes: the launcher's settings, its screen and hooks,
# the main scene, autoloads that need a scene around them, change it, load from a
# thread, or cannot be freed before they are ready, and GDScript warnings taken for
# errors. Then it runs there what ci.yml runs.
#
# For the template alone: ci.yml skips it anywhere else.
#
# Usage: bash ci/check_tests_in_a_game.sh       (Godot at $GODOT, else ~/godot/godot)
set -euo pipefail

export GODOT="${GODOT:-$HOME/godot/godot}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if ! command -v "$GODOT" >/dev/null 2>&1; then
	echo "::error::Godot is not at ${GODOT}. Set GODOT, or run ci/install_godot.sh first." >&2
	exit 1
fi
if [[ ! -d "$ROOT/template" ]]; then
	echo "::error::There is no template/ here, so this is a game already: run its own checks." >&2
	exit 1
fi

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
cp -R "$ROOT/." "$scratch/game"
cd "$scratch/game"

bash ci/new_game.sh "Star Miner" com.example.starminer example/star-miner

cat > launcher_config.tres <<'TRES'
[gd_resource type="Resource" script_class="LauncherConfig" load_steps=2 format=3]

[ext_resource type="Script" path="res://addons/launcher/launcher_config.gd" id="1"]

[resource]
script = ExtResource("1")
game_title = "STAR MINER"
play_scene = "res://main.tscn"
play_text = "Launch"
show_quit = false
extra_buttons = PackedStringArray("Credits", "Settings")
menu_orientation = 1
update_repo = "example/star-miner"
check_on_launch = false
show_update_bar = false
hide_deleted_files = true
build_catalog_url = "https://example.com/builds.json"
build_catalog_default_branch = "trunk"
switch_app_builds = false
kept_builds = 0
builds_show_newest = false
builds_local_time = false
builds_divider = false
builds_install_latest = false
TRES

cat > launcher_screen.tscn <<'TSCN'
[gd_scene load_steps=2 format=3]

[ext_resource type="PackedScene" path="res://addons/launcher/screen/default_screen.tscn" id="1"]

[node name="Screen" instance=ExtResource("1")]
modulate = Color(1, 0.95, 0.9, 1)
TSCN
cat > boot.tscn <<'TSCN'
[gd_scene load_steps=2 format=3]

[ext_resource type="Script" path="res://boot.gd" id="1"]

[node name="Boot" type="Control"]
script = ExtResource("1")
TSCN
cat > boot.gd <<'GD'
extends Control


func _ready() -> void:
	Scenes.go_to.call_deferred("res://addons/launcher/launcher.tscn")
GD
cat > main.tscn <<'TSCN'
[gd_scene format=3]

[node name="Main" type="Node2D"]

[node name="Ship" type="Label" parent="."]
text = "Ship"
TSCN
cat > music.gd <<'GD'
extends Node
## Plays each scene its music: it takes for granted that a scene is running.

var playing: String = ""


func _ready() -> void:
	playing = get_tree().current_scene.scene_file_path
GD
cat > scenes.gd <<'GD'
extends Node
## Changes the scene, much as Godot's documentation on singletons does.

var scene: Node = null
var played: Dictionary = {}


func _ready() -> void:
	scene = get_tree().root.get_child(-1)


func _process(delta: float) -> void:
	var before: float = played.get(scene.name, 0.0)
	played[scene.name] = before + delta


func go_to(path: String) -> void:
	get_tree().current_scene.free()
	var next: PackedScene = load(path)
	scene = next.instantiate()
	get_tree().root.add_child(scene)
	get_tree().current_scene = scene
GD
cat > telemetry.gd <<'GD'
extends Node
## Has a thread from before it is ready, and a connection to close as it is freed.

var thread: Thread = Thread.new()
var leaving: Semaphore = Semaphore.new()
var peer: StreamPeerTCP = null


func _init() -> void:
	if thread.start(leaving.wait) != OK:
		push_error("No thread for the telemetry.")


func _ready() -> void:
	peer = StreamPeerTCP.new()


func _exit_tree() -> void:
	leaving.post()
	var _result: Variant = thread.wait_to_finish()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		peer.disconnect_from_host()
GD
cat > loader.gd <<'GD'
extends Node
## Reads the saved games in a thread, which hands them over once it has them all.

var thread: Thread = Thread.new()
var saves: Array[Dictionary] = []


func _ready() -> void:
	if thread.start(_read) != OK:
		push_error("No thread for the loader.")


func _read() -> void:
	var found: Array[Dictionary] = []
	for slot: int in 30:
		OS.delay_msec(10)
		found.append({"slot": slot})
	_done.call_deferred(found)


func _done(found: Array[Dictionary]) -> void:
	var _result: Variant = thread.wait_to_finish()
	saves = found
GD
cat > launcher_hooks.gd <<'GD'
extends Node


func _launcher_opening(launcher: Control) -> void:
	launcher.modulate = Color(1.0, 0.95, 0.9)
	# Straight to the game when started from the editor's program, as in these checks.
	if OS.has_feature("editor"):
		Scenes.go_to.call_deferred("res://main.tscn")
GD

python3 -I - <<'PY'
import pathlib
import re

project = pathlib.Path("project.godot")
text = project.read_text(encoding="utf-8")


def replace(pattern, new):
    global text
    text, found = re.subn(pattern, lambda _: new, text, flags=re.M)
    if found != 1:
        raise SystemExit(f"::error::project.godot has {found} lines like {pattern}, not one")


replace(r'^run/main_scene=.*$', 'run/main_scene="res://boot.tscn"')
replace(r'^UpdateService=.*$', 'UpdateService="*res://addons/launcher/update_service.gd"\n'
        'Music="*res://music.gd"\nScenes="*res://scenes.gd"\nTelemetry="*res://telemetry.gd"\n'
        'Loader="*res://loader.gd"')
# Each GDScript warning Godot has by default or leaves off, as an error.
warnings = """assert_always_false assert_always_true confusable_capture_reassignment confusable_identifier
confusable_local_declaration confusable_local_usage confusable_temporary_modification deprecated_keyword empty_file
enum_variable_without_default incompatible_ternary inferred_declaration int_as_enum_without_cast int_as_enum_without_match
integer_division missing_await missing_tool narrowing_conversion redundant_await redundant_static_unload
return_value_discarded shadowed_global_identifier shadowed_variable shadowed_variable_base_class standalone_expression
standalone_ternary static_called_on_instance unassigned_variable unassigned_variable_op_assign unreachable_code
unreachable_pattern unsafe_call_argument unsafe_cast unsafe_method_access unsafe_property_access unsafe_void_return
untyped_declaration unused_local_constant unused_parameter unused_private_class_variable unused_signal
unused_variable""".split()
text += "\n[debug]\n\n" + "".join(f"gdscript/warnings/{name}=2\n" for name in warnings)
project.write_text(text, encoding="utf-8")
PY

export HOME="$scratch/home" XDG_DATA_HOME="$scratch/home/data" XDG_CONFIG_HOME="$scratch/home/config" XDG_CACHE_HOME="$scratch/home/cache"
mkdir -p "$HOME"
"$GODOT" --headless --path . --import >"$scratch/import" 2>&1 || { cat "$scratch/import"; exit 1; }

failed=()
bash ci/check_boot.sh || failed+=("ci/check_boot.sh")
bash ci/check_play_scene.sh || failed+=("ci/check_play_scene.sh")
bash ci/check_launcher_screen.sh || failed+=("ci/check_launcher_screen.sh")
# As ci.yml's step does, which reads the output too.
"$GODOT" --headless --path . --script ci/tests/run_gd_tests.gd >"$scratch/out" 2>&1 || echo "exited $?" >>"$scratch/out"
cat "$scratch/out"
if grep -qE 'SCRIPT ERROR|^exited ' "$scratch/out" || ! grep -qE '^[0-9]+ checks, 0 failed$' "$scratch/out"; then
	failed+=("ci/tests/run_gd_tests.gd")
fi

if [[ ${#failed[@]} -gt 0 ]]; then
	printf '::error::%s fails in a game, which cannot fix it: ci/ is the template'"'"'s. See above.\n' "${failed[@]}" >&2
	exit 1
fi
echo "The launcher's checks pass in a game that is not the demo."
