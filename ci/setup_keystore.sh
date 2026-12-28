#!/usr/bin/env bash
# Materialises the Android signing key for this build.
#
# SECURITY NOTES -- this script deliberately:
#   * never echoes a secret, and never puts one on a command line (which would
#     be visible in process listings) or into $GITHUB_ENV (which is not masked);
#   * writes the keystore under $RUNNER_TEMP, OUTSIDE the workspace, so no
#     release/artifact glob can ever sweep it up;
#   * leaves the passwords to be injected straight from the `secrets` context
#     into the export step's env, where Actions masks them automatically.
# It only ever prints the PATH of the keystore, which is not sensitive.
set -euo pipefail

KEYSTORE_DIR="${RUNNER_TEMP:-/tmp}/launcher-signing"
mkdir -p "$KEYSTORE_DIR"
chmod 700 "$KEYSTORE_DIR"
KEYSTORE_PATH="${KEYSTORE_DIR}/android.keystore"

emit() {
	echo "$1"
	if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
		echo "$1" >> "$GITHUB_OUTPUT"
	fi
}

if [[ -n "${ANDROID_KEYSTORE_BASE64:-}" ]]; then
	# Fed through stdin rather than an argument so it never reaches the process table.
	# A failing decode is tested here rather than left to set -e, which would stop the script
	# before the message below could print and leave the half-written file behind. base64's own
	# complaint stays visible (it names the problem, never the input), so a cause other than a bad
	# secret, such as a full disk, shows up next to the annotation.
	if ! printf '%s' "$ANDROID_KEYSTORE_BASE64" | base64 -d > "$KEYSTORE_PATH" \
		|| [[ ! -s "$KEYSTORE_PATH" ]]; then
		rm -f "$KEYSTORE_PATH"
		echo "::error::ANDROID_KEYSTORE_BASE64 did not decode to a usable keystore." >&2
		exit 1
	fi
	chmod 600 "$KEYSTORE_PATH"
	emit "kind=release"
	emit "path=${KEYSTORE_PATH}"
	echo "Signing with the release keystore from repository secrets."
	exit 0
fi

# ---------------------------------------------------------------------------
# Fallback: a throwaway debug key, so the pipeline still produces an installable
# APK before anyone has configured signing secrets.
#
# It is restored from the Actions cache under a fixed key so the SIGNATURE STAYS
# THE SAME between runs. That matters: Android refuses to update an installed
# app whose new APK is signed with a different key, so a freshly generated key
# on every run would break in-place self-update entirely.
# ---------------------------------------------------------------------------
CACHE_DIR="${KEYSTORE_CACHE_DIR:-${RUNNER_TEMP:-/tmp}/launcher-keystore-cache}"
mkdir -p "$CACHE_DIR"
CACHED="${CACHE_DIR}/debug.keystore"

# The name as a value in keytool's distinguished name, where , + ; < > = " \ and a leading
# "#" have a meaning: unescaped, a game called "Papers, Please" made keytool fail (RFC 4514).
# A space is escaped at either end, where it would be dropped. Any other name comes out
# as it went in. A backslash is written as its hex code, since Java can misread a "\\" that a
# separator follows. Java drops a space before hex codes that end the name, so that space is
# escaped too. LC_ALL=C, so that sed takes a name in any encoding.
dn_escape() {
	printf '%s' "$1" | LC_ALL=C sed -e 's/\\/\\5C/g' -e 's/[,+;<>="]/\\&/g' \
		-e 's/ \(\(\\5C\)*\)$/\\ \1/' -e 's/^[# ]/\\&/'
}

if [[ -s "$CACHED" ]]; then
	echo "Reusing the cached debug keystore (signature stays stable)."
else
	echo "Generating a debug keystore (no ANDROID_KEYSTORE_BASE64 secret is set)."
	DN_NAME="$(dn_escape "${GAME_NAME:-Game}")"
	keytool -genkeypair \
		-keystore "$CACHED" \
		-storepass android \
		-keypass android \
		-alias androiddebugkey \
		-keyalg RSA \
		-keysize 2048 \
		-validity 10950 \
		-dname "CN=${DN_NAME} Debug, OU=CI, O=${DN_NAME}, L=, S=, C=US" \
		-noprompt
fi

cp "$CACHED" "$KEYSTORE_PATH"
chmod 600 "$KEYSTORE_PATH"
emit "kind=debug"
emit "path=${KEYSTORE_PATH}"

{
	echo "### ⚠️ Signed with a throwaway debug key"
	echo ""
	echo "No \`ANDROID_KEYSTORE_BASE64\` secret is configured, so this APK was signed"
	echo "with a CI-generated debug key kept alive by the Actions cache."
	echo ""
	echo "Actions caches are evicted after 7 days without a hit. If that happens a new"
	echo "key is generated, and Android will then refuse to update any already-installed"
	echo "copy in place — testers would have to uninstall first."
	echo ""
	echo "See \`docs/UPDATES.md\` for how to create a real keystore and add it as a secret."
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
