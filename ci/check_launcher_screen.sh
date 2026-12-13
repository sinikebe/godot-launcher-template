#!/usr/bin/env bash
# Opens the launcher headless and fails on what is wrong with the screen it shows.
#
# A game can give the launcher a screen of its own, res://launcher_screen.tscn
# (docs/SCREEN.md). When something about it does not fit -- it was made for another
# version of the launcher's screen parts, a part is the wrong class or named twice,
# its dialog is missing a part, or it cannot be loaded at all -- the launcher logs it
# and carries on, falling back where it must, so that players keep getting updates.
# Godot exits 0 all the same. This is where a developer finds out: after a launcher
# sync above all, which may change the parts a screen has to fit.
#
# ci/check_launcher_screen.gd opens the launcher, opens and closes a dialog, and
# prints what it found; this fails on what it reports, and on any SCRIPT ERROR
# logged meanwhile: the screen's scripts, or the game's launcher_hooks.gd, which
# runs first. Without a screen of the game's own it checks the default one, and
# passes.
#
# Needs the project imported first (ci.yml's "Import project" step runs before it).
# Usage: bash ci/check_launcher_screen.sh       (Godot at $GODOT, else ~/godot/godot)
set -euo pipefail

GODOT="${GODOT:-$HOME/godot/godot}"
RUN_TIMEOUT="${LAUNCHER_SCREEN_TIMEOUT:-120}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if ! command -v "$GODOT" >/dev/null 2>&1; then
	echo "::error::Godot is not at ${GODOT}. Set GODOT, or run ci/install_godot.sh first." >&2
	exit 1
fi

# A scratch HOME and XDG dirs, so user:// starts empty, as on a player's first launch.
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

guard=()
if command -v timeout >/dev/null 2>&1; then
	guard=(timeout --kill-after=10 "$RUN_TIMEOUT")
fi

status=0
HOME="$scratch" XDG_DATA_HOME="$scratch/data" XDG_CONFIG_HOME="$scratch/config" XDG_CACHE_HOME="$scratch/cache" \
	${guard[@]+"${guard[@]}"} "$GODOT" --headless --path . --script ci/check_launcher_screen.gd >"$scratch/out" 2>&1 || status=$?
out="$(cat "$scratch/out")"
printf '%s\n' "$out"

if [[ "$status" -eq 124 || "$status" -eq 137 ]]; then
	echo "::error::The launcher's screen was still running after ${RUN_TIMEOUT} seconds. Something in its _ready() waits for what will not come." >&2
	exit 1
fi
if grep -q 'SCRIPT ERROR' <<<"$out"; then
	echo "::error::A script logged a SCRIPT ERROR as the launcher opened or showed a dialog, listed above: the screen's, or launcher_hooks.gd's." >&2
	exit 1
fi
if [[ "$status" -ne 0 ]] || ! grep -qx 'Launcher screen: no problems' <<<"$out"; then
	echo "::error::The launcher's screen does not fit this launcher: see the FAIL lines above, and docs/SCREEN.md." >&2
	exit 1
fi
echo "The launcher's screen fits this launcher."
