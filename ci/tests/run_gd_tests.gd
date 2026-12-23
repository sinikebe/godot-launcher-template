extends SceneTree
## Headless tests for the launcher's changelog and staged-pack logic.
##
## Run from the project root, with a throwaway HOME so user:// is not yours:
##
##     HOME=$(mktemp -d) godot --headless --path . --import
##     HOME=$(mktemp -d) godot --headless --path . --script ci/tests/run_gd_tests.gd
##
## It exits non-zero when anything fails. Do NOT trust the exit code of a plain
## boot to mean "no script errors" (issue #71); this script counts its own.
##
## Why a script and not an addon: it needs no new dependency in a template that
## is copied into games, and ci/tests/.gdignore keeps it out of every export.
## It reads the real autoloads (UpdateService, BuildInfo), so it covers the code
## the app runs, not a copy of it.

var _fails := 0
var _checks := 0
var _us: Node
var _bi: Node


func check(cond: bool, what: String) -> void:
	_checks += 1
	if not cond:
		_fails += 1
		print("FAIL  " + what)


func eq(got: Variant, want: Variant, what: String) -> void:
	_checks += 1
	if typeof(got) != typeof(want) or got != want:
		_fails += 1
		print("FAIL  %s\n      got : %s\n      want: %s" % [what, var_to_str(got), var_to_str(want)])


func _initialize() -> void:
	# Expected strings are English. A game that ships a translation of the launcher
	# must not make these fail on a machine set to another language.
	TranslationServer.set_locale("en")
	_us = root.get_node_or_null("UpdateService")
	_bi = root.get_node_or_null("BuildInfo")
	if _us == null or _bi == null:
		print("FAIL  autoloads missing: run with --path at the project root")
		quit(2)
		return

	# These tests write user://update_state.json, user://changelog.json and
	# user://content/. Refuse to run over somebody's real data.
	for path: String in [_bi.STATE_PATH, _us.CHANGELOG_CACHE_PATH, _bi.SELECTION_PATH, _us.CATALOG_CACHE_PATH,
			_bi.KEPT_BUILDS_PATH]:
		if FileAccess.file_exists(path):
			print("REFUSING: %s exists. Run with HOME=$(mktemp -d) so user:// is scratch." % path)
			quit(2)
			return

	_test_format_entries()
	# The history of the default branch's builds, whatever build the checkout is stamped as.
	var stamped: String = _bi.release_branch
	_bi.release_branch = ""
	_test_full_changelog()
	_test_pending_and_has_notes()
	_test_more_changelog()
	_test_history_outlives_a_short_manifest()
	_test_own_notes_under_an_update()
	_test_changelog_on_a_branch()
	_test_changelog_streams()
	_bi.release_branch = stamped
	_test_mount_staged_content()
	_test_mount_edge_cases()
	_test_checksum_at_mount()
	_test_staging_sweep()
	_test_too_new_manifest_is_not_cached()
	_test_check_deadline()
	_test_cancel()
	_test_pack_reader()
	_test_chosen_build()
	_test_start_files()
	_test_catalog()
	_test_chosen_check()
	_test_switching()
	_test_kept_builds()
	_test_builds_view()
	_test_builds_rows()
	await _test_install_latest_state()
	_test_catalog_answers()
	_test_app_build_install()
	await _test_app_build_apply()
	await _test_app_build_switch()
	# The launcher scene needs the tree, which root enters only once _initialize() has
	# returned: nothing added to it before then is made ready.
	await process_frame
	_test_screen()
	await _test_default_look()
	_test_controls_look()
	await _test_game_screen()
	await _test_builds_dialog()
	await _test_install_latest()
	_test_update_button_press()
	await _test_startup_check()
	await _test_dialog_input()
	await _test_first_dialog_fits()
	await _test_paused_return()
	await _test_launcher_version()
	# Last: they hide files from this process's res://, which nothing after them may need.
	_test_removal_pack()
	await _test_deleted_files()
	_cleanup()

	print("%d checks, %d failed" % [_checks, _fails])
	quit(1 if _fails > 0 else 0)


# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------

func _entry(version: int, changes: Variant, name := "") -> Dictionary:
	return {"content_version": version, "version_name": name if name != "" else "1.%d" % version,
			"released_at": "t", "changes": changes}


func _reset_build(installed: int, own: Array = []) -> void:
	_bi.base_content_version = installed
	_bi.content_version = installed
	_bi.version_name = "own"
	_bi.built_at = "built"
	_bi.own_changes = own
	_us.manifest = {}
	if FileAccess.file_exists(_us.CHANGELOG_CACHE_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(_us.CHANGELOG_CACHE_PATH))


func _versions(entries: Array) -> Array:
	return entries.map(func(e: Dictionary) -> int: return int(e.get("content_version", -99)))


# ---------------------------------------------------------------------------
# UpdateService._format_entries
# ---------------------------------------------------------------------------

func _test_format_entries() -> void:
	_reset_build(2)
	var f := func(entries: Array, max_lines: int, mark: bool) -> String:
		return _us._format_entries(entries, max_lines, mark)

	eq(f.call([], 10, false), "", "no entries renders nothing")

	# entries with nothing to say are skipped, whatever "nothing" looks like
	var empties := [_entry(3, []), {"content_version": 4, "version_name": "x"},
			_entry(5, "not an array"), _entry(6, null)]
	eq(f.call(empties, 10, false), "", "entries without changes render nothing")

	var one: String = f.call([_entry(3, ["a", "b"], "1.3")], 10, false)
	eq(one, "v1.3  ·  build 3\n  •  a\n  •  b", "one entry: heading, then bullets")

	var two: String = f.call([_entry(3, ["a"], "1.3"), _entry(2, ["b"], "1.2")], 10, false)
	eq(two, "v1.3  ·  build 3\n  •  a\n\nv1.2  ·  build 2\n  •  b",
			"entries are separated by one blank line, in the order given")

	var mixed: String = f.call([_entry(4, []), _entry(3, ["a"], "1.3")], 10, false)
	eq(mixed, "v1.3  ·  build 3\n  •  a", "a skipped entry leaves no stray blank line")

	eq(f.call([_entry(3, [7, true], "1.3")], 10, false), "v1.3  ·  build 3\n  •  7\n  •  true",
			"non-string changes are stringified")
	eq(f.call([{"content_version": 3, "changes": ["a"]}], 10, false), "v?  ·  build 3\n  •  a",
			"a missing version_name shows as ?")

	# the running build is marked only when asked, and only that entry
	var marked: String = f.call([_entry(3, ["a"], "1.3"), _entry(2, ["b"], "1.2")], 10, true)
	eq(marked, "v1.3  ·  build 3\n  •  a\n\nv1.2  ·  build 2     <- installed\n  •  b",
			"mark_installed flags the running build (content version 2) and nothing else")
	check(not "<- installed" in two, "mark_installed false marks nothing")

	# the cap counts lines of text, headings included, and says what it dropped
	var a := _entry(3, ["a1", "a2"], "1.3")
	var b := _entry(2, ["b1", "b2"], "1.2")
	eq(f.call([a, b], 3, false), "v1.3  ·  build 3\n  •  a1\n  •  a2\n\n…and 2 more changes.",
			"cap reached at an entry boundary drops the next entry whole, and counts its changes")
	eq(f.call([a, b], 2, false), "v1.3  ·  build 3\n  •  a1\n\n…and 3 more changes.",
			"cap reached mid-entry drops the rest of it plus every later entry")
	eq(f.call([a], 2, false), "v1.3  ·  build 3\n  •  a1\n\n…and 1 more change.",
			"exactly one dropped change uses the singular")
	eq(f.call([a, b], 100, false).contains("more change"), false, "under the cap nothing is reported dropped")
	# a heading is never drawn without room for it, and never left bare
	eq(f.call([a, b], 1, false), "v1.3  ·  build 3\n\n…and 4 more changes.",
			"a heading alone fits max_lines=1; both entries' changes are counted as dropped")
	# a later entry starts only where its blank line, heading and one change fit (#75)
	for cap: int in [4, 5]:
		eq(f.call([a, b], cap, false), "v1.3  ·  build 3\n  •  a1\n  •  a2\n\n…and 2 more changes.",
				"no room for a change under it: the next entry is dropped whole, not left a bare heading (cap %d)" % cap)
	eq(f.call([a, b], 6, false), "v1.3  ·  build 3\n  •  a1\n  •  a2\n\nv1.2  ·  build 2\n  •  b1\n\n…and 1 more change.",
			"room for one change: the next entry starts, and the rest of it is counted")
	# the case reported: build 9's ten changes, then build 8's four, at the prompt's cap of 12
	var nine := _entry(9, range(10).map(func(i: int) -> String: return "change %d" % i), "1.1.0")
	var eight := _entry(8, ["e1", "e2", "e3", "e4"], "1.0.9")
	var prompt: String = f.call([nine, eight], 12, false)
	eq([prompt.contains("build 8"), prompt.ends_with("…and 4 more changes."), prompt.split("\n").size()], [false, true, 13],
			"the prompt's notes end with build 9's changes and a count of build 8's, no bare heading")

	# CI's own cap ends a long release in a line counting the rest: left out, it
	# stands for that many changes, not one
	var capped := _entry(3, ["c1", "…and 2982 more changes."], "1.3")
	eq(f.call([capped], 100, false), "v1.3  ·  build 3\n  •  c1\n  •  …and 2982 more changes.",
			"shown, CI's count line is just a line")
	eq(f.call([capped], 2, false), "v1.3  ·  build 3\n  •  c1\n\n…and 2982 more changes.",
			"left out mid-entry, CI's count line counts as the changes it stands for")
	eq(f.call([a, capped], 3, false), "v1.3  ·  build 3\n  •  a1\n  •  a2\n\n…and 2983 more changes.",
			"left out with its whole entry, it still counts as what it stands for")
	eq(f.call([_entry(3, ["x", "…and lots more changes.", "…and 0 more changes."], "1.3")], 2, false),
			"v1.3  ·  build 3\n  •  x\n\n…and 2 more changes.",
			"a line that only looks like the count line counts as one change")
	eq(f.call([_entry(3, ["x", "…and 9223372036854775807 more changes.", "y"], "1.3")], 2, false),
			"v1.3  ·  build 3\n  •  x\n\n…and 2 more changes.",
			"a count too long to be CI's counts as one change, and cannot overflow the total")


# ---------------------------------------------------------------------------
# UpdateService.full_changelog
# ---------------------------------------------------------------------------

func _test_full_changelog() -> void:
	_reset_build(2)
	eq(_us.full_changelog(), [], "nothing known and no own notes: empty")

	# the manifest's history, newest first whatever order it arrives in
	_us.manifest = {"changelog": [_entry(1, ["x"]), _entry(3, ["y"]), _entry(2, ["z"])]}
	eq(_versions(_us.full_changelog()), [3, 2, 1], "sorted newest first")

	# a version seen twice keeps the first entry
	_us.manifest = {"changelog": [_entry(3, ["first"]), _entry(3, ["second"]), _entry(2, ["z"])]}
	var dedup: Array = _us.full_changelog()
	eq(_versions(dedup), [3, 2], "duplicate content_version collapsed")
	eq(dedup[0]["changes"], ["first"], "the first of a duplicate pair wins")

	# junk inside the list is ignored
	_us.manifest = {"changelog": ["junk", 7, null, _entry(3, ["y"])]}
	eq(_versions(_us.full_changelog()), [3], "non-dictionary items skipped")

	# own-build fallback: added when the history lacks the running build
	_reset_build(2, ["own change"])
	_us.manifest = {"changelog": [_entry(3, ["y"])]}
	var with_own: Array = _us.full_changelog()
	eq(_versions(with_own), [3, 2], "own build appended and sorted into place")
	eq(with_own[1], {"content_version": 2, "version_name": "own", "released_at": "built",
			"changes": ["own change"]}, "own-build entry is built from BuildInfo")

	# ...not when the history already has it, and not when it has nothing to say
	_us.manifest = {"changelog": [_entry(3, ["y"]), _entry(2, ["from manifest"])]}
	var has_own: Array = _us.full_changelog()
	eq(_versions(has_own), [3, 2], "own build not added twice")
	eq(has_own[1]["changes"], ["from manifest"], "the manifest's entry for the running build wins")
	_reset_build(2, [])
	_us.manifest = {"changelog": [_entry(3, ["y"])]}
	eq(_versions(_us.full_changelog()), [3], "no own notes: no own entry")

	# fresh install, no network: the own notes alone
	_reset_build(2, ["only mine"])
	eq(_versions(_us.full_changelog()), [2], "offline and uncached: just this build's notes")

	# the cache stands in for the manifest, and continues one that stops short of it (#51)
	_reset_build(2)
	var f := FileAccess.open(_us.CHANGELOG_CACHE_PATH, FileAccess.WRITE)
	f.store_string(JSON.stringify({"changelog": [_entry(5, ["cached"]), _entry(4, ["cached"])]}))
	f.close()
	eq(_versions(_us.full_changelog()), [5, 4], "empty manifest falls back to the cached history")
	_us.manifest = {"changelog": [_entry(9, ["live"])]}
	eq(_versions(_us.full_changelog()), [9, 5, 4], "a manifest is continued with the older releases cached")
	_us.manifest = {"changelog": []}
	eq(_versions(_us.full_changelog()), [5, 4], "an empty manifest changelog still uses the cache")
	_us.manifest = {"changelog": "oops"}
	eq(_versions(_us.full_changelog()), [5, 4], "a malformed manifest changelog uses the cache")

	# a corrupt cache is "nothing", not a crash. Godot logs an ERROR line for the
	# JSON it cannot parse; that is the case under test, not a failure.
	var g := FileAccess.open(_us.CHANGELOG_CACHE_PATH, FileAccess.WRITE)
	g.store_string("{not json")
	g.close()
	_us.manifest = {}
	eq(_us.full_changelog(), [], "unreadable cache is treated as empty")
	# an entry whose content_version is no number is dropped, and the rest kept: int() of
	# null, a Dictionary or an Array was a script error that lost the whole history (#50)
	for bad: Variant in [null, {}, []]:
		var broken := {"content_version": bad, "version_name": "x", "changes": ["lost?"]}
		g = FileAccess.open(_us.CHANGELOG_CACHE_PATH, FileAccess.WRITE)
		g.store_string(JSON.stringify({"changelog": [broken, _entry(5, ["kept"])]}))
		g.close()
		eq(_versions(_us.full_changelog()), [5], "a cached entry with content_version %s is dropped, the rest kept" % [bad])
		_us.manifest = {"changelog": [_entry(6, ["live"]), broken]}
		eq([_versions(_us.full_changelog()), _versions(_us.pending_changelog())], [[6, 5], [6]],
			"a manifest's entry with content_version %s is dropped from the history and the notes on offer" % [bad])
		_us.manifest = {}
	# a string is no script error to int(): it is read as it always was, not dropped
	_us.manifest = {"changelog": [_entry(6, ["live"]), {"content_version": "4", "version_name": "x", "changes": ["s"]}]}
	eq(_versions(_us.full_changelog()), [6, 4], "an entry whose content_version is a string is still read, as int() reads it")
	_us.manifest = {"changelog": [_entry(6, ["live"]), {"content_version": true, "version_name": "x", "changes": ["b"]}]}
	eq(_versions(_us.full_changelog()), [6, 1], "an entry whose content_version is a bool is still read, as int() reads it")
	_us.manifest = {}
	g = FileAccess.open(_us.CHANGELOG_CACHE_PATH, FileAccess.WRITE)
	g.store_string(JSON.stringify({"changelog": "nope"}))
	g.close()
	eq(_us.full_changelog(), [], "cache without a changelog array is treated as empty")


# ---------------------------------------------------------------------------
# pending_changelog / has_notes / the text wrappers
# ---------------------------------------------------------------------------

func _test_pending_and_has_notes() -> void:
	_reset_build(2)
	_us.manifest = {"changelog": [_entry(4, ["d"]), _entry(3, ["c"]), _entry(2, ["b"]), _entry(1, ["a"])]}
	eq(_versions(_us.pending_changelog()), [4, 3], "pending = strictly newer than the installed content version")
	_us.manifest = {"changelog": "nope"}
	eq(_us.pending_changelog(), [], "malformed changelog: nothing pending")

	_reset_build(2)
	check(not _us.has_notes(), "no history: no notes")
	_us.manifest = {"changelog": [_entry(3, []), _entry(2, null)]}
	check(not _us.has_notes(), "a history of empty entries has no notes")
	eq(_us.history_text(), "", "...and history_text agrees: it renders nothing")
	_us.manifest = {"changelog": [_entry(3, []), _entry(2, ["real"])]}
	check(_us.has_notes(), "one entry with changes means notes")
	check(_us.history_text() != "", "...and history_text agrees: it renders something")
	check("<- installed" in _us.history_text(), "history_text marks the running build")

	_us.manifest = {"changelog": [_entry(4, ["d"]), _entry(2, ["b"])]}
	var pending: String = _us.pending_notes_text()
	check("build 4" in pending and not "build 2" in pending, "pending_notes_text shows only what is on offer")
	check(not "<- installed" in pending, "pending_notes_text marks nothing installed")



func _test_more_changelog() -> void:
	# a mounted pack: the live content version is ahead of the binary's own
	_reset_build(5)
	_bi.content_version = 7
	_us.manifest = {"changelog": [_entry(8, ["new"]), _entry(7, ["live"]), _entry(6, ["mid"]), _entry(5, ["old"])]}
	eq(_versions(_us.pending_changelog()), [8], "pending is measured from the live content version, not the binary's")
	var h: String = _us.history_text()
	check("build 7     <- installed" in h, "the installed mark follows the live content version")
	check(not "build 5     <- installed" in h, "...and not the binary's")

	# entries that are not what the pipeline writes
	_reset_build(2)
	_us.manifest = {"changelog": ["junk", 7, null, {"changes": ["no version"]}, _entry(3, ["ok"])]}
	eq(_versions(_us.pending_changelog()), [3], "pending skips junk and an entry with no content_version")
	eq(_us._format_entries([{"changes": ["a"]}], 10, false), "v?  ·  build 0\n  •  a",
			"an entry with no version or name still renders, as build 0")
	_us.manifest = {"changelog": [{"changes": ["a"]}, _entry(0, ["b"])]}
	eq(_us.full_changelog().size(), 2, "an entry with no content_version is not the same as version 0")
	_us.manifest = {"changelog": [_entry(4, []), _entry(3, ["x"]), _entry(2, [])]}
	check(_us.has_notes(), "has_notes looks past the first and last entries")

	# the cache written by a check is what an offline launch reads
	_reset_build(2)
	_us.manifest = {"changelog": [_entry(6, ["a"]), _entry(5, ["b"])]}
	_us._cache_changelog()
	_us.manifest = {}
	eq(_versions(_us.full_changelog()), [6, 5], "the last check's changelog is cached and read back with no network")
	_us.manifest = {"changelog": []}
	_us._cache_changelog()
	_us.manifest = {}
	eq(_versions(_us.full_changelog()), [6, 5], "an empty changelog never overwrites a good cache")


## What a check leaves: [what this session shows, what the next one reads], each as
## {content_version: changes} for the releases with notes. The manifest is of build
## [param build], the first of its entries unless given.
func _after_check(entries: Array, build := -1) -> Array:
	_us.manifest = {"schema": 1, "changelog": entries, "content_version": build if build > 0 else int(entries[0]["content_version"])}
	_us._interpret_manifest()
	var shown := _noted(_us.full_changelog())
	_us.manifest = {}
	return [shown, _noted(_us.full_changelog())]


func _noted(entries: Array) -> Dictionary:
	var noted := {}
	for entry: Dictionary in entries:
		if entry["changes"] is Array and not (entry["changes"] as Array).is_empty():
			noted[int(entry["content_version"])] = entry["changes"]
	return noted


## A manifest that could not carry the history forward lists its own release alone, and a
## chore-only one lists that with no notes (#51).
func _test_history_outlives_a_short_manifest() -> void:
	_reset_build(5)
	_after_check([_entry(5, ["five"]), _entry(4, ["four"]), _entry(3, ["three"])])
	var before := {5: ["five"], 4: ["four"], 3: ["three"]}
	eq(_after_check([_entry(6, [])]), [before, before],
		"a chore-only manifest alone: the history is still shown, and still on disk")
	check(_us.has_notes(), "a chore-only manifest alone: What's new stays")
	var after := {7: ["seven"], 5: ["five"], 4: ["four"], 3: ["three"]}
	eq(_after_check([_entry(7, ["seven"]), _entry(6, [])]), [after, after],
		"the release after it, which carries only that one forward, adds to the history")
	_us.manifest = {"changelog": [_entry(7, ["seven"]), _entry(6, [])]}
	eq(_versions(_us.full_changelog()), [7, 6, 5, 4, 3], "newest first, each release once")

	# the manifest is the word on the releases it covers
	eq(_after_check([_entry(8, ["eight"]), _entry(7, ["seven, corrected"]), _entry(4, ["four"])]),
		[{8: ["eight"], 7: ["seven, corrected"], 4: ["four"], 3: ["three"]},
		{8: ["eight"], 7: ["seven, corrected"], 4: ["four"], 3: ["three"]}],
		"a release's notes are the manifest's, and one it leaves out of its own range is gone")
	eq(_after_check([_entry(6, ["six"])])[0], {6: ["six"], 4: ["four"], 3: ["three"]},
		"releases newer than the manifest's, withdrawn since, are gone")

	# a release run again without reading its own manifest is published with no notes
	_reset_build(6)
	_after_check([_entry(6, ["six"]), _entry(5, ["five"])])
	eq(_after_check([_entry(6, [])]), [{6: ["six"], 5: ["five"]}, {6: ["six"], 5: ["five"]}],
		"a release listed again with no notes keeps the ones it had")
	_reset_build(6, ["built in"])
	eq(_after_check([_entry(6, [])])[0], {6: ["built in"]}, "and the running build its own")

	# an entry with no version, from a manifest edited by hand, does not end the range
	_reset_build(2)
	_after_check([_entry(2, ["two"])])
	eq(_after_check([_entry(3, ["three"]), {"changes": []}])[1], {3: ["three"], 2: ["two"]},
		"an entry with no version does not cut the history off")

	# nor does one below 1 stay in the cache for good
	_us._write_json(_us.CHANGELOG_CACHE_PATH, {"changelog": [_entry(2, ["two"]), _entry(0, ["zero"]), _entry(-1, ["none"])]})
	eq(_after_check([_entry(3, ["three"])])[1], {3: ["three"], 2: ["two"]}, "a cached entry that is no release is not carried on")

	# only releases with notes count against the cap, and it holds
	_reset_build(1)
	_after_check(range(10, 0, -1).map(func(v: int) -> Dictionary: return _entry(v, ["n"])))
	eq(_after_check(range(40, 20, -1).map(func(v: int) -> Dictionary: return _entry(v, [])))[1].size(), 10,
		"a manifest full of chore-only releases does not push the notes out")
	for v: int in range(41, 91):
		_after_check([_entry(v, ["n"])])
	eq(_noted(_us.full_changelog()).keys(), range(90, 90 - _us.MAX_CACHED_RELEASES, -1),
		"fifty releases that carry nothing forward: the newest MAX_CACHED_RELEASES are kept, newest first")
	eq((_us._read_cached_changelog(_us.CHANGELOG_CACHE_PATH) as Array).size(), _us.MAX_CACHED_RELEASES,
		"and the file on disk holds no more than those")
	_after_check(range(130, 100, -1).map(func(v: int) -> Dictionary: return _entry(v, ["n"])))
	eq(_noted(_us.full_changelog()).keys(), range(130, 100, -1), "a manifest that lists more is kept whole, with nothing added")
	_reset_build(2)


## The notes built into the app are the app build's. A content update running on top of it
## never shows them as its own, least of all one with no notes (#51).
func _test_own_notes_under_an_update() -> void:
	_reset_build(5, ["built in"])
	_bi.content_version = 8
	eq(_noted(_us.full_changelog()), {5: ["built in"]}, "an update runs, offline and uncached: the app build's notes, as its own")
	eq(_after_check([_entry(8, []), _entry(7, ["seven"]), _entry(5, ["five"])]),
		[{7: ["seven"], 5: ["five"]}, {7: ["seven"], 5: ["five"]}], "a chore-only update runs: it shows no notes of its own")
	_reset_build(5, ["built in"])
	_bi.content_version = 8
	eq(_after_check([_entry(8, []), _entry(7, ["seven"])])[0], {7: ["seven"], 5: ["built in"]},
		"a chore-only update runs, in a history that stops short of the app build: both in their place")
	eq(_us.full_changelog().map(func(e: Dictionary) -> String: return str(e.get("version_name", ""))).back(), "own",
		"with the app build's version name")
	_reset_build(2)


## A branch build's notes are everything since the latest release, so the ones of its earlier
## builds are copies: it shows and keeps its manifest's alone, and still loses nothing (#51).
func _test_changelog_on_a_branch() -> void:
	_bi.release_branch = "dev"
	# No release on the default branch yet, so each manifest lists its own build alone.
	_reset_build(24, ["a"])
	_after_check([_entry(25, ["b", "a"])])
	_bi.base_content_version = 26
	_bi.content_version = 26
	var after := {26: ["c", "b", "a"]}
	eq(_after_check([_entry(26, ["c", "b", "a"])]), [after, after],
		"on a branch: an earlier build's notes are not listed again, on screen or on disk")
	# The app is still build 24, and 26 an update of it.
	_bi.base_content_version = 24
	eq(_after_check([_entry(26, ["c", "b", "a"])]), [after, after], "on a branch: nor the app build's under an update of it")
	eq(_after_check([_entry(27, [])]), [after, after], "on a branch: a manifest with no notes at all still loses nothing")

	# A branch with fewer commits than the default one's oldest release listed.
	_reset_build(55)
	_after_check([_entry(60, ["released"]), _entry(55, ["b", "a"])], 55)
	after = {60: ["released"], 56: ["c", "b", "a"]}
	eq(_after_check([_entry(60, ["released"]), _entry(56, ["c", "b", "a"])], 56), [after, after],
		"on a branch behind the releases: nor there")

	# The releases before one that lost its history stay, as on the default branch.
	_reset_build(61)
	_after_check([_entry(61, ["b", "a"]), _entry(60, ["sixty"]), _entry(58, ["fifty-eight"])])
	after = {61: ["b", "a"], 60: ["sixty"], 58: ["fifty-eight"]}
	eq(_after_check([_entry(63, []), _entry(62, [])]), [after, after], "on a branch: a release that lost its history, and nothing since")
	after = {64: ["d"], 60: ["sixty"], 58: ["fifty-eight"]}
	eq(_after_check([_entry(64, ["d"]), _entry(62, [])]), [after, after], "on a branch: the older releases stay, its earlier builds do not")
	# An earlier launcher's cache does not say which are which.
	_reset_build(61)
	_us._write_json(_us.CHANGELOG_CACHE_PATH, {"changelog": [_entry(61, ["b", "a"]), _entry(60, ["sixty"])]})
	eq(_noted(_us.full_changelog()), {61: ["b", "a"], 60: ["sixty"]}, "on a branch: an earlier launcher's cache is read")
	after = {62: ["c", "b", "a"]}
	eq(_after_check([_entry(62, ["c", "b", "a"])]), [after, after], "on a branch: and not added to")

	# The build running has its own notes when the manifest does not list it.
	_reset_build(30, ["mine"])
	eq(_after_check([_entry(40, ["new", "mine"])])[0], {40: ["new", "mine"], 30: ["mine"]}, "on a branch: the running build's own notes")
	_reset_build(2)
	_bi.release_branch = ""


## The history of one stream is never continued with another's (#51).
func _test_changelog_streams() -> void:
	var branch: String = _bi.release_branch
	var saved := [_bi.config.update_repo, _bi.config.build_catalog_url, _bi.selected_tag, _bi.active_pack_path]

	# Two branches' app builds that are one app share this file (app_identities).
	_reset_build(5)
	_bi.release_branch = "dev"
	_after_check([_entry(5, ["on dev"]), _entry(4, ["on dev"])])
	_bi.release_branch = ""
	eq(_us.full_changelog(), [], "another branch's cached history is not shown as this one's")
	eq(_after_check([_entry(6, ["released"])]), [{6: ["released"]}, {6: ["released"]}],
		"nor added to this one's, on screen or on disk")
	_bi.release_branch = "dev"
	eq(_us.full_changelog(), [], "and the other way round")
	_bi.release_branch = ""

	# What an earlier launcher cached names no branch.
	_us._write_json(_us.CHANGELOG_CACHE_PATH, {"cached_at": "t", "changelog": [_entry(5, ["old cache"])]})
	eq(_after_check([_entry(6, [])]), [{5: ["old cache"]}, {5: ["old cache"]}], "a cache from an earlier launcher is this app's own")

	# A chosen build runs, with its own history beside its pack.
	var dir := "user://ci_gd_changelog"
	DirAccess.make_dir_recursive_absolute(dir)
	_us._write_json(dir.path_join("changelog.json"), {"changelog": [_entry(3, ["on its branch"])]})
	_bi.selected_tag = "tag-a"
	_bi.active_pack_path = dir.path_join("content.pck")
	eq(_noted(_us.full_changelog()), {3: ["on its branch"]}, "a chosen build shows its own history")
	_us.manifest = {"changelog": [_entry(9, [])]}
	eq(_noted(_us.full_changelog()), {3: ["on its branch"]}, "and still does when a newer build on offer has no notes")
	_us.manifest = {"changelog": [_entry(9, ["offered"])]}
	eq(_noted(_us.full_changelog()), {9: ["offered"]}, "a build on offer with notes shows those alone")

	# With choosing builds turned off since, the check is of the app's own stream.
	_bi.config.build_catalog_url = ""
	eq(_after_check([_entry(8, ["own stream"])]), [{8: ["own stream"]}, {3: ["on its branch"]}],
		"the app's own stream checked while a chosen build runs is not joined with that build's history")
	eq(_noted(_us._read_cached_changelog(_us.CHANGELOG_CACHE_PATH)), {8: ["own stream"], 5: ["old cache"]},
		"and continues its own cache, not that build's")
	eq(_noted(_us._read_cached_changelog(dir.path_join("changelog.json"))), {3: ["on its branch"]}, "whose file is left as it was")

	DirAccess.remove_absolute(dir.path_join("changelog.json"))
	DirAccess.remove_absolute(dir)
	_bi.release_branch = branch
	_bi.config.update_repo = saved[0]
	_bi.config.build_catalog_url = saved[1]
	_bi.selected_tag = saved[2]
	_bi.active_pack_path = saved[3]
	_reset_build(2)


# ---------------------------------------------------------------------------
# BuildInfo._mount_staged_content
# ---------------------------------------------------------------------------

const MARKER := "res://ci_gd_test_marker.txt"


func _make_pack(version: int) -> Dictionary:
	DirAccess.make_dir_recursive_absolute(_bi.CONTENT_DIR)
	var src := "user://marker-%d.txt" % version
	var f := FileAccess.open(src, FileAccess.WRITE)
	f.store_string("pack %d" % version)
	f.close()
	var path: String = _bi.CONTENT_DIR.path_join("content-%d.pck" % version)
	var packer := PCKPacker.new()
	packer.pck_start(path)
	packer.add_file(MARKER, ProjectSettings.globalize_path(src))
	var over := "user://override-%d.json" % version
	var of := FileAccess.open(over, FileAccess.WRITE)
	of.store_string("pack %d" % version)
	of.close()
	packer.add_file("res://version.json", ProjectSettings.globalize_path(over))
	packer.flush()
	return {"path": path, "size": FileAccess.open(path, FileAccess.READ).get_length()}


func _stage(version: int, branch := "", with_pack := true, size_delta := 0, size_key := true) -> Dictionary:
	var pack := _make_pack(version) if with_pack else {"path": _bi.CONTENT_DIR.path_join("content-%d.pck" % version), "size": 0}
	var state := {"content_version": version, "pack_path": pack["path"], "branch": branch}
	if size_key:
		state["size"] = int(pack["size"]) + size_delta
	_bi.write_state(state)
	return pack


func _mount_from_clean(installed: int, branch := "") -> void:
	_reset_build(installed)
	_bi.release_branch = branch
	_bi.pack_error = ""
	_bi.active_pack_path = ""
	_bi._mount_staged_content()


func _wipe() -> void:
	_bi.clear_state()
	var dir := DirAccess.open(_bi.CONTENT_DIR)
	if dir != null:
		for file in dir.get_files():
			dir.remove(file)
	DirAccess.remove_absolute(_bi.HIDING_PATH)


func _test_mount_staged_content() -> void:
	_wipe()

	# nothing staged: nothing mounted, nothing broken
	_mount_from_clean(5)
	eq(_bi.content_version, 5, "no state: content version stays the binary's")
	eq(_bi.active_pack_path, "", "no state: no pack mounted")
	eq(_bi.pack_error, "", "no state: no error")

	# state pointing at a pack that is gone
	_stage(9, "", false)
	_mount_from_clean(5)
	eq(_bi.content_version, 5, "missing pack file: not mounted")
	check(_bi.read_state().is_empty(), "missing pack file: state cleared")

	# rollback guard: at or below the binary's own content is stale
	var stale := _stage(5)
	_mount_from_clean(5)
	eq(_bi.content_version, 5, "staged == installed: discarded, content does not move")
	eq(_bi.active_pack_path, "", "staged == installed: nothing mounted")
	check(_bi.read_state().is_empty(), "staged == installed: state cleared")
	check(not FileAccess.file_exists(stale["path"]), "staged == installed: the stale pack is swept")
	_stage(3)
	_mount_from_clean(5)
	eq(_bi.content_version, 5, "staged < installed: a newer binary is never rolled back")
	check(_bi.read_state().is_empty(), "staged < installed: state cleared")

	# a pack from another release stream is not ours, whatever its version
	_stage(7, "dev")
	_mount_from_clean(5, "")
	eq(_bi.content_version, 5, "pack from another branch: not mounted")
	check("different build stream" in _bi.pack_error, "pack from another branch: says why")
	check(_bi.read_state().is_empty(), "pack from another branch: state cleared")
	_stage(7, "")
	_mount_from_clean(5, "dev")
	eq(_bi.content_version, 5, "release pack on a branch build: not mounted either")
	_wipe()

	# a truncated pack is refused
	_stage(7, "", true, -1)
	_mount_from_clean(5)
	eq(_bi.content_version, 5, "size mismatch: not mounted")
	check("truncated" in _bi.pack_error, "size mismatch: says why")
	check(_bi.read_state().is_empty(), "size mismatch: state cleared")

	# a pack that is not a pack fails to mount cleanly
	_wipe()
	DirAccess.make_dir_recursive_absolute(_bi.CONTENT_DIR)
	var junk: String = _bi.CONTENT_DIR.path_join("content-8.pck")
	var jf := FileAccess.open(junk, FileAccess.WRITE)
	jf.store_string("this is not a pack")
	jf.close()
	_bi.write_state({"content_version": 8, "pack_path": junk, "branch": "", "size": 18})
	_mount_from_clean(5)
	eq(_bi.content_version, 5, "garbage pack: content version unchanged")
	check(_bi.active_pack_path == "", "garbage pack: nothing active")
	check(_bi.read_state().is_empty(), "garbage pack: state cleared")

	# the happy path last: a mounted pack stays mounted for the life of the process
	_wipe()
	var good := _stage(7)
	var other := _make_pack(6)
	check(FileAccess.file_exists(other["path"]), "(setup) a second pack exists to be swept")
	_mount_from_clean(5)
	eq(_bi.pack_error, "", "good pack: no error")
	eq(_bi.content_version, 7, "good pack: content version is the pack's")
	eq(_bi.base_content_version, 5, "good pack: the binary's own version is untouched")
	eq(_bi.active_pack_path, good["path"], "good pack: its path is recorded")
	check(FileAccess.file_exists(MARKER), "good pack: its files are visible under res://")
	var vj := FileAccess.open("res://version.json", FileAccess.READ)
	eq(vj.get_as_text() if vj != null else "", "pack 7", "good pack: its file replaces one the binary already ships")
	check(not FileAccess.file_exists(other["path"]), "good pack: other packs are swept")
	check(FileAccess.file_exists(good["path"]), "good pack: the mounted pack is kept")
	check(not _bi.read_state().is_empty(), "good pack: state stays so the next launch mounts it again")

	# no "size" key (state written before it existed) still mounts
	_wipe()
	_stage(11, "", true, 0, false)
	_mount_from_clean(5)
	eq(_bi.content_version, 11, "state without a size key: still mounts")


func _write_text(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


## Stages a real pack with a hand-built state: [param changes] are merged over the
## usual keys and every key in [param drop] is removed.
func _stage_state(version: int, changes := {}, drop := []) -> Dictionary:
	var pack := _make_pack(version)
	var state := {"content_version": version, "pack_path": pack["path"], "branch": "", "size": pack["size"]}
	state.merge(changes, true)
	for key: String in drop:
		state.erase(key)
	_bi.write_state(state)
	return pack


func _test_mount_edge_cases() -> void:
	# The order of the guards decides which reason a player-facing log gives, and
	# which of two bad states wins: branch, then rollback, then size.
	_wipe()
	_stage(3, "dev")
	_mount_from_clean(5, "")
	check("different build stream" in _bi.pack_error, "order: stale AND another stream is reported as the stream (branch first)")
	_wipe()
	_stage(3, "", true, -1)
	_mount_from_clean(5)
	eq(_bi.pack_error, "", "order: stale AND truncated is just stale (rollback before size)")
	_wipe()
	_stage(7, "dev", true, -1)
	_mount_from_clean(5, "")
	check("different build stream" in _bi.pack_error, "order: truncated AND another stream is reported as the stream (branch before size)")
	_wipe()
	_stage(7, "DEV")
	_mount_from_clean(5, "dev")
	eq(_bi.content_version, 5, "branch names are compared exactly, case included")

	# a discarded stale pack is not an error
	_wipe()
	_stage(5)
	_mount_from_clean(5)
	eq(_bi.pack_error, "", "stale pack: discarded quietly, no pack_error")

	# every way out of the mount clears the whole content dir, not just .pck files
	_wipe()
	_write_text(_bi.CONTENT_DIR.path_join("stray.txt"), "x")
	_stage(3)
	_mount_from_clean(5)
	check(not FileAccess.file_exists(_bi.CONTENT_DIR.path_join("stray.txt")), "stale: anything in the content dir is swept")
	_wipe()
	var other := _stage(7, "dev")
	_mount_from_clean(5, "")
	check(not FileAccess.file_exists(other["path"]), "another stream: the pack is swept")
	_wipe()
	var short := _stage(7, "", true, -1)
	_mount_from_clean(5)
	check(not FileAccess.file_exists(short["path"]), "truncated: the pack is swept")
	_wipe()
	var orphan := _make_pack(9)  # a pack with no state at all
	_mount_from_clean(5)
	check(not FileAccess.file_exists(orphan["path"]), "no state: an orphan pack is swept")
	_wipe()
	DirAccess.make_dir_recursive_absolute(_bi.CONTENT_DIR)
	var junk: String = _bi.CONTENT_DIR.path_join("content-8.pck")
	_write_text(junk, "this is not a pack")
	_bi.write_state({"content_version": 8, "pack_path": junk, "branch": "", "size": 18})
	_mount_from_clean(5)
	check("failed to mount" in _bi.pack_error, "garbage pack: pack_error says the mount failed")
	check(not FileAccess.file_exists(junk), "garbage pack: it is swept")

	# state as written by older builds, or damaged
	_wipe()
	_stage_state(7, {}, ["branch"])
	_mount_from_clean(5, "")
	eq(_bi.content_version, 7, "state with no branch key (older builds) is a release pack and mounts on a release build")
	_wipe()
	_stage_state(7, {}, ["branch"])
	_mount_from_clean(5, "dev")
	eq(_bi.content_version, 5, "...and is refused by a branch build")
	_wipe()
	_stage_state(7, {}, ["content_version"])
	_mount_from_clean(5)
	eq(_bi.content_version, 5, "state with no content_version never mounts (it reads as 0, which is stale)")
	_wipe()
	_stage_state(7, {"size": 0})
	_mount_from_clean(5)
	check("truncated" in _bi.pack_error, "a recorded size of 0 is still a size: a non-empty pack does not match it")
	_wipe()
	_stage_state(7, {"pack_path": ""})
	_mount_from_clean(5)
	eq(_bi.content_version, 5, "empty pack_path: nothing to mount")
	check(_bi.read_state().is_empty(), "empty pack_path: state cleared")

	_write_text(_bi.STATE_PATH, "[1, 2]")
	eq(_bi.read_state(), {}, "read_state: valid JSON that is not an object reads as empty")
	_write_text(_bi.STATE_PATH, "{not json")
	eq(_bi.read_state(), {}, "read_state: invalid JSON reads as empty")
	_bi.clear_state()


# ---------------------------------------------------------------------------
# BuildInfo: checksum at mount, staging sweep.  UpdateService: schema vs cache.
# ---------------------------------------------------------------------------

## Stages a real pack whose state records [param sha]; "" records the right one.
func _stage_sha(version: int, sha := "") -> Dictionary:
	var pack := _make_pack(version)
	_bi.write_state({"content_version": version, "pack_path": pack["path"], "branch": "",
			"size": pack["size"], "sha256": sha if sha != "" else FileAccess.get_sha256(pack["path"])})
	return pack


func _test_checksum_at_mount() -> void:
	_wipe()
	_stage_sha(21)
	_mount_from_clean(5)
	eq(_bi.content_version, 21, "checksum recorded and right: mounts")
	eq(_bi.pack_error, "", "checksum right: no error")

	# the manifest's hex may be any case and the state may carry stray whitespace
	_wipe()
	var upper := _make_pack(22)
	_bi.write_state({"content_version": 22, "pack_path": upper["path"], "branch": "", "size": upper["size"],
			"sha256": "  " + FileAccess.get_sha256(upper["path"]).to_upper() + " "})
	_mount_from_clean(5)
	eq(_bi.content_version, 22, "checksum in another case, padded: still compared as the same hash")

	# nothing recorded means nothing to compare: older state, or an empty value
	_wipe()
	_stage_sha(23)
	var state: Dictionary = _bi.read_state()
	state.erase("sha256")
	_bi.write_state(state)
	_mount_from_clean(5)
	eq(_bi.content_version, 23, "no sha256 key: still mounts")
	_wipe()
	var empty := _make_pack(24)
	_bi.write_state({"content_version": 24, "pack_path": empty["path"], "branch": "", "size": empty["size"], "sha256": ""})
	_mount_from_clean(5)
	eq(_bi.content_version, 24, "empty sha256: still mounts")

	# a recorded hash that is not the file's: refused, and the pack does not stay behind
	_wipe()
	var wrong := _stage_sha(25, "0".repeat(64))
	_mount_from_clean(5)
	eq(_bi.content_version, 5, "wrong checksum: not mounted")
	check("checksum" in _bi.pack_error, "wrong checksum: says why")
	eq(_bi.active_pack_path, "", "wrong checksum: nothing active")
	check(_bi.read_state().is_empty(), "wrong checksum: state cleared")
	check(not FileAccess.file_exists(wrong["path"]), "wrong checksum: the pack is swept")

	# the case the size check cannot see: same length, different bytes
	_wipe()
	var tampered := _stage_sha(26)
	var f := FileAccess.open(tampered["path"], FileAccess.READ_WRITE)
	f.seek(f.get_length() - 1)
	var last := f.get_8()
	f.seek(f.get_length() - 1)
	f.store_8(last ^ 0xFF)
	f.close()
	eq(FileAccess.open(tampered["path"], FileAccess.READ).get_length(), tampered["size"], "(setup) the tampered pack keeps its size")
	_mount_from_clean(5)
	eq(_bi.content_version, 5, "same size, altered bytes: not mounted")
	check("checksum" in _bi.pack_error, "same size, altered bytes: caught by the checksum")

	# order: the cheap size check still comes first
	_wipe()
	var short := _make_pack(27)
	_bi.write_state({"content_version": 27, "pack_path": short["path"], "branch": "", "size": int(short["size"]) - 1,
			"sha256": "0".repeat(64)})
	_mount_from_clean(5)
	check("truncated" in _bi.pack_error, "order: truncated AND wrong checksum is reported as truncated")
	_wipe()


func _staging_file(file_name: String) -> String:
	DirAccess.make_dir_recursive_absolute(_bi.STAGING_DIR)
	var path: String = _bi.STAGING_DIR.path_join(file_name)
	_write_text(path, "x")
	return path


func _wipe_staging() -> void:
	var dir := DirAccess.open(_bi.STAGING_DIR)
	if dir != null:
		for file in dir.get_files():
			dir.remove(file)


func _newest_mtime(paths: Array) -> int:
	var newest := 0
	for path: String in paths:
		newest = maxi(newest, int(FileAccess.get_modified_time(path)))
	return newest


func _oldest_mtime(paths: Array) -> int:
	var oldest := 1 << 62
	for path: String in paths:
		oldest = mini(oldest, int(FileAccess.get_modified_time(path)))
	return oldest


func _test_staging_sweep() -> void:
	var real_binary: int = _bi.binary_version
	_bi.binary_version = 4
	_wipe_staging()

	# no staging dir at all is fine
	DirAccess.remove_absolute(_bi.STAGING_DIR)
	_bi._sweep_staging_dir()
	check(true, "no staging dir: nothing to sweep, no crash")

	var installed_apk := _staging_file("update-3.apk")
	var installed_exe := _staging_file("update-4.exe")
	var pending_apk := _staging_file("update-5.apk")
	var part := _staging_file("content-9.pck.part")
	var script := _staging_file("apply_update.ps1")
	var strangers := [_staging_file("notes.txt"), _staging_file("update-x.apk"), _staging_file("update-5.zip"),
			_staging_file("update-.apk"), _staging_file("update--3.apk"), _staging_file("update-3.apk.bak")]
	var content_pack := _make_pack(31)

	_bi._sweep_staging_dir()
	check(not FileAccess.file_exists(installed_apk), "an update at or below this binary's version is installed: swept")
	check(not FileAccess.file_exists(installed_exe), "an update AT this binary's version is swept too")
	check(FileAccess.file_exists(pending_apk), "an update for a newer binary is kept while it is fresh")
	check(FileAccess.file_exists(part), "a fresh .part is kept: another copy of the app may be writing it")
	check(FileAccess.file_exists(script), "a fresh apply_update.ps1 is kept: the helper may still be running")
	for path: String in strangers:
		check(FileAccess.file_exists(path), "a file the launcher did not write is left alone: " + path.get_file())
	check(FileAccess.file_exists(content_pack["path"]), "the content dir is not touched by the staging sweep")

	# age: strictly more than the limit since the last write. The files were written a moment
	# apart, so their whole-second times can differ: "kept" is judged from the oldest, "swept"
	# from the newest, which keeps the test from depending on a second not rolling over.
	eq(_bi.STAGING_MAX_AGE_SECONDS, 86400, "the staging age limit is 24 hours")
	var keepers := [pending_apk, part, script]
	var oldest := _oldest_mtime(keepers)
	var newest := _newest_mtime(keepers)
	_bi._sweep_staging_dir(oldest + _bi.STAGING_MAX_AGE_SECONDS)
	for path: String in keepers:
		check(FileAccess.file_exists(path), "exactly at the age limit: kept: " + path.get_file())
	_bi._sweep_staging_dir(newest + _bi.STAGING_MAX_AGE_SECONDS + 1)
	for path: String in keepers:
		check(not FileAccess.file_exists(path), "past the age limit: swept: " + path.get_file())
	for path: String in strangers:
		check(FileAccess.file_exists(path), "past the age limit, still left alone: " + path.get_file())

	# a clock that reads earlier than the file never deletes it
	var future := _staging_file("content-10.pck.part")
	_bi._sweep_staging_dir(int(FileAccess.get_modified_time(future)) - 10 * _bi.STAGING_MAX_AGE_SECONDS)
	check(FileAccess.file_exists(future), "a file dated after 'now' is kept")

	# a launch does it: a real BuildInfo, built from scratch, sweeps as it starts
	_wipe()
	_wipe_staging()
	var done := _staging_file("update-%d.apk" % real_binary)
	var next := _staging_file("update-%d.apk" % (real_binary + 1))
	var fresh: Node = load("res://addons/launcher/build_info.gd").new()
	check(not FileAccess.file_exists(done), "at launch: the update this binary already is gets swept")
	check(FileAccess.file_exists(next), "at launch: the one for a newer binary stays")
	fresh.free()

	_wipe_staging()
	_bi.binary_version = real_binary


func _test_too_new_manifest_is_not_cached() -> void:
	_reset_build(2)
	_us.manifest = {"schema": _us.SUPPORTED_SCHEMA + 1, "changelog": [_entry(9, ["new"])]}
	_us._interpret_manifest()
	eq(_us.state, _us.State.UNAVAILABLE, "a manifest from a newer schema: the check is refused")
	check(not FileAccess.file_exists(_us.CHANGELOG_CACHE_PATH), "a newer schema: its changelog is not cached")

	# and it cannot overwrite a good cache either
	_us.manifest = {"changelog": [_entry(6, ["a"])]}
	_us._cache_changelog()
	_us.manifest = {"schema": _us.SUPPORTED_SCHEMA + 1, "changelog": [_entry(9, ["new"])]}
	_us._interpret_manifest()
	eq(_versions(_us.full_changelog()), [6], "a newer schema: the menu in this same session still shows the cached history")
	_us.manifest = {}
	eq(_versions(_us.full_changelog()), [6], "a newer schema leaves the cached history as it was")

	# the ones this build can read are cached, including a manifest with no schema key at all
	for schema: Variant in [_us.SUPPORTED_SCHEMA, null]:
		_reset_build(2)
		_us.manifest = {"changelog": [_entry(8, ["b"])]}
		if schema != null:
			_us.manifest["schema"] = schema
		_us._interpret_manifest()
		_us.manifest = {}
		eq(_versions(_us.full_changelog()), [8], "a readable manifest (schema %s) is cached" % str(schema))
	_reset_build(2)


## A check stopped by a script error never reaches _finish() or _fail() (#24), so
## its deadline has to end it. Driven by hand: the real deadline is a timer.
func _test_check_deadline() -> void:
	check(_us.CHECK_DEADLINE > _us.MANIFEST_TIMEOUT, "the check deadline outlasts the manifest request's own timeout")
	var timer: SceneTreeTimer = _us._arm_check_deadline(-1)
	check(timer != null and absf(timer.time_left - _us.CHECK_DEADLINE) < 0.01, "the deadline is a timer of CHECK_DEADLINE")
	var targets: Array = []
	if timer != null:
		for connection: Dictionary in timer.timeout.get_connections():
			targets.append(str((connection.callable as Callable).get_method()))
	eq(targets, ["_on_check_overdue"], "the deadline ends the check when it fires")

	# What a check that died after starting leaves behind.
	_us._check_serial += 1
	var serial: int = _us._check_serial
	_us._busy = true
	_us._set_state(_us.State.CHECKING)
	_us._on_check_overdue(serial)
	eq(_us.state, _us.State.FAILED, "the deadline fails a check that never finished")
	check(not _us._busy, "after the deadline, the next check can start")
	check(not _us.status_text().is_empty(), "after the deadline, the bar says what happened")

	# A check that finished is left alone.
	_us._check_serial += 1
	serial = _us._check_serial
	_us._finish(_us.State.UP_TO_DATE, "")
	_us._on_check_overdue(serial)
	eq(_us.state, _us.State.UP_TO_DATE, "the deadline leaves a finished check alone")

	# An older check's deadline cannot end a newer check.
	_us._check_serial += 1
	var older: int = _us._check_serial
	_us._check_serial += 1
	_us._busy = true
	_us._set_state(_us.State.CHECKING)
	_us._on_check_overdue(older)
	eq(_us.state, _us.State.CHECKING, "an older check's deadline leaves a newer check running")
	check(_us._busy, "an older check's deadline leaves the newer check busy")
	_us._busy = false

	# A check that died before reaching CHECKING left the state as it was, and the
	# player may since have started a download from it.
	_us._check_serial += 1
	serial = _us._check_serial
	_us._busy = true
	_us._set_state(_us.State.DOWNLOADING)
	_us._on_check_overdue(serial)
	eq(_us.state, _us.State.DOWNLOADING, "the deadline leaves a download alone")
	check(_us._busy, "the deadline does not release a download")

	# The answer to a check its deadline gave up on arrives during that download.
	var late := {"ok": true, "code": 200, "body": '{"content_version": 999}'.to_utf8_buffer(), "error": ""}
	_us._check_serial += 1
	serial = _us._check_serial
	_us._set_state(_us.State.CHECKING)
	_us._on_check_overdue(serial)
	_us._busy = true
	_us._set_state(_us.State.DOWNLOADING)
	_us._settle_check(serial, late)
	eq(_us.state, _us.State.DOWNLOADING, "a late answer to a check given up on is dropped")
	check(_us._busy, "a late answer does not release the download")
	check(not _us.manifest.has("content_version"), "a late answer does not replace the manifest")
	_us._busy = false

	# The answer to the current check is used.
	_us._check_serial += 1
	serial = _us._check_serial
	_us._busy = true
	_us._set_state(_us.State.CHECKING)
	_us._settle_check(serial, {"ok": false, "code": 404, "body": PackedByteArray(), "error": ""})
	eq(_us.state, _us.State.FAILED, "the current check's answer settles it")
	check(not _us._busy, "the current check's answer releases it")

	# check_for_updates() numbers each check and marks it settled when it ends.
	var repo: String = _bi.config.update_repo
	_bi.config.update_repo = ""
	var before: int = _us._check_serial
	_us.check_for_updates()
	_bi.config.update_repo = repo
	eq(_us._check_serial, before + 1, "each check gets its own serial")
	check(_us._check_deadline != null and _us._check_deadline.time_left > _us.CHECK_DEADLINE - 1.0,
		"each check starts its own deadline")
	eq(_us._settled_serial, before + 1, "a check that ends early is settled, so its deadline does nothing")
	eq(_us.state, _us.State.UNAVAILABLE, "a check with no update_repo ends at once")
	_us._finish(_us.State.IDLE, "")

	# A check that makes a second request re-arms its deadline, so the first cannot end the
	# second request early (a chosen build's check fetches a catalog, then a manifest).
	var first: SceneTreeTimer = _us._arm_check_deadline(serial)
	_us._check_deadline = first
	var second: SceneTreeTimer = _us._arm_check_deadline(serial)
	_us._check_deadline = second
	eq(first.timeout.get_connections().size(), 0, "a re-armed deadline: the earlier timer no longer ends the check")
	eq(second.timeout.get_connections().size(), 1, "a re-armed deadline: the new one does, with the whole deadline")
	check(second.time_left > _us.CHECK_DEADLINE - 1.0, "a re-armed deadline starts from the full length")


## Cancel stops whatever the updater is busy with (#25). Driven by hand, with
## requests that never start: a real transfer needs a server.
func _test_cancel() -> void:
	_us._finish(_us.State.UP_TO_DATE, "")
	eq(_us.cancel(), _us.State.UP_TO_DATE, "cancel does nothing when the updater is not busy")

	# A check: ends on FAILED, and its answer, if it ever comes, is dropped.
	_us._check_serial += 1
	var serial: int = _us._check_serial
	_us._busy = true
	_us._set_state(_us.State.CHECKING)
	check(_us.is_busy(), "a check is busy")
	eq(_us.cancel(), _us.State.FAILED, "a cancelled check ends on FAILED")
	eq(_us.status_text(), "Update check cancelled.", "a cancelled check says so")
	check(not _us._busy, "a cancelled check lets the next one start")
	_us._settle_check(serial, {"ok": true, "code": 200, "body": '{"content_version": 999}'.to_utf8_buffer(), "error": ""})
	eq(_us.state, _us.State.FAILED, "a cancelled check's late answer is dropped")

	# A download: back to its offer, content or app.
	for kind: String in ["content", "binary"]:
		_us.pending_kind = kind
		_us.pending_artifact = {"url": "https://example.invalid/x", "sha256": "00"}
		_us._busy = true
		_us._set_state(_us.State.DOWNLOADING)
		var offer: int = _us.State.CONTENT_READY if kind == "content" else _us.State.BINARY_READY
		eq(_us.cancel(), offer, "a cancelled %s download goes back to its offer" % kind)
		check(not _us._busy, "a cancelled %s download can be started again" % kind)

	# Busy with no busy state, as when apply code stops before DOWNLOADING (#24).
	_us.pending_kind = "content"
	_us._busy = true
	_us._set_state(_us.State.CONTENT_READY)
	check(_us.is_busy(), "a stuck _busy counts as busy, so it can be cancelled")
	eq(_us.cancel(), _us.State.CONTENT_READY, "cancelling a stuck _busy keeps the offer")
	check(not _us._busy, "cancelling a stuck _busy clears it")

	# Stopped after its transfer, with the bytes in staging and nothing to move them.
	DirAccess.make_dir_recursive_absolute(_bi.STAGING_DIR)
	var part: String = _us._part_path("user://content/content-9.pck")
	check(part.begins_with(_bi.STAGING_DIR) and part.ends_with(".part"), "a download is staged as a .part, which a launch sweeps")
	_write_text(part, "verified bytes")
	_us._download_part = part
	_us._busy = true
	_us._set_state(_us.State.VERIFYING)
	_us.cancel()
	check(not FileAccess.file_exists(part), "cancelling after the transfer removes its staged file")
	check(_us._part_path("user://content/content-9.pck") != part, "after a cancel, a new attempt stages under another name")

	# Requests are not threaded: a threaded one's cancel_request() waits on the main
	# thread for a read that a slow or silent server can make last forever (#33).
	for download_to: String in ["", "user://staging/x.part"]:
		var made: HTTPRequest = _us._new_request(download_to)
		check(not made.use_threads, "requests are not threaded, so stopping one never waits on a read")
		check(made.process_mode == Node.PROCESS_MODE_ALWAYS, "a game that pauses its tree does not pause a download")
		eq(made.timeout, _us.DOWNLOAD_TIMEOUT if not download_to.is_empty() else _us.MANIFEST_TIMEOUT,
			"a request %s gets its own timeout" % ("for a file" if not download_to.is_empty() else "for the manifest"))
		made.free()

	# A download that fails is over by the time anyone hears of it: the bar asks
	# is_busy() on state_changed, and a true there leaves it offering Cancel.
	var heard: Array = []
	var listen := func(_s: int) -> void: heard.append(_us.is_busy())
	_us.state_changed.connect(listen)
	for ending: String in ["fail", "finish"]:
		heard.clear()
		_us._busy = true
		_us._set_state(_us.State.DOWNLOADING)
		heard.clear()
		if ending == "fail":
			_us._fail("x")
		else:
			_us._finish(_us.State.CONTENT_READY, "")
		eq(heard, [false], "a download that ends through _%s() is no longer busy when it says so" % ending)
	_us.state_changed.disconnect(listen)

	# Cancel stops the transfer under way and frees it.
	var http := HTTPRequest.new()
	_us.add_child(http)
	_us._active_request = http
	_us._busy = true
	_us._set_state(_us.State.DOWNLOADING)
	_us.cancel()
	check(_us._active_request == null, "after a cancel, no request is the active one")
	check(http.is_queued_for_deletion(), "a cancelled transfer is freed at once")
	_us.pending_kind = ""
	_us.pending_artifact = {}
	_us._finish(_us.State.IDLE, "")


# ---------------------------------------------------------------------------
# BuildInfo: a build chosen in the launcher (#118, #119)
# ---------------------------------------------------------------------------

## The directory the updater gives the build tagged "tag-<label>": 16 hex digits of its SHA-256.
func _build_dir(label: String) -> String:
	return _bi.BUILDS_DIR.path_join(("tag-" + label).sha256_text().substr(0, 16))


## Writes a chosen build's pack into its own directory under BUILDS_DIR, holding MARKER
## (saying "chosen <label>") and [param extra] (path -> text), and returns its record as
## the updater writes it.
func _make_chosen(label: String, extra := {}) -> Dictionary:
	var dir := _build_dir(label)
	DirAccess.make_dir_recursive_absolute(dir)
	var path := dir.path_join("content.pck")
	var files := {MARKER: "chosen " + label}
	files.merge(extra)
	var packer := PCKPacker.new()
	packer.pck_start(path)
	var i := 0
	for target: String in files:
		var src := "user://chosen-%s-%d.txt" % [label, i]
		_write_text(src, files[target])
		packer.add_file(target, ProjectSettings.globalize_path(src))
		i += 1
	packer.flush()
	return {"branch": "feature/" + label, "tag": "tag-" + label, "follow": "pinned",
			"binary_version": _bi.binary_version, "content_version": 3, "pack_path": path,
			"size": FileAccess.open(path, FileAccess.READ).get_length(),
			"sha256": FileAccess.get_sha256(path)}


## A launch, as far as a chosen build goes: true when one was mounted.
func _mount_chosen_from_clean(installed: int) -> bool:
	_reset_build(installed)
	_bi.pack_error = ""
	_bi.selection_error = ""
	_bi.active_pack_path = ""
	_bi.selected_branch = ""
	_bi.selected_tag = ""
	_bi.selection_follows_latest = false
	_bi._shipped_files = {}
	return _bi._mount_selected_build()


func _wipe_chosen() -> void:
	_bi.clear_selection()
	_remove_tree(_bi.BUILDS_DIR)
	if FileAccess.file_exists(_bi.KEPT_BUILDS_PATH):
		DirAccess.remove_absolute(_bi.KEPT_BUILDS_PATH)
	_us._kept = null


## Removes [param path] and everything under it, not following links.
func _remove_tree(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	for sub in dir.get_directories():
		if dir.is_link(sub):
			dir.remove(sub)
		else:
			_remove_tree(path.path_join(sub))
	for file in dir.get_files():
		dir.remove(file)
	DirAccess.remove_absolute(path)


## A format-4 pack's bytes, written by hand: a header, no file data, and a directory of
## [param paths] at [param dir_offset] (where it really is, when -1).
func _raw_pack(paths: Array, dir_offset := -1) -> PackedByteArray:
	var out := StreamPeerBuffer.new()
	out.put_u32(0x43504447)
	for value: int in [4, 4, 7, 0, 2]:  # format, engine 4.7.0, PACK_REL_FILEBASE
		out.put_u32(value)
	out.put_u64(0)  # file base
	out.put_u64(104 if dir_offset == -1 else dir_offset)  # just after this header
	out.put_data(_zeros(64))  # reserved
	out.put_u32(paths.size())
	for path: String in paths:
		var bytes := path.to_utf8_buffer()
		bytes.append_array(_zeros((4 - bytes.size() % 4) % 4))
		out.put_u32(bytes.size())
		out.put_data(bytes)
		out.put_u64(0)
		out.put_u64(0)
		out.put_data(_zeros(16))
		out.put_u32(0)
	return out.data_array


func _zeros(count: int) -> PackedByteArray:
	var bytes := PackedByteArray()
	bytes.resize(count)
	return bytes


func _write_bytes(path: String, bytes: PackedByteArray) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(bytes)
	f.close()


func _test_pack_reader() -> void:
	var record := _make_chosen("reader", {"res://sub/dir/b.txt": "b", "res://a.gd.remap": "r"})
	var listed: Variant = _bi.list_pack_files(record["pack_path"])
	var files := Array(listed) if listed != null else []
	files.sort()
	eq(files, ["a.gd.remap", "ci_gd_test_marker.txt", "sub/dir/b.txt"], "reader: every file a pack holds, relative to res://")

	var removing := "user://removing.pck"
	_bi._write_removal_pack(PackedStringArray(["gone.txt"]), removing)
	eq(_bi.list_pack_files(removing), PackedStringArray(), "reader: a path the pack removes is not one it ships")

	eq(_bi.list_pack_files("user://no-such.pck"), null, "reader: a missing file is unreadable")
	_write_text("user://not-a-pack.pck", "this is not a pack, but it is longer than a header is")
	eq(_bi.list_pack_files("user://not-a-pack.pck"), null, "reader: a file that is not a pack is unreadable")
	var whole := FileAccess.get_file_as_bytes(record["pack_path"])
	var cut := FileAccess.open("user://cut.pck", FileAccess.WRITE)
	cut.store_buffer(whole.slice(0, whole.size() - 20))
	cut.close()
	eq(_bi.list_pack_files("user://cut.pck"), null, "reader: a truncated pack is unreadable, not empty")

	# Unreadable is null, never an empty list: an empty list would have the mask hide every file.
	_write_bytes("user://raw.pck", _raw_pack(["a.txt", "sub/b.txt"]))
	eq(_bi.list_pack_files("user://raw.pck"), PackedStringArray(["a.txt", "sub/b.txt"]), "reader: (setup) a hand-built pack reads")
	_write_bytes("user://raw.pck", _raw_pack(["a.txt"], 1 << 40))
	eq(_bi.list_pack_files("user://raw.pck"), null, "reader: a directory past the end is unreadable")
	_write_bytes("user://raw.pck", _raw_pack(["a.txt"], -16))
	eq(_bi.list_pack_files("user://raw.pck"), null, "reader: a directory offset of 2^63 or more is unreadable")
	var encrypted := PCKPacker.new()
	encrypted.pck_start("user://encrypted.pck", 32, "0".repeat(64), true)
	encrypted.add_file("res://a.txt", ProjectSettings.globalize_path("user://not-a-pack.pck"))
	encrypted.flush()
	eq(_bi.list_pack_files("user://encrypted.pck"), null, "reader: an encrypted directory is unreadable")
	# Godot files a path as simplify_path() has it; the mask must name the same path.
	_write_bytes("user://raw.pck", _raw_pack(["sub/../a.txt", "./b.txt", "c//d.txt"]))
	eq(_bi.list_pack_files("user://raw.pck"), PackedStringArray(["a.txt", "b.txt", "c/d.txt"]), "reader: paths as Godot files them")
	for file in ["user://removing.pck", "user://not-a-pack.pck", "user://cut.pck", "user://raw.pck", "user://encrypted.pck"]:
		DirAccess.remove_absolute(file)
	_wipe_chosen()


func _test_chosen_build() -> void:
	_wipe()
	_wipe_chosen()

	check(not _mount_chosen_from_clean(5), "nothing chosen: nothing mounted")
	eq(_bi.selection_error, "", "nothing chosen: no error")

	# Below the binary's own content (3 under 5), from another stream: choosing it is the point.
	var a := _make_chosen("a", {"res://only_in_a.txt": "a", "res://hooked.gd.remap": "r", "res://pic.png.import": "i",
			"res://alias.gd.remap": "[remap]\n\npath=\"res://addons/launcher/launcher_version.gd\"\n"})
	_bi.write_selection(a)
	check(_mount_chosen_from_clean(5), "valid choice below the built-in content: mounted")
	eq(_bi.selection_error, "", "valid choice: no error")
	eq(_bi.content_version, 3, "valid choice: the content version is the chosen build's")
	eq(_bi.base_content_version, 5, "valid choice: the binary's own version is untouched")
	eq(_bi.active_pack_path, a["pack_path"], "valid choice: its pack is the active one")
	eq([_bi.selected_branch, _bi.selected_tag, _bi.selection_follows_latest], ["feature/a", "tag-a", false],
			"valid choice: branch, tag and pinned are exposed")
	eq(FileAccess.get_file_as_string(MARKER), "chosen a", "valid choice: its files win over the binary's")
	check(_bi.display_version().begins_with("chosen feature/a  ·  tag-a (pinned)  ·  "),
			"valid choice: the stamp leads with it")
	check(not _bi.read_selection().is_empty(), "valid choice: kept for the next launch")

	check(_bi.active_build_has(MARKER), "active_build_has: a file the chosen build ships")
	check(_bi.active_build_has("res://only_in_a.txt"), "active_build_has: one only it ships")
	check(_bi.active_build_has("res://hooked.gd"), "active_build_has: an exported script, listed under its .remap")
	check(_bi.active_build_has("res://pic.png"), "active_build_has: an imported asset, listed under its .import")
	check(FileAccess.file_exists("res://version.json"), "(setup) the project itself has version.json")
	check(not _bi.active_build_has("res://version.json"), "active_build_has: a file only the binary ships is not the chosen build's")

	# BuildInfo keeps the chosen build's directory and sweeps any other.
	DirAccess.make_dir_recursive_absolute(_build_dir("stale"))
	_write_text(_build_dir("stale").path_join("content.pck"), "old")
	_bi._sweep_builds_dir()
	check(not DirAccess.dir_exists_absolute(_build_dir("stale")), "sweep: a build that is not chosen is removed")
	check(FileAccess.file_exists(a["pack_path"]), "sweep: the chosen build is kept")

	# While a build is chosen, the staged update is left for when the choice ends.
	var staged := _stage(9)
	_bi.write_selection(a)
	check(_mount_chosen_from_clean(5), "a choice made after an update was staged: still mounted")
	check(FileAccess.file_exists(staged["path"]) and not _bi.read_state().is_empty(),
			"a choice: the staged update and its state are left alone")

	# The way back: an ordinary update staged after the choice ends it.
	_stage(10)
	check(not _mount_chosen_from_clean(5), "update staged after the choice: the choice is dropped")
	check(_bi.read_selection().is_empty(), "update staged after the choice: the record is removed")
	eq(_bi.selection_error, "", "update staged after the choice: the way back, not an error")
	_bi._mount_staged_content()
	eq(_bi.content_version, 10, "update staged after the choice: it mounts as it always did")
	_bi._shipped_files = {}
	check(_bi.active_build_has("res://version.json"), "active_build_has with nothing chosen: whether res:// has it")
	# In an exported game a script is only its .remap: FileAccess cannot see it, ResourceLoader can.
	check(not FileAccess.file_exists("res://alias.gd") and ResourceLoader.exists("res://alias.gd"), "(setup) res://alias.gd is only a .remap")
	check(_bi.active_build_has("res://alias.gd"), "active_build_has with nothing chosen: a script reached through its .remap")
	check(not _bi.active_build_has("res://no_such_file.gd"), "active_build_has with nothing chosen: a file res:// lacks")
	_bi._sweep_builds_dir()
	check(not DirAccess.dir_exists_absolute(_build_dir("a")), "sweep with nothing chosen: every build is removed")
	DirAccess.make_dir_recursive_absolute(_bi.BUILDS_DIR.path_join("warrior"))
	# Sixteen characters, but a sign and fifteen hex digits: not a name the updater gives.
	var signed: String = _bi.BUILDS_DIR.path_join("-" + "1".repeat(15))
	DirAccess.make_dir_recursive_absolute(signed)
	_write_text(signed.path_join("content.pck"), "game's")
	var nested: String = _bi.BUILDS_DIR.path_join("2".repeat(16))
	DirAccess.make_dir_recursive_absolute(nested.path_join("sub"))
	_write_text(nested.path_join("sub/keep.txt"), "keep")
	_write_text(_bi.BUILDS_DIR.path_join("warrior/build.json"), "{}")
	DirAccess.make_dir_recursive_absolute("user://outside")
	_write_text("user://outside/keep.txt", "keep")
	DirAccess.open("user://").create_link(ProjectSettings.globalize_path("user://outside"), ProjectSettings.globalize_path(_build_dir("link")))
	check(DirAccess.dir_exists_absolute(_build_dir("link")), "(setup) a linked directory named like a build")
	_bi._sweep_builds_dir()
	check(FileAccess.file_exists(_bi.BUILDS_DIR.path_join("warrior/build.json")), "sweep: a directory the updater does not name is the game's, and kept")
	check(FileAccess.file_exists(signed.path_join("content.pck")), "sweep: a sign and fifteen hex digits is not a build's name, and kept")
	check(FileAccess.file_exists(nested.path_join("sub/keep.txt")), "sweep: not recursive, so a subdirectory is left")
	check(FileAccess.file_exists("user://outside/keep.txt"), "sweep: a link is not followed")
	DirAccess.open(_bi.BUILDS_DIR).remove(_build_dir("link").get_file())
	_remove_tree("user://outside")
	# BUILDS_DIR itself a link: not followed either.
	_wipe_chosen()
	DirAccess.make_dir_recursive_absolute("user://outside".path_join("3".repeat(16)))
	_write_text("user://outside".path_join("3".repeat(16)).path_join("keep.txt"), "keep")
	DirAccess.open("user://").create_link(ProjectSettings.globalize_path("user://outside"), ProjectSettings.globalize_path(_bi.BUILDS_DIR))
	check(DirAccess.open("user://").is_link(_bi.BUILDS_DIR.get_file()), "(setup) BUILDS_DIR is a link")
	_bi._sweep_builds_dir()
	check(FileAccess.file_exists("user://outside".path_join("3".repeat(16)).path_join("keep.txt")), "sweep: BUILDS_DIR that is a link is not followed")
	DirAccess.open("user://").remove(_bi.BUILDS_DIR.get_file())
	_remove_tree("user://outside")
	_wipe_chosen()
	_wipe()

	# Each reason a choice cannot be used: refused, dropped, and said why.
	var cases := [
		# Another app build than this one, on a record this app build wrote: not something an
		# app update explains. (A record an older app build wrote is the way back; tested below.)
		["made for another app build", func(r: Dictionary) -> void: r["binary_version"] = _bi.binary_version + 1, "app build"],
		["made for an older app build", func(r: Dictionary) -> void: r["binary_version"] = _bi.binary_version - 1, "app build"],
		["a wrong checksum", func(r: Dictionary) -> void: r["sha256"] = "0".repeat(64), "checksum"],
		["no checksum", func(r: Dictionary) -> void: r["sha256"] = "", "checksum"],
		["a wrong size", func(r: Dictionary) -> void: r["size"] = int(r["size"]) + 1, "truncated"],
		["a missing pack", func(r: Dictionary) -> void: r["pack_path"] = _build_dir("gone").path_join("content.pck"), "missing"],
		["a pack outside BUILDS_DIR", func(r: Dictionary) -> void: r["pack_path"] = "user://elsewhere.pck", "does not point"],
		["a path that climbs out", func(r: Dictionary) -> void: r["pack_path"] = _bi.BUILDS_DIR + "/../update_state.json", "does not point"],
		["no tag", func(r: Dictionary) -> void: r["tag"] = "", "names no build"],
		# JSON can hold any type. A debug build stops at the script error int() raises, so these
		# reached the mount with the checksum never compared.
		["a wrong checksum and a null size", func(r: Dictionary) -> void:
			r["sha256"] = "0".repeat(64)
			r["size"] = null, "not one this launcher wrote"],
		["a size that is an array", func(r: Dictionary) -> void: r["size"] = [1], "not one this launcher wrote"],
		["a null binary_version", func(r: Dictionary) -> void: r["binary_version"] = null, "not one this launcher wrote"],
		["a null content_version", func(r: Dictionary) -> void: r["content_version"] = null, "not one this launcher wrote"],
		["a null tag", func(r: Dictionary) -> void: r["tag"] = null, "not one this launcher wrote"],
		["a pack_path that is a number", func(r: Dictionary) -> void: r["pack_path"] = 5, "not one this launcher wrote"],
		["a sha256 that is an array", func(r: Dictionary) -> void: r["sha256"] = [], "not one this launcher wrote"],
		# Where the updater puts a chosen build, exactly: the sweep or the mask would remove any other.
		["a pack one level deeper", func(r: Dictionary) -> void: r["pack_path"] = _build_dir("b").path_join("x/content.pck"), "does not point"],
		["a pack named like the mask", func(r: Dictionary) -> void: r["pack_path"] = _build_dir("b").path_join("mask.pck"), "does not point"],
		["a directory the updater would not name", func(r: Dictionary) -> void: r["pack_path"] = _bi.BUILDS_DIR.path_join("b/content.pck"), "does not point"],
		["a directory named with a sign", func(r: Dictionary) -> void:
			var dir: String = _bi.BUILDS_DIR.path_join("-" + _build_dir("b").get_file().substr(1))
			DirAccess.make_dir_recursive_absolute(dir)
			DirAccess.copy_absolute(r["pack_path"], dir.path_join("content.pck"))
			r["pack_path"] = dir.path_join("content.pck"), "does not point"],
		["an uppercase directory", func(r: Dictionary) -> void: r["pack_path"] = _bi.BUILDS_DIR.path_join(_build_dir("b").get_file().to_upper() + "/content.pck"), "does not point"],
		["a 16-letter directory that is not hex", func(r: Dictionary) -> void: r["pack_path"] = _bi.BUILDS_DIR.path_join("ghijklmnopqrstuv/content.pck"), "does not point"],
		["a relative path", func(r: Dictionary) -> void: r["pack_path"] = _build_dir("b").get_file().path_join("content.pck"), "does not point"],
	]
	for case: Array in cases:
		var record := _make_chosen("b")
		(case[1] as Callable).call(record)
		_bi.write_selection(record)
		check(not _mount_chosen_from_clean(5), "a choice with %s: not mounted" % case[0])
		check((case[2] as String) in _bi.selection_error, "a choice with %s: says why (%s)" % [case[0], _bi.selection_error])
		check(_bi.read_selection().is_empty(), "a choice with %s: dropped" % case[0])
		eq(_bi.content_version, 5, "a choice with %s: the content version stays the binary's" % case[0])
		_wipe_chosen()

	# A file that is not a pack, at the right size and checksum, fails to mount and is dropped.
	DirAccess.make_dir_recursive_absolute(_build_dir("junk"))
	var junk := _build_dir("junk").path_join("content.pck")
	_write_text(junk, "this is not a pack")
	_bi.write_selection({"branch": "x", "tag": "t", "follow": "latest", "binary_version": _bi.binary_version,
			"content_version": 4, "pack_path": junk, "size": 18, "sha256": FileAccess.get_sha256(junk)})
	check(not _mount_chosen_from_clean(5), "a choice that is not a pack: not mounted")
	check("failed to mount" in _bi.selection_error, "a choice that is not a pack: says why")
	check(_bi.read_selection().is_empty(), "a choice that is not a pack: dropped")
	_wipe_chosen()

	# A record that is not a record at all: dropped, and said, rather than left to be read again.
	for text: String in ["not json", "[1, 2]", "{}"]:
		_write_text(_bi.SELECTION_PATH, text)
		check(not _mount_chosen_from_clean(5), "a record reading %s: not mounted" % text)
		check("could not be read" in _bi.selection_error, "a record reading %s: says why" % text)
		check(not FileAccess.file_exists(_bi.SELECTION_PATH), "a record reading %s: dropped" % text)

	# An app update since the choice is the way back, like an ordinary update: quiet.
	var before := _make_chosen("d")
	var app: int = _bi.binary_version
	_bi.binary_version = app - 1
	before["binary_version"] = app - 1
	_bi.write_selection(before)
	_bi.binary_version = app
	check(not _mount_chosen_from_clean(5), "a choice made before an app update: not mounted")
	eq(_bi.selection_error, "", "a choice made before an app update: the way back, not an error")
	check(_bi.read_selection().is_empty(), "a choice made before an app update: dropped")
	_wipe_chosen()


func _test_start_files() -> void:
	var all := {"addons/launcher/launcher.tscn.remap": true, "addons/launcher/build_info.gd.remap": true,
			"addons/launcher/update_service.gd.remap": true}
	eq(_bi._first_missing_start_file(all), "", "start files: a build that ships the main scene and every autoload")
	eq(_bi._first_missing_start_file({}), "res://addons/launcher/launcher.tscn", "start files: one without the main scene")
	all.erase("addons/launcher/update_service.gd.remap")
	eq(_bi._first_missing_start_file(all), "res://addons/launcher/update_service.gd", "start files: one without an autoload")
	var main_scene: Variant = ProjectSettings.get_setting("application/run/main_scene")
	var uid := ResourceUID.id_to_text(ResourceLoader.get_resource_uid("res://addons/launcher/launcher.gd"))
	check(uid.begins_with("uid://"), "(setup) launcher.gd has a uid")
	ProjectSettings.set_setting("application/run/main_scene", uid)
	eq(_bi._first_missing_start_file(all), "res://addons/launcher/update_service.gd", "start files: as they were before any pack was mounted")
	_bi._start_paths = _bi._engine_start_paths()
	var with_uid := {"addons/launcher/launcher.gd.remap": true, "addons/launcher/build_info.gd.remap": true,
			"addons/launcher/update_service.gd.remap": true}
	eq(_bi._first_missing_start_file(with_uid), "", "start files: a main scene given as uid:// is the file it names")
	with_uid.erase("addons/launcher/launcher.gd.remap")
	eq(_bi._first_missing_start_file(with_uid), "res://addons/launcher/launcher.gd", "start files: one without the uid:// main scene")
	ProjectSettings.set_setting("application/run/main_scene", main_scene)
	# Certificates outside the app are in no pack, and stay where they are.
	var outside := OS.get_user_data_dir().path_join("ca.crt")
	FileAccess.open(outside, FileAccess.WRITE).store_string("certificates")
	for path: String in [outside, "user://ca.crt"]:
		ProjectSettings.set_setting("network/tls/certificate_bundle_override", path)
		check(FileAccess.file_exists(path) and not path in _bi._engine_start_paths(), "start files: not certificates at %s" % path.get_base_dir())
	ProjectSettings.set_setting("network/tls/certificate_bundle_override", "")
	DirAccess.remove_absolute(outside)
	_bi._start_paths = _bi._engine_start_paths()


# ---------------------------------------------------------------------------
# UpdateService: choosing a build (#118, #119)
# ---------------------------------------------------------------------------

const REPO := "owner/game"
const DOWNLOADS := "https://github.com/owner/game/releases/download/"


## [param value] as it comes back from JSON, numbers as floats.
func _json(value: Variant) -> Variant:
	return JSON.parse_string(JSON.stringify(value))


func _cat_build(tag: String, content: int, version_name := "") -> Dictionary:
	return {"tag": tag, "content_version": content, "released_at": "2026-12-01T00:00:00Z",
			"version_name": version_name if version_name != "" else "1.%d" % content,
			"manifest_url": DOWNLOADS + tag + "/manifest.json", "notes": "ignored"}


func _catalog(branches: Dictionary) -> Dictionary:
	return _json({"schema": 1, "branches": branches})


func _tags(branch: Dictionary) -> Array:
	return (branch["builds"] as Array).map(func(b: Dictionary) -> String: return b["tag"])


func _names(parsed: Dictionary) -> Array:
	return (parsed["branches"] as Array).map(func(b: Dictionary) -> String: return b["name"])


func _ok(data: Variant) -> Dictionary:
	var body: String = data if data is String else JSON.stringify(data)
	return {"ok": true, "code": 200, "body": body.to_utf8_buffer(), "error": ""}


func _http_error(code: int) -> Dictionary:
	return {"ok": false, "code": code, "body": PackedByteArray(), "error": "The server answered with HTTP %d." % code}


## A check as check_for_updates() leaves it waiting for an answer. Returns its serial.
func _start_check() -> int:
	_us._check_serial += 1
	_us._busy = true
	_us._set_state(_us.State.CHECKING)
	return _us._check_serial


## A build's manifest, for app build [param binary], with a content pack for this platform
## whose checksum is [param sha256], and whose size is [param size].
func _build_manifest(content: int, binary: int, sha256: String, size := 10) -> Dictionary:
	var pack := {"url": DOWNLOADS + "x/content.pck", "sha256": sha256, "size": size}
	return {"schema": 1, "version_name": "1.%d" % content, "binary_version": binary,
			"content_version": content, "artifacts": {"content": {_bi.platform_key(): pack}},
			"changelog": [_entry(content, ["change %d" % content])]}


func _test_catalog() -> void:
	var parsed: Dictionary = _us.parse_catalog(_json({"schema": 1, "extra": {"a": 1}, "branches": {
		"feature/x": [_cat_build("x-2", 5), _cat_build("x-1", 4)],
		"main": [_cat_build("v1.1", 3), _cat_build("v1.0", 2)],
	}}), REPO, "main")
	eq(parsed["error"], "", "catalog: a v1 catalog reads, unknown keys and all")
	eq(_names(parsed), ["main", "feature/x"], "catalog: the default branch first, then the rest; a slash is part of a name")
	eq(_tags(parsed["branches"][1]), ["x-2", "x-1"], "catalog: builds stay newest first")
	check(parsed["branches"][0]["default"] and not parsed["branches"][1]["default"], "catalog: the default branch is marked")
	eq(parsed["branches"][1]["builds"][0], {"tag": "x-2", "manifest_url": DOWNLOADS + "x-2/manifest.json",
			"content_version": 5, "version_name": "1.5", "released_at": "2026-12-01T00:00:00Z"},
		"catalog: a build keeps what the launcher reads, as the types it reads them as")
	check(not parsed["branches"][0].has("title") and not parsed["branches"][1].has("title"),
		"catalog: with no titles, no branch has one")

	# A readable title per branch (#138), beside "branches", so schema 1 still reads.
	parsed = _us.parse_catalog(_json({"schema": 1, "titles": {
		"feature/x": "  New\nenemies\t wave two ",
		"main": "Stable",
		"dev": "dev",
		"gone": "Not listed",
		"feature/y": 7,
		"feature/z": "",
	}, "branches": {
		"main": [_cat_build("v1", 1)], "dev": [_cat_build("d", 2)], "feature/x": [_cat_build("x", 3)],
		"feature/y": [_cat_build("y", 4)], "feature/z": [_cat_build("z", 5)],
	}}), REPO, "main")
	eq(parsed["error"], "", "catalog titles: a catalog with titles is still schema 1")
	var titles := {}
	for branch: Dictionary in parsed["branches"]:
		titles[branch["name"]] = branch.get("title", null)
	eq(titles, {"main": "Stable", "dev": null, "feature/x": "New enemies wave two", "feature/y": null, "feature/z": null},
		"catalog titles: text on one line; none for a title that is its name, empty or not text, nor for a branch not listed")
	eq([_us.branch_title(parsed["branches"][0]), _us.branch_title(parsed["branches"][1])], ["Stable", "dev"],
		"catalog titles: a branch is named by its title, or by its name")
	var odd_titles := {
		"\u202eevil\u200b \ufeffname\u2066": "evil name",
		"\u00a0\u3000\u2009": null,
		"a\u00a0b\u202fc": "a b c",
		"x".repeat(1000): "x".repeat(200),
		"\u0645\u06cc\u200c\u062e\u0648\u0627\u0647\u0645": "\u0645\u06cc\u200c\u062e\u0648\u0627\u0647\u0645",
		"\U01f469\u200d\U01f4bb tools": "\U01f469\u200d\U01f4bb tools",
		"\u061cmark": "mark",
		"\u3164\u2800\u115f": null,
	}
	for odd: String in odd_titles:
		parsed = _us.parse_catalog(_json({"schema": 1, "titles": {"main": odd}, "branches": {"main": [_cat_build("v1", 1)]}}), REPO, "main")
		eq(parsed["branches"][0].get("title", null), odd_titles[odd],
			"catalog titles: invisible characters dropped, joiners kept, any space a space, cut at 200: %s" % JSON.stringify(odd.left(20)))
	for not_a_map: Variant in [["Stable"], "Stable", 3, null]:
		parsed = _us.parse_catalog(_json({"schema": 1, "titles": not_a_map, "branches": {"main": [_cat_build("v1", 1)]}}), REPO, "main")
		eq([parsed["error"], parsed["branches"][0].has("title")], ["", false],
			"catalog titles: titles that are not a map are ignored: %s" % JSON.stringify(not_a_map))

	# Only what the catalog lists (#132): not a default branch it lacks, nor the branch an
	# app was built from, once the catalog drops it.
	parsed = _us.parse_catalog(_catalog({"feature/x": [_cat_build("x-1", 4)]}), REPO, "main")
	eq(_names(parsed), ["feature/x"], "catalog: a default branch the catalog does not list is not added")
	check(not parsed["branches"][0]["default"], "catalog: and nothing else is marked default")
	parsed = _us.parse_catalog(_catalog({"dev": [_cat_build("d", 2)], "trunk": [_cat_build("t", 1)]}), REPO, "trunk")
	eq(_names(parsed), ["trunk", "dev"], "catalog: the default branch is found under the name it is given")
	check(parsed["branches"][0]["default"], "catalog: and marked")

	# The trust root stays update_repo's releases.
	var bad := {
		"another repository": "https://github.com/other/game/releases/download/t/manifest.json",
		"a repository whose name starts the same": "https://github.com/owner/game2/releases/download/t/manifest.json",
		"the latest release rather than a build": "https://github.com/owner/game/releases/latest/download/manifest.json",
		"plain http": "http://github.com/owner/game/releases/download/t/manifest.json",
		"another host": "https://example.com/owner/game/releases/download/t/manifest.json",
		"a path that climbs": DOWNLOADS + "../../../other/game/releases/download/t/manifest.json",
		"a climb, encoded": DOWNLOADS + "%2e%2e/manifest.json",
		"a climb, encoded in capitals": DOWNLOADS + "%2E%2E/manifest.json",
		"a dot, encoded": DOWNLOADS + "%2e/manifest.json",
		"a separator, encoded": DOWNLOADS + "t%2F..%2Fx/manifest.json",
		"a climb, encoded twice": DOWNLOADS + "%252e%252e/manifest.json",
		"a broken escape": DOWNLOADS + "t%2/manifest.json",
		"an escape that is not hex": DOWNLOADS + "t%zz/manifest.json",
		"a backslash": DOWNLOADS + "t\\..\\x/manifest.json",
		"a level deeper": DOWNLOADS + "t/sub/manifest.json",
		"no file": DOWNLOADS + "t",
		"an empty tag": DOWNLOADS + "/manifest.json",
		"a query": DOWNLOADS + "t/manifest.json?x=1",
		"a fragment": DOWNLOADS + "t/manifest.json#x",
		"a line break, to add a header": DOWNLOADS + "t/manifest.json\r\nX-Injected: yes",
		"a line break, encoded": DOWNLOADS + "t/manifest.json%0D%0AX-Injected:%20yes",
		"a space": DOWNLOADS + " ../manifest.json",
		"a tab": DOWNLOADS + "t\t/manifest.json",
		"a space, encoded": DOWNLOADS + "t%20x/manifest.json",
		"DEL": DOWNLOADS + "t\u007f/manifest.json",
	}
	for what: String in bad:
		var entry := _cat_build("t", 1)
		entry["manifest_url"] = bad[what]
		eq(_names(_us.parse_catalog(_catalog({"b": [entry]}), REPO, "main")), [],
			"catalog: a manifest at %s is left out" % what)
	var plus := _cat_build("v0.1.0+111", 111)
	var escaped := _cat_build("v0.1.0+112", 112)
	escaped["manifest_url"] = DOWNLOADS + "v0.1.0%2B112/manifest.json"
	eq(_tags(_us.parse_catalog(_catalog({"b": [plus, escaped]}), REPO, "main")["branches"][0]), ["v0.1.0+111", "v0.1.0+112"],
		"catalog: a tag with a + in it is fine, escaped as the pipeline writes it or not")

	# Entries that are not builds, among ones that are.
	var odd: Array = [_cat_build("good", 2), "not a build", 7, null, _cat_build("good", 1)]
	for field: String in ["tag", "manifest_url", "content_version"]:
		for value: Variant in [null, [], {}, true] + ([""] if field != "content_version" else ["3"]):
			var entry := _cat_build("odd", 1)
			entry[field] = value
			odd.append(entry)
		var missing := _cat_build("odd", 1)
		missing.erase(field)
		odd.append(missing)
	var named := _cat_build("named", 1)
	named["version_name"] = 5
	named["released_at"] = null
	odd.append(named)
	parsed = _us.parse_catalog(_catalog({"b": odd, "empty": [], "not a list": {"a": 1}, " ": [_cat_build("s", 1)]}), REPO, "main")
	eq(_names(parsed), ["b"], "catalog: a branch with nothing to choose is left out")
	eq(_tags(parsed["branches"][0]), ["good", "named"], "catalog: only entries that are builds are kept, a tag once")
	eq([parsed["branches"][0]["builds"][1]["version_name"], parsed["branches"][0]["builds"][1]["released_at"]], ["", ""],
		"catalog: a name or date of the wrong type reads as none")

	for data: Variant in [null, [], "catalog", {}, {"schema": "1", "branches": {}}, {"schema": 1},
			{"schema": 1, "branches": []}, {"schema": null, "branches": {}}]:
		eq(_us.parse_catalog(_json(data), REPO, "main")["error"], "malformed", "catalog: %s is malformed" % JSON.stringify(data))
	eq(_us.parse_catalog(_json({"schema": 2, "branches": {}}), REPO, "main")["error"], "schema",
		"catalog: a newer format is told apart")
	eq(_us.parse_catalog(_catalog({}), "", "main")["error"], "malformed", "catalog: none without an update_repo to trust")
	eq(_names(_us.parse_catalog(_catalog({}), REPO, "main")), [], "catalog: an empty one lists nothing")

	# The config, and what it takes to offer a choice.
	var config: LauncherConfig = _bi.config
	var saved := [config.update_repo, config.build_catalog_url, config.build_catalog_default_branch, _bi.release_branch]
	config.update_repo = REPO
	config.build_catalog_url = ""
	check(not _us.can_choose_builds(), "choosing: not without a catalog")
	config.build_catalog_url = " https://example.invalid/catalog.json "
	check(_us.can_choose_builds(), "choosing: offered once the game names a catalog")
	eq(_us._catalog_url(), "https://example.invalid/catalog.json", "choosing: the catalog URL is trimmed")
	config.update_repo = ""
	check(not _us.can_choose_builds(), "choosing: not with updates turned off")
	config.update_repo = REPO
	_bi.release_branch = "not a branch name!"
	check(not _us.can_choose_builds(), "choosing: not with a config a check would refuse")
	_bi.release_branch = ""
	eq(_us._builds_dir(), _bi.BUILDS_DIR, "choosing: the updater keeps builds where BuildInfo mounts them from")
	_bi.release_branch = ""
	eq([_us.default_branch(), _us.own_stream_branch(), _us.default_is_own_stream()], ["main", "main", true],
		"choosing: an app on the latest release follows the default branch, 'main' unless the game says")
	config.build_catalog_default_branch = " trunk "
	eq([_us.default_branch(), _us.own_stream_branch()], ["trunk", "trunk"], "choosing: or whatever the game names")
	config.build_catalog_default_branch = " "
	eq(_us.default_branch(), "main", "choosing: a default left empty is 'main'")
	config.build_catalog_default_branch = "trunk"
	_bi.release_branch = "feature-y"
	eq([_us.default_branch(), _us.own_stream_branch(), _us.default_is_own_stream()], ["trunk", "feature-y", false],
		"choosing: a branch build's own stream is its branch, and its default the game's (#132)")
	config.build_catalog_default_branch = "main"
	_bi.release_branch = ""

	# The copy kept for when there is no network.
	var data := _catalog({"main": [_cat_build("v1", 1)]})
	eq(_us._take_catalog(data, true), "", "catalog cache: a catalog read is taken")
	eq(_tags(_us.catalog_branches[0]), ["v1"], "catalog cache: and is what can be chosen from")
	_us.catalog_branches = []
	eq(_us._take_catalog(_us._read_cached_catalog(), false), "", "catalog cache: the copy kept reads back")
	eq(_tags(_us.catalog_branches[0]), ["v1"], "catalog cache: as the catalog it was")
	eq(_us._take_catalog(_json({"schema": 9}), true), "schema", "catalog cache: a newer format is not taken")
	eq(_tags(_us.catalog_branches[0]), ["v1"], "catalog cache: nor does it replace what was")
	# In the catalog's own order, offline as online (#146): the copy is written as given,
	# not with its keys sorted. Built by hand, as _json() would sort them on the way in.
	var unsorted := {"schema": 1, "branches": {}}
	for name: String in ["dev", "zeta", "alpha"]:
		unsorted["branches"][name] = [_json(_cat_build("t-" + name, 1))]
	var names := func() -> Array: return _us.catalog_branches.map(func(b: Dictionary) -> String: return b["name"])
	_us._take_catalog(unsorted, true)
	var online: Array = names.call()
	_us.catalog_branches = []
	_us._take_catalog(_us._read_cached_catalog(), false)
	eq([online, names.call()], [["dev", "zeta", "alpha"], ["dev", "zeta", "alpha"]],
		"catalog cache: the branches read back in the catalog's order, not alphabetically")
	config.build_catalog_url = "https://example.invalid/another.json"
	eq(_us._read_cached_catalog(), null, "catalog cache: a copy of another catalog is not used")
	config.update_repo = saved[0]
	config.build_catalog_url = saved[1]
	config.build_catalog_default_branch = saved[2]
	_bi.release_branch = saved[3]
	_us.catalog_branches = []
	DirAccess.remove_absolute(_us.CATALOG_CACHE_PATH)


## The check a chosen build gets: against its branch in the catalog. Answers are given by
## hand, as a check's request would return them.
func _test_chosen_check() -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.update_repo, config.build_catalog_url]
	config.update_repo = REPO
	config.build_catalog_url = "https://example.invalid/catalog.json"
	_wipe_chosen()
	var a := _make_chosen("a")
	a["version_name"] = "1.3"
	_bi.write_selection(a)
	check(_mount_chosen_from_clean(5), "(setup) chosen build a mounted")
	_us._launch_record = _us._mounted_record()
	eq([_us.chosen_tag(), _us.chosen_branch(), _us.chosen_follows_latest()], ["tag-a", "feature/a", false],
		"chosen check: the running choice reads from BuildInfo and its record")

	var a_entry := _cat_build("tag-a", 3)
	var b_entry := _cat_build("tag-b", 4)
	var serial := _start_check()
	eq(_us._settle_chosen_check(serial, _ok(_catalog({"feature/a": [b_entry, a_entry], "main": [_cat_build("v1", 9)]}))), {},
		"pinned: nothing to fetch")
	eq(_us.state, _us.State.PINNED, "pinned: a newer build on the branch is not offered")
	eq(_us.status_text(), "Pinned to v1.3 (build 3)  ·  latest is v1.4 (build 4)", "pinned: the bar says what is newer")
	check(not _us._busy, "pinned: the check is over")
	eq(_us.pending_kind, "", "pinned: nothing is pending")
	check(FileAccess.file_exists(_us.CATALOG_CACHE_PATH), "a check keeps the catalog it read")
	eq(_names({"branches": _us.catalog_branches}), ["main", "feature/a"], "a check refreshes what can be chosen")

	serial = _start_check()
	_us._settle_chosen_check(serial, _ok(_catalog({"feature/a": [a_entry]})))
	eq(_us.status_text(), "Pinned to v1.3 (build 3), the latest build.", "pinned: on the branch's latest build")
	serial = _start_check()
	_us._settle_chosen_check(serial, _ok(_catalog({"feature/a": [b_entry]})))
	eq(_us.status_text(), "Pinned to tag-a  ·  latest is v1.4 (build 4)", "pinned: a build gone from the catalog keeps running")
	serial = _start_check()
	_us._settle_chosen_check(serial, _ok(_catalog({"feature/a": [_cat_build("tag-c", 3), a_entry]})))
	eq(_us.status_text(), "Pinned to v1.3 (build 3) (tag-a)  ·  latest is v1.3 (build 3) (tag-c)",
		"pinned: two builds that read the same are told apart by their tags")

	# Gone from the catalog: it keeps running, and the way on is the player's to take.
	serial = _start_check()
	_us._settle_chosen_check(serial, _ok(_catalog({"main": [_cat_build("v1", 9)]})))
	eq(_us.state, _us.State.UNAVAILABLE, "branch gone: nothing to check against")
	check(_us.chosen_branch_gone, "branch gone: said, so the launcher can offer the way back")
	eq(_us.status_text(), "feature/a is no longer in the build catalog. Return to the default build to keep getting updates.",
		"branch gone: the bar names the branch, and the way back the dialog offers")
	# A branch build's way back needs the default branch in the catalog (#132): the bar does
	# not point at a Return to default build the dialog does not offer.
	_bi.release_branch = "feature-b"
	serial = _start_check()
	_us._settle_chosen_check(serial, _ok(_catalog({"dev": [_cat_build("d1", 9)]})))
	eq([_us.can_return_to_default(), _us.default_unavailable_reason().is_empty()], [true, false],
		"branch gone: (setup) a branch build, its catalog without the default branch")
	eq(_us.status_text(), "feature/a is no longer in the build catalog. Choose another build in Builds to keep getting updates.",
		"branch gone: on a branch build whose catalog lacks the default branch, another build is the way on")
	serial = _start_check()
	_us._settle_chosen_check(serial, _ok(_catalog({"main": [_cat_build("v1", 9)]})))
	eq(_us.status_text(), "feature/a is no longer in the build catalog. Return to the default build to keep getting updates.",
		"branch gone: and with it, returning is")
	# Following the default branch, which the catalog has dropped: nothing to return to.
	check(_us._keep_running_build("main", true), "(setup) following main")
	serial = _start_check()
	_us._settle_chosen_check(serial, _ok(_catalog({"dev": [_cat_build("d1", 9)]})))
	eq([_us.chosen_branch_gone, _us.can_return_to_default()], [true, false], "branch gone: the default branch followed, gone")
	eq(_us.status_text(), "main is no longer in the build catalog. Choose another build in Builds to keep getting updates.",
		"branch gone: the bar does not say to return to the branch that is gone")
	check(_us._keep_running_build("feature/a", false), "(setup) pinned to feature/a again")
	_bi.release_branch = ""
	serial = _start_check()
	_us._settle_chosen_check(serial, _ok(_catalog({"feature/a": [a_entry]})))
	check(not _us.chosen_branch_gone, "branch gone: cleared by the next check that finds it")

	# The catalog cannot be had.
	var failures := {
		"a missing catalog": [_http_error(404), _us.State.FAILED, "The build catalog was not found."],
		"a server error": [_http_error(500), _us.State.FAILED, "The server answered with HTTP 500."],
		"a malformed catalog": [_ok("{"), _us.State.FAILED, "The build catalog is malformed."],
		"a newer format": [_ok({"schema": 2, "branches": {}}), _us.State.UNAVAILABLE, "This build is too old to understand the build catalog."],
	}
	for what: String in failures:
		serial = _start_check()
		_us._settle_chosen_check(serial, failures[what][0])
		eq([_us.state, _us.status_text()], [failures[what][1], failures[what][2]], "chosen check: %s" % what)
		check(not _us._busy, "chosen check: %s ends the check" % what)

	serial = _start_check()
	_us._finish(_us.State.FAILED, "given up")
	eq(_us._settle_chosen_check(serial, _ok(_catalog({"feature/a": [b_entry, a_entry]}))), {}, "chosen check: a late answer is dropped")
	eq(_us.status_text(), "given up", "chosen check: and changes nothing")

	# Following the branch, decided by the record, which choose_build() rewrites in place.
	check(_us._keep_running_build("feature/a", true), "(setup) the running build now follows its branch")
	check(_us.chosen_follows_latest() and _bi.selection_follows_latest, "following: the record says so, and the version stamp with it")
	_bi.selection_follows_latest = false
	check(_us.chosen_follows_latest(), "following: read from the record, not from launch")
	serial = _start_check()
	eq(_us._settle_chosen_check(serial, _ok(_catalog({"feature/a": [a_entry]}))), {}, "following: on the latest, nothing to fetch")
	eq(_us.state, _us.State.UP_TO_DATE, "following: on the latest is up to date")
	serial = _start_check()
	var newer: Dictionary = _us._settle_chosen_check(serial, _ok(_catalog({"feature/a": [b_entry, a_entry]})))
	eq([newer.get("branch"), (newer.get("build", {}) as Dictionary).get("tag"), newer.get("follow"), newer.get("offer")],
		["feature/a", "tag-b", true, true], "following: another tag on top is fetched next")
	check(_us._busy and _us.state == _us.State.CHECKING, "following: the check goes on to its manifest")
	serial = _start_check()
	newer = _us._settle_chosen_check(serial, _ok(_catalog({"feature/a": [_cat_build("tag-old", 1), a_entry]})))
	eq((newer.get("build", {}) as Dictionary).get("tag"), "tag-old", "following: newer means another tag on top, not a higher number")

	# Its manifest.
	var sha := "ab".repeat(32)
	var offered := {"branch": "feature/a", "build": _us._catalog_build(_json(b_entry), DOWNLOADS), "follow": true, "offer": true}
	if FileAccess.file_exists(_us.CHANGELOG_CACHE_PATH):
		DirAccess.remove_absolute(_us.CHANGELOG_CACHE_PATH)
	serial = _start_check()
	eq(_us._settle_chosen_offer(serial, offered, _ok(_build_manifest(4, _bi.binary_version, sha))), _us.State.CONTENT_READY,
		"following: a newer build for this app build is offered")
	eq([_us.pending_kind, _us.pending_version, _us.pending_artifact.get("sha256")], ["chosen", 4, sha],
		"following: as a chosen build, with what the bar shows of it")
	eq(_us.status_text(), "New build on feature/a available (v1.4).", "following: the bar says where it is from")
	eq(_versions(_us.pending_changelog()), [4], "following: its notes are what is newer than the running build")
	check(not FileAccess.file_exists(_us.CHANGELOG_CACHE_PATH), "following: the app's own changelog cache is not touched")

	var problems := {
		"another app build": [_build_manifest(4, _bi.binary_version + 1, sha), _us.State.UNAVAILABLE],
		"no pack for this platform": [_build_manifest(4, _bi.binary_version, sha), _us.State.UNAVAILABLE],
		"no checksum": [_build_manifest(4, _bi.binary_version, " "), _us.State.FAILED],
		"a newer format": [_build_manifest(4, _bi.binary_version, sha), _us.State.UNAVAILABLE],
		"a binary_version that is not a number": [_build_manifest(4, _bi.binary_version, sha), _us.State.FAILED],
		"a content_version that is not a number": [_build_manifest(4, _bi.binary_version, sha), _us.State.FAILED],
		"a schema that is not a number": [_build_manifest(4, _bi.binary_version, sha), _us.State.FAILED],
	}
	problems["no pack for this platform"][0]["artifacts"] = {"content": {"elsewhere": {"url": "u", "sha256": sha}}}
	problems["a newer format"][0]["schema"] = _us.SUPPORTED_SCHEMA + 1
	problems["a binary_version that is not a number"][0]["binary_version"] = str(_bi.binary_version)
	problems["a content_version that is not a number"][0]["content_version"] = null
	problems["a schema that is not a number"][0]["schema"] = [1]
	for what: String in problems:
		_us._clear_pending()
		serial = _start_check()
		_us._settle_chosen_offer(serial, offered, _ok(problems[what][0]))
		eq(_us.state, problems[what][1], "following: %s is not offered" % what)
		eq(_us.pending_kind, "", "following: %s leaves nothing pending" % what)
		check(not _us._busy, "following: %s ends the check" % what)
	_us._clear_pending()
	serial = _start_check()
	_us._settle_chosen_offer(serial, offered, _ok(_build_manifest(4, _bi.binary_version + 1, sha)))
	check(_us.manual_download_needed, "another app build: the bar leads to where it can be had")
	eq(_us._manual_download_url, "https://github.com/owner/game/releases/tag/tag-b", "another app build: its own release page")
	eq(_us.status_text(), "v1.4 (build 4) needs app build %d, and this is app build %d. Open its release page to get it." % [
		_bi.binary_version + 1, _bi.binary_version], "another app build: the bar says which")
	eq(_us._release_page("v0.1.0+111"), "https://github.com/owner/game/releases/tag/v0.1.0%2B111", "a release page names its tag safely")
	serial = _start_check()
	_us._settle_chosen_offer(serial, offered, _http_error(404))
	eq(_us.status_text(), "v1.4 (build 4) has been removed from the releases.", "a build whose manifest is gone says so")

	_us.manual_download_needed = false
	_us._manual_download_url = ""
	config.update_repo = saved[0]
	config.build_catalog_url = saved[1]
	_us._launch_record = {}
	_us.catalog_branches = []
	_wipe_chosen()
	_mount_chosen_from_clean(5)
	_us._finish(_us.State.IDLE, "")


## Switching builds, from the manifest on. The pack is put where the switch would download
## it, so nothing goes over the network.
func _test_switching() -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.update_repo, config.build_catalog_url]
	config.update_repo = REPO
	config.build_catalog_url = "https://example.invalid/catalog.json"
	_wipe_chosen()
	var a := _make_chosen("a")
	_bi.write_selection(a)
	check(_mount_chosen_from_clean(5), "(setup) chosen build a mounted")
	_us._launch_record = _us._mounted_record()

	var made := _make_chosen("new")
	var entry := _cat_build("tag-new", 7)
	var choice := {"branch": "feature/n", "build": _us._catalog_build(_json(entry), DOWNLOADS), "follow": false, "offer": false}
	var manifest := _build_manifest(7, _bi.binary_version, made["sha256"], int(made["size"]))

	# What _switch_to() sets up before it asks for the manifest.
	var begin := func(c: Dictionary) -> int:
		_us._check_serial += 1
		_us._busy = true
		_us._switching = true
		_us._pending_choice = c
		_us.pending_kind = "chosen"
		_us._set_state(_us.State.CHECKING)
		return _us._check_serial

	var serial: int = begin.call(choice)
	_us._settle_choice(serial, _us._generation - 1, choice, _ok(manifest))
	eq(_bi.read_selection().get("tag"), "tag-a", "switching: a cancelled switch's answer records nothing")
	serial = begin.call(choice)
	_us._settle_choice(serial, _us._generation, choice, _http_error(404))
	eq(_us.state, _us.State.FAILED, "switching: a build removed since the catalog was read fails")
	eq([_us.pending_kind, _us._switching, _us._busy], ["", false, false], "switching: a failed switch leaves nothing behind")
	eq(_bi.read_selection().get("tag"), "tag-a", "switching: and the running choice as it was")

	# A release that is another build's than the catalog lists: nothing downloaded or recorded (#150).
	serial = begin.call(choice)
	var disagreeing := _build_manifest(8, _bi.binary_version, made["sha256"], int(made["size"]))
	eq(_us._settle_choice(serial, _us._generation, choice, _ok(disagreeing)), _us.State.FAILED,
		"switching: a release whose manifest is another build's fails")
	eq([_us.last_error.begins_with("The build catalog lists tag-new as build 7, but its release is build 8"),
		_us.pending_kind, _us._switching, _bi.read_selection().get("tag")], [true, "", false, "tag-a"],
		"switching: saying so, leaving nothing behind, and the running choice as it was")

	serial = begin.call(choice)
	eq(_us._settle_choice(serial, _us._generation, choice, _ok(manifest)), _us.State.RESTART_REQUIRED,
		"switching: a build already downloaded and verified needs only a restart")
	var record: Dictionary = _bi.read_selection()
	eq([record.get("tag"), record.get("branch"), record.get("follow"), record.get("pack_path"), record.get("sha256"),
			int(record.get("size", -1)), int(record.get("content_version", -1)), int(record.get("binary_version", -1)),
			record.get("version_name"), record.get("manifest_url")],
		["tag-new", "feature/n", "pinned", made["pack_path"], made["sha256"], int(made["size"]), 7, _bi.binary_version,
			"1.7", DOWNLOADS + "tag-new/manifest.json"],
		"switching: the record names the build, its pack, and how it continues; versions from its manifest")
	eq(_us.status_text(), "Restart to switch builds.", "switching: the bar says what the restart is for")
	eq([_us.pending_kind, _us._busy, _us._switching], ["", false, false], "switching: done, nothing is pending")
	check(FileAccess.file_exists(_build_dir("new").path_join("changelog.json")), "switching: its changelog is kept beside its pack")
	eq(_us.check_for_updates(), _us.State.RESTART_REQUIRED, "switching: until the restart, a check has nothing to say")

	# The record is one BuildInfo mounts.
	_us._choice_awaits_restart = false
	check(_mount_chosen_from_clean(5), "switching: the next launch mounts the build chosen")
	eq([_bi.selected_tag, _bi.selected_branch, _bi.content_version], ["tag-new", "feature/n", 7],
		"switching: and runs it as what was chosen")
	_us._launch_record = _us._mounted_record()
	_bi.own_changes = ["built into the app"]
	_us.manifest = {}
	eq(_versions(_us.full_changelog()), [7], "switching: its history is its own, not what is built into the app")
	_bi.own_changes = []

	# Following its branch, chosen from a check's offer.
	var offer := {"branch": "feature/n", "build": _us._catalog_build(_json(_cat_build("tag-a", 3)), DOWNLOADS), "follow": true, "offer": true}
	serial = begin.call(offer)
	_us._settle_choice(serial, _us._generation, offer, _ok(_build_manifest(3, _bi.binary_version, a["sha256"], int(a["size"]))))
	eq([_bi.read_selection().get("tag"), _bi.read_selection().get("follow")], ["tag-a", "latest"], "switching: from an offer, it follows")

	# Choosing the running build again: put back, under the branch and follow given.
	check(_us._keep_running_build("feature/m", false), "switching: the running build chosen again is recorded")
	record = _bi.read_selection()
	eq([record.get("tag"), record.get("branch"), record.get("follow"), record.get("pack_path")],
		["tag-new", "feature/m", "pinned", made["pack_path"]], "switching: as itself, with no download")
	check(not _us._choice_awaits_restart, "switching: and nothing to restart for")
	eq([_us.chosen_branch(), _bi.selected_branch, _bi.selection_follows_latest], ["feature/m", "feature/m", false],
		"switching: its branch reads from the record, and the version stamp's from BuildInfo")

	# Cancel: a choice from the list is dropped; an offer goes back to being offered.
	for from_offer: bool in [false, true]:
		var c := offer if from_offer else choice
		begin.call(c)
		_us._set_state(_us.State.DOWNLOADING)
		var after: int = _us.cancel()
		if from_offer:
			eq([after, _us.pending_kind], [_us.State.CONTENT_READY, "chosen"], "cancel: an offered build is offered again")
		else:
			eq([after, _us.status_text(), _us.pending_kind], [_us.State.FAILED, "Switching builds cancelled.", ""],
				"cancel: a build chosen from the list is not switched to")
		check(not _us._busy and not _us._switching, "cancel: the switch is over")
	_us._clear_pending()
	_start_check()
	_us.pending_kind = "chosen"
	eq(_us.cancel(), _us.State.FAILED, "cancel: a check is a check, whatever an earlier one offered")
	eq(_us.status_text(), "Update check cancelled.", "cancel: and says so")
	_us._clear_pending()

	# What choose_build() refuses before going anywhere.
	config.build_catalog_url = ""
	eq(_us.choose_build("feature/n", entry, false), _us.State.UNAVAILABLE, "choose: not without a catalog")
	config.build_catalog_url = "https://example.invalid/catalog.json"
	var elsewhere := _cat_build("t", 1)
	elsewhere["manifest_url"] = "https://example.com/manifest.json"
	eq(_us.choose_build("feature/n", elsewhere, false), _us.State.FAILED, "choose: a build from anywhere else is refused")
	eq(_us.status_text(), "That build is not one of this game's releases.", "choose: and says why")

	# The way back.
	eq(_us.choose_build("main", _cat_build("v1", 9), true), _us.State.RESTART_REQUIRED,
		"the way back: following the app's own stream is returning to it")
	check(not FileAccess.file_exists(_bi.SELECTION_PATH), "the way back: the choice is gone")
	check(_us._choice_awaits_restart, "the way back: from the next launch")
	check(not _mount_chosen_from_clean(5), "the way back: which mounts nothing chosen")

	config.update_repo = saved[0]
	config.build_catalog_url = saved[1]
	_us._choice_awaits_restart = false
	_us._launch_record = {}
	_wipe_chosen()
	_mount_chosen_from_clean(5)
	_us._finish(_us.State.IDLE, "")


## An entry of the kept builds' list, as BuildInfo reads it.
func _kept_entry(dir: String, binary: int) -> Dictionary:
	return {"dir": dir, "tag": "t-" + dir, "binary_version": binary}


## The kept builds' tags, most recently used first, as the updater reads them from the file.
func _kept_tags() -> Array:
	_us._kept = null
	return _us.kept_builds().map(func(entry: Dictionary) -> String: return str(entry["tag"]))


## A launch keeps the builds the game switched away from, within the limit, and switching
## back to one finds its pack on the device instead of downloading it (#133).
func _test_kept_builds() -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.update_repo, config.build_catalog_url, config.kept_builds]
	config.update_repo = REPO
	config.build_catalog_url = "https://example.invalid/catalog.json"
	config.kept_builds = 1
	_wipe_chosen()

	# What a launch reads from the list.
	eq(_bi._kept_build_dirs(), {}, "kept dirs: none without a list")
	_write_text(_bi.KEPT_BUILDS_PATH, "{")
	eq(_bi._kept_build_dirs(), {}, "kept dirs: none from a list that is not JSON")
	_write_text(_bi.KEPT_BUILDS_PATH, JSON.stringify({"builds": "a".repeat(16)}))
	eq(_bi._kept_build_dirs(), {}, "kept dirs: none from one whose builds are not a list")
	var entries := [_kept_entry("a".repeat(16), _bi.binary_version), _kept_entry("../" + "b".repeat(13), _bi.binary_version),
		_kept_entry("C".repeat(16), _bi.binary_version), _kept_entry("d".repeat(16), _bi.binary_version + 1),
		_kept_entry("e".repeat(16), _bi.binary_version - 1), {"dir": "f".repeat(16)}, "1".repeat(16),
		_kept_entry("2".repeat(16), _bi.binary_version)]
	_write_text(_bi.KEPT_BUILDS_PATH, JSON.stringify({"builds": entries}))
	eq(_bi._kept_build_dirs().keys(), ["a".repeat(16), "2".repeat(16)],
		"kept dirs: only names the updater gives, of packs made for this app build")
	var many := []
	for i in 12:
		many.append(_kept_entry("%016x" % i, _bi.binary_version))
	_write_text(_bi.KEPT_BUILDS_PATH, JSON.stringify({"builds": many}))
	var spared: Dictionary = _bi._kept_build_dirs()
	eq([spared.size(), spared.has("%016x" % 9), spared.has("%016x" % 10)], [10, true, false],
		"kept dirs: the first ten at most, whatever the list says")

	# A launch spares the mounted build and those kept, and removes the rest.
	var a := _make_chosen("a")
	var b := _make_chosen("b")
	_make_chosen("c")
	_write_text(_bi.KEPT_BUILDS_PATH, JSON.stringify({"builds": [_kept_entry(_build_dir("b").get_file(), _bi.binary_version)]}))
	_bi.write_selection(a)
	check(_mount_chosen_from_clean(5), "(setup) chosen build a mounted")
	_bi._sweep_builds_dir()
	eq([FileAccess.file_exists(a["pack_path"]), FileAccess.file_exists(b["pack_path"]), DirAccess.dir_exists_absolute(_build_dir("c"))],
		[true, true, false], "sweep: the mounted build and the kept one stay, the rest go")

	# The limit: the player's choice, else the game's, else 1; never past 0..10.
	_wipe_chosen()
	eq(_us.kept_builds_limit(), 1, "limit: the game's")
	config.kept_builds = 3
	eq(_us.kept_builds_limit(), 3, "limit: whatever the game sets")
	config.kept_builds = 40
	eq(_us.kept_builds_limit(), 10, "limit: ten at most")
	config.kept_builds = -2
	eq(_us.kept_builds_limit(), 0, "limit: none at least")
	config.kept_builds = 3
	_us.set_kept_builds_limit(2)
	eq(_us.kept_builds_limit(), 2, "limit: the player's choice wins")
	eq(_kept_tags(), [], "limit: and keeps nothing by itself")
	_us._kept = null
	eq(_us.kept_builds_limit(), 2, "limit: the player's choice is kept for the next launch")
	_write_text(_bi.KEPT_BUILDS_PATH, JSON.stringify({"limit": 99, "builds": []}))
	_us._kept = null
	eq(_us.kept_builds_limit(), 10, "limit: a player's choice past ten is ten")
	check(_us.can_keep_builds(), "can_keep_builds: with a catalog, on a binary that spares kept builds")
	config.build_catalog_url = ""
	check(not _us.can_keep_builds(), "can_keep_builds: not where builds cannot be chosen")
	config.build_catalog_url = "https://example.invalid/catalog.json"

	# What _switch_to() sets up before it asks for the manifest.
	var begin := func(c: Dictionary) -> int:
		_us._check_serial += 1
		_us._busy = true
		_us._switching = true
		_us._pending_choice = c
		_us.pending_kind = "chosen"
		_us._set_state(_us.State.CHECKING)
		return _us._check_serial
	var choose := func(label: String, content: int, made: Dictionary) -> int:
		var c := {"branch": "feature/" + label, "build": _us._catalog_build(_json(_cat_build("tag-" + label, content)), DOWNLOADS),
			"follow": false, "offer": false}
		var serial: int = begin.call(c)
		return _us._settle_choice(serial, _us._generation, c,
			_ok(_build_manifest(content, _bi.binary_version, made["sha256"], int(made["size"]))))
	var launch := func() -> void:
		_us._choice_awaits_restart = false
		_mount_chosen_from_clean(5)
		_bi._sweep_builds_dir()
		_us._kept = null
		_us._launch_record = _us._mounted_record()

	# The issue's case: with a limit of 1, A then B then A again downloads A once. Here the
	# packs are in place as a download leaves them, and a download that is not needed is
	# one _settle_choice() does not start: it would fail, with no network in this test.
	_wipe_chosen()
	config.kept_builds = 1
	a = _make_chosen("a")
	_bi.write_selection(a)
	launch.call()
	eq(_bi.selected_tag, "tag-a", "A, B, A: A runs")
	b = _make_chosen("b")
	eq(choose.call("b", 4, b), _us.State.RESTART_REQUIRED, "A, B, A: B is chosen")
	eq(_kept_tags(), ["tag-a"], "A, B, A: A, which the game leaves, is kept")
	launch.call()
	eq([_bi.selected_tag, FileAccess.file_exists(a["pack_path"])], ["tag-b", true], "A, B, A: B runs, and A is still on the device")
	var a_entry: Dictionary = _us._catalog_build(_json(_cat_build("tag-a", 3)), DOWNLOADS)
	check(_us.is_kept(a_entry), "A, B, A: the list says A is kept")
	eq(_us.build_markers({"name": "feature/a", "builds": [a_entry]}, a_entry, 1), PackedStringArray(["kept"]),
		"A, B, A: and the dialog marks it")
	var inspected: Dictionary = _us._inspected(a_entry, _ok(_build_manifest(3, _bi.binary_version, a["sha256"], int(a["size"]))))
	check(bool(inspected["on_device"]), "A, B, A: its confirmation says it is on the device")
	eq(choose.call("a", 3, a), _us.State.RESTART_REQUIRED, "A, B, A: A again, with no download")
	eq(_kept_tags(), ["tag-b"], "A, B, A: B is kept now, and A, about to run, is not")
	launch.call()
	eq([_bi.selected_tag, FileAccess.file_exists(b["pack_path"])], ["tag-a", true], "A, B, A: A runs, and B stays")

	# Past the limit, the one used longest ago goes.
	var c := _make_chosen("c")
	choose.call("c", 5, c)
	eq(_kept_tags(), ["tag-a"], "limit 1: leaving A for C keeps A, and drops B")
	launch.call()
	eq([_bi.selected_tag, FileAccess.file_exists(a["pack_path"]), DirAccess.dir_exists_absolute(_build_dir("b"))],
		["tag-c", true, false], "limit 1: the next launch removes B")
	_us.set_kept_builds_limit(2)
	b = _make_chosen("b")
	choose.call("b", 4, b)
	eq(_kept_tags(), ["tag-c", "tag-a"], "limit 2: the most recently used first")
	# Two choices before one restart: the first, downloaded, is kept too, behind the running one.
	var d := _make_chosen("d")
	choose.call("d", 6, d)
	eq(_kept_tags(), ["tag-c", "tag-b"], "a second choice before the restart: the running build, then the first choice")
	# Nothing goes before the next launch, so a limit lowered can be raised again.
	var tags_now := func() -> Array: return _us.kept_builds().map(func(e: Dictionary) -> String: return str(e["tag"]))
	_us.set_kept_builds_limit(0)
	eq([tags_now.call(), _us.kept_builds_size()], [[], 0], "a limit lowered to none: nothing is kept")
	_us.set_kept_builds_limit(2)
	eq(tags_now.call(), ["tag-c", "tag-b"], "raised again before the next launch: both are kept after all")
	eq(_kept_tags(), ["tag-c", "tag-b"], "and the list says so")
	_us.set_kept_builds_limit(1)
	eq(_kept_tags(), ["tag-c"], "a lower limit takes the rest off the list at once")
	launch.call()
	eq([_bi.selected_tag, FileAccess.file_exists(c["pack_path"]), DirAccess.dir_exists_absolute(_build_dir("a")),
			DirAccess.dir_exists_absolute(_build_dir("b"))], ["tag-d", true, false, false],
		"a lower limit: and the next launch frees their space")

	# A kept pack that no longer matches is downloaded again, never used.
	_write_bytes(c["pack_path"], _zeros(int(c["size"])))
	_us.pending_artifact = {"sha256": c["sha256"], "size": c["size"]}
	check(not _us._matches_pending_checksum(c["pack_path"]), "a corrupted kept pack: its checksum does not match")
	_write_text(c["pack_path"], "cut short")
	check(not _us._matches_pending_checksum(c["pack_path"]), "a kept pack cut short: neither does its size")
	# So _settle_choice() downloads it, as it does any build not on the device: the same
	# download, into the same place (not run here, with no network).
	_us.pending_artifact = {}

	# The way back keeps what the game leaves, too.
	eq(_us.return_to_default(), _us.State.RESTART_REQUIRED, "return: the way back")
	eq(_kept_tags(), ["tag-d"], "return: keeps the build running now")
	launch.call()
	eq([_bi.selected_tag, FileAccess.file_exists(d["pack_path"])], ["", true], "return: which stays on the device")

	# A list from another app build, or one whose pack is gone, is tidied as it is read.
	_write_text(_bi.KEPT_BUILDS_PATH, JSON.stringify({"limit": 1, "builds": [
		_kept_entry(_build_dir("gone").get_file(), _bi.binary_version),
		{"dir": _build_dir("d").get_file(), "tag": "tag-d", "binary_version": _bi.binary_version + 1}]}))
	eq(_kept_tags(), [], "tidy: neither a pack that is gone nor one for another app build is kept")
	var tidied: Variant = JSON.parse_string(FileAccess.get_file_as_string(_bi.KEPT_BUILDS_PATH))
	eq([int(tidied["limit"]), tidied["builds"]], [1, []], "tidy: and the file says so, so the next launch frees the space")

	# A game's lower limit, from a content update: the list is cut down as the updater
	# starts, whether or not the dialog opens, so the next launch frees that space. A size
	# that is not a number counts as nothing.
	_wipe_chosen()
	config.kept_builds = 3
	var listed := []
	for label: String in ["x", "y", "z"]:
		var made := _make_chosen(label)
		listed.append({"dir": _build_dir(label).get_file(), "tag": "tag-" + label, "binary_version": _bi.binary_version,
			"size": null if label == "y" else made["size"]})
	_write_text(_bi.KEPT_BUILDS_PATH, JSON.stringify({"builds": listed}))
	_us._kept = null
	eq(_us.kept_builds_size(), int(listed[0]["size"]) + int(listed[2]["size"]), "a size that is not a number counts as nothing")
	config.kept_builds = 1
	_us._kept = null
	_us._ready()
	var started: Variant = JSON.parse_string(FileAccess.get_file_as_string(_bi.KEPT_BUILDS_PATH))
	eq((started["builds"] as Array).map(func(e: Dictionary) -> String: return str(e["tag"])), ["tag-x"],
		"a game's lower limit: the list is cut down as the updater starts")
	_bi._sweep_builds_dir()
	eq([DirAccess.dir_exists_absolute(_build_dir("x")), DirAccess.dir_exists_absolute(_build_dir("y"))], [true, false],
		"a game's lower limit: and the next launch frees the rest")

	# An updater from before launcher 2.17.0 knows no list (#136). Running from a build switched
	# to, it chooses a kept one again: only the choice is recorded, and the list still has it.
	_wipe_chosen()
	config.kept_builds = 1
	a = _make_chosen("a")
	_bi.write_selection(a)
	launch.call()
	b = _make_chosen("b")
	choose.call("b", 4, b)
	launch.call()
	_bi.write_selection(a)
	check(str(FileAccess.get_file_as_string(_bi.KEPT_BUILDS_PATH)).contains("tag-a"), "(setup) an older updater chose A, and left it listed")
	launch.call()
	eq([_bi.selected_tag, _us.kept_builds(), _us.kept_builds_size()], ["tag-a", [], 0], "an older updater's switch back: the running build is not its own spare")
	eq(JSON.parse_string(FileAccess.get_file_as_string(_bi.KEPT_BUILDS_PATH))["builds"], [], "an older updater's switch back: and the list says so")
	launch.call()
	eq([_bi.selected_tag, FileAccess.file_exists(a["pack_path"])], ["tag-a", true], "an older updater's switch back: its pack stays, as the running build's")
	# A real spare beside it still counts, and the limit is the spares'.
	_us.set_kept_builds_limit(2)
	c = _make_chosen("c")
	_write_text(_bi.KEPT_BUILDS_PATH, JSON.stringify({"limit": 2, "builds": [
		{"dir": _build_dir("a").get_file(), "tag": "tag-a", "binary_version": _bi.binary_version, "size": a["size"]},
		{"dir": _build_dir("c").get_file(), "tag": "tag-c", "binary_version": _bi.binary_version, "size": c["size"]}]}))
	launch.call()
	eq([tags_now.call(), _us.kept_builds_size()], [["tag-c"], int(c["size"])], "an older updater's switch back: a real spare counts, alone")
	_us.set_kept_builds_limit(1)
	launch.call()
	eq([tags_now.call(), FileAccess.file_exists(a["pack_path"]), FileAccess.file_exists(c["pack_path"])], [["tag-c"], true, true],
		"an older updater's switch back: a limit of one keeps the spare, not the running build in its place")
	b = _make_chosen("b")
	choose.call("b", 4, b)
	eq(_kept_tags(), ["tag-a"], "an older updater's switch back: left for another, the build is kept, and the limit holds")
	launch.call()
	eq([_bi.selected_tag, FileAccess.file_exists(a["pack_path"]), DirAccess.dir_exists_absolute(_build_dir("c"))], ["tag-b", true, false],
		"an older updater's switch back: and the one past the limit goes")

	# Limit 0: nothing is kept, as before #133.
	_wipe_chosen()
	_us.set_kept_builds_limit(0)
	a = _make_chosen("a")
	_bi.write_selection(a)
	launch.call()
	b = _make_chosen("b")
	choose.call("b", 4, b)
	eq(_kept_tags(), [], "limit 0: nothing is kept")
	launch.call()
	eq([_bi.selected_tag, DirAccess.dir_exists_absolute(_build_dir("a"))], ["tag-b", false], "limit 0: the next launch removes A")
	# Chosen, left and chosen again in one session still needs no download: nothing goes
	# before a launch.
	a = _make_chosen("a")
	choose.call("a", 3, a)
	var c2 := _make_chosen("c")
	choose.call("c", 5, c2)
	eq(_kept_tags(), [], "limit 0: two choices before a restart, and nothing is kept")
	eq(choose.call("a", 3, a), _us.State.RESTART_REQUIRED, "limit 0: chosen, left and chosen again in one session")

	config.update_repo = saved[0]
	config.build_catalog_url = saved[1]
	config.kept_builds = saved[2]
	_us._choice_awaits_restart = false
	_us._launch_record = {}
	_wipe_chosen()
	_mount_chosen_from_clean(5)
	_us._finish(_us.State.IDLE, "")


func _test_builds_view() -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.update_repo, config.build_catalog_url]
	config.update_repo = REPO
	config.build_catalog_url = "https://example.invalid/catalog.json"
	_wipe_chosen()
	check(not _mount_chosen_from_clean(5), "(setup) nothing chosen")
	_us._launch_record = {}
	_us._choice_awaits_restart = false
	eq(_us._take_catalog(_catalog({
		"feature/a": [_cat_build("tag-a2", 8), _cat_build("tag-a", 3)],
		"main": [_cat_build("v6", 6), _cat_build("v5", 5), _cat_build("v4", 4)],
	}), false), "", "(setup) catalog read")
	var main: Dictionary = _us.catalog_branches[0]
	var feature: Dictionary = _us.catalog_branches[1]
	var v6: Dictionary = main["builds"][0]
	var v5: Dictionary = main["builds"][1]
	var v4: Dictionary = main["builds"][2]
	var a2: Dictionary = feature["builds"][0]
	var a: Dictionary = feature["builds"][1]

	# Nothing chosen: the app's own stream runs, following it.
	eq([_us.can_return_to_default(), _us.pending_switch()], [false, ""], "builds view: nothing chosen, the default branch is followed already")
	eq([_us.is_running_branch(main), _us.is_running_branch(feature)], [true, false], "builds view: the own branch runs")
	eq(Array(_us.build_markers(main, v6, 0)), ["latest"], "builds view: the newest is marked latest")
	eq(Array(_us.build_markers(main, v5, 1)), ["running"], "builds view: the running content is marked")
	eq(Array(_us.build_markers(main, v4, 2)), [], "builds view: an older one is unmarked")
	eq([_us.follow_state(main), _us.follow_state(feature)], ["current", ""], "builds view: following the own branch is current")
	eq(_us.pinned_state(main, v5), "", "builds view: the running build of the own stream is not pinned")
	eq([_us.is_older_than_app(v4), _us.is_older_than_app(v5), _us.is_older_than_app(v6)], [true, false, false],
		"builds view: older is older than the content the app was installed with")
	eq(_us.running_build_label(), "v1.5 (build 5)", "builds view: the own stream's build named from the catalog")
	_bi.content_version = 7
	eq(_us.running_build_label(), "build 7", "builds view: or by number when it is not listed")
	_bi.content_version = 5
	var released: String = _us.release_time_text("2026-12-01T00:00:00Z")
	check(released != "2026-12-01", "(setup) released in local time: " + released)
	eq(_us.build_label(v6, main["builds"]), "v1.6 (build 6)  ·  " + released, "builds view: a build's label and when it was released")
	var twin: Dictionary = _us._catalog_build(_json(_cat_build("v6-again", 6)), DOWNLOADS)
	eq(_us.build_label(v6, [v6, twin]), "v1.6 (build 6) (v6)  ·  " + released, "builds view: labels that collide get their tags")
	config.builds_local_time = false
	eq(_us.build_label(v6, main["builds"]), "v1.6 (build 6)  ·  2026-12-01", "builds view: the UTC date, with local time off")
	config.builds_local_time = true
	var undated := v6.duplicate()
	undated["released_at"] = ""
	eq(_us.build_label(undated, [undated]), "v1.6 (build 6)", "builds view: no date, no separator")
	check(_us.running_branch_listed(), "builds view: the branch running is listed")

	# A chosen build running, pinned.
	var made := _make_chosen("a")
	_bi.write_selection(made)
	check(_mount_chosen_from_clean(5), "(setup) chosen build a mounted")
	_us._launch_record = _us._mounted_record()
	eq([_us.can_return_to_default(), _us.pending_switch()], [true, ""], "builds view: a running choice can be returned from")
	eq([_us.is_running_branch(main), _us.is_running_branch(feature)], [false, true], "builds view: its branch runs")
	eq(Array(_us.build_markers(feature, a, 1)), ["running", "pinned"], "builds view: the running pinned build")
	eq(Array(_us.build_markers(main, v5, 1)), [], "builds view: the own stream's build does not run now")
	eq([_us.pinned_state(feature, a), _us.follow_state(feature), _us.follow_state(main)], ["current", "", ""],
		"builds view: pinning it again would change nothing; following would")
	eq(_us.running_build_label(), "v1.3 (build 3)", "builds view: the chosen build named from the catalog")
	eq(_us._take_catalog(_catalog({"main": [_cat_build("v6", 6)]}), false), "", "(setup) its branch removed")
	check(not _us.running_branch_listed(), "builds view: a branch gone from the catalog is told")
	eq(_us.running_build_label(), "tag-a", "builds view: and the build is named by its tag")
	_us._take_catalog(_catalog({
		"feature/a": [_cat_build("tag-a2", 8), _cat_build("tag-a", 3)],
		"main": [_cat_build("v6", 6), _cat_build("v5", 5), _cat_build("v4", 4)],
	}), false)

	# A switch chosen, waiting for the restart.
	var next := made.duplicate()
	next["tag"] = "tag-a2"
	next["follow"] = "latest"
	next["content_version"] = 8
	next["version_name"] = "1.8"
	_bi.write_selection(next)
	_us._choice_awaits_restart = true
	eq([_us.pending_switch(), _us.next_launch_tag(), _us.next_launch_label()], ["switch", "tag-a2", "v1.8 (build 8) from feature/a"],
		"builds view: the restart due is a switch, to the build chosen")
	eq(Array(_us.build_markers(feature, a2, 0)), ["after restart", "latest"], "builds view: what runs after the restart")
	eq([_us.follow_state(feature), _us.pinned_state(feature, a2), _us.pinned_state(feature, a)], ["next", "", ""],
		"builds view: following it is what the restart does; pinning either is not")
	check(_us.can_return_to_default(), "builds view: a choice waiting for the restart can be returned from")
	# Taking it back to the running build, pinned: undone, with no restart.
	check(_us._keep_running_build("feature/a", false), "(setup) the running build chosen again")
	eq([_us.pending_switch(), _us.pinned_state(feature, a)], ["", "current"], "builds view: back as it was")

	# Returning to the default build, waiting for the restart.
	eq(_us.return_to_default(), _us.State.RESTART_REQUIRED, "(setup) return to default")
	eq([_us.pending_switch(), _us.can_return_to_default()], ["return", false], "builds view: a return due is not offered again")
	eq([_us.follow_state(main), _us.follow_state(feature), _us.pinned_state(feature, a)], ["next", "", ""],
		"builds view: the own stream is what the restart brings")
	eq(_us.next_launch_label(), "", "builds view: no chosen build next")

	# A branch build whose branch the catalog has dropped (#132): only the catalog's
	# branches, the game's default first, and the way back is to follow it.
	_us._choice_awaits_restart = false
	_wipe_chosen()
	check(not _mount_chosen_from_clean(5), "(setup) nothing chosen")
	_us._launch_record = {}
	var saved_branch: String = _bi.release_branch
	_bi.release_branch = "feature-old"
	var two := _catalog({"dev": [_cat_build("d2", 9), _cat_build("d1", 7)], "main": [_cat_build("v6", 6), _cat_build("v5", 5)]})
	eq(_us._take_catalog(two, false), "", "(setup) catalog of main and dev")
	eq(_names({"branches": _us.catalog_branches}), ["main", "dev"], "branch build: only the catalog's branches, the default first")
	var b_main: Dictionary = _us.catalog_branches[0]
	var b_dev: Dictionary = _us.catalog_branches[1]
	eq([b_main["default"], b_dev["default"]], [true, false], "branch build: the game's default branch is the default")
	eq([_us.running_branch(), _us.running_branch_listed()], ["feature-old", false],
		"branch build: its own branch runs, and is said to be gone from the catalog")
	eq([_us.is_running_branch(b_main), _us.is_running_branch(b_dev)], [false, false], "branch build: no listed branch runs")
	eq(Array(_us.build_markers(b_main, b_main["builds"][1], 1)), [], "branch build: nor does the default's build at its content")
	eq([_us.follow_state(b_main), _us.follow_state(b_dev)], ["", ""], "branch build: nor is either followed")
	eq(_us.running_build_label(), "build 5", "branch build: what runs is named by number")
	eq([_us.can_return_to_default(), _us.default_unavailable_reason(), _us.default_build()["tag"]], [true, "", "v6"],
		"branch build: the way back is the default branch's newest build")
	# Returning is a choice of that build, made as any is: here refused, as any is, where the
	# app cannot switch builds, and leaving the app's own stream as it was.
	config.build_catalog_url = ""
	eq(_us.return_to_default(), _us.State.UNAVAILABLE, "branch build: returning chooses the default's newest build")
	eq(_us.status_text(), "This app cannot switch builds.", "branch build: (which choose_build() refuses here)")
	check(not _us._choice_awaits_restart, "branch build: and no return to the app's own stream is made instead")
	config.build_catalog_url = "https://example.invalid/catalog.json"
	# Following the default's newest build: nothing to return to.
	var on_main := _make_chosen("m")
	on_main["branch"] = "main"
	on_main["tag"] = "v6"
	on_main["follow"] = "latest"
	_bi.write_selection(on_main)
	check(_mount_chosen_from_clean(5), "(setup) main's newest build mounted, following it")
	_us._launch_record = _us._mounted_record()
	eq([_us.running_branch(), _us.running_branch_listed(), _us.follow_state(b_main)], ["main", true, "current"],
		"branch build: following the default branch, which runs")
	check(not _us.can_return_to_default(), "branch build: then there is nothing to return to")
	check(_us._keep_running_build("main", false), "(setup) pinned instead")
	check(_us.can_return_to_default(), "branch build: pinned to it, the way back is following it")
	# A switch due that follows the default branch: nothing to return to either.
	var follows_main := on_main.duplicate()
	follows_main["tag"] = "v5"
	_bi.write_selection(follows_main)
	_us._choice_awaits_restart = true
	eq([_us.follow_state(b_main), _us.can_return_to_default()], ["next", false], "branch build: a switch due that follows it")
	_us._choice_awaits_restart = false
	_bi.write_selection(_us._launch_record)
	# The default branch not in the catalog: the way back cannot be taken, and says why.
	eq(_us._take_catalog(_catalog({"dev": [_cat_build("d2", 9)]}), false), "", "(setup) main dropped from the catalog")
	eq([_us.can_return_to_default(), _us.default_build()], [true, {}], "branch build: with no default branch listed")
	eq(_us.default_unavailable_reason(), "The build catalog has no build of main, the default branch, to return to.",
		"branch build: the way back is not there, and says why")
	eq(_us.return_to_default(), _us.State.FAILED, "branch build: returning then changes nothing")
	eq([_us.status_text(), _bi.read_selection().get("tag")], [_us.default_unavailable_reason(), "v6"],
		"branch build: says why, and keeps the build running")
	_us._take_catalog(_catalog({}), false)
	eq(_us.default_unavailable_reason(), "The build catalog has no build of main, the default branch, to return to.",
		"branch build: a catalog read that lists nothing has no build of it either")
	_us.catalog_branches = []
	_us._catalog_read = false
	eq(_us.default_unavailable_reason(), "Returning to main, the default branch, needs the list of builds.",
		"branch build: nor without the list at all")
	# Its own branch, listed: following it ends the choice, back to the app's own stream,
	# whose app builds update in the app, with no download.
	eq(_us._take_catalog(_catalog({"feature-old": [_cat_build("f2", 8)], "main": [_cat_build("v6", 6)]}), false), "",
		"(setup) its own branch listed")
	var b_own: Dictionary = _us.catalog_branches[1]
	eq([b_own["name"], _us.follow_state(b_own)], ["feature-old", ""], "branch build: its own branch, not followed while main's build runs")
	eq(_us.choose_build("feature-old", b_own["builds"][0], true), _us.State.RESTART_REQUIRED,
		"branch build: following its own branch is going back to its own stream")
	check(not FileAccess.file_exists(_bi.SELECTION_PATH), "branch build: the choice ends, so nothing is downloaded")
	eq([_us.pending_switch(), _us.follow_state(b_own)], ["return", "next"], "branch build: and its own branch is followed after the restart")
	_us._choice_awaits_restart = false
	_bi.write_selection(_us._launch_record)
	# Another default branch, named by the game.
	config.build_catalog_default_branch = "dev"
	_us._take_catalog(two, false)
	eq(_names({"branches": _us.catalog_branches}), ["dev", "main"], "branch build: the default is the game's to name")
	eq(_us.default_build()["tag"], "d2", "branch build: and returning follows it")
	config.build_catalog_default_branch = "main"
	_bi.release_branch = saved_branch
	_us._finish(_us.State.IDLE, "")

	# A pending offer names its branch, for the update prompt.
	_us._clear_pending()
	eq(_us.pending_branch(), "", "builds view: no offer, no branch")
	_us.pending_kind = "chosen"
	_us._pending_choice = {"branch": "feature/a", "build": a2, "follow": true, "offer": true}
	eq(_us.pending_branch(), "feature/a", "builds view: an offer's branch")
	_us._clear_pending()

	config.update_repo = saved[0]
	config.build_catalog_url = saved[1]
	_us._choice_awaits_restart = false
	_us._launch_record = {}
	_us.catalog_branches = []
	_wipe_chosen()
	_mount_chosen_from_clean(5)
	_us._finish(_us.State.IDLE, "")


## What the Builds dialog's rows say (#138): a branch's newest build, and when a build was
## released in the device's time, from a fixed clock and time zone.
func _test_builds_rows() -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.builds_show_newest, config.builds_local_time]
	var now := Time.get_unix_time_from_datetime_dict({"year": 2026, "month": 12, "day": 16, "hour": 12, "minute": 0, "second": 0})
	var cases := [
		["2026-12-15T15:35:00Z", 0, "15 Dec, 15:35", "UTC"],
		["2026-12-15T15:35:00Z", 120, "15 Dec, 17:35", "in a zone ahead of UTC"],
		["2026-12-15T15:35:00Z", -300, "15 Dec, 10:35", "in a zone behind UTC"],
		["2026-12-15T23:30:00Z", 60, "16 Dec, 00:30", "on the next day there"],
		["2026-12-15T17:35:00+02:00", 0, "15 Dec, 15:35", "from a time with its offset"],
		["2026-12-15T17:35+0200", 0, "15 Dec, 15:35", "from an offset without a colon, and no seconds"],
		["2026-12-15T10:05:00-05:30", 0, "15 Dec, 15:35", "from a negative offset with minutes"],
		["2026-12-15T15:35:00", 0, "15 Dec, 15:35", "a time without a zone is UTC"],
		["2026-12-15 15:35:07.123z", 0, "15 Dec, 15:35", "with a space, fractions of a second and a small z"],
		["2026-12-15", 600, "15 Dec", "a date alone is that day, in any zone"],
		["2026-12-15", -600, "15 Dec", "behind UTC too"],
		["2025-03-02T08:00:00Z", 0, "2 Mar 2025, 08:00", "with its year when more than half a year ago"],
		["2025-03-02", 0, "2 Mar 2025", "a date alone too"],
		["2026-06-15T08:00:00Z", 0, "15 Jun 2026, 08:00", "this year's too, past half a year"],
		["2026-06-20", 0, "20 Jun", "but not within it"],
		["2027-01-01T00:30:00Z", 0, "1 Jan, 00:30", "nor a time in the next year, a few days away"],
		["2027-07-01", 0, "1 Jul 2027", "but one half a year ahead"],
	]
	for case: Array in cases:
		eq(_us._local_release_time(case[0], case[1], now), case[2], "release time: %s" % case[3])
	# In January, last December's builds need no year.
	var january := now + 25 * 86400
	eq(_us._local_release_time("2026-12-15T15:35:00Z", 0, january), "15 Dec, 15:35",
		"release time: last month's build needs no year in a new one")
	var months := []
	for month in range(1, 13):
		var mid_month := Time.get_unix_time_from_datetime_dict({"year": 2026, "month": month, "day": 15, "hour": 0, "minute": 0, "second": 0})
		months.append(_us._local_release_time("2026-%02d-01" % month, 0, mid_month))
	eq(months, ["1 Jan", "1 Feb", "1 Mar", "1 Apr", "1 May", "1 Jun", "1 Jul", "1 Aug", "1 Sep", "1 Oct", "1 Nov", "1 Dec"],
		"release time: every month by its short name")
	for bad: String in ["", "yesterday", "2026-13-01", "2026-00-10", "2026-02-31", "2026-02-29", "2026-12-32",
			"2026-12-15T24:00:00Z", "2026-12-15T15:60Z", "2026-12-15T15:35:61Z", "2026-12-15T15:35+2",
			"2026-12-15T15:35:00Z trailing", "15/12/2026", "2026-12-15T", "2026-12-15T15:35+24:00", "2026-12-15T15:35-02:60"]:
		eq(_us._local_release_time(bad, 0, now), "", "release time: not one: %s" % JSON.stringify(bad))
	eq(_us._local_release_time("2028-02-29", 0, now), "29 Feb 2028", "release time: a leap day is one")

	config.builds_local_time = false
	eq([_us.release_time_text("2026-12-15T15:35:00Z"), _us.release_time_text("2026-12-15")], ["2026-12-15", "2026-12-15"],
		"release time: off, the catalog's date, as before")
	config.builds_local_time = true
	eq(_us.release_time_text("not a date at all"), "not a date", "release time: one it cannot read is shown as before")
	eq(_us.release_time_text(""), "", "release time: none, nothing")
	var dec_15 := Time.get_unix_time_from_datetime_dict({"year": 2026, "month": 12, "day": 15, "hour": 0, "minute": 0, "second": 0})
	var far: bool = absi(dec_15 - int(Time.get_unix_time_from_system())) > int(_us.RELEASE_YEAR_AFTER)
	eq(_us.release_time_text("2026-12-15"), "15 Dec 2026" if far else "15 Dec", "release time: on, a date in the device's time")
	check(not _us._config_on("no_such_field"), "release time: a field the app's config lacks is off")
	# The device's offset from UTC, read from its local time: get_time_zone_from_system()'s
	# bias is wrong in zones half an hour off the hour behind UTC (Newfoundland's, -03:30).
	var local_minus_utc := Time.get_unix_time_from_datetime_dict(Time.get_datetime_dict_from_system(false)) \
		- Time.get_unix_time_from_datetime_dict(Time.get_datetime_dict_from_system(true))
	eq(_us._device_utc_offset(), roundi(local_minus_utc / 60.0), "release time: in the device's own offset from UTC")

	# A branch's second line: its name under a title, then its newest build.
	var d: String = _us.release_time_text("2026-12-01T00:00:00Z")
	var dn := d.replace(" ", "\u00a0")
	var builds := [_cat_build("v6", 6), _cat_build("v5", 5)]
	var plain := {"name": "main", "default": true, "builds": builds}
	var titled := {"name": "76-some-feature", "title": "Some feature", "default": false, "builds": builds}
	eq([_us.branch_detail(plain), _us.branch_detail(titled)], ["v1.6\u00a0· " + dn, "76-some-feature\u00a0· v1.6\u00a0· " + dn],
		"branch row: the newest build and when, under a title its name first")
	var unnamed := _cat_build("u7", 7)
	unnamed.erase("version_name")
	unnamed.erase("released_at")
	eq(_us.branch_detail({"name": "dev", "builds": [unnamed]}), "build 7", "branch row: a build with no name or date, by its number")
	check(not _us.branch_detail(titled).contains(" ·"), "branch row: a wrapped line never starts with a dot")
	check(d.contains(" ") and _us.branch_detail(plain).ends_with("\u00a0· " + dn), "branch row: nor splits a time from its day")
	eq(_us.branch_detail({"name": "dev", "builds": []}), "", "branch row: no builds, nothing")
	config.builds_show_newest = false
	eq([_us.branch_detail(plain), _us.branch_detail(titled)], ["", "76-some-feature"],
		"branch row: off, nothing but a titled branch's name")
	config.builds_show_newest = saved[0]
	config.builds_local_time = saved[1]


## What Install latest shows beside each branch (#143): pressable, or why not.
func _test_install_latest_state() -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.update_repo, config.build_catalog_url]
	config.update_repo = REPO
	config.build_catalog_url = "https://example.invalid/catalog.json"
	_wipe_chosen()
	check(not _mount_chosen_from_clean(5), "(setup) nothing chosen")
	_us._launch_record = {}
	_us._choice_awaits_restart = false
	eq(_us._take_catalog(_catalog({
		"feature/a": [_cat_build("tag-a2", 8), _cat_build("tag-a", 3)],
		"main": [_cat_build("v6", 6), _cat_build("v5", 5)],
	}), false), "", "(setup) catalog read")
	var main: Dictionary = _us.catalog_branches[0]
	var feature: Dictionary = _us.catalog_branches[1]
	eq([_us.install_latest_state(main), _us.install_latest_state(feature)], ["", ""],
		"install latest: nothing chosen, the app's own stream behind its newest build, and another branch")
	_reset_build(6)
	eq(_us.install_latest_state(main), "running", "install latest: the own stream at its newest build runs it")
	_reset_build(7)
	eq(_us.install_latest_state(main), "running", "install latest: as when the catalog is behind the stream's releases")
	_reset_build(5)
	_write_text("user://ci_staged_update.pck", "staged")
	_bi.write_state({"content_version": 6, "branch": _us._release_branch(), "pack_path": "user://ci_staged_update.pck"})
	eq(_us.install_latest_state(main), "next", "install latest: an update of the own stream downloaded runs it after a restart")
	_bi.write_state({"content_version": 6, "branch": _us._release_branch(), "pack_path": "user://ci_no_such_update.pck"})
	eq(_us.install_latest_state(main), "", "install latest: not one whose pack is gone")
	_bi.clear_state()
	DirAccess.remove_absolute("user://ci_staged_update.pck")

	# A chosen build running.
	var a := _make_chosen("a")
	var a2 := _make_chosen("a2")
	a2["branch"] = "feature/a"
	a2["follow"] = "latest"
	_bi.write_selection(a)
	check(_mount_chosen_from_clean(5), "(setup) a's build mounted")
	_us._launch_record = _us._mounted_record()
	eq([_us.install_latest_state(main), _us.install_latest_state(feature)], ["", ""],
		"install latest: a chosen build that is not its branch's newest, and the own stream left for it")
	# Its newest chosen this session, for the next launch; and the choice ended instead.
	_bi.write_selection(a2)
	_us._choice_awaits_restart = true
	eq([_us.install_latest_state(main), _us.install_latest_state(feature)], ["", "next"],
		"install latest: a branch's newest chosen for the next launch runs after a restart")
	_bi.clear_selection()
	eq([_us.install_latest_state(main), _us.install_latest_state(feature)], ["restart", ""],
		"install latest: the own stream, once the choice ends, offers its newest only after the restart")
	_write_text("user://ci_staged_update.pck", "staged")
	_bi.write_state({"content_version": 6, "branch": _us._release_branch(), "pack_path": "user://ci_staged_update.pck"})
	eq(_us.install_latest_state(main), "next", "install latest: unless it has downloaded its newest for that restart")
	_bi.clear_state()
	DirAccess.remove_absolute("user://ci_staged_update.pck")
	_us._choice_awaits_restart = false
	# Its newest running, pinned or followed.
	_bi.write_selection(a2)
	check(_mount_chosen_from_clean(5), "(setup) a2's build mounted")
	_us._launch_record = _us._mounted_record()
	eq([_us.install_latest_state(main), _us.install_latest_state(feature)], ["", "running"],
		"install latest: a branch whose newest build runs has nothing to install")
	eq(_us.install_latest_state({"name": "empty", "builds": []}), "running", "install latest: nor one with no builds")

	# Downloading it now.
	_us._busy = true
	_us._switching = true
	_us.state = _us.State.DOWNLOADING
	_us._pending_choice = {"branch": "feature/a", "build": {"tag": "tag-a2"}}
	_wipe_chosen()
	_mount_chosen_from_clean(5)
	_us._launch_record = {}
	eq([_us.install_latest_state(main), _us.install_latest_state(feature)], ["", "busy"],
		"install latest: a branch whose newest is downloading says so")
	# The own stream's update downloading, a choice from an install handed to Android left over.
	_us._switching = false
	_us.pending_kind = "content"
	eq([_us.install_latest_state(main), _us.install_latest_state(feature)], ["busy", ""],
		"install latest: as does the own stream while its update downloads")
	# An update offered, for the own stream's Install latest to take: only its own.
	_us._busy = false
	_us.state = _us.State.CONTENT_READY
	_us.pending_artifact = {"url": DOWNLOADS + "x/content.pck", "sha256": "a".repeat(64), "size": 10}
	check(_us.stream_update_offered(), "install latest: the own stream's update offered is one to take, a stale choice or not")
	_us.pending_kind = "chosen"
	check(not _us.stream_update_offered(), "install latest: not a followed branch's build")
	_us.pending_kind = "content"
	_us._busy = true
	check(not _us.stream_update_offered(), "install latest: nor one downloading already")
	_us._busy = false
	_us._clear_pending()
	_us.state = _us.State.IDLE
	# An update downloaded and staged for the restart: never checked for again before it.
	var ahead := {"name": "main", "builds": [_cat_build("v7", 7)]}
	_write_text("user://ci_staged_update.pck", "staged")
	_bi.write_state({"content_version": 6, "branch": _us._release_branch(), "pack_path": "user://ci_staged_update.pck"})
	eq([_us.install_latest_state(main), _us.install_latest_state(ahead)], ["next", "restart"],
		"install latest: a staged update runs after the restart, and a newer one only after it")
	_bi.clear_state()
	DirAccess.remove_absolute("user://ci_staged_update.pck")
	_us.state = _us.State.RESTART_REQUIRED
	eq(_us.install_latest_state(ahead), "restart", "install latest: nor while a restart is due at all")
	_us.state = _us.State.IDLE
	# Ending a switch due, nothing chosen running, with the own stream's update staged:
	# the restart runs that update, and no check offers it again before it.
	_write_text("user://ci_staged_update.pck", "staged")
	_bi.write_state({"content_version": 6, "branch": _us._release_branch(), "pack_path": "user://ci_staged_update.pck"})
	_bi.write_selection(a2)
	_us._choice_awaits_restart = true
	var serial_before: int = _us._check_serial
	var returned: int = await _us.return_to_default()
	eq([returned, _us._check_serial == serial_before, _us.pending_switch(), _bi.read_selection().is_empty()],
		[_us.State.RESTART_REQUIRED, true, "", true],
		"install latest: ending a switch with an update staged asks to restart, checking nothing")
	_bi.clear_state()
	DirAccess.remove_absolute("user://ci_staged_update.pck")
	_us._finish(_us.State.IDLE, "")
	# The app build replaced under this process: nothing installs before the restart.
	_us._app_build_installed = true
	eq([_us.install_latest_state(main), _us.install_latest_state(feature)], ["restart", "restart"],
		"install latest: once the app build is replaced, nothing before the restart")
	_us._app_build_installed = false
	check(_us.shows_install_latest(), "install latest: on by default")
	config.builds_install_latest = false
	check(not _us.shows_install_latest(), "install latest: off in the config, off")
	config.builds_install_latest = true

	_us._finish(_us.State.IDLE, "")
	_us._launch_record = {}
	_us.catalog_branches = []
	_wipe_chosen()
	_mount_chosen_from_clean(5)
	config.update_repo = saved[0]
	config.build_catalog_url = saved[1]


func _test_catalog_answers() -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.update_repo, config.build_catalog_url]
	config.update_repo = REPO
	config.build_catalog_url = "https://example.invalid/catalog.json"
	_wipe_chosen()
	_mount_chosen_from_clean(5)
	var older := _catalog({"main": [_cat_build("v4", 4)], "feature/gone": [_cat_build("g1", 1)]})
	var newer := _catalog({"main": [_cat_build("v6", 6)], "feature/a": [_cat_build("a1", 7)]})

	# Only an answer to the latest request kept so far is kept: a slow one never undoes a newer list.
	_us._catalog_kept_serial = 0
	_us._read_catalog(newer, true, 2)
	eq(_names({"branches": _us.catalog_branches}), ["main", "feature/a"], "catalog answers: the answer to request 2 is kept")
	var late: Dictionary = _us._read_catalog(older, true, 1)
	eq(_names(late), ["main", "feature/gone"], "catalog answers: a late answer is still read")
	eq(_names({"branches": _us.catalog_branches}), ["main", "feature/a"], "catalog answers: but not kept over a later one")
	var cached: Variant = _us._read_cached_catalog()
	var cached_names: Array = (cached["branches"] as Dictionary).keys()
	cached_names.sort()
	eq(cached_names, ["feature/a", "main"], "catalog answers: nor cached")
	_us._read_catalog(older, false, 3)
	eq(_names({"branches": _us.catalog_branches}), ["main", "feature/gone"], "catalog answers: a later request's is kept")
	_us._read_catalog(newer, false, -1)
	eq(_names({"branches": _us.catalog_branches}), ["main", "feature/a"], "catalog answers: one read from no request always is")

	# A chosen build's check decides on its own answer, even one a later request's replaced.
	var made := _make_chosen("a")
	made["branch"] = "feature/a"
	_bi.write_selection(made)
	check(_mount_chosen_from_clean(5), "(setup) chosen build a mounted")
	_us._launch_record = _us._mounted_record()
	_us._catalog_kept_serial = 9
	var serial := _start_check()
	_us._settle_chosen_check(serial, _ok(older), 4)
	eq(_us.state, _us.State.UNAVAILABLE, "catalog answers: the check reads its own answer, without feature/a")
	eq(_names({"branches": _us.catalog_branches}), ["main", "feature/a"], "catalog answers: and keeps the later list")
	_us._catalog_kept_serial = 0

	# What the confirmation reads from a build's manifest, with nothing changed.
	var build: Dictionary = _us._catalog_build(_json(_cat_build("x1", 7)), DOWNLOADS)
	var manifest := _build_manifest(7, _bi.binary_version, "ab".repeat(32))
	eq(_us._inspected(build, _ok(manifest)), {"ok": true, "refused": false, "size": 10, "on_device": false,
		"app_build": _bi.binary_version, "app_switch": false, "error": ""}, "inspect: its pack's size, for this app build")
	var other := _build_manifest(7, _bi.binary_version + 1, "ab".repeat(32))
	_us.manual_download_needed = false
	_us._manual_download_url = ""
	eq(_us._inspected(build, _ok(other)), {"ok": true, "refused": false, "size": 0, "on_device": false,
		"app_build": _bi.binary_version + 1, "app_switch": false, "error": ""},
		"inspect: a build for another app build says which")
	eq([_us.manual_download_needed, _us._manual_download_url], [false, ""], "inspect: and changes nothing")
	eq(_us._inspected(build, _http_error(404)), {"ok": false, "refused": true, "size": 0, "on_device": false, "app_build": 0,
		"app_switch": false, "error": "v1.7 (build 7) has been removed from the releases."}, "inspect: a removed build is refused")
	eq(_us._inspected(build, _ok("{")), {"ok": false, "refused": true, "size": 0, "on_device": false, "app_build": 0,
		"app_switch": false, "error": "The update manifest is malformed."},
		"inspect: so is a manifest that cannot be read")
	var no_pack := _build_manifest(7, _bi.binary_version, "ab".repeat(32))
	(no_pack["artifacts"] as Dictionary)["content"] = {}
	eq([_us._inspected(build, _ok(no_pack))["refused"], _us._inspected(build, _ok(_build_manifest(7, _bi.binary_version, "")))["refused"]],
		[true, true], "inspect: and one with no pack for this platform, or no checksum")
	eq(_us._inspected(build, _http_error(503)), {"ok": false, "refused": false, "size": 0, "on_device": false, "app_build": 0,
		"app_switch": false, "error": "The server answered with HTTP 503."}, "inspect: a transfer that failed is not")
	# A release whose manifest is another build's than the catalog lists is refused (#150),
	# either way round; an older build whose manifest agrees is not.
	var ahead: Dictionary = _us._inspected(build, _ok(_build_manifest(8, _bi.binary_version, "ab".repeat(32))))
	eq([ahead["ok"], ahead["refused"], ahead["error"]], [false, true,
		"The build catalog lists x1 as build 7, but its release is build 8, so it is not installed. The catalog needs correcting."],
		"inspect: a manifest for a later build than the catalog lists is refused, and says why")
	var listed_later: Dictionary = _us._catalog_build(_json(_cat_build("x1", 8)), DOWNLOADS)
	eq(_us._inspected(listed_later, _ok(manifest))["refused"], true, "inspect: so is one for an earlier build")
	var rollback: Dictionary = _us._catalog_build(_json(_cat_build("x0", 3)), DOWNLOADS)
	eq(_us._inspected(rollback, _ok(_build_manifest(3, _bi.binary_version, "ab".repeat(32))))["ok"], true,
		"inspect: an older build whose release agrees is offered")
	var app_ahead: Dictionary = _us._inspected(build, _ok(_build_manifest(8, _bi.binary_version + 1, "ab".repeat(32))))
	eq([app_ahead["ok"], app_ahead["refused"]], [false, true], "inspect: as is a disagreeing build for another app build")
	# The release page is the release the manifest is in, whatever the entry's tag says.
	var odd: Dictionary = _us._catalog_build(_json({"tag": "..", "manifest_url": DOWNLOADS + "x1/manifest.json",
		"content_version": 7}), DOWNLOADS)
	eq(_us._build_release_page(odd), "https://github.com/owner/game/releases/tag/x1", "inspect: a release page from the manifest's release")
	var escaped: Dictionary = _us._catalog_build(_json(_cat_build("v1.0+5", 5)), DOWNLOADS)
	escaped["manifest_url"] = DOWNLOADS + "v1.0%2B5/manifest.json"
	eq(_us._build_release_page(escaped), "https://github.com/owner/game/releases/tag/v1.0%2B5", "inspect: (its tag decoded, then encoded once)")
	# The switch itself still sends the player to that build's release page.
	_us._settle_problem(_us._read_chosen_manifest(build, _ok(other)))
	eq([_us.manual_download_needed, _us._manual_download_url],
		[true, "https://github.com/owner/game/releases/tag/x1"], "inspect: (a switch's answer still leads to the release page)")
	_us.manual_download_needed = false
	_us._manual_download_url = ""

	# Older than what runs now, not only than what the app was installed with.
	_bi.content_version = 7
	eq([_us.is_older_than_running(_cat_build("v6", 6)), _us.is_older_than_app(_cat_build("v6", 6))], [true, false],
		"older: below the running content after an update")
	# On an app whose own stream is the default branch, a return goes back to the app's own
	# content, or to the update it installed: older than a chosen build running now, or not.
	var saved_tag: String = _bi.selected_tag
	var saved_state: Dictionary = _bi.read_state()
	_bi.selected_tag = "a1"
	_bi.clear_state()
	check(_us.is_default_older_than_running(), "older: the default build below the chosen one running")
	var installed_pack := "user://ci_installed_update.pck"
	FileAccess.open(installed_pack, FileAccess.WRITE).store_string("pack")
	_bi.write_state({"content_version": 8, "branch": _bi.release_branch, "pack_path": installed_pack})
	check(not _us.is_default_older_than_running(), "older: not once the app's own branch installed a newer update")
	_bi.write_state({"content_version": 8, "branch": _bi.release_branch, "pack_path": "user://ci_no_such_pack.pck"})
	check(_us.is_default_older_than_running(), "older: (an update whose pack is gone does not count)")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(installed_pack))
	_bi.write_state({"content_version": 8, "branch": "elsewhere"})
	check(_us.is_default_older_than_running(), "older: (an update for another branch does not count)")
	_bi.clear_state()
	_bi.selected_tag = ""
	check(not _us.is_default_older_than_running(), "older: with nothing chosen, there is nothing to return from")
	_bi.selected_tag = saved_tag
	if not saved_state.is_empty():
		_bi.write_state(saved_state)
	eq(_us.build_name(_cat_build("v6", 6), [_cat_build("v6", 6), _cat_build("v6b", 6, "1.6")]), "v1.6 (build 6) (v6)",
		"older: (a build's name tells twins apart by tag)")
	eq(_us.build_name(_cat_build("v6", 6)), "v1.6 (build 6)", "older: (and is plain otherwise)")

	config.update_repo = saved[0]
	config.build_catalog_url = saved[1]
	_us._launch_record = {}
	_us.catalog_branches = []
	_wipe_chosen()
	_mount_chosen_from_clean(5)
	_us._finish(_us.State.IDLE, "")


## The texts of the Builds dialog's list, and which can be pressed.
func _list_of(launcher: Node) -> Array:
	return launcher._overlay_list.get_children().map(func(b: Control) -> Array:
		var row: Control = b.get_child(0) if b.has_meta(&"overlay_pair") else b
		return [row.text, not row.disabled] if row is Button else ["---", false])


## The buttons beside the rows of [param launcher]'s list (#143), as [text, enabled].
func _asides_of(launcher: Node) -> Array:
	var asides := []
	for child: Node in launcher._overlay_list.get_children():
		if child.has_meta(&"overlay_pair"):
			var aside: Button = child.get_child(1)
			asides.append([aside.text, not aside.disabled])
	return asides


# ---------------------------------------------------------------------------
# The launcher's screen and the parts it drives
# ---------------------------------------------------------------------------

func _open_launcher() -> Node:
	var launcher: Node = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	root.add_child(launcher)
	return launcher


func _close_launcher(launcher: Node) -> void:
	root.remove_child(launcher)
	launcher.free()


func _test_screen() -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.check_on_launch, config.show_play, config.show_quit, config.extra_buttons, config.tagline,
		config.theme_override, _us.manifest]
	config.check_on_launch = false
	config.show_play = true
	config.show_quit = true
	config.extra_buttons = PackedStringArray(["Extra"])

	var launcher := _open_launcher()
	var screen: Node = launcher._screen
	eq(screen.scene_file_path, launcher.DEFAULT_SCREEN, "screen: the default one")
	eq(screen.get("_launcher"), launcher, "screen: told the launcher once its parts are connected")
	check(launcher._play_button != null and launcher._play_button.get("text") == config.play_text,
		"screen: Play is a part the default screen builds from the config")
	check(launcher._quit_button != null and launcher._quit_button.get("text") == config.quit_text, "screen: and Quit")
	check(launcher._overlay_title != null and launcher._overlay.is_ancestor_of(launcher._overlay_title),
		"screen: a part is found inside a scene the screen instances")
	check(screen.get_node_or_null("%DialogTitle") == null, "(premise) a % path alone does not reach it")
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._play_button, "screen: focus starts on the menu's first button")

	# The extra buttons are the screen's own, and say they were pressed through the launcher.
	var pressed := []
	launcher.custom_button_pressed.connect(func(label: String) -> void: pressed.append(label))
	for button: Button in screen.find_children("*", "Button", true, false):
		if button.text == "Extra":
			button.pressed.emit()
	eq(pressed, ["Extra"], "screen: an extra button emits custom_button_pressed with its label")

	# The tagline is refilled on a language change, by the screen.
	config.tagline = "changed {build}"
	screen.propagate_notification(NOTIFICATION_TRANSLATION_CHANGED)
	eq(screen.get("_tagline").text, "changed %d" % _bi.content_version, "screen: the tagline follows a language change")

	# Long text scrolls inside the dialog, which fits whatever the screen's height: the
	# frame around the text is measured, not added up from the default dialog's nodes.
	launcher._show_overlay("Long", "A line of text.\n".repeat(200), "OK", Callable(launcher, "_hide_overlay"), "Later", Callable())
	var caps := []
	for height: float in [720.0, 400.0, 1000.0]:
		launcher.size = Vector2(1280, height)
		var frame: Control = launcher._overlay_dialog
		check(frame.get_combined_minimum_size().y <= height - 2.0 * launcher.OVERLAY_MARGIN + 0.5,
			"screen: a long dialog fits a screen %d tall" % height)
		caps.append(launcher._overlay_scroll.custom_maximum_size.y)
	check(caps[1] < caps[0] and caps[2] > caps[0], "screen: its text gets less room on a shorter screen and more on a taller one")
	launcher._hide_overlay()
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._play_button, "screen: closing it gives focus back")
	_close_launcher(launcher)

	# What a game's hooks add to the launcher -- a panel of its own -- is above the
	# screen, where it can be seen and tapped, and styled by the launcher's theme.
	var theme := load("res://addons/launcher/theme/launcher_theme.tres") as Theme
	launcher = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	var panel := PanelContainer.new()
	var panel_button := Button.new()
	panel.add_child(panel_button)
	launcher.add_child(panel)
	root.add_child(launcher)
	check(launcher._screen.get_index() < panel.get_index(), "screen: under a panel the game's hooks added")
	eq(panel.get_theme_stylebox("panel"), theme.get_stylebox("panel", "PanelContainer"), "screen: that panel has the launcher's theme")
	eq(panel_button.get_theme_stylebox("normal"), theme.get_stylebox("normal", "Button"), "screen: and so do its buttons")
	_close_launcher(launcher)
	var override := Theme.new()
	var override_normal := StyleBoxFlat.new()
	override.set_stylebox("normal", "Button", override_normal)
	config.theme_override = override
	launcher = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	panel_button = Button.new()
	launcher.add_child(panel_button)
	root.add_child(launcher)
	eq(panel_button.get_theme_stylebox("normal"), override_normal, "screen: or the config's theme_override, when it has one")
	eq(launcher._update_button.get_theme_stylebox("normal"), override_normal, "screen: as the screen has")
	_close_launcher(launcher)
	config.theme_override = saved[5]

	# With no menu at all, focus starts on the first thing that takes it.
	config.show_play = false
	config.show_quit = false
	config.extra_buttons = PackedStringArray()
	launcher = _open_launcher()
	check(launcher._play_button == null and launcher._quit_button == null, "screen: no Play or Quit when the config hides them")
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._update_button, "screen: with no menu, focus starts on the update bar")
	_close_launcher(launcher)
	# A button of the game's own that its hooks gave focus to keeps it.
	launcher = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	var game_button := Button.new()
	game_button.ready.connect(game_button.grab_focus)
	launcher.add_child(game_button)
	root.add_child(launcher)
	eq(launcher.get_viewport().gui_get_focus_owner(), game_button, "screen: focus stays where the game's hooks put it")
	_close_launcher(launcher)
	# The bar's first button in the scene's order that is showing: What's new, once there are notes.
	_us.manifest = {"changelog": [_entry(3, ["real"])]}
	launcher = _open_launcher()
	check(launcher._notes_button.visible, "(premise) there are notes to show")
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._notes_button, "screen: with no menu, focus starts on the bar's first button")
	_close_launcher(launcher)
	_us.manifest = saved[6]

	config.check_on_launch = saved[0]
	config.show_play = saved[1]
	config.show_quit = saved[2]
	config.extra_buttons = saved[3]
	config.tagline = saved[4]


# ---------------------------------------------------------------------------
# A game's own screen
# ---------------------------------------------------------------------------

const SCREEN_SCRIPT := """extends Control
var calls: Array = []
var stall := false
var closed_frame := -1
func _launcher_ready(_launcher: Node) -> void:
	calls.append("ready")
func _launcher_refreshed() -> void:
	calls.append("refreshed")
	%StatusLabel.text += " (screen)"
func _launcher_dialog_opening(_dialog: Control) -> void:
	calls.append("opening")
func _launcher_dialog_closing(_dialog: Control) -> void:
	calls.append("closing")
	await get_tree().create_timer(100.0 if stall else 0.2, true, false, true).timeout
	calls.append("closed")
	closed_frame = Engine.get_process_frames()
func _launcher_leaving() -> void:
	calls.append("leaving")
	await get_tree().create_timer(0.1, true, false, true).timeout
	calls.append("left")
func _on_row_pressed() -> void:
	calls.append("row pressed")
"""

# Hooks that cannot take what the launcher passes them -- one too few arguments, one
# too many, one of a class the dialog is not -- beside one typed as it may be, and a
# screen that frees two
# of its parts as it starts: one itself, one with what holds it.
const ODD_SCREEN_SCRIPT := """extends Control
func _ready() -> void:
	%StatusLabel.queue_free()
	%QuitButton.get_parent().queue_free()
func _launcher_ready(_launcher: Control) -> void:
	pass
func _launcher_dialog_opening() -> void:
	pass
func _launcher_dialog_closing(_dialog: PanelContainer) -> void:
	pass
func _launcher_leaving(_why: String) -> void:
	pass
"""

# Hooks that take more than the launcher passes, as default or variadic arguments,
# which it can call all the same.
const SPARE_ARGS_SCREEN_SCRIPT := """extends Control
var calls := []
func _launcher_ready(...args: Array) -> void:
	calls.append("ready with %d" % args.size())
func _launcher_refreshed(_extra := 0) -> void:
	calls.append("refreshed")
func _launcher_dialog_opening(_dialog: Control, _extra := 1) -> void:
	calls.append("opening")
func _launcher_dialog_closing(_dialog: Control, ..._rest: Array) -> void:
	calls.append("closing")
"""

const ROW_SCRIPT := """extends Button
func made_from_template() -> bool:
	return true
"""

# A menu of the game's own, instanced by its screen: Play is a part inside it.
const MENU_SCENE := """[gd_scene format=3]
[node name="Menu" type="PanelContainer"]
[node name="PlayButton" type="TextureButton" parent="."]
unique_name_in_owner = true
"""

const OTHER_MENU_SCENE := """[gd_scene format=3]
[node name="Menu" type="PanelContainer"]
[node name="UpdateButton" type="Button" parent="."]
unique_name_in_owner = true
"""

# A panel of the game's own with a %Dialog in it, beside the screen's.
const PANEL_SCENE := """[gd_scene format=3]
[node name="Panel" type="Control"]
[node name="Dialog" type="Control" parent="."]
unique_name_in_owner = true
"""

# Everything a screen can have, except What's new, the progress bar and the update
# bar, which it leaves out; Builds and Update are TextureButtons, with no text to set.
# Quit comes before the menu that holds Play.
const FULL_SCREEN := """[gd_scene load_steps=4 format=3]
[ext_resource type="Script" path="user://ci_screen.gd" id="1"]
[ext_resource type="PackedScene" path="user://ci_menu.tscn" id="2"]
[ext_resource type="Script" path="user://ci_row.gd" id="3"]
[node name="Screen" type="Control"]
script = ExtResource("1")
metadata/launcher_screen_version = VERSION
[node name="QuitButton" type="Button" parent="."]
unique_name_in_owner = true
text = "Leave"
[node name="Menu" parent="." instance=ExtResource("2")]
[node name="StatusLabel" type="Label" parent="."]
unique_name_in_owner = true
[node name="UpdateButton" type="TextureButton" parent="."]
unique_name_in_owner = true
[node name="BuildsButton" type="TextureButton" parent="."]
unique_name_in_owner = true
[node name="VersionLabel" type="Label" parent="."]
unique_name_in_owner = true
[node name="Dialog" type="Control" parent="."]
unique_name_in_owner = true
anchors_preset = 15
anchor_right = 1.0
anchor_bottom = 1.0
[node name="DialogFrame" type="PanelContainer" parent="Dialog"]
unique_name_in_owner = true
custom_minimum_size = Vector2(300, 0)
[node name="Box" type="VBoxContainer" parent="Dialog/DialogFrame"]
[node name="DialogTitle" type="Label" parent="Dialog/DialogFrame/Box"]
unique_name_in_owner = true
[node name="DialogScroll" type="ScrollContainer" parent="Dialog/DialogFrame/Box"]
unique_name_in_owner = true
[node name="Content" type="VBoxContainer" parent="Dialog/DialogFrame/Box/DialogScroll"]
[node name="DialogBody" type="Label" parent="Dialog/DialogFrame/Box/DialogScroll/Content"]
unique_name_in_owner = true
[node name="DialogList" type="VBoxContainer" parent="Dialog/DialogFrame/Box/DialogScroll/Content"]
unique_name_in_owner = true
[node name="DialogRow" type="Button" parent="Dialog/DialogFrame/Box/DialogScroll/Content/DialogList"]
unique_name_in_owner = true
script = ExtResource("3")
text = "row"
[node name="DialogDivider" type="ColorRect" parent="Dialog/DialogFrame/Box/DialogScroll/Content/DialogList"]
unique_name_in_owner = true
custom_minimum_size = Vector2(0, 2)
[node name="DialogRowAction" type="Button" parent="Dialog/DialogFrame/Box/DialogScroll/Content/DialogList"]
unique_name_in_owner = true
script = ExtResource("3")
text = "action"
[node name="DialogSecondary" type="Button" parent="Dialog/DialogFrame/Box"]
unique_name_in_owner = true
[node name="DialogPrimary" type="Button" parent="Dialog/DialogFrame/Box"]
unique_name_in_owner = true
[connection signal="pressed" from="Dialog/DialogFrame/Box/DialogScroll/Content/DialogList/DialogRow" to="." method="_on_row_pressed"]
"""

# What can go wrong: no version, a part of the wrong class, a part named twice, and a
# dialog without its secondary button. Its root is a container, which would lay out
# whatever were added to it, and has a theme of its own, which sets one size for
# every button's text.
const BAD_SCREEN := """[gd_scene load_steps=3 format=3]
[ext_resource type="PackedScene" path="user://ci_other_menu.tscn" id="1"]
[sub_resource type="Theme" id="2"]
Button/font_sizes/font_size = 30
[node name="Screen" type="VBoxContainer"]
theme = SubResource("2")
[node name="Menu" parent="." instance=ExtResource("1")]
[node name="StatusLabel" type="Button" parent="."]
unique_name_in_owner = true
[node name="UpdateButton" type="Button" parent="."]
unique_name_in_owner = true
[node name="Dialog" type="Control" parent="."]
unique_name_in_owner = true
[node name="DialogTitle" type="Label" parent="Dialog"]
unique_name_in_owner = true
[node name="DialogBody" type="Label" parent="Dialog"]
unique_name_in_owner = true
[node name="DialogList" type="VBoxContainer" parent="Dialog"]
unique_name_in_owner = true
[node name="DialogPrimary" type="Button" parent="Dialog"]
unique_name_in_owner = true
"""

# A script that cannot be loaded, as one that fails to parse cannot: Godot loads the
# scene without it. Missing rather than broken, which would log a SCRIPT ERROR.
const SCRIPTLESS_SCREEN := """[gd_scene load_steps=2 format=3]
[ext_resource type="Script" path="user://ci_no_such_screen.gd" id="1"]
[node name="Screen" type="Control"]
script = ExtResource("1")
metadata/launcher_screen_version = 1
"""

# Two %Dialogs, its own and one in a panel; a version that is not an int.
const TWO_DIALOGS_SCREEN := """[gd_scene load_steps=2 format=3]
[ext_resource type="PackedScene" path="user://ci_panel.tscn" id="1"]
[node name="Screen" type="Control"]
metadata/launcher_screen_version = "1"
[node name="Dialog" type="Control" parent="."]
unique_name_in_owner = true
[node name="Panel" parent="." instance=ExtResource("1")]
"""

const ODD_SCREEN := """[gd_scene load_steps=2 format=3]
[ext_resource type="Script" path="user://ci_odd_screen.gd" id="1"]
[node name="Screen" type="Control"]
script = ExtResource("1")
metadata/launcher_screen_version = VERSION
[node name="StatusLabel" type="Label" parent="."]
unique_name_in_owner = true
[node name="Box" type="VBoxContainer" parent="."]
[node name="QuitButton" type="Button" parent="Box"]
unique_name_in_owner = true
[node name="PlayButton" type="Button" parent="."]
unique_name_in_owner = true
"""

const SPARE_ARGS_SCREEN := """[gd_scene load_steps=2 format=3]
[ext_resource type="Script" path="user://ci_spare_args_screen.gd" id="1"]
[node name="Screen" type="Control"]
script = ExtResource("1")
metadata/launcher_screen_version = VERSION
"""

const NODE2D_SCREEN := """[gd_scene format=3]
[node name="Screen" type="Node2D"]
metadata/launcher_screen_version = 1
"""


func _write(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()


func _open_screen(path: String) -> Node:
	var launcher: Node = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	launcher._screen_path = path
	root.add_child(launcher)
	return launcher


func _wait_msec(msec: int) -> void:
	await create_timer(msec / 1000.0, true, false, true).timeout


## Waits until [param condition] holds, a frame at a time, for [param msec] at the
## most, in real time. Whether it held.
func _wait_until(condition: Callable, msec: int) -> bool:
	var deadline := Time.get_ticks_msec() + msec
	while not condition.call():
		if Time.get_ticks_msec() > deadline:
			return false
		await process_frame
	return true


func _has_problem(launcher: Node, fragment: String) -> bool:
	for problem: String in launcher._screen_problems:
		if problem.contains(fragment):
			return true
	return false


func _test_game_screen() -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.check_on_launch, config.play_scene, config.get("play_fade_seconds"), quit_on_go_back]
	config.check_on_launch = false
	# A Back sent to the launcher below must not end the run.
	quit_on_go_back = false
	var version: int = load("res://addons/launcher/launcher.gd").SCREEN_VERSION
	_write("user://ci_screen.gd", SCREEN_SCRIPT)
	_write("user://ci_odd_screen.gd", ODD_SCREEN_SCRIPT)
	_write("user://ci_spare_args_screen.gd", SPARE_ARGS_SCREEN_SCRIPT)
	_write("user://ci_row.gd", ROW_SCRIPT)
	_write("user://ci_menu.tscn", MENU_SCENE)
	_write("user://ci_other_menu.tscn", OTHER_MENU_SCENE)
	_write("user://ci_panel.tscn", PANEL_SCENE)
	_write("user://ci_screen_full.tscn", FULL_SCREEN.replace("VERSION", str(version)))
	_write("user://ci_screen_old.tscn", FULL_SCREEN.replace("VERSION", str(version + 1)))
	# The same, with no %DialogDivider, and with one that is a Button connected to the screen.
	_write("user://ci_screen_no_divider.tscn", FULL_SCREEN.replace("VERSION", str(version))
		.replace('[node name="DialogDivider"', '[node name="NotADivider"'))
	_write("user://ci_screen_button_divider.tscn", FULL_SCREEN.replace("VERSION", str(version))
		.replace('[node name="DialogDivider" type="ColorRect"', '[node name="DialogDivider" type="Button"')
		+ '[connection signal="pressed" from="Dialog/DialogFrame/Box/DialogScroll/Content/DialogList/DialogDivider" to="." method="_on_row_pressed"]\n')
	_write("user://ci_screen_bad.tscn", BAD_SCREEN)
	_write("user://ci_screen_two_dialogs.tscn", TWO_DIALOGS_SCREEN)
	_write("user://ci_screen_odd.tscn", ODD_SCREEN.replace("VERSION", str(version)))
	_write("user://ci_screen_scriptless.tscn", SCRIPTLESS_SCREEN)
	_write("user://ci_screen_node2d.tscn", NODE2D_SCREEN)
	_write("user://ci_screen_spare_args.tscn", SPARE_ARGS_SCREEN.replace("VERSION", str(version)))

	# No file: the default screen.
	var launcher := _open_screen("user://ci_no_such_screen.tscn")
	eq(launcher._screen.scene_file_path, launcher.DEFAULT_SCREEN, "game screen: none, so the default")
	eq(launcher._screen_problems, PackedStringArray(), "game screen: and nothing to report")
	# A window narrower than the dialog, as a game's own window settings can make it.
	var wide: float = launcher._overlay_width
	launcher.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)
	launcher.size = Vector2(360, 640)
	launcher._show_overlay("Title", "Body", "OK", Callable(launcher, "_hide_overlay"), "Later", Callable())
	await process_frame
	var frame: Rect2 = launcher._overlay_dialog.get_global_rect()
	check(launcher.get_global_rect().grow(0.5 - launcher.OVERLAY_MARGIN).encloses(frame),
		"dialog: no wider than a narrow window, less its margins (%s in %s)" % [frame, launcher.get_global_rect()])
	# The widest buttons it has, the Builds dialog's, with more text than fits.
	var lines := "\n".join(range(60).map(func(i: int) -> String: return "Line %d" % i))
	launcher._show_overlay("Builds", lines, "Close", Callable(launcher, "_hide_overlay"), "Return to default build", Callable())
	await process_frame
	await process_frame
	var parts := [launcher._overlay_dialog.get_global_rect(), launcher._overlay_primary.get_global_rect(),
		launcher._overlay_secondary.get_global_rect()]
	check(parts.all(func(part: Rect2) -> bool: return launcher.get_global_rect().grow(0.5).encloses(part)),
		"dialog: and its buttons stay in it, too wide to sit side by side there (%s)" % [parts])
	launcher.size = Vector2(1280, 720)
	await process_frame
	eq(launcher._overlay_dialog.size.x, wide, "dialog: and as wide as it was made once the window has the room")
	# As a screen's opening animation may set it: the title wrapping anew must not undo it.
	launcher._overlay_dialog.custom_minimum_size.x = 300.0
	await process_frame
	await process_frame
	eq(launcher._overlay_dialog.custom_minimum_size.x, 300.0, "dialog: a width the screen gives it stays until the window or the page changes")
	launcher._hide_overlay()
	_close_launcher(launcher)

	launcher = _open_screen("user://ci_screen_full.tscn")
	var screen: Node = launcher._screen
	eq(screen.scene_file_path, "user://ci_screen_full.tscn", "game screen: shown when the game has one")
	eq(launcher._screen_problems, PackedStringArray(), "game screen: one that fits reports nothing")
	eq(screen.size, launcher.size, "game screen: its root fills the launcher")
	check(launcher._play_button is TextureButton and screen.get_node("Menu").is_ancestor_of(launcher._play_button),
		"game screen: a part inside a scene of the game's own, of any button class")
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._play_button, "game screen: focus starts on Play, though Quit comes first")
	check(not launcher._notes_button.is_inside_tree() and not launcher._progress.is_inside_tree() and not launcher._update_bar.is_inside_tree(),
		"game screen: a part left out is a stand-in no one sees")
	eq(screen.calls.slice(0, 2), ["ready", "refreshed"], "game screen: told it is ready, then that its parts are filled")
	check(launcher._status_label.text.ends_with(" (screen)"), "game screen: and has the last word on them")
	var refreshed: int = screen.calls.count("refreshed")
	launcher._refresh_update_ui()
	eq(screen.calls.count("refreshed"), refreshed + 1, "game screen: told again after every refresh")
	launcher._on_progress_changed(10, 100)
	eq(screen.calls.count("refreshed"), refreshed + 2, "game screen: and after every download step")
	check(not launcher._builds_button.visible, "game screen: a TextureButton part is shown and hidden like any other")
	check(launcher._update_button is TextureButton and launcher._update_button.is_inside_tree(), "game screen: the update button can be one too")
	eq(launcher._overlay, screen.get_node("%Dialog"), "game screen: its own dialog, when it has all it needs")
	eq(launcher._quit_button.get_theme_stylebox("normal"),
		(load("res://addons/launcher/theme/launcher_theme.tres") as Theme).get_stylebox("normal", "Button"),
		"game screen: one that sets no theme has the launcher's")
	eq(launcher._overlay_scroll.vertical_scroll_mode, ScrollContainer.SCROLL_MODE_MAXIMIZE_FIRST,
		"game screen: its dialog's text grows up to the cap the launcher sets, whatever mode it was left in")

	# The rows of a list are made from %DialogRow, which is taken out of the list.
	check(launcher._row_template != null and not launcher._row_template.is_inside_tree(), "game screen: the row template is taken out of the tree")
	launcher._fill_overlay_list([{"id": "a", "text": "A"}, {"id": "b", "text": "B", "disabled": true}])
	var rows: Array = launcher._overlay_list.get_children()
	eq(rows.map(func(row: Button) -> String: return row.text), ["A", "B"], "game screen: one row per item, and no template among them")
	check(rows.all(func(row: Button) -> bool: return row.has_method("made_from_template") and row.visible), "game screen: each a copy of the template, script and all")
	check(rows[1].disabled and rows[0].mouse_filter == Control.MOUSE_FILTER_PASS, "game screen: filled in as any row is")
	check(rows.all(func(row: Button) -> bool: return row.is_connected("pressed", Callable(screen, "_on_row_pressed"))),
		"game screen: each connected as the template was in the editor, to the screen outside it")
	# A line between rows is a copy of %DialogDivider (#138), any Control, taken out too.
	check(launcher._divider_template is ColorRect and not launcher._divider_template.is_inside_tree(),
		"game screen: the divider template is taken out of the tree")
	launcher._fill_overlay_list([{"id": "a", "text": "A"}, {"divider": true}, {"id": "b", "text": "B"}])
	var listed: Array = launcher._overlay_list.get_children()
	eq(listed.map(func(node: Node) -> String: return node.get_class()), ["Button", "ColorRect", "Button"],
		"game screen: a copy of the divider where the list has one")
	var line: Control = listed[1]
	eq([line.visible, line.focus_mode, line.mouse_filter], [true, Control.FOCUS_NONE, Control.MOUSE_FILTER_PASS],
		"game screen: shown, never focused, and a swipe on it scrolls the list")
	var list_rows: Array = launcher._list_rows()
	eq(list_rows, [listed[0], listed[2]], "game screen: and not one of the rows")
	# A button beside a row is a copy of %DialogRowAction (#143), taken out as the row is.
	check(launcher._action_template != null and not launcher._action_template.is_inside_tree(),
		"game screen: the button beside a row is taken out of the tree too")
	launcher._fill_overlay_list([{"id": "a", "text": "A", "aside": {"id": "a+", "text": "Do"}}])
	var beside: Button = launcher._overlay_list.get_child(0).get_child(1)
	check(beside.has_method("made_from_template") and beside.visible and beside.text == "Do"
		and str(beside.get_meta(&"overlay_item")) == "a+", "game screen: a copy of it, script and all, filled in as a row is")
	launcher._fill_overlay_list([])

	# A dialog opens with the screen's animation, and stays on screen, closed, while
	# its closing one plays.
	launcher._show_overlay("Title", "Body", "OK", Callable(launcher, "_hide_overlay"), "", Callable())
	check(screen.calls.has("opening") and launcher._overlay_open and launcher._overlay.visible, "game screen: told when a dialog opens")
	# Its own %Dialog holds the keyboard's focus too (#124): nothing outside it can take it.
	var next_focus: Control = launcher._overlay_primary.find_next_valid_focus()
	check(launcher._quit_button.get_focus_mode_with_override() == Control.FOCUS_NONE
		and (next_focus == null or launcher._overlay.is_ancestor_of(next_focus)),
		"game screen: an open dialog of its own holds the focus")
	launcher._show_overlay("Again", "Body", "OK", Callable(launcher, "_hide_overlay"), "", Callable())
	eq(screen.calls.count("opening"), 1, "game screen: and not when an open one says something else")
	var played := [0]
	var count_play := func() -> void: played[0] += 1
	launcher.play_requested.connect(count_play)
	launcher._play_button.pressed.emit()
	eq(played[0], 0, "game screen: a part pressed while a dialog is open does nothing")
	var builds_serial: int = launcher._builds_serial
	var update_state: int = _us.state
	# Update would ask to restart.
	_us.state = _us.State.RESTART_REQUIRED
	for part: BaseButton in [launcher._notes_button, launcher._builds_button, launcher._update_button]:
		part.pressed.emit()
	_us.state = update_state
	check(launcher._overlay_title.text == "Again" and launcher._builds_serial == builds_serial,
		"game screen: nor Notes, Builds or Update, which would each open a dialog over it")
	launcher._hide_overlay()
	check(screen.calls.has("closing") and not launcher._overlay_open and launcher._overlay.visible,
		"game screen: a closing dialog stays up while its animation plays")
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._play_button, "game screen: focus goes back at once")
	launcher._play_button.pressed.emit()
	eq(played[0], 1, "game screen: and the screen answers again")
	launcher.play_requested.disconnect(count_play)
	var cancel := InputEventAction.new()
	cancel.action = &"ui_cancel"
	cancel.pressed = true
	launcher._unhandled_input(cancel)
	check(not launcher.get_viewport().is_input_handled(), "game screen: a closing dialog does not take ui_cancel")
	var backs := [0]
	var count_back := func() -> void: backs[0] += 1
	launcher.back_requested.connect(count_back)
	launcher.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(backs[0] == 1 and launcher._overlay.visible, "game screen: nor Back, which goes to the game, leaving the animation to play")
	launcher.back_requested.disconnect(count_back)
	launcher._on_overlay_primary()
	launcher._on_overlay_secondary()
	eq(screen.calls.count("closing"), 1, "game screen: a closing dialog's buttons do nothing")
	var hidden_on := [-1]
	var note_hidden := func() -> void:
		if not launcher._overlay.visible:
			hidden_on[0] = Engine.get_process_frames()
	launcher._overlay.visibility_changed.connect(note_hidden)
	check(await _wait_until(func() -> bool: return not launcher._overlay.visible, 2000) and screen.calls.has("closed"),
		"game screen: hidden once the animation has played")
	eq(hidden_on[0], screen.closed_frame, "game screen: in the frame it ends, not the one after")
	launcher._overlay.visibility_changed.disconnect(note_hidden)

	# OK closes the dialog once: with its animation, and focus back where it was.
	launcher._quit_button.grab_focus()
	launcher._show_overlay("Title", "Body", "OK", Callable(launcher, "_hide_overlay"), "", Callable())
	launcher._overlay_primary.pressed.emit()
	check(not launcher._overlay_open and launcher._overlay.visible, "game screen: OK closes a dialog with its animation too")
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._quit_button, "game screen: and focus goes back to what had it")
	await _wait_until(func() -> bool: return not launcher._overlay.visible, 2000)

	# Opened again while closing, it stays open.
	launcher._show_overlay("One", "Body", "OK", Callable(launcher, "_hide_overlay"), "", Callable())
	launcher._hide_overlay()
	launcher._show_overlay("Two", "Body", "OK", Callable(launcher, "_hide_overlay"), "", Callable())
	await _wait_msec(400)
	check(launcher._overlay_open and launcher._overlay.visible, "game screen: a dialog opened again during its closing animation stays open")
	launcher._hide_overlay()

	# An animation that never ends does not keep the dialog up.
	await _wait_until(func() -> bool: return not launcher._overlay.visible, 2000)
	screen.stall = true
	launcher._show_overlay("Stuck", "Body", "OK", Callable(launcher, "_hide_overlay"), "", Callable())
	launcher._hide_overlay()
	await _wait_msec(launcher.DIALOG_CLOSING_WAIT_MSEC + 300)
	check(not launcher._overlay.visible, "game screen: a closing animation is waited for a second at the most")
	screen.stall = false

	# Play waits for the screen's way out before it fades, and nothing on the screen
	# answers meanwhile.
	config.play_scene = "res://ci_no_such_play_scene.tscn"
	config.set("play_fade_seconds", 0.0)
	launcher._on_play_pressed()
	var veil: Control = launcher.get_viewport().gui_get_focus_owner()
	check(veil != null and veil.get_script() == launcher.LauncherVeil and veil.get_parent() is CanvasLayer and veil.mouse_filter == Control.MOUSE_FILTER_STOP
		and veil.color.a == 0.0, "game screen: while it leaves, a clear veil takes the mouse and the keyboard")
	launcher._notes_button.pressed.emit()
	check(not launcher._overlay_open, "game screen: and a part pressed meanwhile, as by its shortcut, does nothing")
	launcher._prompt_restart()
	check(not launcher._overlay_open and launcher.get_viewport().gui_get_focus_owner() == veil,
		"game screen: nor does a dialog open, as a download finishing would, to take the focus from the veil")
	check(await _wait_until(func() -> bool: return not launcher._leaving, 3000), "(premise) the scene change failed, leaving the launcher usable")
	var leaving: int = screen.calls.find("leaving")
	check(leaving >= 0 and screen.calls.find("left") > leaving, "game screen: Play waits for _launcher_leaving()")
	check(not is_instance_valid(veil) and launcher.get_viewport().gui_get_focus_owner() == launcher._play_button,
		"game screen: and once the game could not be loaded, the veil is gone and focus is back")
	var detached: Array = launcher._detached.map(func(node: Node) -> int: return node.get_instance_id())
	_close_launcher(launcher)
	check(not detached.is_empty() and detached.all(func(id: int) -> bool: return not is_instance_id_valid(id)),
		"game screen: the stand-ins and row template are freed with the launcher")

	# Made for another version: reported, and shown all the same.
	launcher = _open_screen("user://ci_screen_old.tscn")
	eq(launcher._screen.scene_file_path, "user://ci_screen_old.tscn", "game screen: made for another version, still shown")
	check(_has_problem(launcher, "made for version %d" % (version + 1)), "game screen: and reported")
	_close_launcher(launcher)

	# A screen with no %DialogDivider has no line: the launcher adds none of its own.
	launcher = _open_screen("user://ci_screen_no_divider.tscn")
	check(launcher._overlay == launcher._screen.get_node("%Dialog") and launcher._divider_template == null,
		"game screen: its own dialog, with no divider")
	launcher._fill_overlay_list([{"id": "a", "text": "A"}, {"divider": true}, {"id": "b", "text": "B"}])
	eq(launcher._overlay_list.get_children().map(func(node: Node) -> String: return node.text), ["A", "B"],
		"game screen: so its list has none")
	launcher._fill_overlay_list([])
	_close_launcher(launcher)

	# A divider that is a Button is still not a row, and keeps what it is connected to.
	launcher = _open_screen("user://ci_screen_button_divider.tscn")
	screen = launcher._screen
	launcher._fill_overlay_list([{"id": "a", "text": "A"}, {"divider": true}, {"id": "b", "text": "B"}])
	listed = launcher._overlay_list.get_children()
	list_rows = launcher._list_rows()
	eq([listed.size(), list_rows, launcher._list_row("b")], [3, [listed[0], listed[2]], listed[2]],
		"game screen: a Button divider is not one of the rows, and a row is found past it")
	check(listed[1].is_connected("pressed", Callable(screen, "_on_row_pressed")) and launcher._divider_template.get_signal_connection_list("pressed").is_empty(),
		"game screen: its copies are connected as it was in the editor, the template no longer")
	launcher._fill_overlay_list([])
	_close_launcher(launcher)

	launcher = _open_screen("user://ci_screen_bad.tscn")
	screen = launcher._screen
	eq(screen.scene_file_path, "user://ci_screen_bad.tscn", "game screen: one with problems is still shown")
	check(_has_problem(launcher, "does not say which version"), "game screen: one that does not say its version is reported")
	check(_has_problem(launcher, "%StatusLabel is a Button, and must be a Label"), "game screen: a part of the wrong class is reported")
	check(not launcher._status_label.is_inside_tree(), "game screen: and not driven")
	check(_has_problem(launcher, "2 nodes are called %UpdateButton"), "game screen: a part named twice is reported")
	check(not launcher._update_button.is_inside_tree(), "game screen: and neither is driven")
	check(_has_problem(launcher, "%Dialog has no %DialogSecondary"), "game screen: a dialog missing a part is reported")
	var layer: Node = launcher._overlay.get_parent().get_parent()
	check(launcher._overlay.scene_file_path == launcher.DEFAULT_DIALOG and layer is CanvasLayer
		and layer.get_parent() == launcher and layer.layer == launcher.DIALOG_LAYER,
		"game screen: and the launcher's own dialog shown on a layer above the screen instead")
	check(not screen.get_node("Dialog").visible, "game screen: its own, left over, is hidden")
	launcher._show_overlay("Title", "Body", "OK", Callable(launcher, "_hide_overlay"), "Later", Callable())
	await process_frame
	check(launcher._overlay.is_visible_in_tree() and launcher._overlay_secondary.visible, "game screen: which works")
	check(launcher._divider_template is HSeparator
		and launcher._divider_template.theme_type_variation == &"OverlayDivider",
		"game screen: with the launcher's own divider, as the launcher's own dialog has it")
	eq(launcher._overlay.get_global_rect(), launcher.get_viewport().get_visible_rect(),
		"game screen: covering the window, though the screen's root is a container")
	eq(launcher._overlay_primary.get_theme_stylebox("normal"),
		(load("res://addons/launcher/theme/launcher_theme.tres") as Theme).get_stylebox("normal", "Button"),
		"game screen: in the launcher's theme")
	launcher._fill_overlay_list([{"id": "a", "text": "A"}])
	eq([launcher._overlay_primary.get_theme_font_size("font_size"),
		launcher._overlay_list.get_child(0).get_theme_font_size("font_size")], [30, 30],
		"game screen: under the screen's own, asked first, as it would be inside the screen")
	launcher.hide()
	check(not launcher._overlay.is_visible_in_tree(), "game screen: and hidden with the launcher")
	launcher.show()
	launcher._hide_overlay()
	_close_launcher(launcher)

	# A launcher kept hidden from the start, beside the game.
	var hidden_parent := Control.new()
	hidden_parent.hide()
	root.add_child(hidden_parent)
	launcher = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	launcher._screen_path = "user://ci_screen_bad.tscn"
	hidden_parent.add_child(launcher)
	launcher._show_overlay("Title", "Body", "OK", Callable(launcher, "_hide_overlay"), "", Callable())
	check(not launcher._overlay.is_visible_in_tree(), "game screen: the launcher's own dialog is hidden with a launcher that starts hidden")
	hidden_parent.show()
	check(launcher._overlay.is_visible_in_tree(), "game screen: and shown with it")
	launcher._hide_overlay()
	hidden_parent.free()

	launcher = _open_screen("user://ci_screen_two_dialogs.tscn")
	screen = launcher._screen
	check(_has_problem(launcher, "2 nodes are called %Dialog"), "game screen: two dialogs are reported")
	check(not screen.get_node("Dialog").visible and not screen.get_node("Panel/Dialog").visible, "game screen: and both hidden")
	check(_has_problem(launcher, "launcher_screen_version that is a String, and must be an int"), "game screen: a version that is not an int is reported")
	_close_launcher(launcher)

	launcher = _open_screen("user://ci_screen_odd.tscn")
	screen = launcher._screen
	await process_frame
	check(not launcher._status_label.is_inside_tree() and launcher._quit_button == null,
		"game screen: parts it frees as it starts are left alone")
	launcher._refresh_update_ui()
	check(_has_problem(launcher, "_launcher_dialog_opening() on the screen does not take what the launcher passes it")
		and _has_problem(launcher, "_launcher_leaving() on the screen"), "game screen: methods it cannot call are reported")
	check(_has_problem(launcher, "_launcher_dialog_closing() on the screen"), "game screen: one typed as a class the dialog is not, too")
	check(launcher._screen_has("_launcher_ready") and not _has_problem(launcher, "_launcher_ready()"),
		"game screen: one typed as a class the launcher is, called")
	launcher._show_overlay("Title", "Body", "OK", Callable(launcher, "_hide_overlay"), "", Callable())
	launcher._hide_overlay()
	check(not launcher._screen_has("_launcher_dialog_opening") and not launcher._screen_has("_launcher_leaving")
		and not launcher._screen_has("_launcher_dialog_closing"), "game screen: and not called, which would only log an error")
	_close_launcher(launcher)

	launcher = _open_screen("user://ci_screen_spare_args.tscn")
	screen = launcher._screen
	launcher._show_overlay("Title", "Body", "OK", Callable(launcher, "_hide_overlay"), "", Callable())
	launcher._hide_overlay()
	check(not _has_problem(launcher, "on the screen does not take"), "game screen: hooks with default or variadic arguments are not reported")
	eq(screen.calls.filter(func(entry: String) -> bool: return entry != "refreshed"), ["ready with 1", "opening", "closing"],
		"game screen: and are called, with what the launcher passes")
	check(screen.calls.has("refreshed"), "game screen: each of them")
	_close_launcher(launcher)

	for path: String in ["user://ci_screen_scriptless.tscn", "user://ci_screen_node2d.tscn"]:
		launcher = _open_screen(path)
		eq(launcher._screen.scene_file_path, launcher.DEFAULT_SCREEN, "game screen: %s cannot be used, so the default" % path.get_file())
		check(not launcher._screen_problems.is_empty() and launcher._screen_problems[0].begins_with(path),
			"game screen: and why is reported")
		_close_launcher(launcher)

	# A build chosen in the launcher that does not ship the file does not get the app's.
	_bi._shipped_files = {"addons/launcher/launcher.tscn": true}
	launcher = _open_screen("user://ci_screen_full.tscn")
	eq(launcher._screen.scene_file_path, launcher.DEFAULT_SCREEN, "game screen: not the app's, under a chosen build without one")
	_close_launcher(launcher)
	_bi._shipped_files = {}

	config.check_on_launch = saved[0]
	config.play_scene = saved[1]
	config.set("play_fade_seconds", saved[2])
	quit_on_go_back = saved[3]
	for file in ["ci_screen.gd", "ci_odd_screen.gd", "ci_row.gd", "ci_menu.tscn", "ci_other_menu.tscn", "ci_panel.tscn",
			"ci_screen_full.tscn", "ci_screen_old.tscn", "ci_screen_no_divider.tscn", "ci_screen_button_divider.tscn", "ci_screen_bad.tscn", "ci_screen_two_dialogs.tscn",
			"ci_screen_odd.tscn", "ci_screen_scriptless.tscn", "ci_screen_node2d.tscn",
			"ci_spare_args_screen.gd", "ci_screen_spare_args.tscn"]:
		DirAccess.remove_absolute("user://" + file)


## Install latest beside each branch of the Builds dialog (#143): its newest build in one
## press and a confirmation, and what keeps it from being pressed.
func _test_install_latest() -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.update_repo, config.build_catalog_url, config.check_on_launch, config.show_update_bar]
	config.update_repo = REPO
	config.build_catalog_url = "https://example.invalid/catalog.json"
	config.check_on_launch = false
	config.show_update_bar = true
	_wipe_chosen()
	var a := _make_chosen("a")
	var a2 := _make_chosen("a2")
	a2["branch"] = "feature/a"
	_bi.write_selection(a)
	check(_mount_chosen_from_clean(5), "(setup) chosen build a mounted")
	_us._launch_record = _us._mounted_record()
	_us._choice_awaits_restart = false
	_us._take_catalog(_catalog({
		"feature/a": [_cat_build("tag-a2", 8), _cat_build("tag-a", 3)],
		"main": [_cat_build("v6", 6), _cat_build("v5", 5)],
	}), false)
	var launcher: Node = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	root.add_child(launcher)
	launcher._confirm_delay_msec = 0
	var inspection := {"result": {"ok": true, "size": 2048, "app_build": _bi.binary_version, "error": ""}}
	launcher._inspector = func(_build: Dictionary) -> Dictionary: return inspection["result"]
	launcher._builds_fetch = {"ok": true, "cached": false, "error": ""}
	launcher._go_builds({"page": "branches"})
	var d: String = _us.release_time_text("2026-12-01T00:00:00Z")
	var dn := d.replace(" ", "\u00a0")
	eq(_list_of(launcher), [["main  —  default\nv1.6\u00a0· " + dn, true], ["feature/a  —  running\nv1.8\u00a0· " + dn, true],
		["---", false], ["Kept on this device  —  up to 1 build", true]], "install latest: the rows say what they said")
	eq(_asides_of(launcher), [["Install latest", true], ["Install latest", true]],
		"install latest: beside each branch, and not beside the setting")
	var pair: Control = launcher._overlay_list.get_child(0)
	var row: Button = pair.get_child(0)
	var main_install: Button = pair.get_child(1)
	var feature_install: Button = launcher._overlay_list.get_child(1).get_child(1)
	check(pair is HBoxContainer and row.size_flags_horizontal == Control.SIZE_EXPAND_FILL,
		"install latest: beside its row, which takes the width the button leaves")
	eq([main_install.theme_type_variation, main_install.mouse_filter], [&"OverlayRowAction", Control.MOUSE_FILTER_PASS],
		"install latest: styled by the theme, and a swipe on it scrolls the list")
	check(main_install.custom_minimum_size.x > 0.0 and main_install.custom_minimum_size.x == feature_install.custom_minimum_size.x,
		"install latest: each as wide as the widest, so the rows line up")
	eq(launcher._list_rows().map(func(b: Button) -> String: return str(b.get_meta(&"overlay_item"))),
		["main", "@install:main", "feature/a", "@install:feature/a", "@kept"], "install latest: each after its row, in focus order")
	eq(launcher.get_viewport().gui_get_focus_owner(), row, "install latest: focus still starts on the first branch")
	# Beside rows of two lines its label wraps, which takes no more height and leaves the row the width.
	var one_line := Button.new()
	one_line.theme_type_variation = &"OverlayRowAction"
	one_line.text = main_install.text
	launcher._overlay_list.add_child(one_line)
	var one_line_width := one_line.get_combined_minimum_size().x
	one_line.free()
	check(main_install.autowrap_mode != TextServer.AUTOWRAP_OFF and main_install.custom_minimum_size.x < one_line_width,
		"install latest: beside rows of two lines its label wraps, narrower than on one (%s < %s)" % [main_install.custom_minimum_size.x, one_line_width])
	# A label of three words still takes no more than two lines.
	main_install.text = "Neueste Version installieren"
	feature_install.text = "Installieren"
	launcher._lay_out_list_buttons()
	await process_frame
	await process_frame
	check(main_install.size.y <= row.get_combined_minimum_size().y + 0.5,
		"install latest: a label of three words wraps onto two lines at most (%s <= %s)" % [main_install.size.y, row.get_combined_minimum_size().y])
	launcher._go_builds({"page": "branches"})
	pair = launcher._overlay_list.get_child(0)
	row = pair.get_child(0)
	main_install = pair.get_child(1)
	feature_install = launcher._overlay_list.get_child(1).get_child(1)
	# Left from a row, and right from its button, lead nowhere: past them is the screen behind.
	eq([row.focus_neighbor_left, main_install.focus_neighbor_right, row.focus_neighbor_right, main_install.focus_neighbor_left],
		[^".", ^".", ^"", ^""], "install latest: left and right stay in the dialog, and move between row and button")
	var kept_row: Button = launcher._list_rows().back()
	eq([kept_row.focus_neighbor_left, kept_row.focus_neighbor_right], [^".", ^"."], "install latest: as from a row alone")
	# A focused row far down the list is scrolled to, not the list back to its top.
	var many := {}
	for i in 14:
		many["feature/b%d" % i] = [_cat_build("tag-b%d" % i, 20 + i)]
	many["main"] = [_cat_build("v6", 6)]
	_us._take_catalog(_catalog(many), false)
	launcher.size = Vector2(1280, 720)
	launcher._go_builds({"page": "branches"})
	await process_frame
	await process_frame
	var far_row: Button = launcher._overlay_list.get_child(12).get_child(0)
	far_row.grab_focus()
	await process_frame
	await process_frame
	check(launcher._overlay_scroll.scroll_vertical > 0, "install latest: a row far down, focused, is scrolled to")
	_us._take_catalog(_catalog({
		"feature/a": [_cat_build("tag-a2", 8), _cat_build("tag-a", 3)],
		"main": [_cat_build("v6", 6), _cat_build("v5", 5)],
	}), false)
	launcher._go_builds({"page": "branches"})
	main_install = launcher._overlay_list.get_child(0).get_child(1)
	feature_install = launcher._overlay_list.get_child(1).get_child(1)

	# Pressed: the confirmation following the branch has, for its newest build.
	feature_install.pressed.emit()
	eq([launcher._overlay_title.text, launcher._overlay_primary.text, launcher._overlay_secondary.text],
		["Install the latest on feature/a?", "Install", "Back"], "install latest: asks first, without opening the branch")
	check(launcher._overlay_body.text.begins_with(
		"The game runs v1.8 (build 8), the latest build on feature/a, and each update check offers the newest one there."),
		"install latest: following the branch, not pinning its build: " + launcher._overlay_body.text)
	check(launcher._overlay_body.text.contains("Its content, 2.0 KB, is downloaded and checked"),
		"install latest: read from the build's manifest, as any switch is")
	launcher._overlay_back.call()
	feature_install = launcher._overlay_list.get_child(1).get_child(1)
	eq([launcher._overlay_title.text, launcher.get_viewport().gui_get_focus_owner()], ["Builds", feature_install],
		"install latest: Back goes back to its button")
	# Said again in another language, focus on it stays there.
	launcher._resaying = true
	launcher._overlay_resay.call()
	launcher._resaying = false
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._overlay_list.get_child(1).get_child(1),
		"install latest: a language change keeps focus on it")
	feature_install = launcher._overlay_list.get_child(1).get_child(1)
	feature_install.pressed.emit()
	launcher._on_overlay_primary()
	var switching := [_us._switching, str((_us._pending_choice.get("build", {}) as Dictionary).get("tag", "")),
		bool(_us._pending_choice.get("follow", false))]
	if _us.is_busy():
		_us.cancel()
	eq(switching, [true, "tag-a2", true], "install latest: switches to the newest build, following its branch")

	# On the app's own stream with a choice running: going back to it, as Return to default build does.
	launcher._go_builds({"page": "branches"})
	(launcher._overlay_list.get_child(0).get_child(1) as Button).pressed.emit()
	eq([launcher._overlay_title.text, launcher._overlay_primary.text], ["Return to the default build?", "Return"],
		"install latest: on the own stream with a choice running, the choice ends")
	eq(launcher._overlay_action.get_method(), &"_do_return", "install latest: and restarts, the update coming after")
	launcher._overlay_back.call()
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._overlay_list.get_child(0).get_child(1),
		"install latest: and Back goes back to that button")

	# The branch's newest build running, or running after the restart due: said, not offered.
	_bi.write_selection(a2)
	_us._choice_awaits_restart = true
	launcher._go_builds({"page": "branches"})
	eq(_asides_of(launcher), [["Install latest", true], ["After restart", false]],
		"install latest: the newest build chosen for the next launch")
	_us._choice_awaits_restart = false
	check(_mount_chosen_from_clean(5), "(setup) a2's build mounted")
	_us._launch_record = _us._mounted_record()
	launcher._go_builds({"page": "branches"})
	eq(_asides_of(launcher), [["Install latest", true], ["Latest running", false]], "install latest: the newest build running")

	# Nothing chosen: the own stream's usual update, which the page checks for before it
	# offers anything, and then says as the update prompt would.
	_wipe_chosen()
	_mount_chosen_from_clean(5)
	_us._launch_record = {}
	launcher._go_builds({"page": "branches"})
	eq(_asides_of(launcher), [["Install latest", true], ["Install latest", true]], "(setup) nothing chosen")
	var found := {"state": _us.State.CONTENT_READY, "binary": _bi.binary_version}
	var checks := [0]
	launcher._stream_checker = func() -> int:
		checks[0] += 1
		_us.manifest = {"version_name": "1.6", "content_version": 6, "binary_version": found["binary"]}
		_us.pending_kind = "binary" if found["state"] == _us.State.BINARY_READY else "content"
		_us.pending_artifact = {"url": DOWNLOADS + "v6/content.pck", "sha256": "a".repeat(64), "size": 4096}
		_us.pending_version = 6
		if found["state"] == _us.State.UP_TO_DATE:
			_us._clear_pending()
		_us._finish(found["state"], "")
		return _us.state
	(launcher._overlay_list.get_child(0).get_child(1) as Button).pressed.emit()
	eq([checks[0], launcher._overlay_title.text, launcher._overlay_primary.text], [1, "Install the latest on main?", "Install"],
		"install latest: the own stream checks for its update first")
	check(launcher._overlay_body.text.begins_with("The update check offers v1.6.\n\nIts content, 4.0 KB, is downloaded and checked, then the game restarts to run it."),
		"install latest: and says what it found: " + launcher._overlay_body.text)
	launcher._on_overlay_primary()
	var downloading := [_us._busy, _us.state, _us.pending_kind]
	if _us.is_busy():
		_us.cancel()
	eq(downloading, [true, _us.State.DOWNLOADING, "content"], "install latest: Install downloads what it said")
	# An offer the bar has already is the one offered, with no other check.
	launcher._go_builds({"page": "branches"})
	(launcher._overlay_list.get_child(0).get_child(1) as Button).pressed.emit()
	eq([checks[0], launcher._overlay_primary.text], [1, "Install"], "install latest: an update offered already needs no other check")
	_us._clear_pending()
	_us._finish(_us.State.IDLE, "")
	# An app build: said as such, size and all.
	found["state"] = _us.State.BINARY_READY
	found["binary"] = _bi.binary_version + 1
	launcher._go_builds({"page": "branches"})
	(launcher._overlay_list.get_child(0).get_child(1) as Button).pressed.emit()
	check(launcher._overlay_body.text.contains(("It needs app build %d, and this is app build %d. The app, 4.0 KB, is downloaded and checked")
		% [_bi.binary_version + 1, _bi.binary_version]), "install latest: an app build is said as one: " + launcher._overlay_body.text)
	# An offer changed under the page is not taken: only what the page said.
	_us.pending_version = 7
	launcher._on_overlay_primary()
	check(not _us.is_busy(), "install latest: an offer other than the one the page said is not downloaded")
	_us._clear_pending()
	_us._finish(_us.State.IDLE, "")
	# Nothing newer: said, with what the list has that the stream does not offer yet.
	found["state"] = _us.State.UP_TO_DATE
	launcher._go_builds({"page": "branches"})
	(launcher._overlay_list.get_child(0).get_child(1) as Button).pressed.emit()
	eq([launcher._overlay_title.text, launcher._overlay_primary.text, launcher._overlay_secondary.visible],
		["Nothing to install", "Back", false], "install latest: a check that offers nothing offers nothing, with one Back")
	check(launcher._overlay_body.text.contains("v1.6 (build 6), the latest build on main in the list, is not offered to this app as an update yet."),
		"install latest: and says the list is ahead: " + launcher._overlay_body.text)
	launcher._on_overlay_primary()
	eq([launcher._overlay_title.text, launcher.get_viewport().gui_get_focus_owner()],
		["Builds", launcher._overlay_list.get_child(0).get_child(1)], "install latest: its Back goes back to the button")
	_us._finish(_us.State.IDLE, "")
	# A check that fails says so, once, and can be tried again.
	found["state"] = _us.State.FAILED
	launcher._stream_checker = func() -> int:
		checks[0] += 1
		_us._clear_pending()
		return _us._fail("Could not connect to the update server.")
	launcher._go_builds({"page": "branches"})
	(launcher._overlay_list.get_child(0).get_child(1) as Button).pressed.emit()
	eq([launcher._overlay_title.text, launcher._overlay_body.text, launcher._overlay_primary.text],
		["Update check failed", "Could not connect to the update server.", "Try again"], "install latest: a failed check says so")
	var tried: int = checks[0]
	launcher._on_overlay_primary()
	eq([checks[0], launcher._overlay_title.text], [tried + 1, "Update check failed"], "install latest: and Try again checks again")
	_us._finish(_us.State.IDLE, "")
	# A check under way already is waited for, not run again; and when its answer turns the
	# page into another, that waits its moment, focus off the button it replaced.
	launcher._stream_checker = func() -> int:
		checks[0] += 1
		return _us.state
	_us._check_serial += 1
	_us._busy = true
	_us._set_state(_us.State.CHECKING)
	launcher._confirm_delay_msec = 500
	launcher._go_builds({"page": "branches"})
	(launcher._overlay_list.get_child(0).get_child(1) as Button).pressed.emit()
	var before: int = checks[0]
	eq([launcher._overlay_body.text, launcher._overlay_primary.disabled], ["Checking for updates…", true],
		"install latest: a check under way is waited for")
	launcher._builds_view["armed"] = true
	launcher._resay_builds(launcher._builds_view)
	launcher._overlay_primary.grab_focus()
	_us.manual_download_needed = true
	_us._finish(_us.State.UNAVAILABLE, "This release needs a new app build.")
	eq([checks[0], launcher._overlay_title.text, launcher._overlay_primary.text], [before, "Another app build needed", "Open release page"],
		"install latest: its answer, a release page to open, is said without another check")
	eq([launcher._overlay_primary.disabled, launcher.get_viewport().gui_get_focus_owner()], [true, launcher._overlay_secondary],
		"install latest: whose button waits, focus on Back")
	launcher._confirm_delay_msec = 0
	_us.manual_download_needed = false
	_us._finish(_us.State.IDLE, "")
	# A download under way is not stopped to check before the player says so.
	_us._busy = true
	_us._switching = true
	_us._pending_choice = {"branch": "feature/a", "build": {"tag": "tag-a2"}}
	_us._set_state(_us.State.DOWNLOADING)
	launcher._go_builds({"page": "branches"})
	eq(_asides_of(launcher), [["Install latest", true], ["Downloading…", false]], "install latest: (a switch to feature/a downloading)")
	var downloading_aside: Button = launcher._overlay_list.get_child(1).get_child(1)
	var probe := Button.new()
	probe.theme_type_variation = &"OverlayRowAction"
	probe.text = "Downloading…"
	launcher._overlay_list.add_child(probe)
	var downloading_width := probe.get_combined_minimum_size().x
	probe.free()
	check(downloading_aside.custom_minimum_size.x >= downloading_width,
		"install latest: a label of one word is as wide as the word (%s >= %s)" % [downloading_aside.custom_minimum_size.x, downloading_width])
	(launcher._overlay_list.get_child(0).get_child(1) as Button).pressed.emit()
	eq([launcher._overlay_title.text, launcher._overlay_primary.text, _us.is_busy()],
		["Install the latest on main?", "Check for updates", true], "install latest: the page asks before stopping it")
	_us._busy = false
	_us._switching = false
	_us._clear_pending()
	_us._finish(_us.State.IDLE, "")
	# A return that ends a switch due: the update its check finds is then offered on the page.
	launcher._hide_overlay()
	var offer := func() -> void:
		_us.manifest = {"version_name": "1.6", "content_version": 6, "binary_version": _bi.binary_version}
		_us.pending_kind = "content"
		_us.pending_artifact = {"url": DOWNLOADS + "v6/content.pck", "sha256": "a".repeat(64), "size": 4096}
		_us.pending_version = 6
		_us._finish(_us.State.CONTENT_READY, "")
	before = checks[0]
	await launcher._do_return_then_install(offer, "main")
	eq([launcher._overlay_title.text, launcher._overlay_primary.text, checks[0]], ["Install the latest on main?", "Install", before],
		"install latest: after ending the switch, the update found is offered on its page")
	launcher._hide_overlay()
	_us._clear_pending()
	_us._finish(_us.State.IDLE, "")
	# A switch chosen for the next launch, with nothing running chosen: it is dropped first,
	# then the stream's update offered as above.
	_bi.write_selection(a2)
	_us._choice_awaits_restart = true
	launcher._go_builds({"page": "branches"})
	(launcher._overlay_list.get_child(0).get_child(1) as Button).pressed.emit()
	eq([launcher._overlay_title.text, launcher._overlay_action.get_method()], ["Return to the default build?", &"_do_return_then_install"],
		"install latest: with a switch due and nothing chosen running, it drops the switch, then offers the update")
	_bi.clear_selection()
	_us._choice_awaits_restart = false
	launcher._stream_checker = _us.check_for_updates
	_reset_build(6)
	launcher._go_builds({"page": "branches"})
	eq(_asides_of(launcher)[0], ["Latest running", false], "install latest: nothing to update when the stream runs its newest")
	_reset_build(5)

	# Turned off: rows alone, as before.
	config.builds_install_latest = false
	launcher._go_builds({"page": "branches"})
	check(_asides_of(launcher).is_empty() and launcher._overlay_list.get_child(0) is Button,
		"install latest: off in the config, no button")
	config.builds_install_latest = true
	launcher._hide_overlay()

	root.remove_child(launcher)
	launcher.free()
	config.update_repo = saved[0]
	config.build_catalog_url = saved[1]
	config.check_on_launch = saved[2]
	config.show_update_bar = saved[3]
	_us._choice_awaits_restart = false
	_us._launch_record = {}
	_us.catalog_branches = []
	_wipe_chosen()
	_mount_chosen_from_clean(5)
	_us._finish(_us.State.IDLE, "")


## A press of the update button acts as the button read when it went down (#144): a check
## that ends during the click must not turn a press of Cancel or Check into a download.
func _test_update_button_press() -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.update_repo, config.check_on_launch, config.show_update_bar]
	config.update_repo = REPO
	config.check_on_launch = false
	config.show_update_bar = true
	_wipe_chosen()
	_mount_chosen_from_clean(5)
	_us._launch_record = {}
	_us._choice_awaits_restart = false
	_us._finish(_us.State.IDLE, "")
	var launcher: Node = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	root.add_child(launcher)
	var button: BaseButton = launcher._update_button
	# A check that offers a content update with no notes, which Download starts at once.
	var offer := func() -> void:
		_us.manifest = {"schema": 1, "version_name": "1.6", "content_version": 6, "binary_version": _bi.binary_version,
			"changelog": []}
		_us.pending_kind = "content"
		_us.pending_artifact = {"url": DOWNLOADS + "v6/content.pck", "sha256": "a".repeat(64), "size": 4096}
		_us.pending_version = 6
		_us._finish(_us.State.CONTENT_READY, "")

	# Cancel pressed while the check runs; the check offers an update before the release.
	_start_check()
	button.button_down.emit()
	offer.call()
	button.pressed.emit()
	button.button_up.emit()
	var after_cancel := [_us.is_busy(), _us.state]
	if _us.is_busy():
		_us.cancel()
	eq(after_cancel, [false, _us.State.CONTENT_READY], "update button: a press of Cancel the check ends under starts no download")
	# Check for updates pressed; the startup check starts and ends with an offer before the release.
	_us._clear_pending()
	_us._finish(_us.State.UP_TO_DATE, "")
	button.button_down.emit()
	_start_check()
	offer.call()
	button.pressed.emit()
	button.button_up.emit()
	var after_check := [_us.is_busy(), _us.state]
	if _us.is_busy():
		_us.cancel()
	eq(after_check, [false, _us.State.CONTENT_READY], "update button: nor a press of Check for updates")
	# Download pressed on one update, released on another: neither is downloaded.
	button.button_down.emit()
	_us.pending_version = 7
	button.pressed.emit()
	button.button_up.emit()
	var after_other := [_us.is_busy(), _us.state]
	if _us.is_busy():
		_us.cancel()
	_us.pending_version = 6
	eq(after_other, [false, _us.State.CONTENT_READY], "update button: nor a press of Download on an update another replaced")
	# A deliberate press of Download update still downloads.
	button.button_down.emit()
	button.pressed.emit()
	button.button_up.emit()
	var after_download := [_us.is_busy(), _us.state]
	if _us.is_busy():
		_us.cancel()
	eq(after_download, [true, _us.State.DOWNLOADING], "update button: a press that starts on Download update downloads")
	# Cancel pressed and released while the check still runs cancels it.
	_us._clear_pending()
	_us._finish(_us.State.IDLE, "")
	_start_check()
	button.button_down.emit()
	button.pressed.emit()
	button.button_up.emit()
	eq([_us.is_busy(), _us.state == _us.State.CHECKING], [false, false], "update button: Cancel during the check still cancels it")
	# A shortcut pressed while a press of Cancel is held: neither it nor the release downloads.
	_us._finish(_us.State.IDLE, "")
	_start_check()
	button.button_down.emit()
	offer.call()
	button.pressed.emit()
	var after_shortcut := [_us.is_busy(), _us.state]
	button.pressed.emit()
	button.button_up.emit()
	var after_held := [_us.is_busy(), _us.state]
	if _us.is_busy():
		_us.cancel()
	eq([after_shortcut, after_held], [[false, _us.State.CONTENT_READY], [false, _us.State.CONTENT_READY]],
		"update button: a press during a held press of Cancel, nor that press's release, downloads")
	# A press abandoned, slid off or interrupted, leaves nothing behind for the next.
	_us._clear_pending()
	_us._finish(_us.State.IDLE, "")
	button.button_down.emit()
	button.button_up.emit()
	offer.call()
	button.pressed.emit()
	var after_abandoned := [_us.is_busy(), _us.state]
	if _us.is_busy():
		_us.cancel()
	eq(after_abandoned, [true, _us.State.DOWNLOADING], "update button: a press after an abandoned one acts on what it reads")
	# A press with no button_down before it, as a screen's code may make, acts on the state now.
	_us._clear_pending()
	_us._finish(_us.State.IDLE, "")
	offer.call()
	button.pressed.emit()
	var after_code := [_us.is_busy(), _us.state]
	if _us.is_busy():
		_us.cancel()
	eq(after_code, [true, _us.State.DOWNLOADING], "update button: pressed from code acts on what it reads now")

	root.remove_child(launcher)
	launcher.free()
	_us._clear_pending()
	_us._finish(_us.State.IDLE, "")
	_us.manifest = {}
	config.update_repo = saved[0]
	config.check_on_launch = saved[1]
	config.show_update_bar = saved[2]


## The check the launcher makes as it opens (#145): never once an update is downloaded and
## waiting for the restart, though it was still downloading as the launcher opened.
func _test_startup_check() -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.update_repo, config.check_on_launch, config.show_update_bar]
	config.update_repo = REPO
	config.show_update_bar = true
	_wipe_chosen()
	_mount_chosen_from_clean(5)
	_us._launch_record = {}
	_us._choice_awaits_restart = false
	_us._clear_pending()
	_us._finish(_us.State.IDLE, "")
	var staged_pack := "user://ci_staged_startup.pck"
	_write_text(staged_pack, "staged")

	# The updater: no check of the own stream while its update waits for the restart.
	_bi.write_state({"content_version": 6, "branch": _us._release_branch(), "pack_path": staged_pack})
	_us._finish(_us.State.RESTART_REQUIRED, "")
	_us.check_for_updates()
	var after_staged := [_us.state, _us.is_busy(), _us.pending_kind]
	if _us.is_busy():
		_us.cancel()
	eq(after_staged, [_us.State.RESTART_REQUIRED, false, ""], "startup check: a check with an update staged offers nothing again")
	# Nor does a game's own code download the update offered once it is staged.
	_us.pending_kind = "content"
	_us.pending_artifact = {"url": DOWNLOADS + "v6/content.pck", "sha256": "a".repeat(64), "size": 4096}
	_us.pending_version = 6
	_us._finish(_us.State.CONTENT_READY, "")
	_us.apply_pending_update()
	var after_apply := [_us.state, _us.is_busy()]
	if _us.is_busy():
		_us.cancel()
	eq(after_apply, [_us.State.RESTART_REQUIRED, false], "startup check: nor is the staged update downloaded again on request")
	_us._clear_pending()
	_us._finish(_us.State.IDLE, "")
	# An update that runs already, staged as the app started, is no reason not to check.
	_reset_build(6)
	_us.check_for_updates()
	var after_mounted := [_us.state, _us.is_busy()]
	if _us.is_busy():
		_us.cancel()
	eq(after_mounted, [_us.State.CHECKING, true], "startup check: an update staged and running already does not stop a check")
	_reset_build(5)
	# Nor one staged before the app started, left unmounted under a chosen build.
	var saved_at_launch: int = _us._staged_at_launch
	_us._staged_at_launch = 6
	_us._finish(_us.State.IDLE, "")
	_us.check_for_updates()
	var after_earlier := [_us.state, _us.is_busy()]
	if _us.is_busy():
		_us.cancel()
	eq(after_earlier, [_us.State.CHECKING, true], "startup check: nor one staged before the app started")
	_us._staged_at_launch = saved_at_launch
	_bi.clear_state()
	# After a cancelled installer, a check is still made.
	_us._finish(_us.State.INSTALL_HANDOFF, "")
	var serial_before: int = _us._check_serial
	_us.check_for_updates()
	var made_check := [_us._check_serial > serial_before, _us.is_busy()]
	if _us.is_busy():
		_us.cancel()
	eq(made_check, [true, true], "startup check: after a cancelled installer, a check still runs")

	# The launcher opens while a download runs, which ends during its wait: no check then.
	config.check_on_launch = true
	_us._finish(_us.State.IDLE, "")
	_us._busy = true
	_us._set_state(_us.State.DOWNLOADING)
	var launcher: Node = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	root.add_child(launcher)
	await process_frame
	_bi.write_state({"content_version": 6, "branch": _us._release_branch(), "pack_path": staged_pack})
	_us._finish(_us.State.RESTART_REQUIRED, "")
	launcher._hide_overlay()
	serial_before = _us._check_serial
	await _wait_msec(700)
	eq([_us.state, _us._check_serial == serial_before], [_us.State.RESTART_REQUIRED, true],
		"startup check: a download that ends during the launcher's wait is not checked for again")
	root.remove_child(launcher)
	launcher.free()
	_bi.clear_state()
	# An ordinary start still checks: it gets as far as asking, however fast the answer comes.
	_us._finish(_us.State.IDLE, "")
	var states := []
	var note_state := func(next: int) -> void: states.append(next)
	_us.state_changed.connect(note_state)
	launcher = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	root.add_child(launcher)
	await _wait_msec(700)
	_us.state_changed.disconnect(note_state)
	if _us.is_busy():
		_us.cancel()
	check(states.has(_us.State.CHECKING), "startup check: an ordinary start still checks (%s)" % [states])
	root.remove_child(launcher)
	launcher.free()

	DirAccess.remove_absolute(staged_pack)
	_us._clear_pending()
	_us._finish(_us.State.IDLE, "")
	config.update_repo = saved[0]
	config.check_on_launch = saved[1]
	config.show_update_bar = saved[2]


## The first dialog a launcher opens, long enough to scroll, keeps its buttons in its frame and
## on screen (#130). It is measured before its title and text have their width.
func _test_first_dialog_fits() -> void:
	var config: LauncherConfig = _bi.config
	var saved := config.check_on_launch
	config.check_on_launch = false
	var lines := "\n".join(range(30).map(func(i: int) -> String: return "Line %d" % i))
	var outside := []
	# Measured short, its buttons fall below its frame; measured tall, as a short title is, its
	# frame rises above the window.
	for title: String in ["Update ready", "OK"]:
		for height: float in [720.0, 1000.0]:
			var window := Control.new()
			window.size = Vector2(1280, height)
			root.add_child(window)
			var launcher: Node = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
			window.add_child(launcher)
			await process_frame
			launcher._show_overlay(title, lines, "Restart now", Callable(launcher, "_hide_overlay"), "Later", Callable())
			for i in 4:
				await process_frame
			var frame: Rect2 = launcher._overlay_dialog.get_global_rect()
			if frame.position.y < 0.0 or frame.end.y > height or not launcher._overlay_scroll.size.y > 0.0:
				outside.append([title, height, "frame", frame])
			for button: Button in [launcher._overlay_primary, launcher._overlay_secondary]:
				var at := button.get_global_rect()
				if at.end.y > minf(frame.end.y, height):
					outside.append([title, height, button.text, at.end.y, frame.end.y])
			root.remove_child(window)
			window.free()
	eq(outside, [], "first dialog: it is on screen, and its buttons are in its frame")
	config.check_on_launch = saved


## A game that comes back to the launcher with its tree paused, or with Engine.time_scale at 0,
## gets a launcher that works all the same, and finds both as it left them (#106).
func _test_paused_return() -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.check_on_launch, config.update_repo]
	config.check_on_launch = false
	config.update_repo = REPO
	_us._finish(_us.State.IDLE, "")
	paused = true
	var launcher: Node = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	root.add_child(launcher)
	launcher.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	launcher.size = Vector2(1280, 720)
	await process_frame
	await process_frame
	eq([launcher.can_process(), launcher._play_button.can_process(), _us.can_process()], [true, true, true],
		"paused return: the launcher and the updater run on a paused tree")
	# A key press reaches a dialog's button, as a player's would.
	var done := []
	launcher._show_overlay("Patch notes", "Notes.", "Close", func() -> void: done.append("close"), "", Callable())
	launcher._overlay_primary.grab_focus()
	await process_frame
	for down: bool in [true, false]:
		var accept := InputEventAction.new()
		accept.action = "ui_accept"
		accept.pressed = down
		Input.parse_input_event(accept)
		await process_frame
		await process_frame
	eq([done, paused], [["close"], true], "paused return: a dialog's button answers a key, and the tree stays paused")
	root.remove_child(launcher)
	launcher.free()
	paused = false

	# With time stopped, the launch check is still made, and its deadline still runs.
	config.check_on_launch = true
	Engine.time_scale = 0.0
	var states := []
	var note_state := func(next: int) -> void: states.append(next)
	var deadline_before: SceneTreeTimer = _us._check_deadline
	_us.state_changed.connect(note_state)
	launcher = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	root.add_child(launcher)
	await _wait_msec(1000)
	_us.state_changed.disconnect(note_state)
	var deadline: SceneTreeTimer = _us._check_deadline
	var left := [-1.0, -1.0]
	if deadline != null and deadline != deadline_before:
		left[0] = deadline.time_left
		await _wait_msec(200)
		left[1] = deadline.time_left
	if _us.is_busy():
		_us.cancel()
	check(states.has(_us.State.CHECKING), "paused return: with time stopped, the launch check is made (%s)" % [states])
	check(left[1] > 0.0 and left[1] < left[0], "paused return: and its deadline runs in real time (%s left)" % [left])
	eq(Engine.time_scale, 0.0, "paused return: time is left stopped")
	Engine.time_scale = 1.0
	root.remove_child(launcher)
	launcher.free()
	_us._finish(_us.State.IDLE, "")
	config.check_on_launch = saved[0]
	config.update_repo = saved[1]


## A dialog's input (#153, #124, #77, #106): a press of its buttons acts on the page it began
## on, focus stays in it while it is open, and its text scrolls from the keyboard.
func _test_dialog_input() -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.check_on_launch, config.update_repo]
	config.check_on_launch = false
	config.update_repo = REPO
	_us._finish(_us.State.IDLE, "")
	var launcher: Node = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	root.add_child(launcher)
	launcher.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	launcher.size = Vector2(1280, 720)
	await process_frame
	var primary: Button = launcher._overlay_primary
	var secondary: Button = launcher._overlay_secondary
	var done := []
	var close := func() -> void: done.append("close")
	var restart := func() -> void: done.append("restart")
	var later := func() -> void: done.append("later")

	# Close held on the patch notes, the restart prompt put up under it: the release does nothing.
	launcher._show_overlay("Patch notes", "Notes.", "Close", close, "", Callable())
	primary.button_down.emit()
	launcher._show_overlay("Update ready", "Restart?", "Restart now", restart, "Later", Callable())
	primary.pressed.emit()
	primary.button_up.emit()
	eq([done, launcher._overlay_open, launcher._overlay_title.text], [[], true, "Update ready"],
		"dialog input: a press of Close the restart prompt replaces restarts nothing")
	# Then a press of its own restarts.
	primary.button_down.emit()
	primary.pressed.emit()
	primary.button_up.emit()
	eq(done, ["restart"], "dialog input: a press that begins on Restart now restarts")
	# The second button likewise.
	done.clear()
	launcher._show_overlay("Patch notes", "Notes.", "Close", close, "Later", Callable())
	launcher._overlay_secondary_action = later
	secondary.button_down.emit()
	launcher._show_overlay("Update ready", "Restart?", "Restart now", restart, "Back", Callable())
	launcher._overlay_secondary_action = later
	secondary.pressed.emit()
	secondary.button_up.emit()
	eq(done, [], "dialog input: nor does the second button's, on another page")
	# A page said again as it was, as a Builds page is when its build's manifest is read, keeps the press.
	launcher._show_overlay("Update ready", "Restart?", "Restart now", restart, "Back", Callable())
	launcher._overlay_secondary_action = later
	secondary.button_down.emit()
	launcher._show_overlay("Update ready", "Restart, read again.", "Restart now", restart, "Back", Callable())
	launcher._overlay_secondary_action = later
	secondary.pressed.emit()
	secondary.button_up.emit()
	eq(done, ["later"], "dialog input: a page said again as it was keeps the press")
	# The main button's own text is part of its page.
	done.clear()
	launcher._show_overlay("Update ready", "Restart?", "Later", close, "", Callable())
	primary.button_down.emit()
	launcher._show_overlay("Update ready", "Restart?", "Restart now", restart, "", Callable())
	primary.pressed.emit()
	primary.button_up.emit()
	eq(done, [], "dialog input: nor a main button whose text changed under the press")
	# Back means going back whatever page it is on: held while the page's title changes, it acts.
	launcher._show_overlay("Switch to v1.8?", "Checking…", "Switch", restart, "Back", Callable())
	launcher._overlay_secondary_action = later
	secondary.button_down.emit()
	launcher._show_overlay("Another app build needed", "Needs app build 2.", "Open release page", restart, "Back", Callable())
	launcher._overlay_secondary_action = later
	secondary.pressed.emit()
	secondary.button_up.emit()
	eq(done, ["later"], "dialog input: Back held while its page's title changes still goes back")
	# A press the window lost the focus during is let go of: nothing of it is left to hold back the next.
	done.clear()
	launcher._show_overlay("Patch notes", "Notes.", "Close", close, "", Callable())
	primary.button_down.emit()
	launcher._notification(Window.NOTIFICATION_WM_WINDOW_FOCUS_OUT)
	eq([launcher._dialog_presses, primary.disabled], [{}, false], "dialog input: losing the window's focus lets go of a press")
	launcher._show_overlay("Update ready", "Restart?", "Restart now", restart, "", Callable())
	primary.pressed.emit()
	eq(done, ["restart"], "dialog input: and holds back no other")
	# Held for real, Enter on Close, the window losing the focus, the restart prompt put up and
	# Enter let go: the press was let go of with the focus, so the release restarts nothing.
	done.clear()
	launcher._show_overlay("Patch notes", "Notes.", "Close", close, "", Callable())
	primary.grab_focus()
	await process_frame
	var accept := InputEventAction.new()
	accept.action = "ui_accept"
	accept.pressed = true
	Input.parse_input_event(accept)
	await process_frame
	await process_frame
	check(primary.is_pressed() and launcher._dialog_presses.has(primary), "(setup) Enter holds Close down")
	launcher._notification(Window.NOTIFICATION_WM_WINDOW_FOCUS_OUT)
	launcher._show_overlay("Update ready", "Restart?", "Restart now", restart, "", Callable())
	var let_go := InputEventAction.new()
	let_go.action = "ui_accept"
	let_go.pressed = false
	Input.parse_input_event(let_go)
	await process_frame
	await process_frame
	eq([done, primary.is_pressed()], [[], false], "dialog input: Enter held across the window losing its focus restarts nothing")
	# A press made by code acts.
	done.clear()
	launcher._show_overlay("Patch notes", "Notes.", "Close", close, "", Callable())
	primary.pressed.emit()
	eq(done, ["close"], "dialog input: a press from code acts")

	# While a dialog is open, nothing behind it takes the focus: arrows, d-pad and Tab stay in it.
	var play: Control = launcher._play_button
	play.grab_focus()
	launcher._show_overlay("Title", "Body", "OK", Callable(launcher, "_hide_overlay"), "Later", Callable())
	await process_frame
	var outside := []
	for button: Button in [primary, secondary]:
		for side in [SIDE_LEFT, SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]:
			var to: Control = button.find_valid_focus_neighbor(side)
			if to != null and not launcher._overlay.is_ancestor_of(to):
				outside.append([button.text, side, to.name])
		for to: Control in [button.find_next_valid_focus(), button.find_prev_valid_focus()]:
			if to != null and not launcher._overlay.is_ancestor_of(to):
				outside.append([button.text, "tab", to.name])
	eq(outside, [], "dialog input: no arrow, d-pad or Tab leads out of an open dialog")
	eq(play.get_focus_mode_with_override(), Control.FOCUS_NONE, "dialog input: nothing behind it can take focus")
	# Nor a control on a screen's own CanvasLayer under the dialog, nor one of a game scene the
	# launcher is added after: focus that reaches one goes back into the dialog.
	var layer := CanvasLayer.new()
	layer.layer = -1
	var on_layer := Button.new()
	layer.add_child(on_layer)
	launcher._screen.add_child(layer)
	var around := Button.new()
	root.add_child(around)
	root.move_child(around, launcher.get_index())
	secondary.grab_focus()
	await process_frame
	var strays := []
	for stray: Button in [on_layer, around]:
		stray.grab_focus()
		await process_frame
		strays.append(launcher.get_viewport().gui_get_focus_owner())
	eq(strays, [secondary, secondary], "dialog input: focus that strays outside it comes back to where it was in it")
	# Nor one on a CanvasLayer of the screen's at the dialog's own layer, a menu sharing it with
	# %Dialog: inside the launcher, it is drawn under the dialog all the same.
	var shared := CanvasLayer.new()
	shared.layer = launcher._canvas_layer_of(launcher._overlay)
	var on_shared := Button.new()
	shared.add_child(on_shared)
	launcher._screen.add_child(shared)
	launcher._bounced_frame = -1
	on_shared.grab_focus()
	await process_frame
	eq(launcher.get_viewport().gui_get_focus_owner(), secondary, "dialog input: nor does a control on the screen's own layer at the dialog's")
	shared.free()
	layer.free()
	around.free()
	# A game's own control above the dialog, a console say, keeps the focus it takes.
	var console_layer := CanvasLayer.new()
	console_layer.layer = 120
	var console := LineEdit.new()
	console_layer.add_child(console)
	root.add_child(console_layer)
	console.grab_focus()
	await process_frame
	await process_frame
	eq(launcher.get_viewport().gui_get_focus_owner(), console, "dialog input: a game's control above the dialog keeps the focus")
	# A game's control that takes the focus back itself trades it with the dialog once a frame
	# at most, not for ever.
	var keeper := Button.new()
	root.add_child(keeper)
	root.move_child(keeper, launcher.get_index())
	var takes := [0]
	var keep := func(focused: Control) -> void:
		if focused != keeper and takes[0] < 50:
			takes[0] += 1
			keeper.grab_focus.call_deferred()
	launcher.get_viewport().gui_focus_changed.connect(keep)
	launcher._dialog_focus = secondary
	launcher._bounced_frame = -1
	keeper.grab_focus()
	await process_frame
	await process_frame
	launcher.get_viewport().gui_focus_changed.disconnect(keep)
	check(takes[0] < 5, "dialog input: a game's control that holds the focus too trades it once a frame at most (%d)" % takes[0])
	console_layer.free()
	keeper.free()
	secondary.grab_focus()
	await process_frame
	# Said again without the button that had the focus, the page gives it to its main button.
	launcher._resaying = true
	launcher._show_overlay("Title", "Body", "OK", Callable(launcher, "_hide_overlay"), "", Callable())
	launcher._resaying = false
	eq(launcher.get_viewport().gui_get_focus_owner(), primary, "dialog input: a page said again without its focused button focuses its main one")
	launcher._hide_overlay()
	eq([play.get_focus_mode_with_override(), launcher.get_viewport().gui_get_focus_owner()], [Control.FOCUS_ALL, play],
		"dialog input: once it closes, focus is back where it was, and the menu takes it again")
	eq(launcher._overlay.focus_behavior_recursive, Control.FOCUS_BEHAVIOR_DISABLED,
		"dialog input: nor can focus go into the dialog while it closes")
	# With the launcher hidden, a dialog open in it takes nothing from the game: not by the
	# focus it takes, not by being said again.
	var game_button := Button.new()
	root.add_child(game_button)
	root.move_child(game_button, launcher.get_index())
	launcher._show_overlay("Title", "Body", "OK", Callable(launcher, "_hide_overlay"), "", Callable())
	launcher.visible = false
	game_button.grab_focus()
	await process_frame
	launcher._resaying = true
	launcher._show_overlay("Title", "Body", "OK", Callable(launcher, "_hide_overlay"), "", Callable())
	launcher._resaying = false
	await process_frame
	eq(launcher.get_viewport().gui_get_focus_owner(), game_button, "dialog input: a hidden launcher's dialog leaves the game its focus")
	launcher.visible = true
	launcher._hide_overlay()
	game_button.free()
	# A focus setting the game gave the launcher itself is put back as the dialog closes.
	launcher.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_ENABLED
	launcher._show_overlay("Title", "Body", "OK", Callable(launcher, "_hide_overlay"), "", Callable())
	launcher._hide_overlay()
	eq(launcher.focus_behavior_recursive, Control.FOCUS_BEHAVIOR_ENABLED, "dialog input: the launcher's own setting is put back")
	launcher.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_INHERITED

	# Its text scrolls from the keyboard and a gamepad: Up and Down, Page Up and Page Down, Home and End.
	var lines := "\n".join(range(80).map(func(i: int) -> String: return "Line %d" % i))
	launcher._show_overlay("What's new", lines, "OK", Callable(launcher, "_hide_overlay"), "", Callable())
	await process_frame
	await process_frame
	var key := func(action: String) -> int:
		var event := InputEventAction.new()
		event.action = action
		event.pressed = true
		launcher._input(event)
		return launcher._overlay_scroll.scroll_vertical
	var bar: ScrollBar = launcher._overlay_scroll.get_v_scroll_bar()
	var most := int(bar.max_value - bar.page)
	check(most > 0, "(setup) the text is longer than its box")
	var steps := [key.call("ui_down"), key.call("ui_page_down"), key.call("ui_end"), key.call("ui_up"), key.call("ui_home")]
	check(steps[0] > 0 and steps[1] > steps[0] and steps[2] == most and steps[3] < most and steps[4] == 0,
		"dialog input: the text scrolls by line, by page and to either end (%s of %d)" % [steps, most])
	eq(launcher.get_viewport().gui_get_focus_owner(), primary, "dialog input: focus stays on its button")
	# At either end the key is the buttons', which may sit one above the other.
	var at_end := InputEventAction.new()
	at_end.pressed = true
	at_end.action = "ui_up"
	var top_up: bool = launcher._scroll_dialog_text(at_end)
	key.call("ui_end")
	at_end.action = "ui_down"
	var end_down: bool = launcher._scroll_dialog_text(at_end)
	eq([top_up, end_down], [false, false], "dialog input: Up at the top and Down at the end are the buttons'")
	# A stick held over is one press, as Godot's focus moves take it: not one scroll per motion.
	var stick := InputEventJoypadMotion.new()
	stick.axis = JOY_AXIS_LEFT_Y
	stick.axis_value = -1.0
	check(not launcher._scroll_dialog_text(stick), "dialog input: a stick's motion that presses nothing scrolls nothing")
	# Nor does anything scroll while the dialog closes, nor with no %DialogScroll to scroll.
	launcher._overlay_open = false
	at_end.action = "ui_home"
	var closing: bool = launcher._scroll_dialog_text(at_end)
	launcher._overlay_open = true
	launcher._overlay_scroll.visible = false
	var no_scroll: bool = launcher._scroll_dialog_text(at_end)
	launcher._overlay_scroll.visible = true
	eq([closing, no_scroll], [false, false], "dialog input: nor while it closes, nor with nothing showing to scroll")
	launcher._hide_overlay()
	# Text that fits leaves Up and Down to the buttons.
	launcher._show_overlay("Short", "One line.", "OK", Callable(launcher, "_hide_overlay"), "Later", Callable())
	await process_frame
	await process_frame
	var event := InputEventAction.new()
	event.action = "ui_down"
	event.pressed = true
	check(not launcher._scroll_dialog_text(event), "dialog input: Down over text that fits is the buttons'")
	launcher._hide_overlay()
	# And a list's rows keep Up and Down: the Builds dialog's.
	launcher._show_overlay("Builds", lines, "Close", Callable(launcher, "_hide_overlay"), "", Callable())
	launcher._fill_overlay_list([{"id": "a", "text": "A"}, {"id": "b", "text": "B"}])
	await process_frame
	check(not launcher._scroll_dialog_text(event), "dialog input: and over a list, its rows'")
	var below: Control = (launcher._overlay_list.get_child(0) as Control).find_valid_focus_neighbor(SIDE_BOTTOM)
	eq(below, launcher._overlay_list.get_child(1), "dialog input: Down moves from row to row")
	launcher._hide_overlay()

	root.remove_child(launcher)
	launcher.free()
	config.check_on_launch = saved[0]
	config.update_repo = saved[1]


## launcher_controls.tres (#41): the launcher's look for the controls its own theme does
## not style, for a game to use on its own.
const CONTROLS_THEME := "res://addons/launcher/theme/launcher_controls.tres"
const CONTROL_TYPES: Array[String] = ["CheckBox", "CheckButton", "HScrollBar", "HSlider", "LineEdit", "VScrollBar", "VSlider"]


func _test_controls_look() -> void:
	var own := load("res://addons/launcher/theme/launcher_theme.tres") as Theme
	var extra := load(CONTROLS_THEME) as Theme
	var types := Array(extra.get_type_list())
	types.sort()
	eq(types, CONTROL_TYPES, "controls: it styles these types and no other")

	# A game gets it by asking. In the launcher's own theme, the same entries would
	# restyle the sliders and fields of every game that never did.
	for type in CONTROL_TYPES:
		check(not type in own.get_type_list(), "controls: %s is not in the launcher's own theme" % type)
	for path in ["launcher.tscn", "screen/default_screen.tscn", "screen/default_dialog.tscn"]:
		check(not CONTROLS_THEME in ResourceLoader.get_dependencies("res://addons/launcher/" + path),
			"controls: %s does not use it" % path)

	# Inside a panel in the launcher's theme, as a game would use it: nothing drawn is left
	# to Godot's own look. The scroll bars' arrows are empty there, and stay so; a field's
	# clear cross is Godot's shape in the launcher's colour (clear_button_color).
	var panel := PanelContainer.new()
	panel.theme = own
	var box := VBoxContainer.new()
	box.theme = extra
	panel.add_child(box)
	root.add_child(panel)
	var stock := ThemeDB.get_default_theme()
	for type in CONTROL_TYPES:
		var control := ClassDB.instantiate(type) as Control
		box.add_child(control)
		var left: Array[String] = []
		for item in stock.get_stylebox_list(type):
			if control.get_theme_stylebox(item) == stock.get_stylebox(item, type):
				left.append(item)
		for item in stock.get_icon_list(type):
			if stock.get_icon(item, type).get_size() != Vector2.ZERO and item != "clear" \
					and control.get_theme_icon(item) == stock.get_icon(item, type):
				left.append(item)
		for item in stock.get_color_list(type):
			if item != "font_outline_color" and not extra.has_color(item, type):
				left.append(item)
		eq(left, [] as Array[String], "controls: %s takes nothing from Godot's look" % type)

	# A track with no size of its own is not drawn: only the knob would be.
	for type in ["HSlider", "VSlider"]:
		for item in ["slider", "grabber_area", "grabber_area_highlight"]:
			var least := extra.get_stylebox(item, type).get_minimum_size()
			check(least.x > 0 and least.y > 0, "controls: %s's %s has a thickness" % [type, item])

	# An icon whose drawing Godot cannot read is blank, not an error.
	for type in CONTROL_TYPES:
		for item in extra.get_icon_list(type):
			check(extra.get_icon(item, type).get_image().get_used_rect().has_area(), "controls: %s's %s icon draws something" % [type, item])
	# Godot fills a slider up to the middle of its knob's icon, so a knob smaller than its
	# icon leaves a sliver of the fill showing at 0.
	for type in ["HSlider", "VSlider"]:
		for item in ["grabber", "grabber_highlight", "grabber_disabled"]:
			var knob := extra.get_icon(item, type)
			eq(Vector2(knob.get_image().get_used_rect().size), knob.get_size(), "controls: %s's %s reaches its icon's edges" % [type, item])
		# At 0 there is no fill to brighten: the knob alone says that the slider has the focus.
		var share := _drawn_apart(extra.get_icon("grabber", type), extra.get_icon("grabber_highlight", type))
		check(share >= 0.25, "controls: %s's knob shows the focus, on %.0f%% of it" % [type, share * 100])
	# On and off are told apart by their drawing: what is on is the fuller one.
	for pair: Array in [["CheckBox", "checked", "unchecked"], ["CheckBox", "radio_checked", "radio_unchecked"],
			["CheckButton", "checked", "unchecked"], ["CheckButton", "checked_mirrored", "unchecked_mirrored"]]:
		check(_ink(extra.get_icon(pair[1], pair[0])) > _ink(extra.get_icon(pair[2], pair[0])),
			"controls: %s's %s icon is fuller than %s" % pair)
	var selected := extra.get_color("selection_color", "LineEdit").a
	check(selected > 0.1 and selected < 0.9, "controls: a field's selection shows, and so does its text")

	# The palette is written out twice, so a change to the launcher's has to reach both.
	for type in ["CheckBox", "CheckButton"]:
		for item in ["normal", "hover", "pressed", "disabled", "focus"]:
			eq(_flat_look(extra.get_stylebox(item, type)), _flat_look(own.get_stylebox(item, "Button")),
				"controls: %s's %s box is the launcher's Button's" % [type, item])
		eq(extra.get_stylebox("hover_pressed", type), extra.get_stylebox("pressed", type),
			"controls: %s keeps its box when on and pointed at" % type)
		for item in own.get_color_list("Button"):
			eq(extra.get_color(item, type), own.get_color(item, "Button"), "controls: %s's %s is the Button's" % [type, item])
		eq(extra.get_color("font_hover_pressed_color", type), own.get_color("font_pressed_color", "Button"),
			"controls: and %s's text keeps its colour too" % type)
		eq(extra.get_font_size("font_size", type), own.get_font_size("font_size", "Button"), "controls: %s's text is the Button's size" % type)
	var pairs := {
		"HSlider/grabber_area": "ProgressBar/fill", "HSlider/grabber_area_highlight": "Button/font_pressed_color",
		"HSlider/slider": "Button/normal:border", "HSlider/grabber": "Label/font_color",
		"HSlider/grabber_highlight": "Button/font_pressed_color", "HSlider/grabber_disabled": "Button/font_disabled_color",
		"HSlider/tick": "LauncherVersion/font_color",
		"CheckBox/checkbox_checked_color": "ProgressBar/fill", "CheckBox/checkbox_unchecked_color": "LauncherTagline/font_color",
		"CheckButton/button_checked_color": "ProgressBar/fill", "CheckButton/button_unchecked_color": "LauncherTagline/font_color",
		"LineEdit/normal": "ProgressBar/background", "LineEdit/normal:border": "LauncherVersion/font_color",
		"LineEdit/read_only": "Button/disabled", "LineEdit/read_only:border": "Button/disabled:border",
		"LineEdit/focus:border": "Button/focus:border",
		"LineEdit/font_color": "Label/font_color", "LineEdit/font_selected_color": "Button/font_focus_color",
		"LineEdit/font_uneditable_color": "Button/font_disabled_color", "LineEdit/font_placeholder_color": "LauncherTagline/font_color",
		"LineEdit/caret_color": "Button/font_pressed_color", "LineEdit/selection_color": "ProgressBar/fill",
		"LineEdit/clear_button_color": "LauncherStatus/font_color", "LineEdit/clear_button_color_pressed": "Button/font_hover_color",
		"VScrollBar/scroll": "ProgressBar/background", "VScrollBar/scroll_focus:border": "Button/focus:border",
		"VScrollBar/grabber": "LauncherVersion/font_color", "VScrollBar/grabber_highlight": "LauncherTagline/font_color",
		"VScrollBar/grabber_pressed": "ProgressBar/fill",
	}
	for item: String in pairs.keys():
		for twin in [["HSlider", "VSlider"], ["VScrollBar", "HScrollBar"]]:
			if item.begins_with(twin[0]):
				pairs[item.replace(twin[0], twin[1])] = pairs[item]
	for item: String in pairs:
		var got := _look_color(extra, item)
		var want := _look_color(own, pairs[item])
		# The selection is the accent let through; an icon's colours are whole 255ths.
		if item == "LineEdit/selection_color":
			want.a = got.a
		check(absf(got.r - want.r) < 0.005 and absf(got.g - want.g) < 0.005 and absf(got.b - want.b) < 0.005
			and absf(got.a - want.a) < 0.005, "controls: %s is the launcher's %s: %s, %s" % [item, pairs[item], got, want])
	eq((extra.get_stylebox("focus", "LineEdit") as StyleBoxFlat).border_width_left,
		(own.get_stylebox("focus", "Button") as StyleBoxFlat).border_width_left, "controls: a field's focus ring is as wide as the Button's")

	# What tells a control apart from what it is on: 3:1, WCAG's floor for that.
	var on_panel := (own.get_stylebox("panel", "PanelContainer") as StyleBoxFlat).bg_color
	var on_button := on_panel.blend((own.get_stylebox("normal", "Button") as StyleBoxFlat).bg_color)
	for pair: Array in [
		["a field's edge", (extra.get_stylebox("normal", "LineEdit") as StyleBoxFlat).border_color, on_panel],
		["an empty tick box", extra.get_color("checkbox_unchecked_color", "CheckBox"), on_button],
		["a switch that is off", extra.get_color("button_unchecked_color", "CheckButton"), on_button],
		["a vertical scroll bar", (extra.get_stylebox("grabber", "VScrollBar") as StyleBoxFlat).bg_color, on_panel],
		["a horizontal scroll bar", (extra.get_stylebox("grabber", "HScrollBar") as StyleBoxFlat).bg_color, on_panel],
	]:
		var ratio := _contrast(pair[1], pair[2])
		check(ratio >= 3.0, "controls: %s stands out (%.2f:1)" % [pair[0], ratio])

	# A game's own theme inside it wins, item by item.
	var game := Theme.new()
	game.set_stylebox("slider", "HSlider", StyleBoxFlat.new())
	var inner := VBoxContainer.new()
	inner.theme = game
	box.add_child(inner)
	var slider := HSlider.new()
	inner.add_child(slider)
	eq([slider.get_theme_stylebox("slider"), slider.get_theme_stylebox("grabber_area")],
		[game.get_stylebox("slider", "HSlider"), extra.get_stylebox("grabber_area", "HSlider")],
		"controls: a game's own theme inside it styles what it sets, and leaves the rest")
	root.remove_child(panel)
	panel.free()


## How a flat box looks, to compare one with another.
func _flat_look(box: StyleBox) -> Array:
	var flat := box as StyleBoxFlat
	return [flat.bg_color, flat.draw_center, flat.border_color, flat.border_width_left, flat.border_width_top,
		flat.border_width_right, flat.border_width_bottom, flat.corner_radius_top_left, flat.corner_radius_top_right,
		flat.corner_radius_bottom_right, flat.corner_radius_bottom_left, flat.get_minimum_size()]


## The colour of a theme's "Type/item": a colour, a flat box's fill, its edge for
## "Type/item:border", or the middle of an icon.
func _look_color(theme: Theme, path: String) -> Color:
	var type := path.get_slice("/", 0)
	var item := path.get_slice("/", 1).get_slice(":", 0)
	if theme.has_stylebox(item, type):
		var flat := theme.get_stylebox(item, type) as StyleBoxFlat
		return flat.border_color if path.ends_with(":border") else flat.bg_color
	if theme.has_icon(item, type):
		var image := theme.get_icon(item, type).get_image()
		return image.get_pixelv(image.get_size() / 2)
	check(theme.has_color(item, type), "(premise) the theme has %s" % path)
	return theme.get_color(item, type)


## How much of an icon is drawn, in pixels.
func _ink(icon: Texture2D) -> float:
	var image := icon.get_image()
	var total := 0.0
	for x in image.get_width():
		for y in image.get_height():
			total += image.get_pixel(x, y).a
	return total


## The share of an icon's drawing that another shows at 3:1 or more against it.
func _drawn_apart(icon: Texture2D, other: Texture2D) -> float:
	var a := icon.get_image()
	var b := other.get_image()
	var apart := 0
	var drawn := 0
	for x in a.get_width():
		for y in a.get_height():
			if a.get_pixel(x, y).a > 0.9:
				drawn += 1
				if b.get_pixel(x, y).a > 0.9 and _contrast(a.get_pixel(x, y), b.get_pixel(x, y)) >= 3.0:
					apart += 1
	return float(apart) / maxi(drawn, 1)


func _contrast(a: Color, b: Color) -> float:
	var lights: Array[float] = [a.srgb_to_linear().get_luminance(), b.srgb_to_linear().get_luminance()]
	return (lights.max() + 0.05) / (lights.min() + 0.05)


## The default screen's text is styled by theme type variations, which a game's own
## theme can define (#125), and its menu stays clear of the update bar (#126).
func _test_default_look() -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.check_on_launch, config.theme_override, config.show_play, config.show_quit, config.extra_buttons,
		config.update_repo, config.show_update_bar, config.title_h_align, config.title_v_align, config.menu_h_align,
		config.menu_v_align]
	config.check_on_launch = false
	config.update_repo = REPO
	config.show_update_bar = true
	var looks: GDScript = load("res://addons/launcher/screen/default_screen.gd")
	var own := load("res://addons/launcher/theme/launcher_theme.tres") as Theme

	var launcher := _open_launcher()
	var title: Label = launcher._screen.get("_title")
	eq(title.get_theme_color("font_color"), own.get_color("font_color", "LauncherTitle"), "look: the title's colour is the theme's LauncherTitle")
	eq(title.get_theme_font_size("font_size"), 62, "look: and so is its size")
	eq(launcher._overlay_title.get_theme_color("font_color"), own.get_color("font_color", "OverlayTitle"), "look: the dialog's title is the theme's OverlayTitle")
	_close_launcher(launcher)

	# A game's theme made before the variations keeps the look it had.
	var game := Theme.new()
	game.set_color("font_color", "Label", Color.BLACK)
	game.set_font_size("font_size", "Label", 15)
	config.theme_override = game
	launcher = _open_launcher()
	title = launcher._screen.get("_title")
	eq(title.get_theme_color("font_color"), own.get_color("font_color", "LauncherTitle"), "look: a theme without the variations keeps the title's colour")
	eq(title.get_theme_font_size("font_size"), 62, "look: and its size")
	eq(launcher._overlay_body.get_theme_font_size("font_size"), 17, "look: and the dialog's text size")
	eq(launcher._update_button.get_theme_font_size("font_size"), 17, "look: and the bar's button size")
	eq(game.get_type_list(), PackedStringArray(["Label"]), "look: the game's own theme is left as it was")
	_close_launcher(launcher)

	# One that defines a variation styles that text its own way.
	game.set_type_variation("OverlayTitle", "Label")
	game.set_color("font_color", "OverlayTitle", Color.DARK_BLUE)
	launcher = _open_launcher()
	eq(launcher._overlay_title.get_theme_color("font_color"), Color.DARK_BLUE, "look: a theme's OverlayTitle colours the dialog's title")
	eq(launcher._overlay_title.get_theme_font_size("font_size"), 15, "look: the rest of it falling back to the theme's Label")
	eq(launcher._screen.get("_title").get_theme_color("font_color"), own.get_color("font_color", "LauncherTitle"),
		"look: while what it does not define keeps the launcher's")
	_close_launcher(launcher)

	# Items given under a variation's name, without saying what it varies, still style it.
	var bare := Theme.new()
	bare.set_color("font_color", "OverlayTitle", Color.DARK_RED)
	config.theme_override = bare
	launcher = _open_launcher()
	eq(launcher._overlay_title.get_theme_color("font_color"), Color.DARK_RED, "look: a variation's items without its base type still apply")
	eq(launcher._overlay_title.get_theme_font_size("font_size"), ThemeDB.fallback_font_size,
		"look: the rest of it from Label, which that theme leaves to Godot")
	eq(bare.get_type_variation_base("OverlayTitle"), &"", "look: and the game's theme is left as it was")
	_close_launcher(launcher)

	# A screen's root theme of the game's own, with no override, keeps the look too.
	var kept: Theme = looks.with_look_variations(game.duplicate())
	eq([kept.get_font_size("font_size", "LauncherTitle"), kept.get_color("font_color", "Label")], [62, Color.BLACK],
		"look: any theme given to the screen keeps the launcher's variations, and its own Label")
	check(looks.with_look_variations(own) == own and looks.with_look_variations(null) == null, "look: the launcher's own theme is used as it is")
	ResourceSaver.save(game.duplicate(), "user://ci_game_theme.tres")
	_write("user://ci_themed_screen.tscn", """[gd_scene load_steps=3 format=3]
[ext_resource type="PackedScene" path="res://addons/launcher/screen/default_screen.tscn" id="1"]
[ext_resource type="Theme" path="user://ci_game_theme.tres" id="2"]
[node name="DefaultScreen" instance=ExtResource("1")]
theme = ExtResource("2")
""")
	config.theme_override = null
	launcher = _open_screen("user://ci_themed_screen.tscn")
	title = launcher._screen.get("_title")
	eq([title.get_theme_font_size("font_size"), launcher._version_label.get_theme_font_size("font_size")], [62, 13],
		"look: a screen whose root has a theme of the game's keeps the launcher's text styles")
	_close_launcher(launcher)
	for file in ["ci_game_theme.tres", "ci_themed_screen.tscn"]:
		DirAccess.remove_absolute("user://" + file)

	# The launcher's own dialog, on a screen of the game's that has none, keeps its look
	# under an override.
	config.theme_override = Theme.new()
	_write("user://ci_look_screen.tscn", "[gd_scene format=3]\n[node name=\"Screen\" type=\"Control\"]\nmetadata/launcher_screen_version = 1\n")
	launcher = _open_screen("user://ci_look_screen.tscn")
	eq(launcher._overlay.scene_file_path, launcher.DEFAULT_DIALOG, "(premise) the launcher's own dialog")
	eq([launcher._overlay_title.get_theme_font_size("font_size"), launcher._overlay_title.get_theme_color("font_color")],
		[own.get_font_size("font_size", "OverlayTitle"), own.get_color("font_color", "OverlayTitle")],
		"look: the launcher's own dialog on a game's screen keeps its look under an override")
	_close_launcher(launcher)
	# And under a theme on the screen's root that sets Label but not the dialog's styles,
	# which it is asked before the launcher's.
	config.theme_override = null
	_write("user://ci_look_screen.tscn", "[gd_scene load_steps=2 format=3]\n[sub_resource type=\"Theme\" id=\"1\"]\nLabel/colors/font_color = Color(0, 0, 0, 1)\n[node name=\"Screen\" type=\"Control\"]\ntheme = SubResource(\"1\")\nmetadata/launcher_screen_version = 1\n")
	launcher = _open_screen("user://ci_look_screen.tscn")
	eq([launcher._overlay_title.get_theme_color("font_color"), launcher._overlay_body.get_theme_color("font_color")],
		[own.get_color("font_color", "OverlayTitle"), own.get_color("font_color", "OverlayBody")],
		"look: and on a game's screen whose root has a theme without them")
	eq(launcher._screen.theme.get_color("font_color", "Label"), Color.BLACK, "look: the screen's own theme left as it was")
	_close_launcher(launcher)
	# With the styles of an override that defines them, rather than the bundled theme's;
	# and again when either theme changes as the launcher shows.
	var styled := Theme.new()
	styled.set_type_variation("OverlayTitle", "Label")
	styled.set_color("font_color", "OverlayTitle", Color.DARK_BLUE)
	config.theme_override = styled
	launcher = _open_screen("user://ci_look_screen.tscn")
	eq(launcher._overlay_title.get_theme_color("font_color"), Color.DARK_BLUE,
		"look: the launcher's own dialog takes an override's dialog styles, under a screen theme without them")
	styled.set_color("font_color", "OverlayTitle", Color.DARK_GREEN)
	launcher._screen.theme.set_color("font_color", "Button", Color.ORANGE)
	await process_frame
	eq([launcher._overlay_title.get_theme_color("font_color"), launcher._overlay_primary.get_theme_color("font_color")],
		[Color.DARK_GREEN, Color.ORANGE], "look: and follows a change to the override, or to the screen's theme")
	_close_launcher(launcher)
	config.theme_override = null
	DirAccess.remove_absolute("user://ci_look_screen.tscn")

	# The Builds dialog's rows: their variation declared without its base type is given
	# it; a theme without it is not given the launcher's.
	var rows := Theme.new()
	rows.set_font_size("font_size", "OverlayListButton", 29)
	var rows_looks: Theme = looks.with_look_variations(rows)
	eq([rows_looks.get_type_variation_base("OverlayListButton"), rows_looks.get_font_size("font_size", "OverlayListButton")],
		[&"Button", 29], "look: a row variation without its base type is given it, and keeps its items")
	check(not looks.with_look_variations(Theme.new()).get_type_list().has("OverlayListButton"),
		"look: a theme without one styles the rows as its other buttons")
	# Its line between the branches and the setting (#138), likewise.
	var divider_theme := Theme.new()
	divider_theme.set_constant("separation", "OverlayDivider", 3)
	var divider_looks: Theme = looks.with_look_variations(divider_theme)
	eq([divider_looks.get_type_variation_base("OverlayDivider"), divider_looks.get_constant("separation", "OverlayDivider")],
		[&"HSeparator", 3], "look: a divider variation without its base type is given it, and keeps its items")
	check(not looks.with_look_variations(Theme.new()).get_type_list().has("OverlayDivider"),
		"look: a theme without one draws the line as its HSeparator")
	var no_styles: Theme = looks.with_look_variations(rows, null)
	eq(no_styles.get_color("font_color", "OverlayTitle") if no_styles != null else Color.TRANSPARENT, own.get_color("font_color", "OverlayTitle"),
		"look: with no launcher theme to take them from, a game's hooks having cleared it, the bundled one's")

	# A change the game makes to its theme while the launcher shows, though both style
	# themselves from a copy of it.
	var live := Theme.new()
	live.set_color("font_color", "Button", Color.RED)
	config.theme_override = live
	launcher = _open_launcher()
	var added := Button.new()
	launcher.add_child(added)
	check(launcher.theme != live and launcher._screen.theme != live, "(premise) both styled from a copy")
	live.set_color("font_color", "Button", Color.GREEN)
	await process_frame
	eq([launcher._quit_button.get_theme_color("font_color"), added.get_theme_color("font_color")], [Color.GREEN, Color.GREEN],
		"look: a change the game makes to its theme reaches the screen, and what it added to the launcher")
	# Once for a burst of changes: each restyle copies the whole theme.
	var restyles := [0, 0]
	added.theme_changed.connect(func() -> void: restyles[0] += 1)
	launcher._quit_button.theme_changed.connect(func() -> void: restyles[1] += 1)
	for i in 200:
		live.set_color("font_color", "Button", Color(i / 200.0, 0, 0))
	await process_frame
	eq([restyles[0], added.get_theme_color("font_color")], [1, Color(199 / 200.0, 0, 0)],
		"look: a burst of changes to the game's theme restyles the launcher once")
	# Told twice: by the launcher's restyle, and by the screen's own.
	eq([restyles[1], launcher._quit_button.get_theme_color("font_color")], [2, Color(199 / 200.0, 0, 0)],
		"look: and the screen once")
	# The config letting go of it meanwhile: the launcher keeps the theme it opened with.
	config.theme_override = null
	live.set_color("font_color", "Button", Color.GREEN)
	await process_frame
	eq(added.get_theme_color("font_color"), Color.GREEN, "look: and keeps following it after the config lets go of it")
	config.theme_override = live
	# One still waiting when the launcher closes is dropped with it.
	live.set_color("font_color", "Button", Color.RED)
	_close_launcher(launcher)
	await process_frame
	live.set_color("font_color", "Button", Color.BLUE)
	check(live.changed.get_connections().is_empty(), "look: and the theme is let go of with the launcher")
	config.theme_override = saved[1]

	# The menu stays above the update bar however tall the bar grows: a small base
	# viewport, a status that wraps (#126).
	config.show_play = true
	config.show_quit = true
	config.extra_buttons = PackedStringArray()
	launcher = _open_launcher()
	var screen: Control = launcher._screen
	var menu: Control = screen.get("_menu_block")
	launcher.size = Vector2(1280, 720)
	await process_frame
	await process_frame
	var centred := menu.get_rect().get_center().y
	check(absf(centred - 360.0) < 1.0, "look: a centred menu clear of the bar stays centred")
	launcher.size = Vector2(960, 540)
	launcher._builds_button.show()
	launcher._status_label.text = "Downloading… 18.4 MB of 46.1 MB. " + "A status long enough to wrap onto several lines of the bar. ".repeat(4)
	for i in 4:
		await process_frame
	var bar_top: float = launcher._update_bar.get_global_rect().position.y
	check(launcher._status_label.get_line_count() > 2, "(premise) the status wraps")
	check(launcher._quit_button.get_global_rect().end.y <= bar_top - config.menu_separation + 0.5,
		"look: a menu that would reach into a taller bar is moved above it")
	check(menu.get_rect().position.y >= config.edge_margin - 0.5, "look: but never past the top margin")
	launcher._status_label.text = "Up to date."
	launcher.size = Vector2(1280, 720)
	for i in 4:
		await process_frame
	check(absf(menu.get_rect().get_center().y - centred) < 1.0, "look: and goes back once the bar is short again")

	# Nothing moves for a bar that is hidden.
	launcher.size = Vector2(960, 540)
	launcher._status_label.text = "Downloading… 18.4 MB of 46.1 MB. " + "A status long enough to wrap onto several lines of the bar. ".repeat(4)
	launcher._update_bar.hide()
	for i in 4:
		await process_frame
	check(absf(menu.get_rect().get_center().y - 270.0) < 1.0, "look: a hidden bar moves nothing")
	launcher._update_bar.show()
	for i in 4:
		await process_frame
	check(menu.get_rect().get_center().y < 269.0, "(premise) the bar shown again moves the menu")
	_close_launcher(launcher)

	# A block moved up out of the bar's way does not land on the other.
	config.title_h_align = 1
	config.title_v_align = 1
	config.menu_h_align = 1
	config.menu_v_align = 2
	for size: Vector2 in [Vector2(1280, 720), Vector2(960, 540)]:
		launcher = _open_launcher()
		launcher.size = size
		launcher._builds_button.show()
		launcher._status_label.text = "Downloading… 18.4 MB of 46.1 MB"
		for i in 4:
			await process_frame
		var title_rect: Rect2 = (launcher._screen.get("_title_block") as Control).get_global_rect()
		var menu_rect: Rect2 = (launcher._screen.get("_menu_block") as Control).get_global_rect()
		check(not title_rect.intersects(menu_rect), "look: at %s, the title and a menu moved above the bar do not overlap" % size)
		check(menu_rect.end.y <= launcher._update_bar.get_global_rect().position.y + 0.5, "look: at %s, and the menu is clear of the bar" % size)
		_close_launcher(launcher)

	# A bar that is not shown moves nothing: the menu stays at the bottom.
	config.show_update_bar = false
	launcher = _open_launcher()
	launcher.size = Vector2(1280, 720)
	for i in 4:
		await process_frame
	check(not launcher._update_bar.visible, "(premise) the bar is hidden")
	eq((launcher._screen.get("_menu_block") as Control).get_global_rect().end.y, 720.0 - config.edge_margin,
		"look: with the bar hidden, a bottom menu stays at the bottom")
	_close_launcher(launcher)
	config.show_update_bar = true

	config.check_on_launch = saved[0]
	config.show_play = saved[2]
	config.show_quit = saved[3]
	config.extra_buttons = saved[4]
	config.update_repo = saved[5]
	config.show_update_bar = saved[6]
	config.title_h_align = saved[7]
	config.title_v_align = saved[8]
	config.menu_h_align = saved[9]
	config.menu_v_align = saved[10]


func _test_builds_dialog() -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.update_repo, config.build_catalog_url, config.check_on_launch, config.show_update_bar,
		config.builds_install_latest]
	# The rows alone, as before #143, which _test_install_latest() adds to.
	config.builds_install_latest = false
	config.update_repo = REPO
	config.build_catalog_url = "https://example.invalid/catalog.json"
	config.check_on_launch = false
	config.show_update_bar = true
	_wipe_chosen()
	_bi.write_selection(_make_chosen("a"))
	check(_mount_chosen_from_clean(5), "(setup) chosen build a mounted")
	_us._launch_record = _us._mounted_record()
	_us._choice_awaits_restart = false
	_us._take_catalog(_catalog({
		"feature/a": [_cat_build("tag-a2", 8), _cat_build("tag-a", 3)],
		"main": [_cat_build("v6", 6), _cat_build("v5", 5), _cat_build("v4", 4), _cat_build("v2", 2)],
	}), false)

	# A chosen build that could not be started is said once, by the first launcher.
	_bi.selection_error = "The chosen build's content pack is missing."
	_us._selection_error_taken = false
	var first: Node = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	root.add_child(first)
	eq([first._overlay.visible, first._overlay_title.text], [true, "Chosen build not started"],
		"dialog: a chosen build that could not be started is said at launch")
	check(first._overlay_body.text.ends_with("The chosen build's content pack is missing."), "dialog: with BuildInfo's reason")
	eq(first.get_viewport().gui_get_focus_owner(), first._overlay_primary, "dialog: and holds the focus")
	root.remove_child(first)
	first.free()

	var launcher: Node = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	root.add_child(launcher)
	# Confirmations can be confirmed at once here; the delay itself is checked below.
	launcher._confirm_delay_msec = 0
	check(not launcher._overlay.visible, "dialog: said once, not each time the launcher opens")
	_bi.selection_error = ""
	var builds_button: Button = launcher._builds_button
	check(builds_button.visible, "dialog: the Builds button shows where builds can be chosen")
	eq(builds_button.text, "Builds", "dialog: and is named")

	# The confirmation reads the build's manifest; here, from this instead of the network.
	var inspection := {"result": {"ok": true, "size": 2048, "app_build": _bi.binary_version, "error": ""}}
	launcher._inspector = func(_build: Dictionary) -> Dictionary: return inspection["result"]

	builds_button.grab_focus()
	launcher._builds_fetch = {"ok": true, "cached": false, "error": ""}
	launcher._go_builds({"page": "branches"})
	check(launcher._overlay.visible and launcher._builds_showing, "dialog: the branch list opens")
	eq(launcher._overlay_title.text, "Builds", "dialog: titled")
	var d: String = _us.release_time_text("2026-12-01T00:00:00Z")
	var dn := d.replace(" ", "\u00a0")
	eq(_list_of(launcher), [["main  —  default\nv1.6\u00a0· " + dn, true], ["feature/a  —  running\nv1.8\u00a0· " + dn, true],
		["---", false], ["Kept on this device  —  up to 1 build", true]],
		"dialog: the branches, the default first, the running one marked, each with its newest build; then, set apart, the builds kept on the device")
	check(launcher._overlay_body.text.begins_with("Running v1.3 (build 3) from feature/a, pinned to it."),
		"dialog: says what runs now")
	eq([launcher._overlay_secondary.visible, launcher._overlay_secondary.text], [true, "Return to default build"],
		"dialog: with a choice running, the way back is offered")
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._overlay_list.get_child(0), "dialog: focus on the first branch")
	var width: float = launcher._overlay_dialog.custom_minimum_size.x
	check(width > 440.0, "dialog: wider than the other dialogs, for its list")
	var row: Button = launcher._overlay_list.get_child(0)
	eq([row.mouse_filter, row.theme_type_variation], [Control.MOUSE_FILTER_PASS, &"OverlayListButton"],
		"dialog: a swipe on a row reaches the scroll; rows are styled by the theme")
	var divider: Control = launcher._overlay_list.get_child(2)
	check(divider is HSeparator and divider.theme_type_variation == &"OverlayDivider"
		and divider.focus_mode == Control.FOCUS_NONE and divider.visible,
		"dialog: the setting is set apart by the theme's line, which is never focused")

	# A branch the catalog gives a title (#138): named by it, its name on the line under it.
	_us._take_catalog(_json({"schema": 1, "titles": {"feature/a": "Feature A"}, "branches": {
		"feature/a": [_cat_build("tag-a2", 8), _cat_build("tag-a", 3)],
		"main": [_cat_build("v6", 6), _cat_build("v5", 5), _cat_build("v4", 4), _cat_build("v2", 2)],
	}}), false)
	launcher._go_builds({"page": "branches"})
	eq(_list_of(launcher)[1], ["Feature A  —  running\nfeature/a\u00a0· v1.8\u00a0· " + dn, true],
		"dialog: a titled branch is listed by its title, with its name under it")
	(launcher._overlay_list.get_child(1) as Button).pressed.emit()
	eq(launcher._overlay_title.text, "Feature A", "dialog: its page is titled by it")
	check(launcher._overlay_body.text.begins_with("Branch feature/a.\n\n"), "dialog: and says its name first")
	eq(_list_of(launcher)[0], ["Follow the latest on feature/a", true], "dialog: what acts on it names the branch")
	# Turned off, the rows read as before launcher 2.20.0: a titled branch still says its name.
	config.builds_show_newest = false
	config.builds_local_time = false
	launcher._go_builds({"page": "builds", "branch": "feature/a"})
	eq(_list_of(launcher)[1], ["v1.8 (build 8)  ·  2026-12-01  —  latest", true], "dialog: off, a build's date is the catalog's")
	launcher._go_builds({"page": "branches"})
	eq(_list_of(launcher), [["main  —  default", true], ["Feature A  —  running\nfeature/a", true], ["---", false],
		["Kept on this device  —  up to 1 build", true]], "dialog: off, the branches say no build")
	config.builds_divider = false
	launcher._go_builds({"page": "branches"})
	eq(_list_of(launcher), [["main  —  default", true], ["Feature A  —  running\nfeature/a", true],
		["Kept on this device  —  up to 1 build", true]], "dialog: and with builds_divider off, no line")
	config.builds_divider = true
	config.builds_show_newest = true
	config.builds_local_time = true
	launcher._go_builds({"page": "branches"})
	# Said again in another language, focus on the setting past the line stays there.
	(launcher._overlay_list.get_child(3) as Button).grab_focus()
	launcher._resaying = true
	launcher._overlay_resay.call()
	launcher._resaying = false
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._overlay_list.get_child(3),
		"dialog: a language change keeps focus on the setting, past the line")
	_us._take_catalog(_catalog({
		"feature/a": [_cat_build("tag-a2", 8), _cat_build("tag-a", 3)],
		"main": [_cat_build("v6", 6), _cat_build("v5", 5), _cat_build("v4", 4), _cat_build("v2", 2)],
	}), false)
	launcher._go_builds({"page": "branches"})

	(launcher._overlay_list.get_child(1) as Button).pressed.emit()
	eq(launcher._overlay_title.text, "feature/a", "dialog: a branch opens on its builds")
	eq(_list_of(launcher), [
		["Follow the latest on feature/a", true],
		["v1.8 (build 8)  ·  " + d + "  —  latest", true],
		["v1.3 (build 3)  ·  " + d + "  —  running, pinned", false],
	], "dialog: following first, then the builds newest first; the pinned running one cannot be chosen again")
	eq(launcher._overlay_secondary.text, "Back", "dialog: a branch's page goes back")

	# Said again in another language: the same page, focus where it was.
	(launcher._overlay_list.get_child(1) as Button).grab_focus()
	launcher._resaying = true
	launcher._overlay_resay.call()
	launcher._resaying = false
	eq(launcher._overlay_title.text, "feature/a", "dialog: a language change says the same page")
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._overlay_list.get_child(1), "dialog: and keeps focus in the list")

	(launcher._overlay_list.get_child(1) as Button).pressed.emit()
	eq(launcher._overlay_title.text, "Switch to v1.8 (build 8)?", "dialog: choosing a build asks first")
	check(launcher._overlay_body.text.contains("Its content, 2.0 KB, is downloaded and checked"),
		"dialog: says what it downloads, read from the build's manifest")
	check(launcher._overlay_body.text.contains("Your saves are not touched."), "dialog: and that saves are kept")
	check(not launcher._overlay_body.text.contains("older than"), "dialog: a newer build carries no warning")
	eq(launcher._overlay_list.get_child_count(), 0, "dialog: the confirmation lists nothing")
	eq([launcher._overlay_primary.text, launcher._overlay_secondary.text], ["Switch", "Back"], "dialog: switch, or go back")
	eq(launcher._overlay_dialog.custom_minimum_size.x, width, "dialog: every page as wide, so Back stays put")

	# What the manifest says changes what is offered.
	inspection["result"] = {"ok": true, "size": 0, "app_build": _bi.binary_version + 1, "error": ""}
	launcher._go_builds({"page": "confirm", "kind": "pin", "branch": "feature/a", "build": _us.catalog_branches[1]["builds"][0], "row": "tag-a2"})
	eq([launcher._overlay_title.text, launcher._overlay_primary.text], ["Another app build needed", "Open release page"],
		"dialog: a build for another app build is not offered, but its release page is")
	check(launcher._overlay_body.text.begins_with("v1.8 (build 8) needs app build %d" % (_bi.binary_version + 1)), "dialog: and says why")
	# Unless this app can install that app build (#137): then it is one confirmation away.
	inspection["result"] = {"ok": true, "size": 4096, "app_build": _bi.binary_version + 1, "app_switch": true, "error": ""}
	launcher._go_builds({"page": "confirm", "kind": "pin", "branch": "feature/a", "build": _us.catalog_branches[1]["builds"][0], "row": "tag-a2"})
	eq([launcher._overlay_title.text, launcher._overlay_primary.text], ["Switch to v1.8 (build 8)?", "Switch"],
		"dialog: a build whose app build this app can install is offered")
	check(launcher._overlay_body.text.contains(("It needs app build %d, and this is app build %d. The app, 4.0 KB, is downloaded and "
		+ "checked, then it replaces this one and the game restarts on it.") % [_bi.binary_version + 1, _bi.binary_version]),
		"dialog: it says the app build is downloaded and replaces this one: " + launcher._overlay_body.text)
	check(launcher._overlay_body.text.contains("It is not pinned"), "dialog: and that it is not pinned, but updates as its app does")
	check(launcher._overlay_body.text.contains("It is the feature/a app, which keeps its own saves and settings."),
		"dialog: and that a branch's app keeps saves of its own")
	check(not launcher._overlay_body.text.contains("Your saves are not touched."), "dialog: (which is what it says of saves)")
	eq(launcher._overlay_action.get_bound_arguments().back(), _bi.binary_version + 1,
		"dialog: its Switch installs the app build it names, and no other")
	var v5: Dictionary = _us.catalog_branches[0]["builds"][1]
	launcher._go_builds({"page": "confirm", "kind": "pin", "branch": "main", "build": v5, "row": str(v5["tag"])})
	check(launcher._overlay_body.text.contains("then it replaces this one") and not launcher._overlay_body.text.contains("keeps its own saves"),
		"dialog: a build of the app's own stream comes with this app")
	inspection["result"] = {"ok": false, "size": 0, "app_build": 0, "error": "The connection timed out."}
	launcher._go_builds({"page": "confirm", "kind": "pin", "branch": "feature/a", "build": _us.catalog_branches[1]["builds"][0], "row": "tag-a2"})
	check(launcher._overlay_body.text.contains("This build could not be checked: The connection timed out."),
		"dialog: a manifest that could not be read is said")
	eq(launcher._overlay_primary.text, "Switch", "dialog: and the switch, which reads it again, is still offered")
	eq(launcher._overlay_action.get_bound_arguments().back(), -1, "dialog: (and installs no app build, unsaid)")
	launcher._go_builds({"page": "confirm", "kind": "pin", "branch": "feature/a", "build": _us.catalog_branches[1]["builds"][0], "row": "tag-a2", "inspect": {}})
	check(launcher._overlay_body.text.contains("Checking this build…"), "dialog: while it is read")
	check(launcher._overlay_primary.disabled, "dialog: and it cannot be confirmed until it is")
	var a8: Dictionary = _us.catalog_branches[1]["builds"][0]
	inspection["result"] = {"ok": false, "refused": true, "size": 0, "app_build": 0,
		"error": "v1.8 (build 8) has been removed from the releases."}
	launcher._go_builds({"page": "confirm", "kind": "pin", "branch": "feature/a", "build": a8, "row": str(a8["tag"])})
	eq([launcher._overlay_title.text, launcher._overlay_primary.text, launcher._overlay_secondary.visible, launcher._overlay_primary.disabled],
		["Build not available", "Back", false, false], "dialog: a build its manifest rules out is not offered")
	eq(launcher._overlay_body.text, "v1.8 (build 8) has been removed from the releases.", "dialog: and says why")
	launcher._on_overlay_primary()
	eq([launcher._overlay_title.text, launcher.get_viewport().gui_get_focus_owner()], ["feature/a", launcher._overlay_list.get_child(1)],
		"dialog: its Back goes back to the build's row")

	# A followed branch's new app build, another app's, is never installed unsaid (#137), even
	# with no notes to read.
	launcher._hide_overlay()
	var quiet := _build_manifest(9, _bi.binary_version + 1, "ab".repeat(32))
	quiet["changelog"] = []
	var exe_name := "game." + Engine.get_architecture_name()
	(quiet["artifacts"] as Dictionary)["binary"] = {_bi.platform_key(): {"file": exe_name, "url": DOWNLOADS + "tag-a9/" + exe_name,
		"sha256": "ef".repeat(32), "size": 3072, "files": []}}
	var quiet_serial := _start_check()
	_us._settle_chosen_offer(quiet_serial, {"branch": "feature/a", "build": _us._catalog_build(_json(_cat_build("tag-a9", 9)), DOWNLOADS),
		"follow": true, "offer": true}, _ok(quiet))
	eq(_us.state, _us.State.BINARY_READY, "(setup) another app's build offered")
	await launcher._prompt_update()
	eq([launcher._overlay_open, launcher._overlay_title.text, launcher._overlay_primary.text], [true, "What's new in v1.9", "Update now"],
		"prompt: another app's build is asked about, with no notes")
	check(launcher._overlay_body.text.begins_with("Build on feature/a · 3.0 KB\n\nIt is the feature/a app, which keeps its own saves"),
		"prompt: and says whose app it is: " + launcher._overlay_body.text)
	eq(launcher._install_handoff_text(true), "Confirm the install in the system installer. It installs the feature/a app beside this one: "
		+ "open it once the install finishes to play that build.", "handoff: on Android, another app is opened by the player")
	check(launcher._install_handoff_text(false).begins_with("Confirm the update in the system installer."),
		"handoff: elsewhere it replaces this one")
	launcher._hide_overlay()
	_us._clear_pending()
	check(launcher._install_handoff_text(true).begins_with("Confirm the update in the system installer."), "handoff: an update reopens the game")
	_us._finish(_us.State.IDLE, "")

	# The answer arriving later: a button that would now open a browser hands focus to Back.
	launcher._inspector = func(_build: Dictionary) -> Dictionary:
		await process_frame
		return {"ok": true, "size": 0, "app_build": _bi.binary_version + 1, "error": ""}
	launcher._go_builds({"page": "confirm", "kind": "pin", "branch": "feature/a", "build": a8, "row": str(a8["tag"])})
	eq([launcher._overlay_body.text.contains("Checking this build…"), launcher.get_viewport().gui_get_focus_owner()],
		[true, launcher._overlay_primary], "dialog: (while it is checked, focus is on its button)")
	await process_frame
	await process_frame
	eq([launcher._overlay_title.text, launcher.get_viewport().gui_get_focus_owner()],
		["Another app build needed", launcher._overlay_secondary], "dialog: once that button opens a browser, focus is on Back")
	launcher._overlay_back.call()
	eq(launcher._overlay_title.text, "feature/a", "dialog: (and Back goes back to the branch)")

	# That page is a new page: its button waits too, on a delay of its own.
	launcher._confirm_delay_msec = 500
	launcher._go_builds({"page": "confirm", "kind": "pin", "branch": "feature/a", "build": a8, "row": str(a8["tag"])})
	var first_token: int = launcher._builds_view["arm_token"]
	await process_frame
	await process_frame
	var other_page: Dictionary = launcher._builds_view
	eq([launcher._overlay_title.text, launcher._overlay_primary.disabled], ["Another app build needed", true],
		"dialog: the release page's button is off for a moment too")
	launcher._arm_confirm(other_page, first_token)
	check(launcher._overlay_primary.disabled, "dialog: (the Switch page's own timer does not end that moment)")
	launcher._arm_confirm(other_page, int(other_page["arm_token"]))
	check(not launcher._overlay_primary.disabled, "dialog: its own does")
	launcher._confirm_delay_msec = 0

	# An answer for a launcher gone from the screen is kept, and not said.
	launcher._go_builds({"page": "confirm", "kind": "pin", "branch": "feature/a", "build": a8, "row": str(a8["tag"])})
	var away: Dictionary = launcher._builds_view
	root.remove_child(launcher)
	await process_frame
	await process_frame
	root.add_child(launcher)
	check(not (away["inspect"] as Dictionary).is_empty(), "dialog: an answer that came while the launcher was away is kept")
	launcher._inspector = func(_build: Dictionary) -> Dictionary: return inspection["result"]
	launcher._go_builds({"page": "builds", "branch": "feature/a", "focus": str(a8["tag"])})

	# A double-click on a row: its second click lands where the confirmation's button is.
	inspection["result"] = {"ok": true, "size": 2048, "app_build": _bi.binary_version, "error": ""}
	launcher._confirm_delay_msec = 500
	(launcher._overlay_list.get_child(1) as Button).pressed.emit()
	var opened: Dictionary = launcher._builds_view
	check(launcher._overlay_primary.disabled, "dialog: a confirmation cannot be confirmed the moment it opens")
	var state_before: int = _us.state
	launcher._on_overlay_primary()
	eq([launcher._overlay.visible, launcher._overlay_title.text, _us.state], [true, "Switch to v1.8 (build 8)?", state_before],
		"dialog: a press then does nothing")
	launcher._arm_confirm(opened, int(opened["arm_token"]))
	eq([launcher._overlay_primary.disabled, launcher.get_viewport().gui_get_focus_owner()], [false, launcher._overlay_primary],
		"dialog: a moment later it can, with focus where it was")
	launcher._confirm_delay_msec = 0

	# The running build, pinned where it is followed.
	var a3: Dictionary = _us.catalog_branches[1]["builds"][1]
	launcher._go_builds({"page": "confirm", "kind": "pin", "branch": "feature/a", "build": a3, "row": str(a3["tag"])})
	eq([launcher._overlay_title.text, launcher._overlay_primary.text], ["Pin v1.3 (build 3)?", "Pin"], "dialog: pinning the running build says so")
	check(launcher._overlay_body.text.contains("nothing is downloaded") and not launcher._overlay_body.text.contains("Builds button"),
		"dialog: with nothing to download, and a Builds button it plainly has")
	check(not launcher._overlay_body.text.contains("older than"), "dialog: nor saves it may not read: it runs already")

	# The version stamp follows a pin or follow of the running build.
	var follows: bool = _bi.selection_follows_latest
	_bi.selection_follows_latest = not follows
	launcher._refresh_update_ui()
	eq(launcher._version_label.text, _us.display_version(), "dialog: the version stamp says what runs now")
	_bi.selection_follows_latest = follows
	launcher._refresh_update_ui()

	# A row before the focused one gone when the page is said again: focus stays on its row.
	launcher._go_builds({"page": "builds", "branch": "feature/a"})
	(launcher._overlay_list.get_child(2) as Button).grab_focus()
	var all_builds: Array = _us.catalog_branches[1]["builds"]
	_us.catalog_branches[1]["builds"] = [all_builds[1]]
	launcher._resaying = true
	launcher._overlay_resay.call()
	launcher._resaying = false
	eq((launcher.get_viewport().gui_get_focus_owner() as Button).text.begins_with("v1.3 (build 3)"), true,
		"dialog: a row gone before it leaves focus on the same row")
	_us.catalog_branches[1]["builds"] = all_builds

	# A row gone from the list when the page is said again: focus on the nearest one.
	launcher._go_builds({"page": "builds", "branch": "feature/a"})
	(launcher._overlay_list.get_child(2) as Button).grab_focus()
	var kept_builds: Array = _us.catalog_branches[1]["builds"]
	_us.catalog_branches[1]["builds"] = [kept_builds[0]]
	launcher._resaying = true
	launcher._overlay_resay.call()
	launcher._resaying = false
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._overlay_list.get_child(1), "dialog: a row gone leaves focus on the nearest")
	_us.catalog_branches[1]["builds"] = kept_builds
	(launcher._overlay_list.get_child(1) as Button).pressed.emit()

	# Back goes up a page at a time, to the row it came from; ui_cancel does as Back.
	launcher._overlay_back.call()
	eq(launcher._overlay_title.text, "feature/a", "dialog: back from the confirmation, to the branch")
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._overlay_list.get_child(1), "dialog: on the build it was opened from")
	var cancel := InputEventAction.new()
	cancel.action = &"ui_cancel"
	cancel.pressed = true
	launcher._unhandled_input(cancel)
	eq(launcher._overlay_title.text, "Builds", "dialog: ui_cancel goes back to the branches")
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._overlay_list.get_child(1), "dialog: on the branch it was opened from")

	launcher._go_builds({"page": "builds", "branch": "main"})
	eq(_list_of(launcher), [
		["Follow the latest on main", true],
		["v1.6 (build 6)  ·  " + d + "  —  latest", true],
		["v1.5 (build 5)  ·  " + d, true],
		["v1.4 (build 4)  ·  " + d, true],
		["v1.2 (build 2)  ·  " + d, true],
	], "dialog: the own branch; following it is the way back")
	(launcher._overlay_list.get_child(2) as Button).pressed.emit()
	check(not launcher._overlay_body.text.contains("older than"), "dialog: the build the app was installed with is not older")
	launcher._go_builds({"page": "builds", "branch": "main"})
	(launcher._overlay_list.get_child(3) as Button).pressed.emit()
	check(launcher._overlay_body.text.contains("older than the one this app was installed with. Your saves"),
		"dialog: a build below the app's own warns about saves")
	check(launcher._overlay_body.text.contains("may have no Builds button"), "dialog: and about a way back")
	launcher._go_builds({"page": "builds", "branch": "main"})
	(launcher._overlay_list.get_child(4) as Button).pressed.emit()
	check(launcher._overlay_body.text.contains("older than the one running now"), "dialog: a build below the running one says so")
	launcher._go_builds({"page": "builds", "branch": "feature/a"})
	(launcher._overlay_list.get_child(0) as Button).pressed.emit()
	eq([launcher._overlay_title.text, launcher._overlay_primary.text], ["Follow feature/a?", "Follow"],
		"dialog: following is confirmed as following")
	launcher._go_builds({"page": "builds", "branch": "main"})
	(launcher._overlay_list.get_child(0) as Button).pressed.emit()
	eq([launcher._overlay_title.text, launcher._overlay_primary.text], ["Return to the default build?", "Return"],
		"dialog: following the own branch is returning to the default build")
	launcher._overlay_back.call()
	eq([launcher._overlay_title.text, launcher.get_viewport().gui_get_focus_owner()], ["main", launcher._overlay_list.get_child(0)],
		"dialog: and Back goes to the branch it came from")
	launcher._go_builds({"page": "branches"})
	launcher._overlay_secondary.pressed.emit()
	launcher._overlay_back.call()
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._overlay_secondary, "dialog: back from returning, to its button")

	# Returning to a default build older than the chosen one running.
	var running_content: int = _bi.content_version
	_bi.content_version = 9
	launcher._go_builds({"page": "confirm", "kind": "return", "from": "branches"})
	check(launcher._overlay_body.text.contains("The default build is older than the one running now."),
		"dialog: returning to an older default build warns about saves")
	_bi.content_version = running_content

	# Returning: the restart prompt says what it is for.
	launcher._go_builds({"page": "confirm", "kind": "return", "from": "branches"})
	launcher._on_overlay_primary()
	eq(_us.state, _us.State.RESTART_REQUIRED, "dialog: returning waits for a restart")
	eq(launcher._overlay_title.text, "Default build ready", "dialog: the restart prompt says what it is for")
	check(not launcher._builds_showing and launcher._overlay_list.get_child_count() == 0,
		"dialog: another dialog leaves no list behind")
	eq(launcher._overlay_dialog.custom_minimum_size.x, launcher._overlay_width, "dialog: nor its width")
	launcher._go_builds({"page": "branches"})
	check(not launcher._overlay_secondary.visible, "dialog: a return already due is not offered again")
	check(launcher._overlay_body.text.contains("After a restart: the default build."), "dialog: it is said instead")

	# A branch build whose branch the catalog has dropped (#132): the catalog's branches only,
	# and Return to default build follows the game's default branch.
	_us._choice_awaits_restart = false
	_wipe_chosen()
	_mount_chosen_from_clean(5)
	_us._launch_record = {}
	var saved_branch: String = _bi.release_branch
	_bi.release_branch = "feature-old"
	_us._take_catalog(_catalog({"dev": [_cat_build("d1", 7)], "main": [_cat_build("v6", 6), _cat_build("v5", 5)]}), false)
	inspection["result"] = {"ok": true, "size": 2048, "app_build": _bi.binary_version, "error": ""}
	launcher._go_builds({"page": "branches"})
	eq(_list_of(launcher), [["main  —  default\nv1.6\u00a0· " + dn, true], ["dev\nv1.7\u00a0· " + dn, true], ["---", false],
		["Kept on this device  —  up to 1 build", true]], "dialog: a branch build lists the catalog's branches only")
	check(launcher._overlay_body.text.begins_with(
		"Running build 5 from feature-old, following its latest build. feature-old is not in the build catalog."),
		"dialog: and says its own branch runs, gone from the catalog")
	eq([launcher._overlay_secondary.visible, launcher._overlay_secondary.text], [true, "Return to default build"],
		"dialog: the way back is offered")
	launcher._overlay_secondary.pressed.emit()
	eq([launcher._overlay_title.text, launcher._overlay_primary.text], ["Return to the default build?", "Return"],
		"dialog: returning is confirmed as returning")
	check(launcher._overlay_body.text.begins_with("The game follows main, the default branch: it runs v1.6 (build 6), the latest build there"),
		"dialog: by following the default branch")
	check(launcher._overlay_body.text.contains("Its content, 2.0 KB, is downloaded and checked"),
		"dialog: downloaded as any build is, read from its manifest first")
	launcher._overlay_back.call()
	eq([launcher._overlay_title.text, launcher.get_viewport().gui_get_focus_owner()], ["Builds", launcher._overlay_secondary],
		"dialog: Back goes back to its button")
	launcher._go_builds({"page": "builds", "branch": "main"})
	eq(launcher._overlay_body.text.contains("updates to by itself"), false, "dialog: the default branch is a branch like another here")
	(launcher._overlay_list.get_child(0) as Button).pressed.emit()
	eq(launcher._overlay_title.text, "Follow main?", "dialog: and following it from its page is following it")
	_us._take_catalog(_catalog({"dev": [_cat_build("d1", 7)]}), false)
	launcher._go_builds({"page": "branches"})
	check(not launcher._overlay_secondary.visible, "dialog: with no default branch in the catalog, no way back is offered")
	check(launcher._overlay_body.text.contains("The build catalog has no build of main, the default branch, to return to."),
		"dialog: and it says why")
	# Its own branch, listed, while a build of dev runs: following it is going back to the
	# app's own stream, and said so, not as a return to the default build.
	var on_dev := _make_chosen("dv")
	on_dev["branch"] = "dev"
	on_dev["tag"] = "d1"
	_bi.write_selection(on_dev)
	check(_mount_chosen_from_clean(5), "(setup) dev's build mounted")
	_us._launch_record = _us._mounted_record()
	_us._take_catalog(_catalog({"dev": [_cat_build("d1", 7)], "feature-old": [_cat_build("f2", 8)], "main": [_cat_build("v6", 6)]}), false)
	launcher._go_builds({"page": "builds", "branch": "feature-old"})
	check(launcher._overlay_body.text.begins_with("The builds this app updates to by itself."),
		"dialog: a branch build's own branch is its own stream")
	(launcher._overlay_list.get_child(0) as Button).pressed.emit()
	eq([launcher._overlay_title.text, launcher._overlay_primary.text], ["Follow feature-old?", "Follow"],
		"dialog: following it goes back to that stream")
	check(launcher._overlay_body.text.begins_with("The game goes back to the builds this app updates to by itself"),
		"dialog: and says so")
	# Pressed as the player presses it: a switch to the default branch would be the wrong way.
	launcher._on_overlay_primary()
	var pressed := [_us._switching, _us.pending_switch(), FileAccess.file_exists(_bi.SELECTION_PATH)]
	if _us.is_busy():
		_us.cancel()
	eq(pressed, [false, "return", false], "dialog: pressing Follow on it ends the choice, with no switch")
	launcher._prompt_restart()
	eq([launcher._overlay_title.text, launcher._overlay_body.text.begins_with("The game runs this app's own build again")],
		["Build ready", true], "dialog: the restart prompt names the app's own build, not the default")
	launcher._hide_overlay()
	launcher._go_builds({"page": "branches"})
	check(launcher._overlay_body.text.contains("After a restart: this app's own build."),
		"dialog: a return due is to the app's own build, not the default")
	_us._choice_awaits_restart = false
	_wipe_chosen()
	_mount_chosen_from_clean(5)
	_us._launch_record = {}
	_bi.release_branch = saved_branch
	# A release app's own stream updates without the catalog: one without main is not alarming.
	launcher._go_builds({"page": "branches"})
	check(launcher._overlay_body.text.begins_with("Running build 5 from main, following its latest build.")
		and not launcher._overlay_body.text.contains("not in the build catalog"),
		"dialog: a release app running its own stream says nothing of main missing from the catalog")
	_us._take_catalog(_catalog({
		"feature/a": [_cat_build("tag-a2", 8), _cat_build("tag-a", 3)],
		"main": [_cat_build("v6", 6), _cat_build("v5", 5), _cat_build("v4", 4), _cat_build("v2", 2)],
	}), false)

	# The builds kept on the device (#133): the last row of the branch list, and a page.
	launcher._builds_fetch = {"ok": true, "cached": false, "error": ""}
	launcher._go_builds({"page": "branches"})
	var last: int = launcher._overlay_list.get_child_count() - 1
	(launcher._overlay_list.get_child(last) as Button).pressed.emit()
	eq(launcher._overlay_title.text, "Kept builds", "kept: a page of its own")
	check(launcher._overlay_body.text.contains("None is kept now."), "kept: says what is kept now")
	check(launcher._overlay_body.text.contains("A lower limit frees the space at the next launch. Your saves are not touched."),
		"kept: and when a lower limit frees space")
	eq(_list_of(launcher), [["Keep none", true], ["Keep 1 build  —  current", false], ["Keep 2 builds", true],
		["Keep 3 builds", true], ["Keep 5 builds", true], ["Keep 10 builds", true]], "kept: the limits, the one in force marked")
	# A double-click on its row: the second click must not land on a limit.
	launcher._confirm_delay_msec = 500
	launcher._go_builds({"page": "kept"})
	var kept_view: Dictionary = launcher._builds_view
	eq(_list_of(launcher).map(func(r: Array) -> bool: return r[1]), [false, false, false, false, false, false],
		"kept: no limit can be pressed the moment the page opens")
	launcher._arm_confirm(kept_view, int(kept_view["arm_token"]))
	eq(_list_of(launcher).map(func(r: Array) -> bool: return r[1]), [true, false, true, true, true, true],
		"kept: a moment later they can, but the one in force")
	launcher._confirm_delay_msec = 0
	launcher._go_builds({"page": "kept"})
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._overlay_list.get_child(1), "kept: focus on the one in force")
	(launcher._overlay_list.get_child(2) as Button).pressed.emit()
	eq(_us.kept_builds_limit(), 2, "kept: a press sets the player's limit")
	eq([launcher._overlay_title.text, _list_of(launcher)[1], _list_of(launcher)[2]],
		["Kept builds", ["Keep 1 build", true], ["Keep 2 builds  —  current", false]], "kept: and the page says so")
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._overlay_list.get_child(2), "kept: focus stays on it")
	launcher._overlay_secondary.pressed.emit()
	eq(launcher._overlay_title.text, "Builds", "kept: Back goes to the branch list")
	last = launcher._overlay_list.get_child_count() - 1
	eq(launcher.get_viewport().gui_get_focus_owner(), launcher._overlay_list.get_child(last), "kept: onto its row")
	eq(_list_of(launcher)[last], ["Kept on this device  —  up to 2 builds", true], "kept: which reads the new limit")
	# A limit the game set that the dialog does not offer is listed in its place; a build
	# kept is counted, with the space it takes.
	_us.set_kept_builds_limit(0)
	eq(_list_of(launcher)[last][0], "Kept on this device  —  up to 2 builds", "(setup) the row as it was said")
	launcher._go_builds({"page": "branches"})
	eq(_list_of(launcher)[last][0], "Kept on this device  —  none", "kept: none")
	DirAccess.remove_absolute(_bi.KEPT_BUILDS_PATH)
	var kept_pack := _make_chosen("k")
	_write_text(_bi.KEPT_BUILDS_PATH, JSON.stringify({"builds": [{"dir": _build_dir("k").get_file(), "tag": "tag-k",
		"binary_version": _bi.binary_version, "size": 2048}]}))
	_us._kept = null
	config.kept_builds = 4
	launcher._go_builds({"page": "kept"})
	eq(_list_of(launcher).map(func(r: Array) -> String: return r[0]), ["Keep none", "Keep 1 build", "Keep 2 builds",
		"Keep 3 builds", "Keep 4 builds  —  current", "Keep 5 builds", "Keep 10 builds"], "kept: the game's 4, among the others")
	check(launcher._overlay_body.text.contains("Kept now: 1 build, 2.0 KB."), "kept: what is kept now, and its size")
	config.kept_builds = 1
	DirAccess.remove_absolute(_bi.KEPT_BUILDS_PATH)
	_remove_tree(str(kept_pack["pack_path"]).get_base_dir())
	_us._kept = null
	# A build on the device already: checked, and downloaded only should the check fail.
	var read_before: Dictionary = inspection["result"]
	inspection["result"] = {"ok": true, "refused": false, "size": 2048, "on_device": true,
		"app_build": _bi.binary_version, "error": ""}
	var near: Dictionary = _us.catalog_branches[1]["builds"][0]
	launcher._go_builds({"page": "confirm", "kind": "pin", "branch": "feature/a", "build": near, "row": str(near["tag"])})
	check(launcher._overlay_body.text.contains("It is on this device already: it is checked, then the game restarts to run it. Should the check fail, it is downloaded again."),
		"kept: a build on the device says so before the switch")
	check(not launcher._overlay_body.text.contains("is downloaded and checked"), "kept: and not that it is downloaded")
	inspection["result"] = read_before

	# Nothing to list.
	launcher._builds_fetch = {"ok": false, "cached": false, "error": "The build catalog was not found."}
	launcher._go_builds({"page": "branches"})
	eq(_list_of(launcher), [["Kept on this device  —  up to 1 build", true]],
		"dialog: no catalog, no branches; the builds kept on the device still")
	check(launcher._overlay_body.text.begins_with("The list of builds could not be loaded: The build catalog was not found."),
		"dialog: and says why")
	launcher._unhandled_input(cancel)
	check(not launcher._overlay.visible and not launcher._builds_showing, "dialog: ui_cancel closes it from the branches")
	eq(launcher.get_viewport().gui_get_focus_owner(), builds_button, "dialog: focus goes back to the Builds button")
	check(not launcher._overlay_back.is_valid() and not launcher._overlay_secondary_action.is_valid(),
		"dialog: closing forgets its pages")
	launcher._unhandled_input(cancel)
	check(not launcher._overlay.visible, "dialog: ui_cancel with no dialog open does nothing")

	# A long branch name wraps in the title rather than widening the dialog off screen.
	launcher.size = Vector2(1280, 720)
	launcher._go_builds({"page": "builds", "branch": "feature/" + "very-long-branch-name-".repeat(6)})
	check(launcher._overlay_title.autowrap_mode != TextServer.AUTOWRAP_OFF, "dialog: titles wrap")
	launcher._hide_overlay()

	# Where builds cannot be chosen, there is no button.
	config.build_catalog_url = ""
	launcher._refresh_update_ui()
	check(not builds_button.visible, "dialog: no catalog configured, no Builds button")

	root.remove_child(launcher)
	launcher.free()
	config.update_repo = saved[0]
	config.build_catalog_url = saved[1]
	config.check_on_launch = saved[2]
	config.show_update_bar = saved[3]
	config.builds_install_latest = saved[4]
	_us._choice_awaits_restart = false
	_us._launch_record = {}
	_us.catalog_branches = []
	_wipe_chosen()
	_mount_chosen_from_clean(5)
	_us._finish(_us.State.IDLE, "")


# ---------------------------------------------------------------------------
# The running launcher's version (#43, #44)
# ---------------------------------------------------------------------------

const VERSION_SCRIPT := "res://addons/launcher/launcher_version.gd"
const REPORT_PATH := "user://ci_launcher_version.json"
## The hooks a content update of these tests brings: they say what its launcher shows and
## sends, and quit.
const REPORTING_HOOKS := """extends Node

func _launcher_opening(launcher: Control) -> void:
	# No check of the game's real releases, from a test.
	BuildInfo.config.check_on_launch = false
	_report.call_deferred(launcher)

func _report(launcher: Control) -> void:
	# As launcher.gd waits before its first check: the first frame's delta is the whole
	# start, and a slow game's would use up the request's timeout.
	await get_tree().create_timer(0.4, true, false, true).timeout
	await UpdateService._request("%s", "", false)
	var file := FileAccess.open("%s", FileAccess.WRITE)
	file.store_string(JSON.stringify({
		"content": BuildInfo.content_version,
		"stamp": launcher._version_label.text,
		"app_stamp": BuildInfo.display_version(),
		"app": (load("%s") as Script).get_script_constant_map()["VERSION"],
		"constant": UpdateService.USER_AGENT,
	}))
	file.close()
	get_tree().quit()
"""


## Answers the next request [param server] gets, and returns its User-Agent headers, or
## none when no request came.
func _user_agents_sent(server: TCPServer, msec: int) -> Array:
	if not await _wait_until(server.is_connection_available, msec):
		return []
	var peer := server.take_connection()
	var got: Array[String] = [""]
	await _wait_until(func() -> bool:
		peer.poll()
		if peer.get_available_bytes() > 0:
			got[0] += peer.get_utf8_string(peer.get_available_bytes())
		return got[0].contains("\r\n\r\n"), 5000)
	peer.put_data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}".to_utf8_buffer())
	return Array(got[0].split("\r\n")).filter(func(line: String) -> bool: return line.to_lower().begins_with("user-agent:"))


## False once a start of _run_with_update() reported nothing: the next ones would not either,
## and each would take all the time it is given.
var _starts_report := true


## Starts the launcher as a player does, in a process of its own, with a content update
## staged that holds [param version_source] as its launcher_version.gd. Returns what its
## REPORTING_HOOKS wrote, under "sent" the User-Agent headers of the request they made, and
## under "errors" the script errors it logged, each as the line that says where it was.
## A start gets as long as check_boot.sh gives one: a game's own autoloads can be slow.
func _run_with_update(version_source: String, server: TCPServer) -> Dictionary:
	if not _starts_report:
		check(false, "(setup) the launcher started with a content update: not tried again")
		return {}
	var seconds := int(OS.get_environment("BOOT_TIMEOUT"))
	if seconds <= 0:
		seconds = 120
	_wipe()
	if FileAccess.file_exists(REPORT_PATH):
		DirAccess.remove_absolute(REPORT_PATH)
	DirAccess.make_dir_recursive_absolute(_bi.CONTENT_DIR)
	# What that process will be built as: these tests change this one's BuildInfo.
	var built: Dictionary = (load("res://build_version.gd") as Script).get_script_constant_map()
	var content := int(built["CONTENT_VERSION"]) + 1
	var pack: String = _bi.CONTENT_DIR.path_join("content-%d.pck" % content)
	var url := "http://127.0.0.1:%d/" % server.get_local_port()
	_write_text("user://marker-version.gd", version_source)
	_write_text("user://marker-hooks.gd", REPORTING_HOOKS % [url, REPORT_PATH, VERSION_SCRIPT])
	var packer := PCKPacker.new()
	packer.pck_start(pack)
	packer.add_file(VERSION_SCRIPT, ProjectSettings.globalize_path("user://marker-version.gd"))
	packer.add_file("res://launcher_hooks.gd", ProjectSettings.globalize_path("user://marker-hooks.gd"))
	packer.flush()
	_bi.write_state({"content_version": content, "pack_path": pack, "branch": str(built.get("RELEASE_BRANCH", "")),
			"size": FileAccess.get_file_as_bytes(pack).size(), "sha256": FileAccess.get_sha256(pack)})

	# Its output is read here, and not left to join this process's, where CI takes any
	# script error for one of these tests'.
	var process := OS.execute_with_pipe(OS.get_executable_path(), ["--headless", "--path",
			ProjectSettings.globalize_path("res://"), "res://addons/launcher/launcher.tscn"], false)
	var pid: int = process.get("pid", -1)
	var output := PackedByteArray()
	var ended := func() -> bool:
		var running := pid > 0 and OS.is_process_running(pid)
		for pipe: String in ["stdio", "stderr"]:
			if process.has(pipe):
				output.append_array((process[pipe] as FileAccess).get_buffer(65536))
		return not running
	await _wait_until(func() -> bool: return server.is_connection_available() or ended.call(), seconds * 1000)
	var sent := await _user_agents_sent(server, 0)
	if not await _wait_until(ended, 10000):
		OS.kill(pid)
	var log_text := output.get_string_from_utf8()
	var report: Variant = JSON.parse_string(FileAccess.get_file_as_string(REPORT_PATH)) \
			if FileAccess.file_exists(REPORT_PATH) else null
	if FileAccess.file_exists(REPORT_PATH):
		DirAccess.remove_absolute(REPORT_PATH)
	_wipe()
	check(report is Dictionary, "(setup) the launcher started with a content update reports within %d s (BOOT_TIMEOUT)" % seconds)
	if not report is Dictionary:
		print(log_text)
		_starts_report = false
		return {}
	eq(int(report["content"]), content, "(setup) the launcher started runs the content update")
	report["sent"] = sent
	var lines := log_text.split("\n")
	report["errors"] = range(lines.size() - 1).filter(func(i: int) -> bool: return lines[i].contains("SCRIPT ERROR")) \
			.map(func(i: int) -> String: return lines[i + 1])
	return report


func _test_launcher_version() -> void:
	var own: Dictionary = (load(VERSION_SCRIPT) as Script).get_script_constant_map()
	var version: String = own["VERSION"]
	var agent := "GodotLauncher/%s (+https://github.com/sinikebe/godot-launcher-template)"

	# With no update mounted the app's launcher is the one running, and nothing changes.
	eq(_us.display_version(), _bi.display_version(), "launcher version: with no update, the stamp is the app's, to the letter")
	eq(_us.USER_AGENT, agent % version, "launcher version: USER_AGENT holds launcher_version.gd's VERSION")
	var server := TCPServer.new()
	eq(server.listen(0, "127.0.0.1"), OK, "(setup) a loopback server")
	var ask := func() -> void: await _us._request("http://127.0.0.1:%d/" % server.get_local_port(), "", false)
	ask.call()
	eq(await _user_agents_sent(server, 5000), ["User-Agent: " + agent % version], "launcher version: a request says it")

	# VERSION is edited by hand, and a header is sent as it is given.
	for case: Array in [["2.25.0-rc.1+b_7", "2.25.0-rc.1+b_7"], ["2.25.0\n", "2.25.0"], [" 2.25 .0\t", "2.25.0"],
			["2.25.0\r\nX-Other: 1", "2.25.0X-Other1"], ["2.25.0 (é)/%s", "2.25.0s"], ["", "unknown"], ["\r\n", "unknown"]]:
		eq(_us._user_agent(case[0]), agent % case[1], "launcher version: the User-Agent for VERSION %s" % var_to_str(case[0]))

	# The launcher line, over what each app there has been puts in its own.
	var game := "v0.2.0  ·  bin 2  ·  content 13  ·  6721df5d"
	for case: Array in [
			["launcher 2.25.0  ·  b0f419d7", "launcher 2.25.0  ·  b0f419d7", "the same launcher"],
			["launcher 2.25.0  ·  6a3796da", "launcher 2.25.0  ·  b0f419d7", "the same version from another template commit"],
			["launcher 2.24.0  ·  6a3796da", "launcher 2.25.0  ·  b0f419d7  (app 2.24.0)", "an older app"],
			["launcher 2.26.0  ·  6a3796da", "launcher 2.25.0  ·  b0f419d7  (app 2.26.0)", "a newer app, under a chosen build"],
			["launcher 2.24.0", "launcher 2.25.0  ·  b0f419d7  (app 2.24.0)", "an app with no synced commit"],
			["launcher 1.0.0  ·  local", "launcher 2.25.0  ·  b0f419d7  (app 1.0.0)", "an app that still said local"]]:
		eq(_us._stamp_running_launcher(game + "\n" + case[0], case[0], "2.25.0", "b0f419d7"), game + "\n" + case[1],
				"launcher version: the stamp over %s" % case[2])
	eq(_us._stamp_running_launcher(game, "", "2.25.0", "b0f419d7"), game + "\nlauncher 2.25.0  ·  b0f419d7  (app unknown)",
			"launcher version: the stamp over an app with no launcher line")
	eq(_us._stamp_running_launcher(game + "\nlauncher 2.24.0", "launcher 2.24.0", "2.25.0", "local"),
			game + "\nlauncher 2.25.0  (app 2.24.0)", "launcher version: the stamp with no synced commit of its own")

	# And a real start with an update mounted, since what decides it is the order the
	# app's scripts and the update's are loaded in.
	var source := FileAccess.get_file_as_string(VERSION_SCRIPT)
	var same := await _run_with_update(source, server)
	eq(same.get("stamp"), same.get("app_stamp", ""), "launcher version: an update with the same launcher leaves the stamp as it was")
	eq(same.get("sent"), ["User-Agent: " + agent % version], "launcher version: and the User-Agent")
	eq(same.get("errors"), [], "launcher version: with no script error")
	var newer := RegEx.create_from_string("(?m)^const VERSION: String = .*$").sub(source, "const VERSION: String = \"99.1.2\"")
	newer = RegEx.create_from_string("(?m)^const COMMIT: String = .*$").sub(newer, "const COMMIT: String = \"abcd1234\"")
	var other := await _run_with_update(newer, server)
	var app_stamp: String = other.get("app_stamp", "")
	eq(other.get("stamp"), app_stamp.get_slice("\n", 0) + "\nlauncher 99.1.2  ·  abcd1234  (app %s)" % version,
			"launcher version: the stamp names the launcher an update brought, and the app's")
	check(app_stamp.get_slice("\n", 1).begins_with("launcher %s" % version), "launcher version: BuildInfo still names the app's")
	eq(other.get("sent"), ["User-Agent: " + agent % "99.1.2"], "launcher version: a request says the launcher an update brought")
	eq(other.get("constant"), agent % "99.1.2", "launcher version: and so does USER_AGENT")
	eq(other.get("app"), version, "launcher version: the app's launcher_version.gd stays the one loaded")

	# A mistake in an update's version file costs the version and nothing else: the updater
	# still runs, and so can bring the update that puts it right.
	for case: Array in [["does not compile", "<<<<<<< HEAD\n" + newer], ["has no COMMIT", newer.replace("const COMMIT", "const COMMIT_ID")],
			["holds a number", newer.replace("\"99.1.2\"", "99.1").replace("const VERSION: String", "const VERSION")]]:
		var broken := await _run_with_update(case[1], server)
		eq(broken.get("stamp"), app_stamp.get_slice("\n", 0) + "\nlauncher unknown  (app %s)" % version,
				"launcher version: the stamp when an update's version file %s" % case[0])
		eq(broken.get("sent"), ["User-Agent: " + agent % "unknown"], "launcher version: and a request is still sent")
		var errors: Array = broken.get("errors", [])
		check(not errors.is_empty() and errors.all(func(line: String) -> bool: return line.contains("running_version.gd")),
				"launcher version: and the log says so, with an error in running_version.gd alone")
	var broken_line := await _run_with_update(newer.replace("\"99.1.2\"", "\"99.1.2\\r\\nX-Other: 1\""), server)
	eq(broken_line.get("sent"), ["User-Agent: " + agent % "99.1.2X-Other1"], "launcher version: a line break in an update's starts no header of its own")
	server.stop()


func _test_removal_pack() -> void:
	# The editor's res:// is the project folder, which no pack can hide, so this only runs
	# in an exported game; here the hiding is shown on files a mounted pack provides.
	eq(_bi._can_hide_built_in_files(), false, "hiding built-in files: not attempted from the editor")
	var c := _make_chosen("c", {"res://kept.txt": "kept"})
	_bi.write_selection(c)
	check(_mount_chosen_from_clean(5), "(setup) chosen build c mounted")
	check(FileAccess.file_exists(MARKER) and FileAccess.file_exists("res://kept.txt"), "(setup) its files are visible")
	# As if the binary shipped MARKER and kept.txt, and the chosen build only kept.txt.
	_bi._shipped_files = {"kept.txt": true}
	_bi._hide_files_not_shipped(PackedStringArray(["ci_gd_test_marker.txt", "kept.txt"]),
			_build_dir("c").path_join("mask.pck"), "the chosen build")
	check(not FileAccess.file_exists(MARKER), "removal pack: a file the chosen build lacks is gone from FileAccess")
	check(not ResourceLoader.exists(MARKER), "removal pack: and from ResourceLoader")
	check(not ("ci_gd_test_marker.txt" in DirAccess.get_files_at("res://")), "removal pack: and from folder listings")
	eq(FileAccess.get_file_as_string("res://kept.txt"), "kept", "removal pack: a file the chosen build ships stays")
	_wipe_chosen()


## BuildInfo as an exported game has it, where a mounted pack can hide the app's own files.
## new() is a launch: _init() mounts what is staged. Its app ships only what is under APP_RES,
## which a mounted pack provides, so that nothing hides the project's own files.
class ExportedBuildInfo extends "res://addons/launcher/build_info.gd":
	func _can_hide_built_in_files() -> bool:
		return true

	func _list_res_files(dir: String) -> PackedStringArray:
		return super(dir if dir != "res://" else APP_RES)


const APP_RES := "res://ci_gd_test_app"
const APP_PACK := "user://ci_gd_test_app.pck"
const CONFIG_TEXT := """[gd_resource type="Resource" script_class="LauncherConfig" load_steps=2 format=3]

[ext_resource type="Script" path="res://addons/launcher/launcher_config.gd" id="1"]

[resource]
script = ExtResource("1")
game_title = "%s"
%s
"""


## Writes a pack at [param path] of [param files] (path under APP_RES -> text) and, with
## [param start_files], of what every whole export has and the app starts from. [param key],
## when given, encrypts its directory. [param without] is what a pack of only the files that
## changed lacks, those among them.
func _write_pack(path: String, files: Dictionary, start_files := false, key := "", without: Array = []) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var packer := PCKPacker.new()
	if key.is_empty():
		packer.pck_start(path)
	else:
		packer.pck_start(path, 32, key, true)
	for file: String in files:
		packer.add_file_from_buffer(APP_RES.path_join(file), str(files[file]).to_utf8_buffer())
	if start_files:
		var needed := {"res://project.binary": true}
		for file: String in ["launcher.tscn", "build_info.gd", "update_service.gd"]:
			needed["res://addons/launcher/" + file] = true
		for named: Dictionary in ProjectSettings.get_global_class_list():
			needed[named["path"]] = true
		for target: String in needed:
			if target in without:
				continue
			# From the disk: res:// may still have it from an earlier update's pack, swept since.
			var disk := ProjectSettings.globalize_path(target)
			packer.add_file_from_buffer(target, FileAccess.get_file_as_bytes(disk) if FileAccess.file_exists(disk) else "never read".to_utf8_buffer())
	packer.flush()


## The content version [param releases] after the app's own. Counted from the build stamp, as
## CI stamps the checkout before it runs these: an update at or below it is stale, not mounted.
func _ahead(releases: int) -> int:
	return int(_bi.BuildVersion.CONTENT_VERSION) + releases


## Launches the app with an update staged, [param releases] after its own, a pack of
## [param files] as _write_pack() takes them. The app is made whole again first: what an
## earlier launch hid from this process comes back.
func _launch_update(releases: int, files: Dictionary, start_files := true, key := "", without: Array = []) -> Node:
	ProjectSettings.load_resource_pack(APP_PACK, true)
	var version := _ahead(releases)
	var path: String = _bi.CONTENT_DIR.path_join("content-%d.pck" % version)
	_write_pack(path, files, start_files, key, without)
	# The stamp's branch: _bi.release_branch is what an earlier test left there.
	_bi.write_state({"content_version": version, "pack_path": path, "branch": _bi.BuildVersion.RELEASE_BRANCH,
			"size": FileAccess.get_file_as_bytes(path).size(), "sha256": FileAccess.get_sha256(path)})
	return ExportedBuildInfo.new()


## The app [param launch] is of gets as far as its first frame.
func _start_up(launch: Node) -> void:
	root.add_child(launch)
	await process_frame
	root.remove_child(launch)


## The files of the app's levels folder, as a game that lists it sees them.
func _levels() -> Array:
	var levels := Array(DirAccess.get_files_at(APP_RES.path_join("levels")))
	levels.sort()
	return levels


## A file a content update deletes is gone once the update runs, though the app still has its
## own copy (#120). And whatever is wrong with the hiding, the update still runs.
func _test_deleted_files() -> void:
	_wipe()
	_wipe_chosen()
	var hooks := APP_RES.path_join("hooks.gd")
	var hide := "hide_deleted_files = true"
	var both := {"levels/one.txt": "update", "config.tres": CONFIG_TEXT % ["the update", hide]}
	_write_pack(APP_PACK, {"hooks.gd": "app", "levels/one.txt": "app", "levels/two.txt": "app",
			"config.tres": CONFIG_TEXT % ["the app", hide]})
	ProjectSettings.set_setting("launcher/config_path", APP_RES.path_join("config.tres"))
	ProjectSettings.load_resource_pack(APP_PACK, true)
	eq([FileAccess.file_exists(hooks), _levels()], [true, ["one.txt", "two.txt"]], "(setup) the app ships a hooks file and two levels")

	var launch := _launch_update(1, both)
	eq([launch.content_version, launch.pack_error, launch.config.game_title], [_ahead(1), "", "the update"], "deleted files: the update runs")
	eq([FileAccess.file_exists(hooks), ResourceLoader.exists(hooks)], [false, false], "deleted files: one the update deleted cannot be opened")
	eq(_levels(), ["one.txt"], "deleted files: nor is one listed in its folder")
	eq(FileAccess.get_file_as_string(APP_RES.path_join("levels/one.txt")), "update", "deleted files: what the update ships stays, its own copy")
	eq([launch.active_build_has(hooks), launch.active_build_has(APP_RES.path_join("levels/one.txt"))], [false, true],
			"deleted files: active_build_has answers from the update's own files")
	# In the editor the project's files can still be opened by path once hidden, as on Android
	# an app's can: asking the update's own list is what tells there.
	check(FileAccess.file_exists("res://version.json") and not launch.active_build_has("res://version.json"),
			"deleted files: also for a file that can still be opened by its path")
	await _start_up(launch)
	launch.free()

	# The next launch does it again, and never with what an earlier one, or anything else, left.
	_write_pack(_bi.CONTENT_MASK_PATH, {"levels/one.txt": "planted", "levels/three.txt": "planted"})
	launch = _launch_update(1, both)
	eq([_levels(), FileAccess.get_file_as_string(APP_RES.path_join("levels/one.txt"))], [["one.txt"], "update"],
			"next launch: hidden again, and a mask left in place is not used")
	launch.free()

	# An app that does not start with them hidden could not download an update that puts it
	# right. So the first launch under an update that never gets there is the last to hide.
	var more := both.merged({"levels/one.txt": "more"}, true)
	launch = _launch_update(1, more)
	eq(_levels(), ["one.txt"], "another update: its first launch hides")
	launch.free()
	launch = _launch_update(1, more)
	eq([launch.content_version, _levels(), launch.active_build_has(hooks)], [_ahead(1), ["one.txt", "two.txt"], true],
			"an app that did not start with them hidden: the update runs, and hides nothing")
	await _start_up(launch)
	launch.free()
	launch = _launch_update(1, more)
	eq(_levels(), ["one.txt", "two.txt"], "an app that did not start with them hidden: nor at the launch after, though it starts now")
	launch.free()
	ProjectSettings.set_setting("autoload/Absent", "*" + hooks)
	launch = _launch_update(1, more.merged({"hooks.gd": "update"}))
	eq(_levels(), ["one.txt"], "(setup) the next update: hides again")
	await _start_up(launch)
	launch.free()
	launch = _launch_update(1, more.merged({"hooks.gd": "update"}))
	eq(_levels(), ["one.txt", "two.txt"], "an app that started without one of its autoloads: hides nothing")
	launch.free()
	ProjectSettings.set_setting("autoload/Absent", null)
	# Nor is one whose main scene lacks a part: a scene still loads without it, and without a
	# script that does not compile.
	var parts := {"scene.tscn": "[gd_scene load_steps=2 format=3]\n[ext_resource type=\"Texture2D\" path=\"%s\" id=\"1\"]\n[node name=\"A\" type=\"Node\"]\n"
			% APP_RES.path_join("gone.png")}
	launch = _launch_update(1, more.merged(parts))
	eq(_levels(), ["one.txt"], "(setup) an update with a scene that lacks a part: hides")
	launch._start_paths.append(APP_RES.path_join("scene.tscn"))
	await _start_up(launch)
	launch.free()
	launch = _launch_update(1, more.merged(parts))
	eq(_levels(), ["one.txt", "two.txt"], "an app that started without a part of its main scene: hides nothing")
	launch.free()
	eq([_bi._loads_whole(_bi.LAUNCHER_SCENE), _bi._loads_whole(APP_RES.path_join("scene.tscn"))], [true, false], "the launcher's scene has all its parts")
	_write_text("user://marker-moved.tscn", "[gd_scene load_steps=2 format=3]\n[ext_resource type=\"Script\" uid=\"%s\" path=\"res://gone.gd\" id=\"1\"]\n[node name=\"A\" type=\"Node\"]\n"
			% ResourceUID.id_to_text(ResourceLoader.get_resource_uid("res://addons/launcher/launcher.gd")))
	check(_bi._loads_whole("user://marker-moved.tscn"), "a part that moved since its scene was saved is found by its uid")
	eq([_bi._is_usable(_bi.get_script()), _bi._is_usable(GDScript.new()), _bi._is_usable(null)], [true, false, false],
			"a script that did not compile is not a part that loaded")
	# What a launch showed is of that app and that update: another app build ships other files.
	launch = _launch_update(1, both)
	root.add_child(launch)
	eq(JSON.parse_string(FileAccess.get_file_as_string(_bi.HIDING_PATH))["started"], false, "still on trial while the rest of the app gets ready")
	await process_frame
	root.remove_child(launch)
	launch.free()
	launch = _launch_update(1, both)
	eq([launch._hiding_tried, _levels()], ["", ["one.txt"]], "an update the app started under: hidden, and no longer on trial")
	launch.base_content_version += 1
	check(launch._may_hide() and not launch._hiding_tried.is_empty(), "the same update under another app build: on trial again")
	launch.free()
	DirAccess.remove_absolute(_bi.HIDING_PATH)
	DirAccess.make_dir_recursive_absolute(_bi.HIDING_PATH)
	launch = _launch_update(1, both)
	eq([launch.content_version, _levels()], [_ahead(1), ["one.txt", "two.txt"]], "a first launch that cannot be recorded: hides nothing")
	launch.free()
	DirAccess.remove_absolute(_bi.HIDING_PATH)

	# An update that deletes nothing hides nothing, and writes nothing.
	var all := both.merged({"hooks.gd": "update", "levels/two.txt": "update"})
	launch = _launch_update(2, all)
	eq([_levels(), FileAccess.file_exists(hooks)], [["one.txt", "two.txt"], true], "nothing deleted: nothing hidden")
	check(not FileAccess.file_exists(_bi.CONTENT_MASK_PATH), "nothing deleted: no mask written")
	launch.free()

	# Off unless the game asks for it: the update's own config says so, whatever the app's says.
	eq(LauncherConfig.new().hide_deleted_files, false, "hide_deleted_files: off by default")
	DirAccess.remove_absolute(_bi.HIDING_PATH)
	launch = _launch_update(3, both.merged({"config.tres": CONFIG_TEXT % ["the update", ""]}, true))
	eq([launch.content_version, launch.config.game_title], [_ahead(3), "the update"], "hide_deleted_files off: the update runs")
	eq([_levels(), FileAccess.get_file_as_string(hooks)], [["one.txt", "two.txt"], "app"], "hide_deleted_files off: the app's files stay in sight")
	check(launch.active_build_has(hooks), "hide_deleted_files off: and active_build_has finds them")
	check(not FileAccess.file_exists(_bi.HIDING_PATH), "hide_deleted_files off: and nothing is on trial")
	launch.free()

	# An update without a config runs on the app's: with that hidden first, the launcher would
	# have no update_repo, and no update could ever put it right.
	launch = _launch_update(4, {"levels/one.txt": "update"})
	eq([launch.config.game_title, _levels()], ["the app", ["one.txt"]], "an update without a config: the app's is read before it is hidden")
	launch.free()

	# What cannot be hidden safely stays in sight, and the update runs as it always has.
	launch = _launch_update(5, both, false)
	eq([launch.content_version, launch.pack_error], [_ahead(5), ""], "an update without what the app starts from: still runs")
	eq([_levels(), launch.active_build_has(hooks)], [["one.txt", "two.txt"], true], "an update without what the app starts from: hides nothing")
	launch.free()
	# One of only the files that changed can hold every one of those, after a launcher sync.
	# With a setting changed, project.binary too.
	for lacks: String in ["res://project.binary", "res://addons/launcher/launcher_config.gd"]:
		launch = _launch_update(5, both, true, "", [lacks])
		eq([launch.content_version, _levels(), launch.active_build_has(hooks)], [_ahead(5), ["one.txt", "two.txt"], true],
				"an update of only the files that changed, without %s: runs, and hides nothing" % lacks.get_file())
		launch.free()
	# Not for the script of a class_name that an export filter keeps out of the app as well.
	var nowhere: Array[Dictionary] = [{"class": &"Nowhere", "path": "res://nowhere.gd"}]
	check(_bi._is_whole_export({"project.binary": true}, nowhere), "an update without a class the app does not have either: a whole one")
	# What the engine loads by the app's settings once the update runs, as its platform has
	# them: without the certificates no update could be downloaded to put it right.
	for case: Array in [["network/tls/certificate_bundle_override", "", "the app's certificates", hooks],
			["network/tls/certificate_bundle_override", "", "the app's certificates, named without res://", hooks.trim_prefix("res://")],
			["application/run/main_scene.editor", null, "the main scene of the app's platform", hooks]]:
		ProjectSettings.set_setting(case[0], case[3])
		launch = _launch_update(5, both)
		eq([launch.content_version, _levels(), FileAccess.file_exists(hooks)], [_ahead(5), ["one.txt", "two.txt"], true],
				"an update without %s: runs, and hides nothing" % case[2])
		launch.free()
		launch = _launch_update(5, both.merged({"hooks.gd": "update"}))
		eq(_levels(), ["one.txt"], "an update with %s: hides what it deletes" % case[2])
		await _start_up(launch)
		launch.free()
		ProjectSettings.set_setting(case[0], case[1])
	ProjectSettings.set_setting("network/tls/certificate_bundle_override", APP_RES.path_join("none.crt"))
	launch = _launch_update(5, both)
	eq(_levels(), ["one.txt"], "certificates the app does not have either: no reason not to hide")
	launch.free()
	ProjectSettings.set_setting("network/tls/certificate_bundle_override", "")
	launch = _launch_update(6, both, true, "0".repeat(64))
	eq([launch.content_version, launch.pack_error], [_ahead(6), ""], "an update whose file table cannot be read: still runs")
	eq([_levels(), launch.active_build_has(hooks)], [["one.txt", "two.txt"], true], "an update whose file table cannot be read: hides nothing")
	launch.free()
	DirAccess.make_dir_recursive_absolute(_bi.CONTENT_MASK_PATH)
	launch = _launch_update(7, both)
	eq([launch.content_version, launch.pack_error, launch.config.game_title], [_ahead(7), "", "the update"], "a mask that cannot be written: the update still runs")
	eq(_levels(), ["one.txt", "two.txt"], "a mask that cannot be written: the files stay in sight")
	check(not launch.active_build_has(hooks), "a mask that cannot be written: active_build_has still tells they are not the update's")
	check(not FileAccess.file_exists(_bi.HIDING_PATH), "a mask that cannot be written: shows nothing about an app with them hidden")
	await _start_up(launch)
	check(not FileAccess.file_exists(_bi.HIDING_PATH), "a mask that cannot be written: nor once the app has started")
	launch.free()
	DirAccess.remove_absolute(_bi.CONTENT_MASK_PATH)

	# Run from the editor, res:// is the project folder: nothing is hidden, and nothing written.
	_launch_update(7, both).free()
	ProjectSettings.load_resource_pack(APP_PACK, true)
	DirAccess.remove_absolute(_bi.CONTENT_MASK_PATH)
	launch = (load("res://addons/launcher/build_info.gd") as Script).new()
	eq([launch.content_version, _levels(), FileAccess.file_exists(_bi.CONTENT_MASK_PATH)], [_ahead(7), ["one.txt", "two.txt"], false],
			"in the editor: the update runs, and hides nothing")
	launch.free()

	# A build chosen in the launcher hides them whatever its config says, as it did before the
	# field, and once: the update's mask is not written for it.
	ProjectSettings.load_resource_pack(APP_PACK, true)
	var pack := _build_dir("exported").path_join("content.pck")
	_write_pack(pack, both.merged({"config.tres": CONFIG_TEXT % ["the chosen build", ""]}, true), true)
	_bi.write_selection({"branch": "x", "tag": "tag-exported", "follow": "latest", "binary_version": _bi.binary_version,
			"content_version": 4, "pack_path": pack, "size": FileAccess.get_file_as_bytes(pack).size(), "sha256": FileAccess.get_sha256(pack)})
	launch = ExportedBuildInfo.new()
	eq([launch.selected_tag, launch.config.game_title, _levels(), launch.active_build_has(hooks)],
			["tag-exported", "the chosen build", ["one.txt"], false], "a chosen build: hidden whatever hide_deleted_files says")
	check(not FileAccess.file_exists(_bi.CONTENT_MASK_PATH), "a chosen build: with a mask of its own, not the update's")
	launch.free()
	_wipe_chosen()

	# PCKPacker says it wrote what a full disk did not take. Entries that do not read back as
	# they were given stand in for that here.
	check(_bi._write_removal_pack(PackedStringArray(["a.txt", ".godot/b.txt", "é.txt"]), "user://mask-test.pck"), "mask: one that reads back whole is used")
	check(not _bi._write_removal_pack(PackedStringArray(["a.txt", "b//c.txt"]), "user://mask-test.pck"), "mask: one that does not is not")
	DirAccess.remove_absolute("user://mask-test.pck")

	# Back on the app's own content: whole again, and the mask is gone with the update.
	launch = _launch_update(8, both)
	eq([_levels(), FileAccess.file_exists(_bi.CONTENT_MASK_PATH)], [["one.txt"], true], "(setup) an update that hides a level")
	launch.free()
	ProjectSettings.load_resource_pack(APP_PACK, true)
	_bi.write_state({"content_version": 0, "pack_path": _bi.CONTENT_DIR.path_join("content-%d.pck" % _ahead(8)), "branch": _bi.BuildVersion.RELEASE_BRANCH})
	launch = ExportedBuildInfo.new()
	eq([launch.active_pack_path, launch.config.game_title, _levels(), launch.active_build_has(hooks)],
			["", "the app", ["one.txt", "two.txt"], true], "back to the app's own content: every file of it")
	eq(Array(DirAccess.get_files_at(_bi.CONTENT_DIR)), [], "back to the app's own content: neither pack stays behind")
	launch.free()

	ProjectSettings.set_setting("launcher/config_path", "res://launcher_config.tres")
	DirAccess.remove_absolute(APP_PACK)
	_wipe()


func _cleanup() -> void:
	_wipe_staging()
	_remove_tree(APP_DIR)
	_wipe()
	_wipe_chosen()
	if FileAccess.file_exists(_us.CATALOG_CACHE_PATH):
		DirAccess.remove_absolute(_us.CATALOG_CACHE_PATH)
	var dir := DirAccess.open("user://")
	if dir != null:
		for file in dir.get_files():
			if file.begins_with("marker-") or file.begins_with("override-") or file.begins_with("chosen-") or file == "changelog.json":
				dir.remove(file)


# ---------------------------------------------------------------------------
# Desktop app builds (#140)
# ---------------------------------------------------------------------------

const APP_DIR := "user://appbuild"


func _sha_of(bytes: PackedByteArray) -> String:
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	if not bytes.is_empty():
		hashing.update(bytes)
	return hashing.finish().hex_encode()


func _make_zip(path: String, entries: Dictionary) -> void:
	var zip := ZIPPacker.new()
	zip.open(path)
	for name: String in entries:
		zip.start_file(name)
		var bytes: PackedByteArray = entries[name]
		if not bytes.is_empty():
			zip.write_file(bytes)
		zip.close_file()
	zip.close()


func _read_bytes(path: String) -> PackedByteArray:
	return FileAccess.get_file_as_bytes(path) if FileAccess.file_exists(path) else PackedByteArray()


func _listed(path: String, bytes: PackedByteArray) -> Dictionary:
	return {"path": path, "size": bytes.size(), "sha256": _sha_of(bytes)}


## A folder holding an installed app build: its executable and one library.
func _install_app_dir() -> String:
	_remove_tree(APP_DIR)
	DirAccess.make_dir_recursive_absolute(APP_DIR)
	_write_bytes(APP_DIR.path_join("game.x86_64"), "old exe".to_utf8_buffer())
	_write_bytes(APP_DIR.path_join("libfake.so"), "old lib".to_utf8_buffer())
	return ProjectSettings.globalize_path(APP_DIR.path_join("game.x86_64"))


func _leftovers(dir_path: String) -> Array:
	var found: Array = []
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return found
	for file in dir.get_files():
		if file.ends_with(_us.NEW_SUFFIX) or file.ends_with(_us.OLD_SUFFIX):
			found.append(file)
	for sub in dir.get_directories():
		for file: String in _leftovers(dir_path.path_join(sub)):
			found.append(sub.path_join(file))
	return found


func _test_app_build_install() -> void:
	# --- the paths an app build may install (the same rules as ci/package_app_build.py) ---
	for good: String in ["libfake.so", "deps/dep.dll", "a b.dll", "lib.so.1", ".hidden"]:
		eq(_us.install_path_problem(good), "", "installable path: " + good)
	for bad: String in ["", "/abs.so", "a//b", "./a", "a/./b", "../a", "a/..", "a\\b", "c:x", "a*", "a?",
			"a\"b", "a<b", "a>b", "a|b", "a\tb", "a\u007fb", "a.", "a ", "dir./x", "game.launcher-new",
			"game.launcher-old"]:
		check(not _us.install_path_problem(bad).is_empty(), "refused path: " + var_to_str(bad))

	# --- the files a manifest entry lists ---
	var lib := "new lib".to_utf8_buffer()
	var package := {"file": "game-linux.zip", "url": "https://example.invalid/z", "sha256": "c".repeat(64), "size": 1}
	eq(_us.app_build_files({}), [], "no files key: the executable alone (a manifest from before #140)")
	eq(_us.app_build_files({"files": []}), [], "an empty list: the executable alone")
	var upper := _listed("libfake.so", lib)
	upper["sha256"] = " " + str(upper["sha256"]).to_upper() + " "
	upper["size"] = float(lib.size())
	eq(_us.app_build_files({"files": [upper], "package": package}), [_listed("libfake.so", lib)],
		"a listed file: its sha256 trimmed and lowercased, its size a whole number")
	eq(_us.app_build_files({"files": [_listed("libfake.so", lib)]}), null,
		"files with no package to bring them: nothing installs, not the executable alone")
	var malformed := {
		"files not a list": {"files": {"libfake.so": 1}},
		"an item not an object": {"files": ["libfake.so"]},
		"no path": {"files": [{"size": 1, "sha256": "a".repeat(64)}]},
		"a path that is not text": {"files": [{"path": 3, "size": 1, "sha256": "a".repeat(64)}]},
		"no sha256": {"files": [{"path": "a.so", "size": 1}]},
		"a short sha256": {"files": [{"path": "a.so", "size": 1, "sha256": "a".repeat(63)}]},
		"a size that is text": {"files": [{"path": "a.so", "size": "1", "sha256": "a".repeat(64)}]},
		"a negative size": {"files": [{"path": "a.so", "size": -1, "sha256": "a".repeat(64)}]},
		"an unsafe path": {"files": [{"path": "../a.so", "size": 1, "sha256": "a".repeat(64)}]},
		"two paths Windows sees as one": {"files": [{"path": "A.so", "size": 1, "sha256": "a".repeat(64)},
			{"path": "a.so", "size": 1, "sha256": "b".repeat(64)}]},
		"the executable's own name": {"file": "Game.x86_64", "files": [{"path": "game.X86_64", "size": 1,
			"sha256": "a".repeat(64)}]},
	}
	for what: String in malformed:
		var entry: Dictionary = malformed[what]
		entry["package"] = package
		eq(_us.app_build_files(entry), null, "malformed files refused: " + what)
	for what: String in ["url", "sha256"]:
		var partial := package.duplicate()
		partial.erase(what)
		eq(_us.app_build_files({"files": [], "package": partial}), null,
			"a package with no %s is refused before it is downloaded" % what)
	eq(_us.app_build_files({"files": [], "package": package}), [], "a package of the executable alone is fine")

	# --- how much the update prompt says it downloads ---
	var kept_artifact: Dictionary = _us.pending_artifact
	_us.pending_artifact = {"size": 10}
	eq(_us.pending_download_size(), 10, "download size: the executable's, with no package")
	_us.pending_artifact = {"size": 10, "package": {"size": 99}}
	eq(_us.pending_download_size(), 99, "download size: the package's, when there is one")
	_us.pending_artifact = {}
	eq(_us.pending_download_size(), 0, "download size: 0 when the manifest gives none")
	_us.pending_artifact = kept_artifact

	# --- where each file goes: beside the executable, the executable last ---
	eq(_us._app_build_targets("/games/x/game.x86_64", [{"path": "a.so"}, {"path": "deps/b.so"}]),
		PackedStringArray(["/games/x/a.so", "/games/x/deps/b.so", "/games/x/game.x86_64"]),
		"targets: every listed file beside the executable, the executable last")

	# --- a package written beside the executable, then swapped in ---
	DirAccess.make_dir_recursive_absolute(_bi.STAGING_DIR)
	var exe := _install_app_dir()
	var dir := exe.get_base_dir()
	var new_exe := "new exe".to_utf8_buffer()
	var dep := "dep".to_utf8_buffer()
	var empty := PackedByteArray()
	var files := [_listed("libfake.so", lib), _listed("deps/dep.so", dep), _listed("empty.dat", empty)]
	var staged: String = _bi.STAGING_DIR.path_join("update-test.zip")
	_make_zip(staged, {"game.x86_64": new_exe, "libfake.so": lib, "deps/dep.so": dep, "empty.dat": empty})
	var targets: PackedStringArray = _us._app_build_targets(exe, files)
	eq(_us._write_beside(staged, true, "game.x86_64", _sha_of(new_exe), new_exe.size(), exe, files), "",
		"package: every file written beside the executable")
	for item: Dictionary in files:
		eq(_sha_of(_read_bytes(dir.path_join(item["path"]) + _us.NEW_SUFFIX)), item["sha256"],
			"package: written as .launcher-new: " + str(item["path"]))
	eq(_read_bytes(exe + _us.NEW_SUFFIX), new_exe, "package: the executable written as .launcher-new")
	check(FileAccess.get_unix_permissions(exe + _us.NEW_SUFFIX) & FileAccess.UNIX_EXECUTE_OWNER != 0,
		"package: the new executable is marked executable")
	eq(_read_bytes(exe), "old exe".to_utf8_buffer(), "package: nothing replaced before the swap")
	eq(_read_bytes(dir.path_join("libfake.so")), "old lib".to_utf8_buffer(),
		"package: the old library untouched before the swap")
	check(FileAccess.file_exists(staged), "package: the download is kept until the build is in")

	_write_bytes(dir.path_join("libfake.so") + _us.OLD_SUFFIX, "stale".to_utf8_buffer())
	check(_us._swap_in(targets), "swap: every file swapped in")
	eq(_read_bytes(exe), new_exe, "swap: the new executable is in place")
	eq(_read_bytes(dir.path_join("libfake.so")), lib, "swap: the new library replaced the old one")
	eq(_read_bytes(dir.path_join("deps/dep.so")), dep, "swap: a library in a subfolder is added")
	check(FileAccess.file_exists(dir.path_join("empty.dat")), "swap: an empty file is added")
	eq(_leftovers(dir), [], "swap: no .launcher-new or .launcher-old left behind, a stale one included")

	# --- a swap that fails partway puts the build back as it was ---
	exe = _install_app_dir()
	dir = exe.get_base_dir()
	_write_bytes(dir.path_join("libfake.so") + _us.NEW_SUFFIX, lib)
	_write_bytes(dir.path_join("added.so") + _us.NEW_SUFFIX, dep)
	# No game.x86_64.launcher-new: the last rename fails.
	targets = PackedStringArray([dir.path_join("libfake.so"), dir.path_join("added.so"), exe])
	var twice := PackedStringArray([dir.path_join("libfake.so"), dir.path_join("LIBFAKE.so"), exe])
	check(not _us._swap_in(twice), "a swap naming one file twice refuses before renaming anything")
	eq(_read_bytes(dir.path_join("libfake.so")), "old lib".to_utf8_buffer(), "a swap naming one file twice: nothing replaced")
	check(not FileAccess.file_exists(dir.path_join("libfake.so") + _us.NEW_SUFFIX),
		"a swap naming one file twice: what was written is removed")
	_write_bytes(dir.path_join("libfake.so") + _us.NEW_SUFFIX, lib)
	check(not _us._swap_in(targets), "rollback: a failed rename fails the swap")
	eq(_read_bytes(exe), "old exe".to_utf8_buffer(), "rollback: the executable is the old one")
	eq(_read_bytes(dir.path_join("libfake.so")), "old lib".to_utf8_buffer(), "rollback: the old library is back")
	check(not FileAccess.file_exists(dir.path_join("added.so")), "rollback: a file the swap added is removed")
	eq(_leftovers(dir), [], "rollback: no .launcher-new or .launcher-old left behind")

	# --- a package that does not match the manifest writes nothing usable ---
	var corrupted := "The download is corrupted (checksum mismatch) and was discarded."
	var cases := {
		"a library that differs": {"game.x86_64": new_exe, "libfake.so": "other".to_utf8_buffer()},
		"a library missing": {"game.x86_64": new_exe},
		"the executable missing": {"libfake.so": lib},
		"another executable": {"game.x86_64": "other".to_utf8_buffer(), "libfake.so": lib},
	}
	for what: String in cases:
		exe = _install_app_dir()
		_make_zip(staged, cases[what])
		files = [_listed("libfake.so", lib)]
		targets = _us._app_build_targets(exe, files)
		eq(_us._write_beside(staged, true, "game.x86_64", _sha_of(new_exe), new_exe.size(), exe, files),
			corrupted, "package refused: " + what)
		check(not FileAccess.file_exists(staged), "package refused, and removed: " + what)
		_us._remove_new_files(targets)
		eq(_leftovers(exe.get_base_dir()), [], "package refused, nothing left once removed: " + what)
		eq(_read_bytes(exe), "old exe".to_utf8_buffer(), "package refused, the executable untouched: " + what)
	exe = _install_app_dir()
	_write_bytes(staged, "not a zip".to_utf8_buffer())
	eq(_us._write_beside(staged, true, "game.x86_64", _sha_of(new_exe), new_exe.size(), exe, []), corrupted,
		"not a zip: refused")
	check(not FileAccess.file_exists(staged), "not a zip: removed")
	_make_zip(staged, {"game.x86_64": new_exe})
	eq(_us._write_beside(staged, true, "game.x86_64", _sha_of(new_exe), new_exe.size() + 1, exe, []), corrupted,
		"an executable of another size than the manifest's: refused")
	_make_zip(staged, {"game.x86_64": new_exe})
	eq(_us._write_beside(staged, true, "game.x86_64", _sha_of(new_exe), -1, exe, []), "",
		"no size in the manifest: the checksum alone decides")
	_us._remove_new_files(_us._app_build_targets(exe, []))

	# --- a folder it cannot write to is the player's to update by hand ---
	exe = _install_app_dir()
	_write_bytes(exe.get_base_dir().path_join("blocker"), "a file, not a folder".to_utf8_buffer())
	files = [_listed("blocker/x.so", lib)]
	_make_zip(staged, {"game.x86_64": new_exe, "blocker/x.so": lib})
	var cannot_write: String = _us._write_beside(staged, true, "game.x86_64", _sha_of(new_exe), new_exe.size(),
		exe, files)
	check(cannot_write.contains("cannot be written to"), "a file it cannot write: says the folder is not writable")
	check(FileAccess.file_exists(staged), "a file it cannot write: the good download is kept")

	# --- a program beside the executable stays one on Linux ---
	exe = _install_app_dir()
	var elf := PackedByteArray([0x7f, 0x45, 0x4c, 0x46, 2, 1, 1, 0])
	var script_bytes := "#!/bin/sh\necho hi\n".to_utf8_buffer()
	files = [_listed("crash_handler", elf), _listed("tool.sh", script_bytes), _listed("libfake.so", lib)]
	_make_zip(staged, {"game.x86_64": new_exe, "crash_handler": elf, "tool.sh": script_bytes, "libfake.so": lib})
	eq(_us._write_beside(staged, true, "game.x86_64", _sha_of(new_exe), new_exe.size(), exe, files), "",
		"package with programs: written")
	var dir_now := exe.get_base_dir()
	for program: String in ["crash_handler", "tool.sh"]:
		check(FileAccess.get_unix_permissions(dir_now.path_join(program) + _us.NEW_SUFFIX) & FileAccess.UNIX_EXECUTE_OWNER != 0,
			"an ELF file or a script beside the executable is marked executable: " + program)
	eq(FileAccess.get_unix_permissions(dir_now.path_join("libfake.so") + _us.NEW_SUFFIX) & FileAccess.UNIX_EXECUTE_OWNER, 0,
		"a file that is no program is not")
	_us._remove_new_files(_us._app_build_targets(exe, files))

	# --- the executable alone ---
	exe = _install_app_dir()
	var lone: String = _bi.STAGING_DIR.path_join("update-test.x86_64")
	_write_bytes(lone, new_exe)
	eq(_us._write_beside(lone, false, "game.x86_64", _sha_of(new_exe), new_exe.size(), exe, []), "",
		"executable alone: written beside")
	eq(_read_bytes(exe + _us.NEW_SUFFIX), new_exe, "executable alone: written as .launcher-new")
	check(FileAccess.get_unix_permissions(exe + _us.NEW_SUFFIX) & FileAccess.UNIX_EXECUTE_OWNER != 0,
		"executable alone: marked executable")
	check(_us._swap_in(_us._app_build_targets(exe, [])), "executable alone: swapped in")
	eq(_read_bytes(exe), new_exe, "executable alone: in place")
	eq(_read_bytes(exe.get_base_dir().path_join("libfake.so")), "old lib".to_utf8_buffer(),
		"executable alone: what it does not list is left alone")
	DirAccess.remove_absolute(lone)
	DirAccess.remove_absolute(staged)

	# --- a Linux build for another architecture is not installed over this one ---
	var arch := Engine.get_architecture_name()
	check(_us._runs_on_this_machine("linux", {"file": "Game." + arch}), "a Linux build for this machine's architecture runs here")
	var other_arch := "arm64" if arch != "arm64" else "x86_64"
	check(not _us._runs_on_this_machine("linux", {"file": "Game." + other_arch}), "a Linux build for another architecture does not")
	check(not _us._runs_on_this_machine("linux", {"file": "Game"}), "a Linux build that names no architecture does not")
	check(_us._runs_on_this_machine("windows", {"file": "Game.exe"}), "Windows builds are not judged by their name")
	if _bi.platform_key() == "linux":
		for file: String in ["Game." + arch, "Game." + other_arch]:
			_reset_build(2)
			_us.manual_download_needed = false
			_us.manifest = {"schema": 1, "version_name": "9.0", "binary_version": _bi.binary_version + 1,
				"content_version": 2, "artifacts": {"binary": {"linux": {"file": file, "url": DOWNLOADS + "x/" + file,
					"sha256": "a".repeat(64), "size": 1, "files": []}}}}
			_us._interpret_manifest()
			if file.get_extension() == arch:
				eq(_us.state, _us.State.BINARY_READY, "a Linux app build for this machine is offered")
			else:
				eq(_us.state, _us.State.UNAVAILABLE, "a Linux app build for another architecture is not offered")
				check(_us.manual_download_needed, "the player is sent to the releases page instead")
		_us._clear_pending()
		_us.manifest = {}
		_us.manual_download_needed = false
		_us.state = _us.State.IDLE
		_us.last_error = ""
		_reset_build(2)

	# --- the Windows helper: the same steps, the paths as arguments ---
	var script := "\n".join(_us._windows_swap_script())
	check(script.begins_with("param([int]$OwnerPid, [string]$Executable, [string]$Targets, [string]$Leave = '')"),
		"windows helper: takes its paths as arguments")
	for part: String in ["$Targets.Split('|')", "-LiteralPath ($t + '.launcher-new') -Destination $t",
			"-LiteralPath $t -Destination ($t + '.launcher-old')", "Start-Process -FilePath $Executable"]:
		check(script.contains(part), "windows helper: " + part)
	check(not script.contains("%s"), "windows helper: every suffix filled in")

	# --- the app build downloads a launch sweeps ---
	var real_binary: int = _bi.binary_version
	_bi.binary_version = 4
	_wipe_staging()
	var installed := [_staging_file("update-3.zip"), _staging_file("update-4.x86_64")]
	var newer := [_staging_file("update-5.zip"), _staging_file("update-5.x86_64")]
	var strangers := [_staging_file("update-5.zip.7.part"), _staging_file("update-x.zip"),
		_staging_file("update--1.zip"), _staging_file("notes.zip"), _staging_file("update-3.tar")]
	eq(_us.APP_BUILD_DOWNLOAD_MAX_AGE, _bi.STAGING_MAX_AGE_SECONDS, "app build sweep: the same age limit as BuildInfo's")
	_us._sweep_app_build_downloads()
	for path: String in installed:
		check(not FileAccess.file_exists(path), "app build sweep: one this app build is at or past: " + path.get_file())
	for path: String in newer:
		check(FileAccess.file_exists(path), "app build sweep: a fresh one for a newer build stays: " + path.get_file())
	for path: String in strangers:
		check(FileAccess.file_exists(path), "app build sweep: leaves alone: " + path.get_file())
	_us._sweep_app_build_downloads(_oldest_mtime(newer) + _us.APP_BUILD_DOWNLOAD_MAX_AGE)
	for path: String in newer:
		check(FileAccess.file_exists(path), "app build sweep: exactly a day old, kept: " + path.get_file())
	_us._sweep_app_build_downloads(_newest_mtime(newer) + _us.APP_BUILD_DOWNLOAD_MAX_AGE + 1)
	for path: String in newer:
		check(not FileAccess.file_exists(path), "app build sweep: idle past a day, swept: " + path.get_file())
	for path: String in strangers:
		check(FileAccess.file_exists(path), "app build sweep: still leaves alone: " + path.get_file())
	_wipe_staging()
	_bi.binary_version = real_binary
	_remove_tree(APP_DIR)


## The whole apply, as far as the editor goes: it stops before touching the editor's
## own executable.
func _test_app_build_apply() -> void:
	var new_exe := "new exe".to_utf8_buffer()
	var lib := "new lib".to_utf8_buffer()
	DirAccess.make_dir_recursive_absolute(_bi.STAGING_DIR)
	var staged: String = _bi.STAGING_DIR.path_join("update-77.zip")
	_make_zip(staged, {"game.x86_64": new_exe, "libfake.so": lib})
	var zip_bytes := _read_bytes(staged)
	_us.pending_kind = "binary"
	_us.pending_version = 77
	_us.pending_artifact = {"file": "game.x86_64", "url": "https://example.invalid/game.x86_64",
		"sha256": _sha_of(new_exe), "size": new_exe.size(), "files": [_listed("libfake.so", lib)],
		"package": {"file": "game-linux.zip", "url": "https://example.invalid/game-linux.zip",
			"sha256": _sha_of(zip_bytes), "size": zip_bytes.size()}}
	var result: int = await _us._apply_desktop_binary()
	eq(result, _us.State.UNAVAILABLE, "apply from the editor: stops before installing")
	check(_us.last_error.contains("update-77.zip"),
		"apply: a verified package already downloaded is used, not fetched again: " + _us.last_error)
	check(FileAccess.file_exists(staged), "apply from the editor: the package is kept")

	_us.pending_artifact["files"] = [{"path": "../escape.so", "size": 1, "sha256": "a".repeat(64)}]
	result = await _us._apply_desktop_binary()
	eq(result, _us.State.FAILED, "apply: a manifest listing a file it cannot install fails")
	eq(_us.last_error, "The update manifest lists files this app cannot install.", "apply: and says why")

	# A listed file named as the running executable, which the manifest calls otherwise.
	_us.pending_artifact["files"] = [{"path": OS.get_executable_path().get_file().to_upper(), "size": 1,
		"sha256": "a".repeat(64)}]
	result = await _us._apply_desktop_binary()
	eq(result, _us.State.FAILED, "apply: a listed file that is the running executable is refused")

	# A process that has swapped a new build in beside itself offers nothing more.
	_us._app_build_installed = true
	result = await _us.check_for_updates()
	eq(result, _us.State.UNAVAILABLE, "after a swap: a check offers nothing")
	eq(_us.last_error, "The new app build is installed. Start the game again to run it.", "after a swap: and says why")
	_us._app_build_installed = false

	_us._clear_pending()
	_us.state = _us.State.IDLE
	_us.last_error = ""
	_wipe_staging()


## A build that needs another app build (#137): read from its manifest, offered as an app
## update is, and taken up once what this app staged and chose is dropped, which is put back
## should installing fail.
## A switch to an app build of this app's own stream sets the choice aside, and should that
## app build never go in, the next launch puts it back (#137).
func _test_left_choice(build: Dictionary, base: Dictionary, offered: Dictionary) -> void:
	var config: LauncherConfig = _bi.config
	var saved_kept := config.kept_builds
	config.kept_builds = 2
	var selection_path: String = _us._build_info_constant("SELECTION_PATH")
	var own := "." + "launcher-left-%d" % _bi.binary_version
	var other_own := "." + "launcher-left-%d" % (_bi.binary_version + 1)
	var own_stream := offered.duplicate()
	own_stream["branch"] = _us.own_stream_branch()
	var leave := func() -> Dictionary:
		_wipe_chosen()
		_bi.clear_state()
		var chosen := _make_chosen("left")
		_bi.write_state({"content_version": 99, "pack_path": "user://content/content-99.pck", "size": 1, "sha256": ""})
		_bi.write_selection(chosen)
		_us._clear_pending()
		_us._settle_chosen_offer(_start_check(), own_stream, _ok(base))
		return _us._leave_for_app_build()

	var left: Dictionary = leave.call()
	var state_bytes: PackedByteArray = left.get(_bi.STATE_PATH, PackedByteArray())
	var selection_bytes: PackedByteArray = left.get(selection_path, PackedByteArray())
	eq([_us.pending_app_switch().get("other_app"), left.size()], [false, 2], "(setup) leaving for this app's own app build")
	eq([_read_bytes(_bi.STATE_PATH + own), _read_bytes(selection_path + own)], [state_bytes, selection_bytes],
		"left choice: set aside, with the staged update its record is fingerprinted against")
	eq(_kept_tags(), ["tag-left"], "left choice: its pack is kept on the device")
	_us._restore_files({})
	check(FileAccess.file_exists(selection_path + own), "left choice: a retry of the installer leaves what the first try set aside")
	_us._restore_files(left)
	eq([_read_bytes(_bi.STATE_PATH), _read_bytes(selection_path), FileAccess.file_exists(_bi.STATE_PATH + own),
		FileAccess.file_exists(selection_path + own)], [state_bytes, selection_bytes, false, false],
		"left choice: put back at once should installing fail to start, and nothing left aside")
	eq(_kept_tags(), [], "left choice: and the kept builds as they were")

	# With a limit of one, the build that would come back is the one kept, not the one running.
	config.kept_builds = 1
	var saved_launch: Dictionary = _us._launch_record
	_wipe_chosen()
	_us._launch_record = _make_chosen("running")
	leave.call()
	eq(_kept_tags(), ["tag-left"], "left choice: kept before the build running, within a limit of one")
	_us._launch_record = saved_launch
	config.kept_builds = 2

	# Two leaves in one session leave one pair: the second choice, with no staged update.
	leave.call()
	_make_chosen("second")
	_bi.write_selection(_make_chosen("second"))
	_us._settle_chosen_offer(_start_check(), own_stream, _ok(base))
	_us._leave_for_app_build()
	eq([str(_bi.read_selection().get("tag")), _us._left_asides()], ["tag-second", []],
		"left choice: a second leave drops what the first set aside; its own choice, for a newer app build, stays (#149)")

	# A choice recorded or ended since is the player's: nothing left before comes back.
	var since := {
		"a return to the app's own stream": func() -> void:
			_bi.selected_tag = "tag-left"
			_us._return_to_own_stream()
			_bi.selected_tag = "",
		"the running build chosen again": func() -> void:
			_us._launch_record = _make_chosen("running")
			_us._keep_running_build("main", false)
			_us._launch_record = saved_launch,
		"another build chosen": func() -> void:
			var third := _make_chosen("third")
			var c := {"branch": "feature/third", "build": _us._catalog_build(_json(_cat_build("tag-third", 5)), DOWNLOADS),
				"follow": false, "offer": false}
			_us._check_serial += 1
			_us._busy = true
			_us._switching = true
			_us._pending_choice = c
			_us.pending_kind = "chosen"
			_us._set_state(_us.State.CHECKING)
			eq(_us._settle_choice(_us._check_serial, _us._generation, c,
				_ok(_build_manifest(5, _bi.binary_version, third["sha256"], int(third["size"])))), _us.State.RESTART_REQUIRED,
				"(setup) another build chosen, from its pack on the device"),
	}
	for what: String in since:
		leave.call()
		(since[what] as Callable).call()
		eq(_us._left_asides(), [], "left choice: dropped by %s" % what)
		var chosen_now := _read_bytes(selection_path)
		_us._choice_awaits_restart = false
		_us._recover_left_choice()
		eq([_read_bytes(selection_path), _us._choice_awaits_restart], [chosen_now, false],
			"left choice: and not put back after %s" % what)
	_us._clear_pending()
	_us._finish(_us.State.IDLE, "")

	# The app build never went in: the next launch, run without a choice, puts it back.
	leave.call()
	_us._choice_awaits_restart = false
	_us._recover_left_choice()
	eq([_read_bytes(_bi.STATE_PATH), _read_bytes(selection_path), _us._choice_awaits_restart, _us.pending_switch()],
		[state_bytes, selection_bytes, true, "switch"], "left choice: put back at the next launch, which asks for a restart")
	check(not FileAccess.file_exists(_bi.STATE_PATH + own) and not FileAccess.file_exists(selection_path + own),
		"left choice: (nothing left aside)")
	eq(_kept_tags(), [], "left choice: chosen again, no longer kept")
	var restored: Dictionary = _bi.read_selection()
	eq([str(restored.get("default_state_sha256")) == _bi._default_state_digest(), _bi._selection_problem(restored)], [true, ""],
		"left choice: a record the next launch mounts")
	_us._choice_awaits_restart = false

	# What rules it out: the asides are dropped, and nothing is put back.
	var dropped := {
		"another app build set it aside, so that one went in": func() -> void:
			for path: String in [_bi.STATE_PATH, selection_path]:
				DirAccess.rename_absolute(path + own, path + other_own),
		"a choice was made since": func() -> void: _write_text(selection_path, "{}"),
		"an update was staged since": func() -> void: _write_text(_bi.STATE_PATH, "{}"),
		"its pack is gone": func() -> void: _wipe_chosen(),
		"its staged update was not set aside with it": func() -> void:
			DirAccess.remove_absolute(_bi.STATE_PATH + own),
		"it is a day old": func() -> void: pass,
	}
	for what: String in dropped:
		leave.call()
		(dropped[what] as Callable).call()
		var before := [_read_bytes(_bi.STATE_PATH), _read_bytes(selection_path)]
		_us._choice_awaits_restart = false
		var now := int(Time.get_unix_time_from_system())
		_us._recover_left_choice(now + _us.LEFT_MAX_AGE if what == "it is a day old" else now)
		eq([_read_bytes(_bi.STATE_PATH), _read_bytes(selection_path), _us._choice_awaits_restart], before + [false],
			"left choice: not put back when %s" % what)
		var lingering := []
		for path: String in [_bi.STATE_PATH, selection_path]:
			for suffix: String in [own, other_own]:
				if FileAccess.file_exists(path + suffix):
					lingering.append((path + suffix).get_file())
		eq(lingering, [], "left choice: and dropped, when %s" % what)

	# Another app's: the player has left this one, and nothing comes back on returning.
	_wipe_chosen()
	_bi.clear_state()
	var chosen := _make_chosen("other")
	_bi.write_selection(chosen)
	_us._clear_pending()
	_us._settle_chosen_offer(_start_check(), offered, _ok(base))
	left = _us._leave_for_app_build()
	eq([_us.pending_app_switch().get("other_app"), left.keys(), FileAccess.file_exists(selection_path + own)],
		[true, [selection_path], false], "left choice: none for another app's app build")
	_us._clear_pending()
	_wipe_chosen()
	_bi.clear_state()
	config.kept_builds = saved_kept


## Branches a game's LauncherConfig.app_identities makes one installed app (#148): a build of
## one is this app on another, so switching to it replaces this app, keeps its saves, and
## leaves what a launch of this app would need should the switch never go in.
func _test_shared_app(base: Dictionary, offered: Dictionary) -> void:
	var config: LauncherConfig = _bi.config
	var saved_identities := config.app_identities.duplicate()
	# What the app it runs in was stamped with, a release app's "" on CI: the pretend qa build
	# below names itself from the config, as an app stamped before launcher 2.22.0 does.
	var saved_stamp: Variant = _us._identity_stamp
	_us._identity_stamp = null
	var selection_path: String = _us._build_info_constant("SELECTION_PATH")
	var own := "." + "launcher-left-%d" % _bi.binary_version
	eq([_us.app_identity("main"), _us.app_identity("qa"), _us.is_other_app("qa")], ["", "qa", true],
		"shared app: with no mapping, each branch is an app of its own, as before")
	# The stamp is the one in the build_version.gd the app was built with, none from an older one.
	eq(_us._stamped_identity(), (load("res://build_version.gd") as Script).get_script_constant_map().get("APP_IDENTITY"),
		"shared app: the identity stamped into the app is read")
	config.app_identities = {"qa": "test", "beta": "test"}
	eq([_us.app_identity("main"), _us.app_identity("qa"), _us.app_identity("beta"), _us.app_identity("other")],
		["", "test", "test", "other"], "shared app: branches mapped to one name are that app; others their own")
	eq([_us.is_other_app("main"), _us.is_other_app("qa")], [false, true],
		"shared app: to the release app, a mapped branch's build is still another app")
	# Not from a binary config, which ci/prepare_build.sh cannot read: every branch its own app.
	var config_setting: String = _bi.CONFIG_PATH_SETTING
	var saved_path: Variant = ProjectSettings.get_setting(config_setting, null)
	ProjectSettings.set_setting(config_setting, "res://launcher_config.res")
	eq(_us.app_identity("qa"), "qa", "shared app: a .res config's mapping is not read, as the pipeline cannot")
	ProjectSettings.set_setting(config_setting, saved_path)
	_bi.release_branch = "qa"
	eq([_us.is_other_app("qa"), _us.is_other_app("beta"), _us.is_other_app("other"), _us.is_other_app("main")],
		[false, false, true, true], "shared app: to a qa build, beta's builds are this app; other's and the release's are not")

	# Switching to beta's app build from qa's: this app, replaced; its staged update stays, as
	# beta's build discards an update staged by qa's, and its choice is set aside.
	_wipe_chosen()
	_bi.clear_state()
	DirAccess.make_dir_recursive_absolute(_bi.CONTENT_DIR)
	var pack: String = _bi.CONTENT_DIR.path_join("content-99.pck")
	_write_text(pack, "qa's update")
	_bi.write_state({"content_version": 99, "branch": "qa", "pack_path": pack,
		"size": FileAccess.open(pack, FileAccess.READ).get_length(), "sha256": FileAccess.get_sha256(pack)})
	_bi.write_selection(_make_chosen("qa-choice"))
	var state_bytes := _read_bytes(_bi.STATE_PATH)
	var beta := offered.duplicate()
	beta["branch"] = "beta"
	_us._clear_pending()
	_us._settle_chosen_offer(_start_check(), beta, _ok(base))
	eq(_us.pending_app_switch().get("other_app"), false, "shared app: the switch is to this app")
	check(_us._switch_discards(_bi.read_state()), "shared app: beta's build discards qa's staged update, newer as it is")
	var left: Dictionary = _us._leave_for_app_build(false, true)
	eq([left.keys(), _read_bytes(_bi.STATE_PATH) == state_bytes, FileAccess.file_exists(pack), FileAccess.file_exists(selection_path)],
		[[], true, true, true], "shared app: for beta's newer app build, qa's staged update and choice stay, for it to drop")
	_us._restore_files(left)
	_us._clear_pending()

	# The confirmation says so: this same app, replaced, with its saves.
	var launcher: Node = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	root.add_child(launcher)
	var lines: PackedStringArray = launcher._app_switch_lines("beta", _bi.binary_version + 1, 10)
	eq(lines[lines.size() - 1], "Builds of beta are this same app: it replaces this one, and keeps this app's saves and settings.",
		"shared app: the confirmation says it is this same app, with its saves")
	check(not "\n".join(lines).contains("its own saves"), "shared app: and not that it keeps saves of its own")
	_bi.release_branch = ""
	lines = launcher._app_switch_lines("qa", _bi.binary_version + 1, 10)
	eq(lines[lines.size() - 1], "It is the test app, which keeps its own saves and settings. This app's saves stay on this device, for when you come back to it.",
		"shared app: from the release app, the other app is named as its icon is")
	root.remove_child(launcher)
	launcher.free()

	# The app's own name is the one stamped into it, which a content update's config cannot
	# change: a qa app built before qa was mapped stays the qa app.
	_bi.release_branch = "qa"
	_us._identity_stamp = "qa"
	eq([_us.own_app_identity(), _us.is_other_app("beta"), _us.is_other_app("qa")], ["qa", true, true],
		"shared app: an app's own name is the stamped one, whatever a later config says: qa's new builds are the test app")
	_us._identity_stamp = "test"
	check(not _us.is_other_app("beta"), "shared app: stamped as the test app, beta's builds are this app")
	# Names the pipeline makes one package segment and one directory are one app.
	config.app_identities = {"beta": "Test", "rc": "test.app"}
	check(not _us.is_other_app("beta"), "shared app: names that differ only in case are one app")
	_us._identity_stamp = "test-app"
	check(not _us.is_other_app("rc"), "shared app: nor in punctuation")
	eq([_us._app_key("1x", true), _us._app_key("1x", false), _us._app_key("Rc.1", true)], ["b1x", "1x", "rc_1"],
		"shared app: keys as prepare_build.sh makes a package segment and a directory name")
	_us._identity_stamp = null
	config.app_identities = {"qa": "test", "beta": "test"}

	# Android refuses an older versionCode, each build's content version, and branches that are one
	# app number theirs apart: the warning goes by content.
	var saved_base: int = _bi.base_content_version
	_bi.base_content_version = 50
	eq([_us.app_build_may_be_refused("beta", _bi.binary_version + 1, 40), _us.app_build_may_be_refused("beta", _bi.binary_version - 1, 60),
		_us.app_build_may_be_refused("other", _bi.binary_version + 1, 40), _us.app_build_may_be_refused("beta", _bi.binary_version - 1, -1)],
		[true, false, false, true], "shared app: Android may refuse an app build of lower content, whatever its app build")
	_bi.base_content_version = saved_base

	# Abandoned for an older app build of beta: qa's staged update stays, its choice comes back.
	_wipe_chosen()
	_bi.clear_state()
	_write_text(pack, "qa's update")
	_bi.write_state({"content_version": 99, "branch": "qa", "pack_path": pack,
		"size": FileAccess.open(pack, FileAccess.READ).get_length(), "sha256": FileAccess.get_sha256(pack)})
	_bi.write_selection(_make_chosen("qa-choice"))
	state_bytes = _read_bytes(_bi.STATE_PATH)
	var selection_bytes := _read_bytes(selection_path)
	var older := base.duplicate(true)
	older["binary_version"] = _bi.binary_version - 1
	_us._clear_pending()
	_us._settle_chosen_offer(_start_check(), beta, _ok(older))
	_us._leave_for_app_build(false, true)
	_us._choice_awaits_restart = false
	_us._note_launch_staged()
	eq([_read_bytes(_bi.STATE_PATH) == state_bytes, _read_bytes(selection_path) == selection_bytes, _us._choice_awaits_restart,
		_us._left_asides()], [true, true, true, []], "shared app: abandoned, qa's choice comes back against its staged update")
	_us._clear_pending()

	# Back to the default branch's app, which is another app: what this one staged and chose is
	# dropped on Windows and Linux, as for any other app.
	var default_build := offered.duplicate()
	default_build["branch"] = _us.default_branch()
	_us._settle_chosen_offer(_start_check(), default_build, _ok(base))
	left = _us._leave_for_app_build()
	eq([_us.pending_app_switch().get("other_app"), left.keys()], [true, [_bi.STATE_PATH, selection_path]],
		"shared app: returning to the release app leaves this one, as another app")
	_us._restore_files(left)
	_us._clear_pending()

	config.app_identities = saved_identities
	_bi.release_branch = ""
	_us._identity_stamp = saved_stamp
	_wipe_chosen()
	_bi.clear_state()


## A test edition whose every catalog build is one installed app (#159): the default branch's,
## another's, and a branch made after this app, all this app; Return to default build still
## goes to the configured default.
func _test_one_app_catalog(base: Dictionary, offered: Dictionary) -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.catalog_is_one_app, config.build_catalog_default_branch, config.app_identities.duplicate()]
	var saved_stamp: Variant = _us._identity_stamp
	var selection_path: String = _us._build_info_constant("SELECTION_PATH")
	var own := "." + "launcher-left-%d" % _bi.binary_version
	# The issue's case: the catalog's default is a test branch, and a beta build is installed.
	config.app_identities = {"preview": "test", "beta": "test"}
	config.build_catalog_default_branch = "preview"
	_bi.release_branch = "beta"
	_us._identity_stamp = null
	eq([_us.is_other_app("preview"), _us.is_other_app("brand-new")], [true, true],
		"one-app catalog: (off) the default branch's builds and a new branch's are other apps, as before")
	config.catalog_is_one_app = true
	for stamp: Variant in [null, "test"]:
		_us._identity_stamp = stamp
		eq([_us.is_other_app("preview"), _us.is_other_app("beta"), _us.is_other_app("brand-new"), _us.is_other_app("main")],
			[false, false, false, false], "one-app catalog: every build is this app, stamped %s" % [stamp])
	# Only for an app packaged as the one app: a beta build packaged as its own, which a content
	# update turned the field on for, is still its own app.
	_us._identity_stamp = "beta"
	check(_us.is_other_app("preview"), "one-app catalog: not for an app packaged as its branch's own")
	# The production app, stamped "", shares this config: to it, every catalog build is the test
	# app, beside it, its own default branch's too.
	_us._identity_stamp = ""
	eq([_us.is_other_app("preview"), _us.is_other_app("beta"), _us.is_other_app("brand-new"), _us.is_other_app("main")],
		[true, true, true, true], "one-app catalog: to the production app, every build is the test app, another")
	# Nor when app_identities names more than one app, which the pipeline refuses.
	_us._identity_stamp = null
	config.app_identities = {"preview": "test", "beta": "other"}
	check(_us.is_other_app("brand-new"), "one-app catalog: not when app_identities names two apps")
	config.app_identities = {"preview": "test", "beta": "test"}
	_us._identity_stamp = "test"
	eq(_us.default_branch(), "preview", "one-app catalog: Return to default build still goes to the configured default")
	# Not from a binary config, which ci/prepare_build.sh cannot read either.
	var config_setting: String = _bi.CONFIG_PATH_SETTING
	var saved_path: Variant = ProjectSettings.get_setting(config_setting, null)
	ProjectSettings.set_setting(config_setting, "res://launcher_config.res")
	check(_us.is_other_app("brand-new"), "one-app catalog: not read from a .res config")
	ProjectSettings.set_setting(config_setting, saved_path)

	# Back to the default branch, on app builds either side of this one, with beta's staged update
	# and a choice: this app replaced; the staged update stays, as the default's build discards
	# another stream's; the choice stays for a newer app build to drop, or is set aside.
	var pack: String = _bi.CONTENT_DIR.path_join("content-99.pck")
	var stage := func() -> void:
		_wipe_chosen()
		_bi.clear_state()
		DirAccess.make_dir_recursive_absolute(_bi.CONTENT_DIR)
		_write_text(pack, "beta's update")
		_bi.write_state({"content_version": 99, "branch": "beta", "pack_path": pack,
			"size": FileAccess.open(pack, FileAccess.READ).get_length(), "sha256": FileAccess.get_sha256(pack)})
		_bi.write_selection(_make_chosen("beta-choice"))
	var to_default := offered.duplicate()
	to_default["branch"] = "preview"
	var older := base.duplicate(true)
	older["binary_version"] = _bi.binary_version - 1
	_us._identity_stamp = "test"
	for manifest: Dictionary in [base, older]:
		var newer: bool = int(manifest["binary_version"]) > int(_bi.binary_version)
		stage.call()
		var state_bytes := _read_bytes(_bi.STATE_PATH)
		var selection_bytes := _read_bytes(selection_path)
		_us._clear_pending()
		_us._settle_chosen_offer(_start_check(), to_default, _ok(manifest))
		eq(_us.pending_app_switch().get("other_app"), false, "one-app catalog: the default's app build is this app (%s)" % ("newer" if newer else "older"))
		var left: Dictionary = _us._leave_for_app_build(false, true)
		eq([left.keys(), _read_bytes(_bi.STATE_PATH) == state_bytes, FileAccess.file_exists(selection_path + own)],
			[[] if newer else [selection_path], true, not newer],
			"one-app catalog: the staged update stays; the choice %s" % ("too" if newer else "is set aside"))
		# Abandoned: the next launch has both again.
		_us._choice_awaits_restart = false
		_us._note_launch_staged()
		eq([_read_bytes(_bi.STATE_PATH) == state_bytes, _read_bytes(selection_path) == selection_bytes, _us._left_asides()],
			[true, true, []], "one-app catalog: abandoned, the app has its staged update and its choice (%s)" % ("newer" if newer else "older"))
		_us._clear_pending()

	# The default's builds are branch builds here, stamped with its name: an update preview's
	# build staged is one an older preview app build would mount, so it is set aside.
	_bi.release_branch = "preview"
	stage.call()
	_bi.clear_selection()
	var preview_state: Dictionary = _bi.read_state()
	preview_state["branch"] = "preview"
	_bi.write_state(preview_state)
	_us._clear_pending()
	_us._settle_chosen_offer(_start_check(), to_default, _ok(older))
	eq(_us._leave_for_app_build(false, false).keys(), [_bi.STATE_PATH],
		"one-app catalog: an update of the default's stream, stamped with its name, is set aside for its older app build")
	_us._drop_left_choice()
	_bi.clear_state()
	_us._clear_pending()
	# And from preview to beta's newer app build: beta's build discards preview's update.
	stage.call()
	preview_state = _bi.read_state()
	preview_state["branch"] = "preview"
	_bi.write_state(preview_state)
	var to_beta := offered.duplicate()
	to_beta["branch"] = "beta"
	_us._settle_chosen_offer(_start_check(), to_beta, _ok(base))
	eq([_us.pending_app_switch().get("other_app"), _us._leave_for_app_build(false, false)], [false, {}],
		"one-app catalog: from preview to beta's newer app build, this app, its update and choice left in place")
	_us._clear_pending()
	_bi.release_branch = "beta"

	# The confirmation says it is this same app.
	var launcher: Node = (load("res://addons/launcher/launcher.tscn") as PackedScene).instantiate()
	root.add_child(launcher)
	var lines: PackedStringArray = launcher._app_switch_lines("preview", _bi.binary_version + 1, 10)
	eq(lines[lines.size() - 1], "Builds of preview are this same app: it replaces this one, and keeps this app's saves and settings.",
		"one-app catalog: the confirmation says the default's build is this same app")
	root.remove_child(launcher)
	launcher.free()

	config.catalog_is_one_app = saved[0]
	config.build_catalog_default_branch = saved[1]
	config.app_identities = saved[2]
	_bi.release_branch = ""
	_us._identity_stamp = saved_stamp
	_wipe_chosen()
	_bi.clear_state()


## A switch to an app build of the app's own stream that never goes in leaves the app its
## staged update, with its pack, as well as its choice (#149).
func _test_abandoned_switch(base: Dictionary, offered: Dictionary) -> void:
	var config: LauncherConfig = _bi.config
	var saved_kept := config.kept_builds
	config.kept_builds = 2
	var real_binary: int = _bi.binary_version
	_bi.binary_version = 5
	var selection_path: String = _us._build_info_constant("SELECTION_PATH")
	var own := "." + "launcher-left-%d" % _bi.binary_version
	var own_stream := offered.duplicate()
	own_stream["branch"] = _us.own_stream_branch()
	# The build switched to, of content 4: on app build 6, newer than this one, or 4, older.
	var newer := base.duplicate(true)
	newer["binary_version"] = 6
	var older := base.duplicate(true)
	older["binary_version"] = 4
	var target := [newer]
	# A staged update of [param version], with a pack, and the switch to target's app build
	# offered; with a choice when [param label] is given.
	var stage := func(version: int, label: String) -> String:
		_wipe_chosen()
		_bi.clear_state()
		_remove_tree(_us.LEFT_PACK_DIR)
		for aside: String in _us._left_asides():
			DirAccess.remove_absolute(aside)
		DirAccess.make_dir_recursive_absolute(_bi.CONTENT_DIR)
		var pack: String = _bi.CONTENT_DIR.path_join("content-%d.pck" % version)
		_write_text(pack, "pack %d" % version)
		_bi.write_state({"content_version": version, "branch": _us._release_branch(), "pack_path": pack,
			"size": FileAccess.open(pack, FileAccess.READ).get_length(), "sha256": FileAccess.get_sha256(pack)})
		if not label.is_empty():
			_bi.write_selection(_make_chosen(label))
		_us._clear_pending()
		_us._settle_chosen_offer(_start_check(), own_stream, _ok(target[0]))
		return pack
	# What a launch of this app with no staged update does to the content directory.
	var launch_without_state := func() -> void:
		if not FileAccess.file_exists(_bi.STATE_PATH):
			_bi._sweep_content_dir("")
		_us._choice_awaits_restart = false
		_us._note_launch_staged()

	# Newer content on the app build switched to: the staged update stays, as that one discards it.
	var pack: String = stage.call(3, "")
	var state_bytes := _read_bytes(_bi.STATE_PATH)
	eq(_us.pending_app_switch().get("content_version"), 4, "(setup) the app build switched to ships content 4")
	var left: Dictionary = _us._leave_for_app_build(false, true)
	eq([left, _read_bytes(_bi.STATE_PATH) == state_bytes, FileAccess.file_exists(pack), _us._left_asides()], [{}, true, true, []],
		"abandoned switch: a staged update the app build switched to discards is left as it is")
	check(_us._switch_discards(_bi.read_state()), "abandoned switch: (that app build discards it as stale)")
	# At the build's own content it stays; one above it would mount there, and is set aside.
	stage.call(4, "")
	eq(_us._leave_for_app_build(false, true), {}, "abandoned switch: a staged update at the build's content stays")
	stage.call(5, "")
	eq(_us._leave_for_app_build(false, true).keys(), [_bi.STATE_PATH], "abandoned switch: one above it is set aside")
	# With a choice, for a newer app build: the choice stays too. That app build drops a choice made
	# on an older one, saying nothing, and this app, started again, runs it still.
	pack = stage.call(3, "up")
	state_bytes = _read_bytes(_bi.STATE_PATH)
	var selection_bytes := _read_bytes(selection_path)
	left = _us._leave_for_app_build(false, true)
	eq([left, _read_bytes(_bi.STATE_PATH) == state_bytes, _read_bytes(selection_path) == selection_bytes, _us._left_asides(), _kept_tags()],
		[{}, true, true, [], []], "abandoned switch: with a choice, for a newer app build, both stay")
	_bi.binary_version = 6
	_bi.selection_error = ""
	var mounted: bool = _bi._mount_selected_build()
	_bi.binary_version = 5
	eq([mounted, _bi.selection_error, FileAccess.file_exists(selection_path)], [false, "", false],
		"abandoned switch: which that app build drops, saying nothing")
	# For an older app build, which would refuse the choice: it is set aside, and comes back with
	# the staged update still in place.
	target[0] = older
	pack = stage.call(3, "down")
	state_bytes = _read_bytes(_bi.STATE_PATH)
	selection_bytes = _read_bytes(selection_path)
	left = _us._leave_for_app_build(false, true)
	eq([left.keys(), FileAccess.file_exists(_bi.STATE_PATH + own), FileAccess.file_exists(selection_path + own)],
		[[selection_path], false, true], "abandoned switch: with a choice, for an older app build, only the choice leaves")
	launch_without_state.call()
	eq([_read_bytes(_bi.STATE_PATH) == state_bytes, _read_bytes(selection_path) == selection_bytes, _us._choice_awaits_restart,
		_us._left_asides()], [true, true, true, []], "abandoned switch: and comes back, against the staged update left in place")
	eq(_bi._selection_problem(_bi.read_selection()), "", "abandoned switch: a choice the next launch mounts")
	eq(_kept_tags(), [], "abandoned switch: chosen again, no longer kept")
	target[0] = newer

	# Older content on the app build switched to, on Android: set aside, its pack moved out of the
	# content directory, which the next launch without a staged update empties.
	pack = stage.call(99, "")
	state_bytes = _read_bytes(_bi.STATE_PATH)
	var moved: String = _us._left_pack_path(pack, _bi.binary_version)
	left = _us._leave_for_app_build(false, true)
	eq([left.keys(), FileAccess.file_exists(_bi.STATE_PATH), FileAccess.file_exists(_bi.STATE_PATH + own),
		FileAccess.file_exists(pack), FileAccess.file_exists(moved)], [[_bi.STATE_PATH], false, true, false, true],
		"abandoned switch: a staged update that would mount there is set aside, with its pack")
	launch_without_state.call()
	eq([_read_bytes(_bi.STATE_PATH) == state_bytes, FileAccess.file_exists(pack), _us._left_asides(), _us._choice_awaits_restart],
		[true, true, [], false], "abandoned switch: the next launch puts it back, its pack too")
	eq([_us._staged_this_session(), await _us.check_for_updates(), _us.status_text()],
		[true, _us.State.RESTART_REQUIRED, "Update ready — restart to finish."],
		"abandoned switch: and the bar asks for the restart that mounts it, offering no download")
	_us._finish(_us.State.IDLE, "")
	# With a choice: both come back, and the choice mounts against the staged update.
	pack = stage.call(99, "down")
	state_bytes = _read_bytes(_bi.STATE_PATH)
	selection_bytes = _read_bytes(selection_path)
	moved = _us._left_pack_path(pack, _bi.binary_version)
	_us._leave_for_app_build(false, true)
	launch_without_state.call()
	eq([_read_bytes(_bi.STATE_PATH) == state_bytes, _read_bytes(selection_path) == selection_bytes, FileAccess.file_exists(pack),
		_us._choice_awaits_restart, _us._left_asides()], [true, true, true, true, []],
		"abandoned switch: with a choice, both come back, and the pack")
	eq(_bi._selection_problem(_bi.read_selection()), "", "abandoned switch: a choice the next launch mounts, with that update")
	# The pack running now is copied, not moved: Godot reads a mounted pack from its path for as
	# long as the game runs, so a player who declines the installer plays on from it.
	pack = stage.call(99, "")
	state_bytes = _read_bytes(_bi.STATE_PATH)
	moved = _us._left_pack_path(pack, _bi.binary_version)
	var saved_active: String = _bi.active_pack_path
	_bi.active_pack_path = pack
	_us._leave_for_app_build(false, true)
	_bi.active_pack_path = saved_active
	eq([FileAccess.file_exists(pack), _read_bytes(moved) == _read_bytes(pack)], [true, true],
		"abandoned switch: the pack running is copied aside, and stays where the game reads it")
	launch_without_state.call()
	eq([_read_bytes(_bi.STATE_PATH) == state_bytes, FileAccess.file_exists(pack), _us._left_asides()], [true, true, []],
		"abandoned switch: and comes back from its copy")
	_us._finish(_us.State.IDLE, "")
	# Installing never started: put back at once, pack and all.
	pack = stage.call(99, "")
	state_bytes = _read_bytes(_bi.STATE_PATH)
	left = _us._leave_for_app_build(false, true)
	_us._restore_files(left)
	eq([_read_bytes(_bi.STATE_PATH) == state_bytes, FileAccess.file_exists(pack), _us._left_asides()], [true, true, []],
		"abandoned switch: put back at once should the installer not open")
	# However long after: set aside for this app build, it can only be this app build's.
	var now := int(Time.get_unix_time_from_system())
	pack = stage.call(99, "")
	state_bytes = _read_bytes(_bi.STATE_PATH)
	_us._leave_for_app_build(false, true)
	_bi._sweep_content_dir("")
	_us._recover_left_choice(now + 30 * _us.LEFT_MAX_AGE)
	eq([_read_bytes(_bi.STATE_PATH) == state_bytes, FileAccess.file_exists(pack), _us._left_asides()], [true, true, []],
		"abandoned switch: a staged update comes back however long after")
	# A choice a day old does not, and its record stays away: the staged update comes back alone.
	pack = stage.call(99, "old")
	state_bytes = _read_bytes(_bi.STATE_PATH)
	_us._leave_for_app_build(false, true)
	_bi._sweep_content_dir("")
	_us._choice_awaits_restart = false
	# Read again: a second may have passed since, and the choice would be that much short of a day.
	now = int(Time.get_unix_time_from_system())
	_us._recover_left_choice(now + _us.LEFT_MAX_AGE)
	eq([_read_bytes(_bi.STATE_PATH) == state_bytes, FileAccess.file_exists(pack), FileAccess.file_exists(selection_path),
		_us._choice_awaits_restart, _us._left_asides()], [true, true, false, false, []],
		"abandoned switch: a choice a day old stays away, and the staged update comes back without it")
	# Another update staged since: not put back, and the pack set aside removed.
	pack = stage.call(99, "")
	_us._leave_for_app_build(false, true)
	_bi._sweep_content_dir("")
	_write_text(_bi.STATE_PATH, "{}")
	var before := _read_bytes(_bi.STATE_PATH)
	_us._recover_left_choice()
	eq([_read_bytes(_bi.STATE_PATH), FileAccess.file_exists(pack), _us._left_asides(), DirAccess.dir_exists_absolute(_us.LEFT_PACK_DIR)],
		[before, false, [], false], "abandoned switch: not put back, and nothing left aside, when an update was staged since")
	# A launcher before 2.21.5 puts the records back without the pack: it goes back where they name it.
	pack = stage.call(99, "early")
	_us._leave_for_app_build(false, true)
	for path: String in [_bi.STATE_PATH, selection_path]:
		DirAccess.rename_absolute(path + own, path)
	_us._note_launch_staged()
	eq([FileAccess.file_exists(pack), _us._left_asides(), _us._staged_this_session()], [true, [], false],
		"abandoned switch: a pack set aside goes back where records an earlier launcher put back name it, asking no restart")

	# On Windows the helper drops the records once the swap has worked: until then nothing goes.
	pack = stage.call(99, "win")
	state_bytes = _read_bytes(_bi.STATE_PATH)
	selection_bytes = _read_bytes(selection_path)
	left = _us._leave_for_app_build(true)
	eq([left.keys(), _read_bytes(_bi.STATE_PATH) == state_bytes, _read_bytes(selection_path) == selection_bytes,
		FileAccess.file_exists(pack), _kept_tags()], [[_bi.STATE_PATH, selection_path], true, true, true, ["tag-win"]],
		"abandoned switch: on Windows, the records the helper drops stay until it does")
	# The swap failed: the game starts again on its build, as it was, and the choice is not kept twice.
	launch_without_state.call()
	eq([_read_bytes(_bi.STATE_PATH) == state_bytes, _read_bytes(selection_path) == selection_bytes, _us._choice_awaits_restart,
		_us._left_asides(), _kept_tags()], [true, true, false, [], []],
		"abandoned switch: a failed Windows swap starts the game as it was, nothing left aside or kept")
	var script := "\n".join(_us._windows_swap_script())
	check(script.contains("if (Test-Path -LiteralPath $l) { Remove-Item -LiteralPath $l -Force }"),
		"abandoned switch: a record the Windows helper cannot drop undoes the swap")
	eq(_us._helper_leave_order([_bi.STATE_PATH, selection_path]), [selection_path, _bi.STATE_PATH],
		"abandoned switch: the helper drops the choice first, so a failure keeps the staged update")
	var drops := script.find("$Leave.Split('|')")
	check(drops > script.find("'.launcher-new') -Destination $t") and drops < script.find("\n} catch {"),
		"abandoned switch: the Windows helper drops the records after the swap, never when it fails")

	_us._clear_pending()
	_us._finish(_us.State.IDLE, "")
	_wipe_chosen()
	_bi.clear_state()
	_remove_tree(_us.LEFT_PACK_DIR)
	config.kept_builds = saved_kept
	_bi.binary_version = real_binary


func _test_app_build_switch() -> void:
	var config: LauncherConfig = _bi.config
	var saved := [config.update_repo, config.build_catalog_url, config.switch_app_builds]
	config.update_repo = REPO
	config.build_catalog_url = "https://example.invalid/catalog.json"
	_wipe_chosen()
	_bi.clear_state()
	var platform: String = _bi.platform_key()
	var other: int = _bi.binary_version + 1
	var exe := "another app build".to_utf8_buffer()
	var file := "game." + Engine.get_architecture_name()
	var entry := {"file": file, "url": DOWNLOADS + "tag-b/" + file, "sha256": _sha_of(exe), "size": exe.size(), "files": []}
	var base := _build_manifest(4, other, "ab".repeat(32))
	(base["artifacts"] as Dictionary)["binary"] = {platform: entry}
	var build: Dictionary = _us._catalog_build(_json(_cat_build("tag-b", 4)), DOWNLOADS)

	check(_us.switches_app_builds(), "app switch: on by default, on Linux")
	eq([_us.is_other_app("main"), _us.is_other_app("feature/a")], [false, true],
		"app switch: a branch's build comes with another app; the app's own stream's with this one")

	var read: Dictionary = _us._read_chosen_manifest(build, _ok(base))
	eq([str((read.get("binary", {}) as Dictionary).get("url")), read.get("app_build"), read.get("version_name"), read.has("state")],
		[entry["url"], other, "1.4", false],
		"app switch: the build's own app build for this platform is taken up")
	eq(_us._inspected(build, _ok(base)), {"ok": true, "refused": false, "size": exe.size(), "on_device": false,
		"app_build": other, "app_switch": true, "error": "", "content_version": 4}, "app switch: the confirmation reads what it downloads")
	var packaged := base.duplicate(true)
	packaged["artifacts"]["binary"][platform]["package"] = {"file": "game-linux.zip", "url": DOWNLOADS + "tag-b/game-linux.zip",
		"sha256": "cd".repeat(32), "size": 12345}
	eq(_us._inspected(build, _ok(packaged))["size"], 12345, "app switch: its package's size, when it has one")

	# What rules it out leads to the build's release page, as before #137.
	var ruled_out := {
		"switching turned off": func(_m: Dictionary) -> void: config.switch_app_builds = false,
		"a build for another processor": func(m: Dictionary) -> void: m["artifacts"]["binary"][platform]["file"] = "game.other",
		"no checksum": func(m: Dictionary) -> void: m["artifacts"]["binary"][platform]["sha256"] = "",
		"files it cannot install": func(m: Dictionary) -> void: m["artifacts"]["binary"][platform]["files"] = [
			{"path": "../x.so", "size": 1, "sha256": "a".repeat(64)}],
		"no app build for this platform": func(m: Dictionary) -> void: m["artifacts"]["binary"] = {},
	}
	for what: String in ruled_out:
		var m := base.duplicate(true)
		(ruled_out[what] as Callable).call(m)
		read = _us._read_chosen_manifest(build, _ok(m))
		eq([read.get("state"), read.get("release_page"), read.has("binary")],
			[_us.State.UNAVAILABLE, "https://github.com/owner/game/releases/tag/tag-b", false],
			"app switch: %s leads to the release page" % what)
		eq(_us._inspected(build, _ok(m))["app_switch"], false, "app switch: %s is no switch in the confirmation" % what)
		config.switch_app_builds = true

	# A followed branch that moves to another app build: offered as an app update is.
	var offered := {"branch": "feature/a", "build": build, "follow": true, "offer": true}
	var serial := _start_check()
	eq(_us._settle_chosen_offer(serial, offered, _ok(base)), _us.State.BINARY_READY, "app switch: a followed branch's new app build is offered")
	eq([_us.pending_kind, _us.pending_version, _us.pending_branch(), _us.pending_download_size()], ["binary", other, "feature/a", exe.size()],
		"app switch: as that app build, on its branch")
	eq(_us.pending_app_switch(), {"branch": "feature/a", "tag": "tag-b", "version_name": "1.4", "other_app": true, "content_version": 4},
		"app switch: whose app build it is, and that it is another app")
	eq(_us.status_text(), "New build on feature/a available (v1.4).", "app switch: the bar names the branch")
	eq(_us._manual_download_url, "https://github.com/owner/game/releases/tag/tag-b", "app switch: should installing fail, its release page")
	check(not _us._busy, "app switch: the check is over")
	_us._clear_pending()
	eq(_us.pending_app_switch(), {}, "app switch: nothing once nothing is pending")

	# What this app staged and chose is dropped before another build's app build goes in.
	var selection_path: String = _us._build_info_constant("SELECTION_PATH")
	_bi.write_state({"content_version": 99, "pack_path": "user://content/content-99.pck", "size": 1, "sha256": ""})
	var record := FileAccess.open(selection_path, FileAccess.WRITE)
	record.store_string("{\"tag\": \"tag-a\"}")
	record.close()
	var state_bytes := _read_bytes(_bi.STATE_PATH)
	var selection_bytes := _read_bytes(selection_path)
	_us.pending_kind = "binary"
	eq(_us._leave_for_app_build(), {}, "leaving: an ordinary app update drops nothing")
	check(FileAccess.file_exists(_bi.STATE_PATH) and FileAccess.file_exists(selection_path), "leaving: (both kept)")
	serial = _start_check()
	_us._settle_chosen_offer(serial, offered, _ok(base))
	var left: Dictionary = _us._leave_for_app_build()
	eq(left.keys(), [_bi.STATE_PATH, selection_path], "leaving: a switch drops the staged update and the choice")
	check(not FileAccess.file_exists(_bi.STATE_PATH) and not FileAccess.file_exists(selection_path), "leaving: (both gone)")
	_us._restore_files(left)
	eq([_read_bytes(_bi.STATE_PATH), _read_bytes(selection_path)], [state_bytes, selection_bytes],
		"leaving: and puts them back as they were, should installing fail")
	# An ordinary check is never taken for a switch.
	_us.manifest = {"schema": 1, "binary_version": other, "content_version": 1, "version_name": "2.0",
		"artifacts": {"binary": {platform: entry}}}
	eq(_us._interpret_manifest(), _us.State.BINARY_READY, "(setup) an ordinary app update")
	eq([_us.pending_app_switch(), _us.status_text()], [{}, "New app version available (v2.0)."],
		"app switch: a later check's app update is the app's own")
	_us._clear_pending()

	# Chosen in Builds: switched to as an app update; from the editor it stops before
	# installing, having dropped nothing.
	DirAccess.make_dir_recursive_absolute(_bi.STAGING_DIR)
	var staged := FileAccess.open(_bi.STAGING_DIR.path_join("update-%d.x86_64" % other), FileAccess.WRITE)
	staged.store_buffer(exe)
	staged.close()
	var begin := func(c: Dictionary) -> int:
		_us._check_serial += 1
		_us._busy = true
		_us._switching = true
		_us._pending_choice = c
		_us.pending_kind = "chosen"
		_us._set_state(_us.State.CHECKING)
		return _us._check_serial
	# Only the app build the player was told the switch installs (#137): none from a page that
	# promised a content pack (its manifest could not be read then), or from an offer of one.
	var unconfirmed := {
		"no app build confirmed": {"branch": "main", "build": build, "follow": false, "offer": false},
		"another app build confirmed": {"branch": "main", "build": build, "follow": false, "offer": false, "app_build": other + 1},
		"a content offer": {"branch": "main", "build": build, "follow": true, "offer": true},
	}
	for what: String in unconfirmed:
		var c: Dictionary = unconfirmed[what]
		var refused: int = await _us._settle_choice(begin.call(c), _us._generation, c, _ok(base))
		eq([refused, _us.pending_kind, _us._switching, _us._busy, _us.pending_app_switch()],
			[_us.State.UNAVAILABLE, "", false, false, {}], "app switch: %s installs nothing" % what)
		eq(_us.last_error, "v1.4 (build 4) needs app build %d, and this is app build %d. Choose it again in Builds to switch to it." % [
			other, _bi.binary_version], "app switch: %s says to choose it again" % what)
	eq([_read_bytes(_bi.STATE_PATH), _read_bytes(selection_path)], [state_bytes, selection_bytes],
		"app switch: nor drops anything")
	check(not FileAccess.file_exists(_bi.STAGING_DIR.path_join("update-%d.x86_64.part" % other)), "app switch: (nor downloads)")
	eq(_us.choose_build.get_argument_count(), 4, "app switch: choose_build() takes the confirmed app build")
	_us._app_build_installed = true
	eq([_us.choose_build("main", build, false, other), _us.last_error], [_us.State.UNAVAILABLE,
		"The new app build is installed. Start the game again to run it."], "app switch: none once an app build is in place")
	_bi.selected_tag = "tag-x"
	eq([_us.return_to_default(), _us.pending_switch()], [_us.State.UNAVAILABLE, ""], "app switch: nor a return")
	_bi.selected_tag = ""
	_us._app_build_installed = false

	var choice := {"branch": "main", "build": build, "follow": false, "offer": false, "app_build": other}
	serial = begin.call(choice)
	var outcome: int = await _us._settle_choice(serial, _us._generation, choice, _ok(base))
	eq(outcome, _us.State.UNAVAILABLE, "app switch from the editor: stops before installing")
	check(_us.last_error.contains("update-%d.x86_64" % other), "app switch: the verified download is used: " + _us.last_error)
	eq([_us.pending_kind, _us._switching, _us._busy, _us.pending_app_switch()], ["", false, false, {}],
		"app switch: one that went no further leaves nothing pending")
	eq([_read_bytes(_bi.STATE_PATH), _read_bytes(selection_path)], [state_bytes, selection_bytes],
		"app switch: nor drops anything, as nothing was installed")

	await _test_left_choice(build, base, offered)
	await _test_abandoned_switch(base, offered)
	await _test_shared_app(base, offered)
	await _test_one_app_catalog(base, offered)

	config.update_repo = saved[0]
	config.build_catalog_url = saved[1]
	config.switch_app_builds = saved[2]
	_us._manual_download_url = ""
	_us.manual_download_needed = false
	_us.manifest = {}
	_bi.clear_state()
	_wipe_chosen()
	_wipe_staging()
	_us._finish(_us.State.IDLE, "")
