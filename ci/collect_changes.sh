#!/usr/bin/env bash
# Collects the patch notes for this release.
#
# Writes two files that make_manifest.py folds into the manifest:
#   build/notes/changes.json    - this release's changes, as a JSON string array
#   build/notes/previous.json   - the latest release's manifest, if there is
#                                 one, so its changelog can be carried forward
# and one for the release page, which publish_release.sh reads when it is there:
#   build/notes/changes_full.json - the same changes without the cap on their number
#
# Carrying the history forward matters: a player who is several releases behind
# should see everything that happened since their build, not only the newest
# entry.
#
# The notes start where the latest release was built: the "commit" its manifest
# records. That works the same whether releases are published to this repository
# or, with RELEASE_REPO, to a separate public one that holds only releases and
# shares none of this history. Without a token, or without a usable manifest, it
# falls back to the newest "v<name>+<n>" tag in this repository.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

OUT_DIR="build/notes"
mkdir -p "$OUT_DIR"
# A manifest left by an earlier run must not be carried forward as this one's.
rm -f "$OUT_DIR/previous.json"

# Where releases are published. gh reads GH_REPO, so every gh call below asks
# that repository; unset, gh uses this checkout's own.
RELEASE_REPO="${RELEASE_REPO:-${GITHUB_REPOSITORY:-}}"
if [[ -n "$RELEASE_REPO" ]]; then
	export GH_REPO="$RELEASE_REPO"
fi

# Pull the latest release's manifest. Absent on the very first release, and a
# failure here must not break the build.
PREV_COMMIT=""
if [[ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
	FROM_REPO="$RELEASE_REPO"
	# A releases repository with no release yet is a game moving to one: its
	# releases so far are in this repository, and so is the history its players
	# have. Only when GitHub says there is none -- a 404 for the latest release,
	# which drafts and prereleases never are. Any other error is not "none".
	# `gh api`, which every gh has, rather than `gh release list --json`, which
	# gh before 2.43 rejects.
	if [[ -n "${GITHUB_REPOSITORY:-}" && "${RELEASE_REPO,,}" != "${GITHUB_REPOSITORY,,}" ]]; then
		if LATEST_ERR="$(gh api "repos/${RELEASE_REPO}/releases/latest" --silent 2>&1)"; then
			:
		elif [[ "$LATEST_ERR" == *"(HTTP 404)"* ]]; then
			echo "${RELEASE_REPO} has no release yet; starting from the latest release in ${GITHUB_REPOSITORY}."
			FROM_REPO="$GITHUB_REPOSITORY"
			export GH_REPO="$FROM_REPO"
		else
			echo "::warning::Could not tell whether ${RELEASE_REPO} has a release yet, so the notes start from its latest release, if any: ${LATEST_ERR}"
		fi
	fi
	if gh release download --pattern manifest.json --output "$OUT_DIR/previous.json" --clobber 2>/dev/null; then
		echo "Carried forward the changelog of the latest release${FROM_REPO:+ in ${FROM_REPO}}."
		# Checked as hex before git sees it: the manifest is downloaded, and a value
		# starting with "-" would otherwise reach git as an option.
		PREV_COMMIT="$(python3 -I - "$OUT_DIR/previous.json" <<'PY'
import json, re, sys

try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        commit = json.load(fh).get("commit", "")
except (ValueError, OSError, AttributeError):
    commit = ""
if isinstance(commit, str) and re.fullmatch(r"[0-9a-f]{7,40}", commit):
    print(commit)
PY
)"
	else
		rm -f "$OUT_DIR/previous.json"
		echo "No previous manifest to carry forward."
	fi
fi

RANGE=""
RERUN=false
if [[ -n "$PREV_COMMIT" ]]; then
	if PREV_FULL="$(git rev-parse --verify --quiet "${PREV_COMMIT}^{commit}")"; then
		if [[ "$PREV_FULL" == "$(git rev-parse HEAD)" ]]; then
			# The latest release was built from this very commit: this is a re-run, and
			# the range since it is empty. Describe what that release described.
			echo "The latest release was built from this commit; reusing its notes."
			RERUN=true
		else
			echo "Previous release: commit ${PREV_COMMIT}"
			RANGE="${PREV_COMMIT}..HEAD"
		fi
	else
		echo "The latest release was built from ${PREV_COMMIT}, which is not in this history; falling back to release tags."
	fi
fi

# Whether the release page lists the changes past the cap (#113). FULL_RELEASE_NOTES, a
# repository variable, says "on" or "off". Without it: on, except on a separate releases
# repository, which is public when this code may not be. A game that has shown its players
# twenty commit subjects a release publishes more of them only when it says so.
SEPARATE_REPO=false
if [[ -n "${GITHUB_REPOSITORY:-}" && "${RELEASE_REPO,,}" != "${GITHUB_REPOSITORY,,}" ]]; then
	SEPARATE_REPO=true
fi
LIST_ALL=true
if [[ "$SEPARATE_REPO" == true ]]; then
	LIST_ALL=false
fi
case "${FULL_RELEASE_NOTES:-}" in
	"") ;;
	on) LIST_ALL=true ;;
	off) LIST_ALL=false ;;
	*)
		# The shorter page: what is published cannot be taken back.
		LIST_ALL=false
		echo "::warning::FULL_RELEASE_NOTES is neither \"on\" nor \"off\", so the release page lists what the game shows, as with \"off\"."
		;;
esac
if [[ -z "$RANGE" ]]; then
	# Release tags are "v<name>+<content_version>", and content_version is the commit
	# count, so sorting numerically on the suffix gives the true previous release.
	# The current release's own tag, there when this is a re-run, is left out with
	# --no-contains: starting from it found no notes at all, and published none over
	# the ones the release had.
	PREV_TAG="$(git tag --list 'v*+*' --no-contains HEAD \
		| awk -F'+' 'NF==2 && $2 ~ /^[0-9]+$/ {print $2"\t"$0}' \
		| sort -n -k1,1 \
		| tail -1 \
		| cut -f2-)"

	if [[ -n "$PREV_TAG" ]]; then
		echo "Previous release: ${PREV_TAG}"
		RANGE="${PREV_TAG}..HEAD"
	else
		if [[ "$RERUN" == false ]]; then
			echo "No previous release found; describing the whole history."
		fi
		RANGE="HEAD"
		# Not every commit there has ever been on a separate repository's release page, even
		# with the variable on: with no tags here, a manifest that failed to download is
		# enough to get to this point.
		if [[ "$SEPARATE_REPO" == true ]]; then
			LIST_ALL=false
		fi
	fi
fi

# Subject lines only, newest first, merges dropped.
git log --no-merges --pretty=format:%s "$RANGE" > "$OUT_DIR/changes.txt" || true

python3 -I - "$OUT_DIR" "$RERUN" "$LIST_ALL" <<'PY'
import json, sys

out_dir, rerun, list_all = sys.argv[1], sys.argv[2] == "true", sys.argv[3] == "true"

# The cap on the notes players are shown in the game. The manifest and the notes baked
# into the build both read changes.json, so they show the same lines: the manifest is
# fetched on every launch and the baked notes ship in every build, and a first release on
# top of a long history would otherwise put every commit it has ever had in both. The
# lines past it are for the GitHub release page alone, in changes_full.json (#113).
MAX_LINES = 20


def capped(changes):
    if len(changes) <= MAX_LINES:
        return changes
    # Newest first, so the oldest are the ones left out -- and the reader is told.
    # Always two or more: one line over the cap is still two lines left out.
    # publish_release.sh looks for this line, to put the ones it counts under it.
    more = len(changes) - (MAX_LINES - 1)
    return changes[: MAX_LINES - 1] + ["…and %d more changes." % more]


with open(out_dir + "/changes.txt", encoding="utf-8") as fh:
    lines = [line.strip() for line in fh if line.strip()]
# Drop the housekeeping commits nobody wants in a player-facing patch note.
NOISE = ("bump ", "chore", "ci:", "wip", "merge ", "revert ")
full = [l for l in lines if not l.lower().startswith(NOISE)]
changes = capped(full)

if rerun:
    # What that release's manifest says of it, which stops at the cap too. The commits
    # since the release before it have the rest, if they are the ones it was made from.
    changes = []
    try:
        with open(out_dir + "/previous.json", encoding="utf-8") as fh:
            entry = json.load(fh)["changelog"][0]
        if isinstance(entry["changes"], list):
            changes = capped([str(c) for c in entry["changes"]])
    except (ValueError, OSError, KeyError, IndexError, TypeError):
        pass
    if capped(full) != changes:
        full = changes
if not list_all:
    full = changes

for name, notes in (("changes.json", changes), ("changes_full.json", full)):
    with open(out_dir + "/" + name, "w", encoding="utf-8") as fh:
        json.dump(notes, fh, indent=2)
print(f"{len(changes)} change(s) collected")
PY
