#!/usr/bin/env bash
# Pulls the launcher from the template repository into this project.
#
# Replaces addons/launcher/ and ci/ wholesale -- those directories are owned by
# the template and must never be edited in a consuming game, or the next sync
# silently reverts the edit. Everything a project legitimately changes lives in
# its LauncherConfig resource instead.
#
# Run this from a COPY outside ci/ (the workflow does), because the sync
# overwrites this very script while it is executing.
set -euo pipefail

TEMPLATE_REPO="${LAUNCHER_TEMPLATE_REPO:-sinikebe/godot-launcher-template}"
TEMPLATE_REF="${LAUNCHER_TEMPLATE_REF:-main}"

# Owned by the template. Anything outside these paths belongs to the game.
OWNED_PATHS=("addons/launcher" "ci")

ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Fetching ${TEMPLATE_REPO}@${TEMPLATE_REF}…"
git clone --quiet --depth 1 --branch "$TEMPLATE_REF" \
	"https://github.com/${TEMPLATE_REPO}.git" "$WORK/template"

SHA="$(git -C "$WORK/template" rev-parse HEAD)"
SHORT_SHA="$(git -C "$WORK/template" rev-parse --short=8 HEAD)"
SUBJECT="$(git -C "$WORK/template" log -1 --pretty=%s)"

RECORD="addons/launcher/.launcher-sync.json"
PREVIOUS_SHA=""
if [[ -f "$RECORD" ]]; then
	PREVIOUS_SHA="$(python3 -I -c "
import json, sys
try:
    print(json.load(open('$RECORD', encoding='utf-8')).get('commit', ''))
except Exception:
    print('')
")"
fi

# GITHUB_TOKEN is not allowed to write .github/workflows/, so the starter
# workflows cannot be synced automatically. Detect when they have drifted and
# say so, rather than letting a game silently run year-old CI.
#
# Deliberately ABOVE the "already up to date" exit below. Workflows drift
# independently of the launcher SHA -- that is the entire premise of the check
# -- so running it after that exit made it unreachable in exactly the steady
# state it was written for: once a game merges its sync pull request,
# PREVIOUS_SHA equals SHA on every later scheduled run, and the check never ran
# again.
#
# What it reports is what it can show (#52). The record keeps, for each of the
# template's workflows, the hash it had when this game last took it in: so a
# copy that differs is reported as changed upstream only when the template's has
# moved since, and a game's own edit -- a branch added to release.yml, a step of
# its own in ci.yml -- is left in peace until there is something new to bring
# across. A copy still byte for byte the version the record names is the other
# case: out of date and never edited, so it goes on being reported until it is
# brought up to date. With no record of a file yet, all that can be said is that
# the two differ, and that is all that is said.
#
# "name hash" lines. Empty for a record written before these were kept.
RECORDED_WORKFLOWS="$WORK/recorded-workflows"
: > "$RECORDED_WORKFLOWS"
if [[ -f "$RECORD" ]]; then
	python3 -I - "$RECORD" > "$RECORDED_WORKFLOWS" <<'PY' || : > "$RECORDED_WORKFLOWS"
import json, re, sys

try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        workflows = json.load(fh).get("workflows")
except (OSError, ValueError, AttributeError):
    workflows = None
# The record is this repository's own file, but these reach the same sinks as the
# template's filenames below, so they are held to the same shape.
if isinstance(workflows, dict):
    for name, digest in workflows.items():
        if (re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9._-]*\.ya?ml", str(name))
                and re.fullmatch(r"[0-9a-f]{40,64}", str(digest))):
            print(name, digest)
PY
fi

recorded_hash() {
	awk -v name="$1" '$1 == name { print $2; exit }' "$RECORDED_WORKFLOWS"
}

# The file's bytes as git names them. Compared as hashes, not with diff: a diff
# that is not installed, or a file that cannot be read, exits non-zero exactly as
# a difference does, and every workflow was then reported as changed (#40).
workflow_hash() {
	git hash-object --no-filters -- "$1" 2>/dev/null
}

# What the next record will hold, written only when there is something to sync.
NEXT_WORKFLOWS="$WORK/next-workflows"
: > "$NEXT_WORKFLOWS"

WORKFLOW_CHANGED=()
WORKFLOW_DIFFERS=()
WORKFLOW_MISSING=()
WORKFLOW_RETIRED=()
WORKFLOW_UNREADABLE=()
WORKFLOW_REJECTED=0
# Both extensions: GitHub loads .yaml as it loads .yml, and a glob for one let a
# workflow the template had renamed to the other go unseen (#40).
for candidate in "$WORK/template/.github/workflows/"*.yml "$WORK/template/.github/workflows/"*.yaml; do
	[[ -f "$candidate" ]] || continue
	name="$(basename "$candidate")"
	# This name comes from the TEMPLATE repository, so it is attacker-controlled
	# if that repository is compromised. Git allows every byte but "/" and NUL in
	# a filename, and the name reaches four sinks that each read something into
	# it: $GITHUB_OUTPUT, parsed line by line, where a newline forges step outputs
	# -- a forged empty workflow_drift erases this very warning; the job log, where
	# a workflow command is recognised in either the ::cmd:: or the ##[cmd] form;
	# and $GITHUB_STEP_SUMMARY and the pull request body, both rendered as markdown.
	#
	# An allowlist, not a denylist of dangerous characters, because "dangerous" is
	# not a property of the byte -- it is a property of the sink, and the sinks
	# decode. This guard was briefly relaxed to reject only control characters, on
	# the reasoning that only a newline carries line meaning. That was wrong twice:
	# the runner maps the three literal characters %0A to a newline when it
	# unescapes an annotation, so a plain-ASCII name injects log lines; and a
	# backtick closes the markdown code span these names are printed inside, after
	# which GitHub's www. autolink turns the rest into a live link -- no "/" needed,
	# which is the only character git itself forbids.
	#
	# A leading underscore is legal: _reusable.yml is the ordinary name for a
	# called workflow, and an earlier version of this allowlist rejected it,
	# hiding a real new workflow and announcing it as though it were hostile.
	# GitHub loads any .yml in .github/workflows/ whatever it is named.
	if [[ ! "$name" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*\.ya?ml$ ]]; then
		WORKFLOW_REJECTED=$((WORKFLOW_REJECTED + 1))
		continue
	fi
	theirs="$(workflow_hash "$candidate")" || theirs=""
	was="$(recorded_hash "$name")"
	keep="$theirs"
	mine=".github/workflows/${name}"
	if [[ ! -f "$mine" ]]; then
		# Upstream-only: the template added a workflow, or split an existing one
		# in two. The old check required the file to exist here before comparing
		# it, so this case was skipped entirely -- and it is the one kind of
		# drift a game cannot notice for itself, because there is nothing on
		# disk to look at.
		WORKFLOW_MISSING+=("$name")
	elif ! ours="$(workflow_hash "$mine")" || [[ -z "$ours" || -z "$theirs" ]]; then
		# Not compared is not the same as different, and is said as itself.
		WORKFLOW_UNREADABLE+=("$name")
		keep="${was:-$theirs}"
	elif [[ "$ours" == "$theirs" ]]; then
		:
	elif [[ -z "$was" ]]; then
		WORKFLOW_DIFFERS+=("$name")
	elif [[ "$was" != "$theirs" ]]; then
		WORKFLOW_CHANGED+=("$name")
		# Still the version the record names, never edited: it stays recorded as
		# that version, and so stays reported, until it is brought up to date.
		if [[ "$ours" == "$was" ]]; then
			keep="$was"
		fi
	fi
	if [[ -n "$keep" ]]; then
		printf '%s %s\n' "$name" "$keep" >> "$NEXT_WORKFLOWS"
	fi
done

# The other direction: a workflow here that the template no longer has (#40). The
# loop above reads the template's files, so it could never name one. Only a file
# shown to be the template's is reported, never a workflow of the game's own: one
# the record names, or one the template now has under the other extension, which
# is a rename, and GitHub would go on running the old file beside the new.
for mine in .github/workflows/*.yml .github/workflows/*.yaml; do
	[[ -f "$mine" ]] || continue
	name="$(basename "$mine")"
	[[ "$name" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*\.ya?ml$ ]] || continue
	[[ ! -e "$WORK/template/.github/workflows/${name}" ]] || continue
	case "$name" in
		*.yml) twin="${name%.yml}.yaml" ;;
		*) twin="${name%.yaml}.yml" ;;
	esac
	was="$(recorded_hash "$name")"
	if [[ -n "$was" || -f "$WORK/template/.github/workflows/${twin}" ]]; then
		WORKFLOW_RETIRED+=("$name")
		# As above: an unedited copy of the template's stays on record, and
		# reported, until it is deleted. An edited one has become the game's own.
		if [[ -n "$was" && "$(workflow_hash "$mine" || true)" == "$was" ]]; then
			printf '%s %s\n' "$name" "$was" >> "$NEXT_WORKFLOWS"
		fi
	fi
done

# "${array[*]}" joins on the first character of IFS and adds no separator at the
# end. The previous string form accumulated "${name} " and carried a trailing
# space into the pull request body, where it rendered inside the backticks.
CHANGED_LIST=""
DIFFERS_LIST=""
MISSING_LIST=""
RETIRED_LIST=""
UNREADABLE_LIST=""
if (( ${#WORKFLOW_CHANGED[@]} > 0 )); then
	CHANGED_LIST="${WORKFLOW_CHANGED[*]}"
fi
if (( ${#WORKFLOW_DIFFERS[@]} > 0 )); then
	DIFFERS_LIST="${WORKFLOW_DIFFERS[*]}"
fi
if (( ${#WORKFLOW_MISSING[@]} > 0 )); then
	MISSING_LIST="${WORKFLOW_MISSING[*]}"
fi
if (( ${#WORKFLOW_RETIRED[@]} > 0 )); then
	RETIRED_LIST="${WORKFLOW_RETIRED[*]}"
fi
if (( ${#WORKFLOW_UNREADABLE[@]} > 0 )); then
	UNREADABLE_LIST="${WORKFLOW_UNREADABLE[*]}"
fi

# Report to the job log and to the run summary.
#
# The run summary is what makes this reachable at all. When the launcher is
# already up to date the workflow opens no pull request, and the PR body was
# the only human-facing surface this note ever reached. $GITHUB_STEP_SUMMARY is
# written here, by the script itself, so it does not depend on a later step
# running.
drift_report() {
	local all="$CHANGED_LIST$DIFFERS_LIST$MISSING_LIST$RETIRED_LIST$UNREADABLE_LIST"
	if [[ -z "$all" ]] && (( WORKFLOW_REJECTED == 0 )); then
		return 0
	fi

	# ::warning:: rather than a plain echo: a sync run that finds nothing to sync
	# is green and uneventful, and nobody opens the log of a green run. An
	# annotation surfaces in the Actions list without one. Safe to build from these
	# names only because the allowlist above admits nothing the runner or a
	# markdown renderer decodes -- no %, no backtick, no @, no control character.
	#
	# None of them says "copy it across" of a file that exists here: copying
	# replaces a game's own edit, and a release.yml copied over one with a branch
	# added to it stops that branch's releases with no failing run (#52).
	if [[ -n "$CHANGED_LIST" ]]; then
		echo "::warning::Workflows changed upstream since this game last took them in; bring the change across by hand: ${CHANGED_LIST}"
	fi
	if [[ -n "$DIFFERS_LIST" ]]; then
		echo "::warning::Workflows differ from the template's, and there is no record yet of which side changed: ${DIFFERS_LIST}"
	fi
	if [[ -n "$MISSING_LIST" ]]; then
		echo "::warning::Workflows are new upstream and not present here; copy them by hand: ${MISSING_LIST}"
	fi
	if [[ -n "$RETIRED_LIST" ]]; then
		echo "::warning::Workflows the template no longer has under these names are still here; delete them by hand: ${RETIRED_LIST}"
	fi
	if [[ -n "$UNREADABLE_LIST" ]]; then
		echo "::warning::Workflows could not be read here, so they were not compared with the template's: ${UNREADABLE_LIST}"
	fi
	if (( WORKFLOW_REJECTED > 0 )); then
		echo "::warning::${WORKFLOW_REJECTED} upstream workflow filename(s) are not plain names and were not reported by name."
	fi

	[[ -n "${GITHUB_STEP_SUMMARY:-}" ]] || return 0
	local name
	{
		# Guarded: a run whose only finding is a rejection would otherwise print
		# this heading, the "leaves these alone" line, and then no list at all.
		if [[ -n "$all" ]]; then
			echo "### Workflows to bring up to date by hand"
			echo
			echo "A token scoped to \`contents\` cannot write \`.github/workflows/\`, so the sync leaves these alone:"
			echo
			if [[ -n "$CHANGED_LIST" ]]; then
				echo "- **Changed upstream since this game last took them in:** \`${CHANGED_LIST}\`"
			fi
			if [[ -n "$DIFFERS_LIST" ]]; then
				echo "- **Differ from the template's, with no record yet of which side changed:** \`${DIFFERS_LIST}\`"
			fi
			if [[ -n "$MISSING_LIST" ]]; then
				echo "- **New upstream, not present here:** \`${MISSING_LIST}\`"
			fi
			if [[ -n "$RETIRED_LIST" ]]; then
				echo "- **No longer in the template under these names, still here:** \`${RETIRED_LIST}\`"
			fi
			if [[ -n "$UNREADABLE_LIST" ]]; then
				echo "- **Could not be read here, so not compared:** \`${UNREADABLE_LIST}\`"
			fi
			echo
			echo '```bash'
			echo "git clone --depth 1 https://github.com/${TEMPLATE_REPO}.git /tmp/launcher-template"
			for name in ${WORKFLOW_CHANGED[@]+"${WORKFLOW_CHANGED[@]}"} ${WORKFLOW_DIFFERS[@]+"${WORKFLOW_DIFFERS[@]}"}; do
				echo "git diff --no-index .github/workflows/${name} /tmp/launcher-template/.github/workflows/${name}"
			done
			for name in ${WORKFLOW_MISSING[@]+"${WORKFLOW_MISSING[@]}"}; do
				echo "cp /tmp/launcher-template/.github/workflows/${name} .github/workflows/"
			done
			for name in ${WORKFLOW_RETIRED[@]+"${WORKFLOW_RETIRED[@]}"}; do
				echo "git rm .github/workflows/${name}"
			done
			echo "rm -rf /tmp/launcher-template"
			echo '```'
			if [[ -n "$CHANGED_LIST$DIFFERS_LIST" ]]; then
				echo
				echo "Copying the template's file over one that differs replaces any edit of your own in it, such as a branch added to \`release.yml\`. Copy it only if you have made none; otherwise bring the template's change into your file."
			fi
		fi
		if (( WORKFLOW_REJECTED > 0 )); then
			echo
			echo "> [!WARNING]"
			echo "> ${WORKFLOW_REJECTED} upstream workflow filename(s) are not plain names and are not named here."
			echo "> A workflow filename has no reason to contain a control character, a backtick or a percent escape. Treat this as a sign the template repository has been tampered with."
		fi
	} >> "$GITHUB_STEP_SUMMARY" || echo "::warning::Could not write the run summary; the log above is the only copy."
	# This function runs BEFORE the sync, and set -e would make the group above
	# the function's exit status. A reporting failure must not become a total
	# sync failure.
	return 0
}

# Called on both paths below, exactly once each.
emit_outputs() {
	[[ -n "${GITHUB_OUTPUT:-}" ]] || return 0
	# key<<DELIM / value / DELIM, with a delimiter no value can contain. The plain
	# key=value form is read line by line by the runner, so a newline anywhere in
	# a value starts a line the runner accepts as another output key. The guard in
	# the drift loop already keeps newlines out of these two values; this closes
	# the shape of the bug rather than one instance of it, and covers whatever the
	# next output added here happens to be.
	local delim
	delim="ghadelim_$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
	# A /dev/urandom that succeeds but yields nothing would leave the bare prefix.
	# set -e does not fire on that, and a predictable delimiter is no delimiter:
	# the whole defence is that no value can contain it. 9 prefix + 32 hex.
	if (( ${#delim} != 41 )); then
		echo "::error::Could not generate a unique delimiter for step outputs." >&2
		exit 1
	fi
	{
		printf 'commit<<%s\n%s\n%s\n'           "$delim" "$SHA"          "$delim"
		printf 'short_commit<<%s\n%s\n%s\n'     "$delim" "$SHORT_SHA"    "$delim"
		printf 'subject<<%s\n%s\n%s\n'          "$delim" "$SUBJECT"      "$delim"
		printf 'previous<<%s\n%s\n%s\n'         "$delim" "$PREVIOUS_SHA" "$delim"
		printf 'workflow_drift<<%s\n%s\n%s\n'   "$delim" "$CHANGED_LIST" "$delim"
		printf 'workflow_differs<<%s\n%s\n%s\n' "$delim" "$DIFFERS_LIST" "$delim"
		printf 'workflow_missing<<%s\n%s\n%s\n' "$delim" "$MISSING_LIST" "$delim"
		printf 'workflow_retired<<%s\n%s\n%s\n' "$delim" "$RETIRED_LIST" "$delim"
		printf 'workflow_unreadable<<%s\n%s\n%s\n' "$delim" "$UNREADABLE_LIST" "$delim"
		printf 'workflow_rejected<<%s\n%s\n%s\n' "$delim" "$WORKFLOW_REJECTED" "$delim"
	} >> "$GITHUB_OUTPUT"
}

# Stamps the launcher's own version so the game can report, on screen, exactly
# which revision of the launcher it is running. A .json record is not enough:
# dotfiles are not exported into the shipped pack, and a GDScript constant is.
#
# Every value comes from the sync record, so stamping twice from one record
# writes the same file: a run with nothing to sync changes nothing. Called on
# every run, not only after a sync, because the sync that delivers a change to
# this script runs the copy from before it. That is how a game that crossed into
# stamping kept COMMIT "local", which reads as "the template itself", until the
# template next moved (#22).
stamp_from_record() {
	[[ -f "$RECORD" && -f addons/launcher/launcher_version.gd ]] || return 0
	python3 -I - "$RECORD" <<'PYEOF'
import json, pathlib, re, sys

try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        record = json.load(fh)
    commit, synced_at, source = (str(record.get(key, "")) for key in ("commit", "synced_at", "source"))
except (OSError, ValueError, AttributeError):
    sys.exit(0)
# Each value lands inside a GDScript string literal, so only the shapes this
# script itself writes are accepted: nothing that could close the literal.
# An owner may hold "_" (managed-user handles do).
if not (re.fullmatch(r"[0-9a-f]{7,40}", commit)
        and re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z", synced_at)
        and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]*/[A-Za-z0-9._-]+", source)):
    print("::warning::%s does not hold a usable commit, date and source, so the launcher's version stamp was not written." % sys.argv[1])
    sys.exit(0)

path = pathlib.Path("addons/launcher/launcher_version.gd")
before = path.read_text(encoding="utf-8")
# Already stamped for this commit: leave it. Older copies of this script took
# SYNCED_AT from a second clock reading, which can be a second off the record's,
# and rewriting it would open a pull request -- and on merge, a release -- for
# nothing.
if re.search(r'^const COMMIT: String = "%s"$' % re.escape(commit[:8]), before, flags=re.M):
    sys.exit(0)
text = before
# VERSION is the template's to declare and travels with the copied file.
for const, value in (("COMMIT", commit[:8]), ("SYNCED_AT", synced_at), ("SOURCE", source)):
    text, found = re.subn(rf'^const {const}: String = ".*"$',
                          f'const {const}: String = "{value}"', text, count=1, flags=re.M)
    if not found:
        print("::warning::addons/launcher/launcher_version.gd has no line 'const %s: String = \"...\"', so it could not be stamped." % const)
if text != before:
    path.write_text(text, encoding="utf-8")
    print("Stamped addons/launcher/launcher_version.gd with %s from the sync record." % commit[:8])
PYEOF
}

drift_report

if [[ "$PREVIOUS_SHA" == "$SHA" ]]; then
	# Nothing new, but the stamp may still be missing: see above.
	STAMPED="$(stamp_from_record)"
	if [[ -n "$STAMPED" ]]; then
		printf '%s\n' "$STAMPED"
	fi
	if [[ "$STAMPED" == *"Stamped addons/launcher/launcher_version.gd"* ]]; then
		echo "Already on ${SHORT_SHA}; only the launcher's version stamp was missing."
	else
		echo "Already on ${SHORT_SHA}; nothing to do."
	fi
	emit_outputs
	exit 0
fi

for path in "${OWNED_PATHS[@]}"; do
	if [[ ! -d "$WORK/template/$path" ]]; then
		echo "::error::Template has no ${path}; refusing to sync a partial launcher." >&2
		exit 1
	fi
	rm -rf "${ROOT:?}/$path"
	mkdir -p "$(dirname "$ROOT/$path")"
	cp -R "$WORK/template/$path" "$ROOT/$path"
done

python3 -I - "$RECORD" "$TEMPLATE_REPO" "$TEMPLATE_REF" "$SHA" "$SUBJECT" "$NEXT_WORKFLOWS" <<'PY'
import datetime, json, sys

record, repo, ref, sha, subject, workflows = sys.argv[1:7]
with open(workflows, encoding="utf-8") as fh:
    workflows = dict(line.split() for line in fh if line.strip())
with open(record, "w", encoding="utf-8") as fh:
    json.dump({
        "_comment": "Written by ci/sync_launcher.sh. Do not edit addons/launcher/ or ci/ by hand -- the next sync overwrites them.",
        "source": repo,
        "ref": ref,
        "commit": sha,
        "subject": subject,
        "synced_at": datetime.datetime.now(datetime.timezone.utc)
            .replace(microsecond=0).isoformat().replace("+00:00", "Z"),
        # The template's workflows as this game last took them in: what a later
        # run compares the template's with, to say which side changed (#52).
        "workflows": dict(sorted(workflows.items())),
    }, fh, indent=2)
    fh.write("\n")
PY

stamp_from_record

echo "Synced launcher to ${SHORT_SHA} — ${SUBJECT}"

emit_outputs
