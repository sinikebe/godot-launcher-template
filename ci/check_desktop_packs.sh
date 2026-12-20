#!/usr/bin/env bash
# Fails when a desktop export preset would export a different content pack from
# the one the release publishes for it.
#
# release.yml exports ONE desktop content pack, from the "Windows Desktop" preset,
# and publishes it under content:windows, content:linux and content:macos. That is
# sound only while the desktop presets export the same bytes, which they do until
# one of them differs in what decides a pack's contents: custom_features on any
# of them; texture_format/* on the Linux preset; and on the macOS preset
# binary_format/architecture, since its texture_format/* options have no effect
# (Godot 4.7). "universal" and "x86_64" export the desktop pack byte for byte;
# "arm64" adds an ETC2/ASTC variant of every VRAM-compressed texture. A build made
# from a preset that differs is sent a pack that is not the one it was exported
# with, and no run fails (#62). Checked, not assumed.
#
# For each preset named exactly "Linux" or "macOS" in export_presets.cfg -- Godot's
# own names for them, and for Linux the one release.yml builds from -- this exports
# its pack and compares it, byte for byte, with the desktop pack ci.yml has just
# exported. A project with neither preset exports nothing extra and passes.
#
# With PCK encryption on, two exports of one pack differ as well, since each is
# encrypted with a random seed. Nothing can be compared then, and this only says so.
#
# Usage: bash ci/check_desktop_packs.sh [desktop pack]
#   default: build/content/content-desktop.pck, where ci.yml exports it.
# Needs the project imported, and Godot at GODOT, which defaults to where
# ci/install_godot.sh puts it.
set -euo pipefail

GODOT="${GODOT:-$HOME/godot/godot}"
PRESETS=("Linux" "macOS")

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

DESKTOP="${1:-build/content/content-desktop.pck}"

has_preset() {
	# As release.yml finds the "Linux" preset. Tolerant of Windows line endings.
	grep -qE "^name[[:space:]]*=[[:space:]]*\"$1\"[[:space:]]*\$" export_presets.cfg 2>/dev/null
}

found=()
for preset in "${PRESETS[@]}"; do
	if has_preset "$preset"; then
		found+=("$preset")
	fi
done
if (( ${#found[@]} == 0 )); then
	echo "No export preset named \"Linux\" or \"macOS\", so the desktop content pack has nothing to be compared with."
	exit 0
fi

if grep -qE '^encrypt_pck[[:space:]]*=[[:space:]]*true' export_presets.cfg; then
	echo "::notice::PCK encryption is on, so the content pack of ${found[*]} is not compared with the desktop one. Keep custom_features the same as \"Windows Desktop\" on each, texture_format/* too on \"Linux\", and binary_format/architecture at \"universal\" or \"x86_64\" on \"macOS\"."
	exit 0
fi

if [[ ! -f "$DESKTOP" ]]; then
	echo "::error::There is no desktop content pack at ${DESKTOP} to compare with. Export it first, as ci.yml's \"Export content packs\" step does." >&2
	exit 1
fi
if ! command -v "$GODOT" >/dev/null 2>&1; then
	echo "::error::Godot is not at ${GODOT}. Set GODOT, or run ci/install_godot.sh first." >&2
	exit 1
fi

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

failed=0
number=0
for preset in "${found[@]}"; do
	number=$((number + 1))
	pack="$scratch/check-${number}.pck"
	if ! "$GODOT" --headless --path . --export-pack "$preset" "$pack" || [[ ! -f "$pack" ]]; then
		echo "::error::The \"${preset}\" preset's content pack could not be exported, so it could not be compared with the desktop one." >&2
		failed=1
	elif ! cmp -s "$DESKTOP" "$pack"; then
		if [[ "$preset" == "macOS" ]]; then
			# Its texture_format/* options change nothing; the architecture does.
			advice="Set its binary_format/architecture to \"universal\" or \"x86_64\" (\"arm64\" adds ETC2/ASTC textures the desktop pack does not hold), and give the two presets the same custom_features."
		else
			advice="Give the two presets the same texture_format/* options and custom_features."
		fi
		echo "::error::The \"${preset}\" preset exports a different content pack from \"Windows Desktop\", but the release publishes the Windows one for it. ${advice}" >&2
		failed=1
	else
		echo "The \"${preset}\" preset exports the same content pack as \"Windows Desktop\"."
	fi
done
exit "$failed"
