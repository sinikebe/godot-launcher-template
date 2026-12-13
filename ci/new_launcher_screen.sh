#!/usr/bin/env bash
# Starts a game's own launcher screen from the launcher's default one.
#
# Copies addons/launcher/screen/default_screen.tscn to res://launcher_screen.tscn
# and its script to res://launcher_screen.gd, the copy pointing at the copied
# script. Both are then the game's: outside addons/launcher/, which every sync
# replaces, and free to change in any way. The launcher shows the screen from then
# on. Its dialog stays an instance of the launcher's default one, which keeps
# receiving the launcher's fixes until the game makes it local. See docs/SCREEN.md.
#
# Never overwrites. Usage: bash ci/new_launcher_screen.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

SRC_SCENE="addons/launcher/screen/default_screen.tscn"
SRC_SCRIPT="addons/launcher/screen/default_screen.gd"
SCENE="launcher_screen.tscn"
SCRIPT="launcher_screen.gd"

for file in "$SRC_SCENE" "$SRC_SCRIPT"; do
	if [[ ! -f "$file" ]]; then
		echo "::error::${file} is missing: run this from a project with the launcher in addons/launcher/." >&2
		exit 1
	fi
done
for file in "$SCENE" "$SCRIPT"; do
	# -L too: a dangling link would be written through, creating its target.
	if [[ -e "$file" || -L "$file" ]]; then
		echo "::error::${file} exists already. Not overwriting it: move it away first to start again." >&2
		exit 1
	fi
done

# The script's ext_resource may carry a uid, which Godot resolves before the path:
# left in, the copy would still run the launcher's script. So may the scene's own
# header, a uid the copy would then share with the default screen. Both dropped,
# Godot gives the copies their own the first time the editor opens them.
script_line="path=\"res://${SRC_SCRIPT}\""
copy=$(sed -e '/^\[gd_scene /s| uid="[^"]*"||' \
	-e "\\|${script_line}|{s| uid=\"[^\"]*\"||;s|${script_line}|path=\"res://${SCRIPT}\"|;}" "$SRC_SCENE")
if ! grep -qF "path=\"res://${SCRIPT}\"" <<<"$copy"; then
	echo "::error::${SRC_SCENE} does not reference ${SRC_SCRIPT} as expected; copy the screen by hand (docs/SCREEN.md)." >&2
	exit 1
fi
cp "$SRC_SCRIPT" "$SCRIPT"
printf '%s\n' "$copy" >"$SCENE"

echo "Created ${SCENE} and ${SCRIPT}. The launcher shows them from now on: open ${SCENE} in Godot to make it yours."
