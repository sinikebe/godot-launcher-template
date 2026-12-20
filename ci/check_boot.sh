#!/usr/bin/env bash
# Boots the project headless, and fails when it logs an error.
#
# ci.yml used to run this boot as one line and decide by its exit status, under a
# comment promising that "any parse error, bad preload or broken scene reference
# fails the job here". Godot exits 0 after every one of them (#71). A parse error
# in the main scene's script, a preload of a missing file in BuildInfo -- after
# which nothing mounts a content pack -- and a build_version.gd the launcher no
# longer fits (#59) each print their error and carry on, so the step could not
# fail on what it was there to catch. This reads what the boot printed.
#
# It boots the main scene with every autoload, as a player's launch does, and
# counts what ci/check_play_scene.sh counts for Play's scene: lines that begin
# ERROR:, SCRIPT ERROR: or SHADER ERROR:. ERROR: is in because a scene that names a
# missing file in an [ext_resource] logs nothing else. A push_error() of the game's
# own, in an autoload or in the launcher's hooks, therefore fails the check as well,
# as it does there.
#
# Not counted, as there: warnings; the report Godot's editor and debug builds print
# as the process exits, of objects and RIDs left behind, which no player sees; and a
# line that does not begin with the word, because something printed text without a
# newline first.
#
# What it cannot see: --quit-after counts frames, so about a second is run. That is
# every autoload's and the main scene's _ready() and what follows at once, not an
# error behind a timer or a download. And it runs headless, with no window or
# display, so code that assumes one logs errors here that a player's device would
# not (docs/TROUBLESHOOTING.md).
#
# BOOT_TIMEOUT (seconds, default below) ends a boot that never reaches
# --quit-after, which only a project that yields does.
#
# BOOT_IGNORE, empty unless a game sets it, is an extended regular expression: an
# error line it matches anywhere is not counted. It is for an error only the CI
# machine has, such as a GDExtension with no Linux library, which Godot reports
# on every headless boot of a game that ships it for Windows alone. Set it under
# env: on the step, as narrowly as the line allows; what it left out is listed.
# One that would match every line (an empty alternative, ".*") is refused.
#
# Needs the project imported first (ci.yml's "Import project" step runs before it)
# and Godot at GODOT, which defaults to where ci/install_godot.sh puts it. Run in a
# scratch HOME and XDG dirs, so user:// starts empty as it does on a fresh GitHub
# machine: on a runner that keeps its home between jobs, the settings, update state
# or downloaded pack an earlier run left there would otherwise carry into this one.
set -euo pipefail

# Before HOME is replaced below.
GODOT="${GODOT:-$HOME/godot/godot}"
# Frames, not seconds. See above.
QUIT_AFTER=120
RUN_TIMEOUT="${BOOT_TIMEOUT:-120}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if ! command -v "$GODOT" >/dev/null 2>&1; then
	echo "::error::Godot is not at ${GODOT}. Set GODOT, or run ci/install_godot.sh first." >&2
	exit 1
fi

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

echo "Booting the project for ${QUIT_AFTER} frames."
guard=()
if command -v timeout >/dev/null 2>&1; then
	guard=(timeout --kill-after=10 "$RUN_TIMEOUT")
fi
status=0
# Into a file, not a $(...) pipe: a process the project spawns inherits the pipe, and the
# shell would wait for it to close it, however long that process lives.
HOME="$scratch" XDG_DATA_HOME="$scratch/data" XDG_CONFIG_HOME="$scratch/config" XDG_CACHE_HOME="$scratch/cache" \
	${guard[@]+"${guard[@]}"} "$GODOT" --headless --path . --quit-after "$QUIT_AFTER" >"$scratch/out" 2>&1 || status=$?
out="$(cat "$scratch/out")"
printf '%s\n' "$out"

if [[ "$status" -eq 124 || "$status" -eq 137 ]]; then
	echo "::error::The project was still running after ${RUN_TIMEOUT} seconds. A loop in an autoload or the main scene never ends, or something in _ready() waits for what will not come." >&2
	exit 1
fi
if [[ "$status" -ne 0 ]]; then
	echo "::error::The project could not be booted: Godot exited with status ${status}." >&2
	exit 1
fi
logged="$(grep -E '^((SCRIPT|SHADER) )?ERROR:' <<<"$out" || true)"
LEFT_AT_EXIT='^ERROR: ([0-9]+ resources still in use at exit|[0-9]+ RID allocations of type .* were leaked at exit|Pages in use exist at exit in PagedAllocator)'
left="$(grep -E "$LEFT_AT_EXIT" <<<"$logged" || true)"
errors="$(grep -vE "$LEFT_AT_EXIT" <<<"$logged" || true)"
ignored=""
# A YAML block scalar (BOOT_IGNORE: |) ends in a newline. grep reads a newline as
# the end of one expression and the start of another, and the empty one after it
# matches every line, so that newline alone would switch the whole check off.
BOOT_IGNORE="${BOOT_IGNORE:-}"
while [[ "$BOOT_IGNORE" == *$'\n' || "$BOOT_IGNORE" == *$'\r' ]]; do
	BOOT_IGNORE="${BOOT_IGNORE%?}"
done
if [[ -n "$BOOT_IGNORE" ]]; then
	# grep exits 2 on an expression it cannot read. Taken as "no match", that
	# would leave no errors at all, and the check would pass on anything.
	grep -qE -- "$BOOT_IGNORE" </dev/null && unreadable=0 || unreadable=$?
	if [[ "$unreadable" -gt 1 ]]; then
		echo "::error::BOOT_IGNORE is not an extended regular expression grep can read: ${BOOT_IGNORE}" >&2
		exit 1
	fi
	# An expression that matches an empty line matches every line: an empty
	# alternative ("steam|"), a blank line among several, ".*". Every error would
	# be left out, and the step would pass on a parse error.
	if grep -qE -- "$BOOT_IGNORE" <<<""; then
		echo "::error::BOOT_IGNORE matches an empty line, so it would match every error and nothing would be checked. Look for an empty alternative (\"a|\"), a blank line in it, or \".*\": ${BOOT_IGNORE}" >&2
		exit 1
	fi
	ignored="$(grep -E -- "$BOOT_IGNORE" <<<"$errors" || true)"
	errors="$(grep -vE -- "$BOOT_IGNORE" <<<"$errors" || true)"
fi
if [[ -n "$ignored" ]]; then
	echo "Not counted, as BOOT_IGNORE matches them:"
	printf '%s\n' "$ignored"
fi
if [[ -n "$errors" ]]; then
	echo "::error::The project logged errors when it booted headless, listed above. Godot exits 0 after them, so they are read here. See docs/TROUBLESHOOTING.md, \"The CI boot check fails\"." >&2
	exit 1
fi
if [[ -n "$left" ]]; then
	echo "Not counted: the ERROR lines above that report what was left behind as Godot exited."
fi
echo "The project booted without logging an error."
