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
	for path: String in [_bi.STATE_PATH, _us.CHANGELOG_CACHE_PATH, _bi.SELECTION_PATH]:
		if FileAccess.file_exists(path):
			print("REFUSING: %s exists. Run with HOME=$(mktemp -d) so user:// is scratch." % path)
			quit(2)
			return

	_test_format_entries()
	_test_full_changelog()
	_test_pending_and_has_notes()
	_test_more_changelog()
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
	# Last: it hides files from this process's res://, which nothing after it may need.
	_test_removal_pack()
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

	# the cache stands in for the manifest, but never overrides a non-empty one
	_reset_build(2)
	var f := FileAccess.open(_us.CHANGELOG_CACHE_PATH, FileAccess.WRITE)
	f.store_string(JSON.stringify({"changelog": [_entry(5, ["cached"]), _entry(4, ["cached"])]}))
	f.close()
	eq(_versions(_us.full_changelog()), [5, 4], "empty manifest falls back to the cached history")
	_us.manifest = {"changelog": [_entry(9, ["live"])]}
	eq(_versions(_us.full_changelog()), [9], "a non-empty manifest ignores the cache")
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
	_bi._chosen_files = {}
	# As after a launch that started. This process is not in a running tree, so it cannot run
	# _on_chosen_build_first_frame() itself; the exported-game runs in the PR cover that.
	DirAccess.remove_absolute(_bi.SELECTION_STARTING_PATH)
	return _bi._mount_selected_build()


func _wipe_chosen() -> void:
	_bi.clear_selection()
	_remove_tree(_bi.BUILDS_DIR)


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
	_bi._chosen_files = {}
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

	# A launch that never got the chosen build to its first frame ends the choice at the next.
	var stuck := _make_chosen("e")
	_bi.write_selection(stuck)
	_reset_build(5)
	_bi.selection_error = ""
	check(_bi._mount_selected_build(), "(setup) chosen build e mounted, and never started")
	_bi.selection_error = ""
	check(not _bi._mount_selected_build(), "a chosen build that did not start last time: not mounted")
	check("did not start" in _bi.selection_error, "a chosen build that did not start last time: says why")
	check(_bi.read_selection().is_empty() and not FileAccess.file_exists(_bi.SELECTION_STARTING_PATH),
			"a chosen build that did not start last time: dropped")
	_bi.write_selection(stuck)
	check(_mount_chosen_from_clean(5), "a chosen build that started: mounted again")

	# What clears the marker: a frame with a scene in the tree, however many frames that takes.
	check(FileAccess.file_exists(_bi.SELECTION_STARTING_PATH), "(setup) a mounted choice is marked as starting")
	process_frame.connect(_bi._on_chosen_build_frame)
	_bi._on_chosen_build_frame()
	check(FileAccess.file_exists(_bi.SELECTION_STARTING_PATH), "a frame with no scene yet: still starting")
	check(process_frame.is_connected(_bi._on_chosen_build_frame), "a frame with no scene yet: still watching")
	var scene := Node.new()
	root.add_child(scene)
	current_scene = scene
	_bi._on_chosen_build_frame()
	check(not FileAccess.file_exists(_bi.SELECTION_STARTING_PATH), "a frame with a scene: started, the marker is gone")
	check(not process_frame.is_connected(_bi._on_chosen_build_frame), "a frame with a scene: no longer watching")
	current_scene = null
	scene.free()
	check(_mount_chosen_from_clean(5), "a chosen build that started: mounted at the next launch")
	_wipe_chosen()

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
	var with_uid := {"addons/launcher/launcher.gd.remap": true, "addons/launcher/build_info.gd.remap": true,
			"addons/launcher/update_service.gd.remap": true}
	eq(_bi._first_missing_start_file(with_uid), "", "start files: a main scene given as uid:// is the file it names")
	with_uid.erase("addons/launcher/launcher.gd.remap")
	eq(_bi._first_missing_start_file(with_uid), "res://addons/launcher/launcher.gd", "start files: one without the uid:// main scene")
	ProjectSettings.set_setting("application/run/main_scene", main_scene)


func _test_removal_pack() -> void:
	# The editor's res:// is the project folder, which no pack can hide, so this only runs
	# in an exported game; here the hiding is shown on files a mounted pack provides.
	eq(_bi._can_hide_built_in_files(), false, "hiding built-in files: not attempted from the editor")
	var c := _make_chosen("c", {"res://kept.txt": "kept"})
	_bi.write_selection(c)
	check(_mount_chosen_from_clean(5), "(setup) chosen build c mounted")
	check(FileAccess.file_exists(MARKER) and FileAccess.file_exists("res://kept.txt"), "(setup) its files are visible")
	# As if the binary shipped MARKER and kept.txt, and the chosen build only kept.txt.
	_bi._chosen_files = {"kept.txt": true}
	_bi._hide_files_not_in_chosen_build(PackedStringArray(["ci_gd_test_marker.txt", "kept.txt"]),
			_build_dir("c").path_join("mask.pck"))
	check(not FileAccess.file_exists(MARKER), "removal pack: a file the chosen build lacks is gone from FileAccess")
	check(not ResourceLoader.exists(MARKER), "removal pack: and from ResourceLoader")
	check(not ("ci_gd_test_marker.txt" in DirAccess.get_files_at("res://")), "removal pack: and from folder listings")
	eq(FileAccess.get_file_as_string("res://kept.txt"), "kept", "removal pack: a file the chosen build ships stays")
	_wipe_chosen()


func _cleanup() -> void:
	_wipe_staging()
	_wipe()
	_wipe_chosen()
	var dir := DirAccess.open("user://")
	if dir != null:
		for file in dir.get_files():
			if file.begins_with("marker-") or file.begins_with("override-") or file.begins_with("chosen-") or file == "changelog.json":
				dir.remove(file)
