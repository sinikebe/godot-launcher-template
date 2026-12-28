#!/usr/bin/env bash
# Publishes (or refreshes) the GitHub release that the in-app updater polls.
#
# Asset names are intentionally version-free -- <game>.apk, <Game>.exe,
# manifest.json -- because the app fetches them through a path that does not
# change from one release to the next: /releases/latest/download/<name> normally,
# or /releases/download/branch-<name>/<asset> for a branch build.
#
# With RELEASE_BRANCH set, TAG is that branch's rolling tag and the release is
# published as a prerelease. GitHub defines the latest release as the newest one
# that is neither a prerelease nor a draft, so /releases/latest/ never returns it
# and no player on the normal update path can ever be offered it. The same tag is
# reused on every push to the branch -- `gh release upload --clobber` refreshes
# the assets in place -- which is what makes the URL the branch build polls fixed
# while its contents roll forward.
#
# With RELEASE_REPO set to another repository, the release is published there
# instead: a public repository that holds only releases, for a game whose code is
# private. Players' apps download without a token, so the releases they read must
# be public even when the code is not. The token in GH_TOKEN then needs write
# access to that repository; github.token only reaches this one.
set -euo pipefail

: "${TAG:?TAG must be set}"
: "${VERSION_NAME:?VERSION_NAME must be set}"
: "${GAME_NAME:?GAME_NAME must be set}"
: "${APK_NAME:?APK_NAME must be set}"
: "${EXE_NAME:?EXE_NAME must be set}"
# Set by a release.yml that exports a Linux app build (#140); unset or empty, a
# release without one, as every release was before.
LINUX_NAME="${LINUX_NAME:-}"
: "${BINARY_VERSION:?BINARY_VERSION must be set}"
: "${CONTENT_VERSION:?CONTENT_VERSION must be set}"
: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY must be set}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

RELEASE_DIR="${RELEASE_DIR:-build/release}"
COMMIT_SUBJECT="$(git log -1 --pretty=%s)"
SIGNING_KIND="${SIGNING_KIND:-unknown}"
# Empty -- the normal case -- publishes exactly as it always did.
RELEASE_BRANCH="${RELEASE_BRANCH:-}"
# Unset -- the normal case -- publishes to this repository, as it always did.
RELEASE_REPO="${RELEASE_REPO:-$GITHUB_REPOSITORY}"
# gh reads GH_REPO, so every gh call below publishes there.
export GH_REPO="$RELEASE_REPO"
# Extra flags for `gh release create`, which decide where its tag goes.
CREATE_FLAGS=()
SEPARATE_REPO=false
# Without regard to case, as GitHub compares repository names.
if [[ "${RELEASE_REPO,,}" != "${GITHUB_REPOSITORY,,}" ]]; then
	SEPARATE_REPO=true
	# A separate releases repository has none of this history, so its tag goes on
	# that repository's own default branch. --repo as a flag, not only GH_REPO: gh
	# otherwise refuses a tag that exists in this checkout but not over there,
	# which is every re-run of a release first published here.
	CREATE_FLAGS=(--repo "$RELEASE_REPO")
elif [[ -z "$RELEASE_BRANCH" ]]; then
	# At the commit that was built: without it GitHub tags the default branch's
	# newest commit, which is not always the one built. Not for a branch build,
	# whose commit may change .github/workflows/ relative to the default branch,
	# and GitHub will not let the workflow's own token tag such a commit.
	CREATE_FLAGS=(--target "$(git rev-parse HEAD)")
fi
# Whether the page lists the changes past the ones the game shows (#113).
# FULL_RELEASE_NOTES, a repository variable, says "on" or "off". Without it: on, except on
# a separate releases repository, which is public when this code may not be. A game that
# has shown its players twenty commit subjects a release publishes more of them only when
# it says so. Decided here, where they are published, so that nothing a workflow leaves
# out of another step can publish them.
FULL_NOTES="${FULL_RELEASE_NOTES:-}"
FULL_NOTES="${FULL_NOTES//[[:space:]]/}"
case "${FULL_NOTES,,}" in
	"") if [[ "$SEPARATE_REPO" == true ]]; then FULL_NOTES=off; else FULL_NOTES=on; fi ;;
	on) FULL_NOTES=on ;;
	off) FULL_NOTES=off ;;
	*)
		# The shorter page: what is published cannot be taken back.
		FULL_NOTES=off
		echo "::warning::FULL_RELEASE_NOTES is neither \"on\" nor \"off\", so the release page lists what the game shows, as with \"off\"."
		;;
esac

# The signing docs live in the launcher template, which is public. A game's own
# copy may not exist (one that added the launcher by hand has no docs/), and a
# private code repository's would be unreadable to anyone but its team.
DOCS_REPO="${LAUNCHER_TEMPLATE_REPO:-sinikebe/godot-launcher-template}"

# The title has the build number the app's Builds dialog shows. version_name stays the
# same until someone edits version.json, so on its own it gave every release one title.
# The launcher template's has the version in its tag, which is the launcher's: see
# release_version in ci/prepare_build.sh. A branch's rolling tag has none.
RELEASE_VERSION="$VERSION_NAME"
if [[ -z "$RELEASE_BRANCH" && "$TAG" =~ ^v(.+)\+[0-9]+$ ]]; then
	TAG_VERSION="${BASH_REMATCH[1]}"
	if [[ "$(python3 -I -c 'import json;print(json.load(open("version.json",encoding="utf-8")).get("release_version"))' 2>/dev/null)" == launcher ]]; then
		RELEASE_VERSION="$TAG_VERSION"
	fi
fi
if [[ -n "$RELEASE_BRANCH" ]]; then
	RELEASE_TITLE="${GAME_NAME} ${RELEASE_VERSION} (${RELEASE_BRANCH}, build ${CONTENT_VERSION})"
	# --prerelease is the whole mechanism, and it is not paired with an explicit
	# --latest=false: a prerelease cannot be the latest release by GitHub's own
	# definition, so one flag cannot contradict the other.
	RELEASE_FLAGS=(--prerelease)
	# Not /releases/latest/download/: that path is exactly what this release is
	# kept out of, so a link through it would hand out the players' build instead.
	DOWNLOAD_BASE="https://github.com/${RELEASE_REPO}/releases/download/${TAG}"
else
	RELEASE_TITLE="${GAME_NAME} ${RELEASE_VERSION} (build ${CONTENT_VERSION})"
	RELEASE_FLAGS=(--latest)
	DOWNLOAD_BASE="https://github.com/${RELEASE_REPO}/releases/latest/download"
fi

# Said plainly, before the first write into it makes the failure look like
# something else.
if [[ ! -d "$RELEASE_DIR" ]]; then
	echo "::error::${RELEASE_DIR} does not exist, so there is nothing to publish." >&2
	exit 1
fi

# The launcher's licence, beside the apps it is built into. MIT asks that the
# notice ship with substantial portions of the software, and no build carries
# it: the export presets include only what Godot imports as a resource. Copied
# from addons/launcher/, the code that is in the build -- not the root LICENSE,
# which is the game's own after new_game.sh, or gone. Done here rather than in
# release.yml so that a game's releases carry it after its next launcher sync,
# without copying a workflow by hand.
LICENCE_ASSET="LAUNCHER-LICENSE.txt"
if [[ -f addons/launcher/LICENSE && -s addons/launcher/LICENSE ]]; then
	cp addons/launcher/LICENSE "$RELEASE_DIR/$LICENCE_ASSET"
else
	LICENCE_ASSET=""
	echo "::warning::addons/launcher/LICENSE is missing or empty, so this release does not carry the launcher's licence. Restore it from the launcher template."
fi

# Checksums for anyone verifying a manual download. Exclude the file itself so
# reruns stay idempotent.
(
	cd "$RELEASE_DIR"
	find . -maxdepth 1 -type f ! -name 'SHA256SUMS' -printf '%P\n' | sort | xargs sha256sum > SHA256SUMS
)

NOTES="$(mktemp)"
trap 'rm -f "$NOTES"' EXIT

{
	echo "## ${RELEASE_TITLE}"
	echo ""
	if [[ -n "$RELEASE_BRANCH" ]]; then
		echo "> **Branch build — not a release.** This is the rolling prerelease for"
		echo "> \`${RELEASE_BRANCH}\`, refreshed on every push to that branch. Its Android"
		echo "> package id, its name and its saved data are what the launcher config makes"
		echo "> them: by default its branch's own, so that it installs beside the released"
		echo "> app rather than replacing it (see docs/UPDATES.md in the launcher template)."
		echo "> Only a build exported for \`${RELEASE_BRANCH}\` polls this tag; nothing built"
		echo "> from the default branch can reach it."
		echo ""
	fi
	echo "| | |"
	echo "|---|---|"
	if [[ "$RELEASE_VERSION" != "$VERSION_NAME" ]]; then
		echo "| Version in the app | \`${VERSION_NAME}\` |"
	fi
	echo "| Binary version | \`${BINARY_VERSION}\` |"
	echo "| Content version | \`${CONTENT_VERSION}\` |"
	echo "| Commit | \`$(git rev-parse --short=8 HEAD)\` — ${COMMIT_SUBJECT} |"
	if [[ -n "$RELEASE_BRANCH" ]]; then
		echo "| Branch | \`${RELEASE_BRANCH}\` |"
	fi
	echo ""
	if [[ -s "build/notes/changes.json" ]]; then
		echo "### What's new"
		echo ""
		# The lines the app shows, the last of which only counts the ones past its cap. Here
		# that line opens to list them (#113), folded so that the downloads stay in reach.
		python3 -I - build/notes/changes.json build/notes/changes_full.json "$FULL_NOTES" "$SEPARATE_REPO" <<'PY' || true
import json
import re
import sys

# GitHub refuses a release whose notes are over 125,000 characters, and a first release
# can have thousands of changes. Counted in bytes, which are never fewer, and leaving
# the difference to what goes around the list.
room = 100000


def load(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return None


def strings(data):
    return [str(line) for line in data] if isinstance(data, list) else []


def text_only(line):
    """The line with no HTML tag or comment left in it, which could end the fold or hide
    what comes after it. A link in angle brackets is neither."""
    tag = r"<(?=[!/?]|[A-Za-z][A-Za-z0-9-]*(?:[\s/>]|$))"
    # Code in backticks stays as it is: GitHub shows it as written. But not every backtick
    # opens or ends one: not an escaped one, nor one taken into a link before it.
    if re.search(r"\\`|://|www\.|\]\(|<[^\s<]*[:@]", line):
        return re.sub(tag, "&lt;", line)
    parts = re.split(r"((?<!`)(`+)(?!`).*?(?<!`)\2(?!`))", line)
    # Every third part is code, and the one after it the backticks that open it.
    parts[::3] = [re.sub(tag, "&lt;", part) for part in parts[::3]]
    del parts[2::3]
    return "".join(parts)


def bullets(lines):
    """The lines as a list, ending in a count of those there is no room for."""
    global room
    text = ""
    for done, line in enumerate(lines):
        item = f"- {text_only(line)}\n"
        size = len(item.encode("utf-8", "replace"))
        if size > room:
            room = 0
            left = len(lines) - done
            return text + f"- …and {left} more change{'' if left == 1 else 's'}.\n"
        room -= size
        text += item
    return text


shown, found, wanted, separate = strings(load(sys.argv[1])), load(sys.argv[2]), sys.argv[3], sys.argv[4]
full = []
if wanted == "on" and isinstance(found, dict):
    # Not every commit there has ever been on a separate repository's page, even when it
    # asks for the rest: with no tags here, a manifest that failed to download is enough for
    # the list to start at the first one.
    if separate != "true" or found.get("whole_history") is False:
        full = strings(found.get("changes"))
# Only the list the app's was cut from. There is none from a workflow that does not carry
# the file this far, and a game's own step may have written other notes since.
kept = len(shown) - 1
rest = full[max(kept, 0):]
if kept > 0 and full[:kept] == shown[:kept] and shown[kept] == f"…and {len(rest)} more changes.":
    text = bullets(shown[:kept])
    text += f"\n<details><summary>{shown[kept]}</summary>\n\n{bullets(rest)}\n</details>\n"
else:
    text = bullets(shown)
# In one write, whatever the runner's locale: half a list would leave the fold open.
sys.stdout.buffer.write(text.encode("utf-8", "replace"))
PY
		echo ""
	fi
	echo "### Download"
	echo ""
	echo "- **Android** — [${APK_NAME}](${DOWNLOAD_BASE}/${APK_NAME})"
	# A desktop app build with files beside its executable, such as a GDExtension's
	# libraries, is published as a zip of them all as well (package_app_build.py): the
	# executable alone would start without them. That zip is the one to link.
	WINDOWS_ZIP="${EXE_NAME%.exe}-windows.zip"
	if [[ -f "$RELEASE_DIR/$WINDOWS_ZIP" ]]; then
		echo "- **Windows** — [${WINDOWS_ZIP}](${DOWNLOAD_BASE}/${WINDOWS_ZIP}) (unzip it into a folder of its own, and keep its files together)"
	else
		echo "- **Windows** — [${EXE_NAME}](${DOWNLOAD_BASE}/${EXE_NAME}) (single self-contained file)"
	fi
	if [[ -n "$LINUX_NAME" && -f "$RELEASE_DIR/$LINUX_NAME" ]]; then
		LINUX_ZIP="${LINUX_NAME%.*}-linux.zip"
		if [[ -f "$RELEASE_DIR/$LINUX_ZIP" ]]; then
			echo "- **Linux** — [${LINUX_ZIP}](${DOWNLOAD_BASE}/${LINUX_ZIP}) (unzip it into a folder of its own, and keep its files together)"
		else
			echo "- **Linux** — [${LINUX_NAME}](${DOWNLOAD_BASE}/${LINUX_NAME}) (make it executable after downloading: \`chmod +x ${LINUX_NAME}\`)"
		fi
	fi
	echo ""
	if [[ -n "$RELEASE_BRANCH" ]]; then
		echo "Install once and this build updates itself from this tag on every launch, so"
		echo "each push to \`${RELEASE_BRANCH}\` reaches the device without another manual"
		echo "install — including a binary update, which is the part only a real device can"
		echo "prove works."
	else
		echo "Install once and the app updates itself from then on: the main menu checks this"
		echo "release feed on launch, and applies whatever it finds — a new APK on Android, or a"
		echo "content pack plus a restart when the change does not need a new binary."
	fi
	echo ""
	if [[ "$SIGNING_KIND" != "release" ]]; then
		echo "> ⚠️ This APK is signed with a CI debug key, not a release keystore."
		echo "> See [Signing](https://github.com/${DOCS_REPO}/blob/main/docs/UPDATES.md#signing)."
		echo ""
	fi
	if [[ -n "$LICENCE_ASSET" ]]; then
		echo "<sub>\`manifest.json\` is what the updater reads. \`SHA256SUMS\` covers every asset here. \`${LICENCE_ASSET}\` is the licence of the launcher built into these apps.</sub>"
	else
		echo "<sub>\`manifest.json\` is what the updater reads. \`SHA256SUMS\` covers every asset here.</sub>"
	fi
} > "$NOTES"

if gh release view "$TAG" >/dev/null 2>&1; then
	echo "Release ${TAG} exists — refreshing its assets."
	gh release upload "$TAG" "$RELEASE_DIR"/* --clobber
	# A rolling release keeps every asset an earlier build uploaded. An app build zip
	# (package_app_build.py, #140) that this build no longer makes would stay beside
	# the new executable, as a download of an older build, so it goes. Only those two
	# names: anything else, such as a build attached by hand, is left alone.
	LINUX_EXECUTABLE="${LINUX_NAME:-${EXE_NAME%.exe}.x86_64}"
	for stale in "${EXE_NAME%.exe}-windows.zip" "${LINUX_EXECUTABLE%.*}-linux.zip"; do
		if [[ ! -e "$RELEASE_DIR/$stale" ]]; then
			gh release delete-asset "$TAG" "$stale" --yes >/dev/null 2>&1 || true
		fi
	done
	gh release edit "$TAG" --title "$RELEASE_TITLE" --notes-file "$NOTES" "${RELEASE_FLAGS[@]}"
else
	gh release create "$TAG" "$RELEASE_DIR"/* \
		--title "$RELEASE_TITLE" \
		--notes-file "$NOTES" \
		${CREATE_FLAGS[@]+"${CREATE_FLAGS[@]}"} \
		"${RELEASE_FLAGS[@]}"
fi

echo "Published ${TAG}: https://github.com/${RELEASE_REPO}/releases/tag/${TAG}"

# The release is out: say whether it holds launcher files that reach nobody who
# already has the app (#53). Here rather than in release.yml so that a game's
# releases say it after its next launcher sync, without copying a workflow by hand.
# Not for a branch build, which is not the players' app. Never fails the release.
if [[ -z "$RELEASE_BRANCH" && -f ci/check_app_side.py ]]; then
	python3 -I ci/check_app_side.py || echo "::warning::Could not tell whether this release changes launcher files that only a new app build can replace."
fi
