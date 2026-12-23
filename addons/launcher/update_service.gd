extends Node
## Autoload: checks GitHub Releases for a newer build and applies it.
##
## Two kinds of update, decided by the manifest:
##
##   BINARY  -- binary_version went up. Only a new APK/EXE can deliver it.
##              On Android the APK is downloaded and handed to the system
##              installer, which updates this app in place.
##   CONTENT -- only content_version went up. A .pck is downloaded, staged in
##              user://, and mounted at the next launch, so the app just has to
##              restart. No reinstall, no app-store round trip.
##
## Every download is verified against the SHA-256 in the manifest before it is
## allowed anywhere near the install step.

## The version and template commit of the launcher that is running (#43, #44), which
## running_version.gd holds: "unknown" and "" when an update brought a version file with a
## mistake in it.
static var running_version := _running_launcher("VERSION", "unknown")
static var running_commit := _running_launcher("COMMIT", "")
## What the updater calls itself in every request.
static var USER_AGENT := _user_agent(running_version)
## The changelog of the app's own stream as the checks so far have built it up, so patch
## notes stay readable with no network. See _cache_changelog().
const CHANGELOG_CACHE_PATH := "user://changelog.json"
## How many releases with notes a manifest's changelog is continued up to from the cache, so
## that the cache stops growing: as many as a manifest lists (ci/make_manifest.py).
const MAX_CACHED_RELEASES := 20
## HTTPRequest.timeout is total wall-clock from request(), not an idle timeout:
## it fires while bytes are still arriving. So the manifest and the artifacts
## cannot share one value -- a bound sized for a few hundred bytes of JSON
## cancels a download that is progressing perfectly well.
##
## The manifest is small and fetched on every launch, so it should give up fast.
const MANIFEST_TIMEOUT := 30.0

## Artifacts are tens to hundreds of megabytes -- the demo's own release is a
## 50 MB APK and a 104 MB EXE. At the old shared 30 s those needed 14.0 and
## 29.1 Mbps respectively just to finish, and anything slower failed outright
## with the partial file deleted and no resume. Half an hour brings that down to
## 0.23 and 0.49 Mbps.
##
## That is not "every connection": a 0.2 Mbps link -- congested cell, EDGE --
## still cannot finish either inside half an hour. It is the point past which
## the wait is the problem rather than the deadline, and where the player's
## Cancel (cancel()) is the better answer than a larger number.
##
## Not 0 (unlimited): a peer that accepts and then goes silent would hang the
## download forever.
const DOWNLOAD_TIMEOUT := 1800.0
## How long a check may run before it is given up on. Longer than
## MANIFEST_TIMEOUT, so a request that times out, on a silent server too, ends
## the check first, and this only ends a check that stopped partway through; see
## check_for_updates().
const CHECK_DEADLINE := MANIFEST_TIMEOUT + 15.0
const SUPPORTED_SCHEMA := 1
## The game's catalog of builds (#118, #119), as last fetched, so the list of what
## can be chosen is there with no network.
const CATALOG_CACHE_PATH := "user://launcher_catalog.json"
const SUPPORTED_CATALOG_SCHEMA := 1
## The most of a catalog's branch title read (#138): a longer one is cut, so it cannot
## take over the Builds dialog.
const CATALOG_TITLE_MAX := 200
## How far from now a build's release is said with its year in the Builds dialog (#138):
## half a year, so last December's builds need none in January.
const RELEASE_YEAR_AFTER := 183 * 86400
## The most builds a player may keep on the device (#133). BuildInfo spares no more.
const MAX_KEPT_BUILDS := 10
## Platforms whose app build a game may not publish at all: a release with no binary entry
## for them sends the player to the releases page, rather than saying CI is behind. Linux
## installs its app build itself when the game publishes one (#140); macOS never does.
const MANUAL_BINARY_PLATFORMS: Array[String] = ["linux", "macos"]
## The suffixes an app build's files carry beside the executable while it is swapped in
## (#140): each new file is written as <name>.launcher-new first, and the file it replaces
## is moved to <name>.launcher-old until every file is in place.
const NEW_SUFFIX := ".launcher-new"
const OLD_SUFFIX := ".launcher-old"
## How long an app build download for a newer build may sit untouched in the staging
## directory before a launch removes it: BuildInfo.STAGING_MAX_AGE_SECONDS, which older
## apps were built without.
const APP_BUILD_DOWNLOAD_MAX_AGE := 86400
## What _leave_for_app_build() adds to the name of a file it sets aside, followed by the app
## build that set it aside (#137), and how long _recover_left_choice() may put it back for.
const LEFT_SUFFIX := ".launcher-left-"
const LEFT_MAX_AGE := 86400
## Where _leave_for_app_build() puts a staged update's pack on Android, out of the content
## directory every launch without a staged update empties (#149).
const LEFT_PACK_DIR := "user://launcher_left"

enum State {
	IDLE,             ## Nothing has been checked yet this session.
	CHECKING,         ## Manifest request in flight.
	UP_TO_DATE,       ## Manifest fetched, nothing newer.
	CONTENT_READY,    ## A content update is available to download.
	BINARY_READY,     ## A new APK/EXE is available to download.
	DOWNLOADING,      ## Transfer in flight.
	VERIFYING,        ## Hashing the finished download.
	RESTART_REQUIRED, ## Content staged; relaunch to finish.
	INSTALL_HANDOFF,  ## APK handed to the system installer.
	NEEDS_PERMISSION, ## APK downloaded and verified, but Android will not let us install it yet.
	UNAVAILABLE,      ## No build published for this platform (see manual_download_needed).
	FAILED,           ## Check or download failed; see last_error.
	PINNED,           ## A chosen build is pinned: nothing is offered. last_error says what is newer.
}

signal state_changed(new_state: State)
signal progress_changed(downloaded_bytes: int, total_bytes: int)
## Emitted once per check or apply with the outcome, for one-shot UI reactions.
signal check_completed(final_state: State)

var state: State = State.IDLE
var last_error: String = ""
var manifest: Dictionary = {}

## Populated once a check finds something to download.
var pending_kind: String = ""      ## "binary", "content", or "chosen" (a build from the catalog)
var pending_artifact: Dictionary = {}
var pending_version: int = 0

## True when the last check found a release that needs a new binary on a platform
## that can neither be given one by CI nor swap it in place (Linux, macOS). The
## only way forward there is the release page; see [method open_releases_page].
var manual_download_needed: bool = false

## The branches of the game's build catalog this app may choose from, the default branch
## first: [{name, default, builds: [{tag, manifest_url, content_version, version_name,
## released_at}, ...]}], each branch's builds newest first. Empty until fetch_catalog()
## has read a catalog, or found one cached. See parse_catalog().
var catalog_branches: Array = []
## Whether a catalog has been read, from the network or the cached copy: an empty
## catalog_branches is then the catalog's own answer, not the lack of one.
var _catalog_read := false
## True when the last check found the branch of the running chosen build gone from the
## catalog: it keeps running, and another choice is the way on, return_to_default() where
## the catalog still has the default branch.
var chosen_branch_gone: bool = false

var _busy := false
## The update of the own stream staged as this process started, as _staged_own_version()
## reads it: one downloaded since differs (#145).
var _staged_at_launch := 0
## The kept builds' record as last read or written (#133), or null until then. Only this
## node writes it, so the copy in memory is the file's.
var _kept: Variant = null
## While pending_kind is "chosen": {branch, build, follow, offer}, the catalog build a
## check found newer on the branch the running build follows (offer), or the one
## choose_build() is switching to.
var _pending_choice: Dictionary = {}
## True while _switch_to() runs, so cancel() knows what it is stopping.
var _switching := false
## While pending_kind is "binary" for a build that needs another app build (#137):
## {branch, tag, version_name, other_app}, the build whose app build is pending. {} for an
## ordinary app update.
var _app_switch: Dictionary = {}
## True once a choice made this session is recorded, or ended, and waits for the next
## launch to take effect. A check until then would be about the build still mounted.
var _choice_awaits_restart := false
## True once this process has swapped a new app build in beside itself (#140): it is the
## old build still, and nothing it would check for or install is right any more.
var _app_build_installed := false
## The kept builds as they were before _leave_for_app_build() kept the choice it set aside,
## for _restore_files(), or {}.
var _kept_before_leaving := {}
## [from, to] once _leave_for_app_build() has moved the staged update's pack out of the content
## directory, for _restore_files() to move back; [] otherwise, as when it copied the pack.
var _moved_pack: Array = []
## This app's own name among the apps a game's branches make, as ci/prepare_build.sh stamped
## it into the app (#148): "" for the release app. null from an app stamped before launcher
## 2.22.0, whose name is then read from the config.
var _identity_stamp: Variant = null
## The fields _config_is_text() has said a binary config's value of is not read.
var _warned_identities := {}
## The choice record of the chosen build mounted at launch, or {} when none is. Kept
## because a later choice overwrites the record before the restart that mounts it, and
## choosing the running build again must be able to put it back.
var _launch_record: Dictionary = {}
## Where open_releases_page() goes instead of this app's own stream, when the last check
## or switch found a build that needs another app build.
var _manual_download_url := ""
## Numbers each request for the catalog, fetch_catalog()'s and a chosen build's check's.
## An answer is kept, in catalog_branches and its cached copy, only when no answer to a
## later request has been kept already, so a slow one never undoes a newer list.
var _catalog_serial := 0
var _catalog_kept_serial := 0
## True once take_selection_error() has handed over BuildInfo's reason, so the launcher,
## which opens again each time the game returns to it, says it only once.
var _selection_error_taken := false
var _active_request: HTTPRequest = null
## Counts checks, so the deadline set for one cannot end the next.
var _check_serial := 0
## The serial of the check that last reached _finish() or _fail().
var _settled_serial := 0
## The latest check's deadline.
var _check_deadline: SceneTreeTimer = null
## Bumped by cancel(). Code awaiting a transfer remembers the value it started
## under, and finding it changed when it resumes, returns without touching
## anything: a newer check or download may own the state by then.
var _generation := 0
## The file the current download is filling, until it is verified and in place.
var _download_part := ""
## Set once an APK has been downloaded and its checksum verified, so a retry
## after granting the install permission does not download it a second time.
var _verified_apk_path := ""


func _ready() -> void:
	set_process(false)
	_identity_stamp = _stamped_identity()
	# Its requests already run whatever the tree's pause; so does the progress it reports of
	# them, for a launcher a game opened with its tree paused, which runs all the same (#106).
	process_mode = Node.PROCESS_MODE_ALWAYS
	# Nothing has written the record since BuildInfo mounted it: autoloads are made first.
	_launch_record = _mounted_record()
	_note_launch_staged()
	# Read now, so a list the game's lower kept_builds cuts down is written cut down, and the
	# next launch frees that space, whether or not anything opens the Builds dialog (#133).
	_kept_record()
	_sweep_app_build_downloads()


func _process(_delta: float) -> void:
	# The manifest fetch goes through the same request helper, but a few hundred
	# bytes of JSON is not worth reporting as a download -- and doing so would
	# stomp the "Checking for updates…" status with a progress line.
	if _active_request == null or state != State.DOWNLOADING:
		return
	progress_changed.emit(_active_request.get_downloaded_bytes(), _active_request.get_body_size())


# ---------------------------------------------------------------------------
# The installed binary's side
# ---------------------------------------------------------------------------
#
# This file ships in content packs; BuildInfo and LauncherConfig never do.
# BuildInfo mounts the pack, so it is compiled from the binary before any pack
# exists, and LauncherConfig comes with it, because BuildInfo names the class.
# Every launch after a content update therefore runs this script against a
# BuildInfo and a LauncherConfig as old as the installed binary -- as old as the
# first launcher a game shipped. A member added to either since then is not
# there, and reading it fails at runtime (#24, #70). A debug build aborts the
# function; a release build runs on with nil. In check_for_updates() either one
# left the updater unable ever to run again, and so unable to fetch its own fix.
#
# So everything below reads them by name and falls back to what an older binary
# actually did. ci/check_binary_skew.py fails a change that reads one directly in
# the ordinary way; its docstring lists the forms it cannot follow.

## The release stream this binary follows. A binary built before branch builds
## existed has no such member, and follows /releases/latest/: "".
func _release_branch() -> String:
	if "release_branch" in BuildInfo:
		return str(BuildInfo.get("release_branch"))
	return ""


## Why updates cannot run, or "" when they can.
func _config_error(branch: String) -> String:
	var config := BuildInfo.config
	if _accepts(config, "update_config_error", 1):
		return str(config.call("update_config_error", branch))
	# Before branch builds, an unset update_repo was the only way to be unusable.
	if config.update_repo.is_empty():
		return tr("No update repository configured (set update_repo in the launcher config).")
	# A branch stamp alongside a config that cannot take one: only a commit made
	# while branch builds were being written ever shipped like that. Its URLs
	# would point at the releases players get, which a branch build must never
	# update itself from.
	if not branch.is_empty() and not _accepts(config, "manifest_url", 1):
		return tr("This build follows branch \"%s\", but its launcher config cannot. Install the branch's current build.") % branch
	return ""


## Where this binary polls for its manifest, or "" when it cannot say.
func _manifest_url(branch: String) -> String:
	return _config_url("manifest_url", branch)


## The release page for this binary's stream, or "" when it cannot say.
func _releases_url(branch: String) -> String:
	return _config_url("releases_url", branch)


## Every config there has ever been answers for the release stream with no
## argument; only one built for branch builds takes the branch.
func _config_url(method: String, branch: String) -> String:
	var config := BuildInfo.config
	if branch.is_empty():
		return str(config.call(method))
	if _accepts(config, method, 1):
		return str(config.call(method, branch))
	return ""


## BuildInfo.launcher_source(), or "" from a binary that predates it. That binary
## also predates the check it feeds, so skipping the check is what it did.
func _launcher_source() -> String:
	if BuildInfo.has_method("launcher_source"):
		return str(BuildInfo.call("launcher_source"))
	return ""


## The string constant [param name] of running_version.gd, or [param fallback] without one.
static func _running_launcher(name: String, fallback: String) -> String:
	var script := load("res://addons/launcher/running_version.gd") as GDScript
	# One that does not compile is still a script, but cannot be instantiated.
	if script == null or not script.can_instantiate():
		return fallback
	var value: String = script.get_script_constant_map().get(name, "")
	return value if not value.is_empty() else fallback


## The User-Agent for launcher [param version], with whatever cannot be in a header's
## product token left out. The version is edited by hand, and Godot sends a header as it is
## given: a line break in it would start a header of its own, in every request.
static func _user_agent(version: String) -> String:
	var token := RegEx.create_from_string("[^0-9A-Za-z.+_-]+").sub(version, "", true)
	return "GodotLauncher/%s (+https://github.com/sinikebe/godot-launcher-template)" % (token if not token.is_empty() else "unknown")


## The version stamp the launcher shows: BuildInfo.display_version(), with its launcher
## line naming the launcher that is running. When the app was built with another version
## the line ends with that one, "(app 2.24.0)", since BuildInfo and the config still run
## from it (#44, #53). The very same text as BuildInfo's when the two are one launcher.
func display_version() -> String:
	var app_line := ""
	if BuildInfo.has_method("launcher_version"):
		app_line = str(BuildInfo.call("launcher_version"))
	return _stamp_running_launcher(BuildInfo.display_version(), app_line, running_version, running_commit)


## [param stamp] with [param app_line], the launcher line an app with
## BuildInfo.launcher_version() ends it with, replaced by the running launcher's. An app
## from before that method has no such line, and gets one.
static func _stamp_running_launcher(stamp: String, app_line: String, version: String, commit: String) -> String:
	var line := "launcher %s" % version
	if not commit.is_empty() and commit != "local":
		line += "  ·  %s" % commit
	# By version alone, which a launcher change moves unless its pull request was exempted.
	# The commit moves with any other change to the template too, and the launcher is then
	# the same one.
	var app_version := app_line.trim_prefix("launcher ").get_slice("  ·  ", 0)
	if app_version != version:
		line += "  (app %s)" % (app_version if not app_version.is_empty() else "unknown")
	return stamp.trim_suffix("\n" + app_line) + "\n" + line


## The game's build catalog (#118, #119), or "" when it has none or this binary's
## config predates the field.
func _catalog_url() -> String:
	var config := BuildInfo.config
	if "build_catalog_url" in config:
		return str(config.get("build_catalog_url")).strip_edges()
	return ""


## The branch the Builds dialog calls default (#132): the one Return to default build
## follows, on every app, a branch build's too. The game names it; "main" from a binary
## whose config predates the field.
func default_branch() -> String:
	var config := BuildInfo.config
	if "build_catalog_default_branch" in config:
		var name := str(config.get("build_catalog_default_branch")).strip_edges()
		if not name.is_empty():
			return name
	return "main"


## The catalog's name for the app's own stream, which runs when nothing is chosen: a
## branch build's branch, and for an app that follows the latest release, the default
## branch, which its releases are built from.
func own_stream_branch() -> String:
	var branch := _release_branch()
	return branch if not branch.is_empty() else default_branch()


## Whether the app's own stream is the default branch, as it is for an app that follows the
## latest release. Returning to the default is then running that stream again, which needs
## neither the catalog nor a download. A branch build returns by choosing the default
## branch's newest build instead.
func default_is_own_stream() -> bool:
	return own_stream_branch() == default_branch()


## Whether this app can offer a choice of builds: the game publishes a catalog, the
## updater is on and configured as check_for_updates() requires, and the installed
## binary can mount a chosen build (one built before #118 cannot, and has nothing to
## read its record).
func can_choose_builds() -> bool:
	var config := BuildInfo.config
	if _catalog_url().is_empty() or config.update_repo.is_empty() \
			or not BuildInfo.has_method("write_selection") or _builds_dir().is_empty():
		return false
	# What a check refuses before it starts, a choice refuses too: a config that cannot
	# update, and one still pointing at the launcher template's own releases.
	var source := _launcher_source()
	return _config_error(_release_branch()).is_empty() and (source.is_empty() or config.update_repo != source)


## The tag of the chosen build running now, or "" when the app runs its own stream.
func chosen_tag() -> String:
	return str(BuildInfo.get("selected_tag")) if "selected_tag" in BuildInfo else ""


## The catalog branch of the chosen build running now. From its record while that is
## still the running build's, since choose_build() can change it without a restart.
func chosen_branch() -> String:
	var record := _mounted_record()
	if not record.is_empty():
		return str(record.get("branch", ""))
	return str(BuildInfo.get("selected_branch")) if "selected_branch" in BuildInfo else ""


## Whether the choice running now keeps to its branch's newest build rather than pins
## this one. From its record, as chosen_branch() is.
func chosen_follows_latest() -> bool:
	var record := _mounted_record()
	if not record.is_empty():
		return str(record.get("follow", "")) == "latest"
	return "selection_follows_latest" in BuildInfo and bool(BuildInfo.get("selection_follows_latest"))


## Why the build chosen for this launch could not be started, the first time this is
## asked; "" after that, and when there was nothing wrong. BuildInfo dropped the choice,
## so the app's own stream runs instead.
func take_selection_error() -> String:
	if _selection_error_taken or not "selection_error" in BuildInfo:
		return ""
	_selection_error_taken = true
	return str(BuildInfo.get("selection_error"))


## The choice record, or {} when there is none or this binary cannot read one.
func _selection_record() -> Dictionary:
	if not BuildInfo.has_method("read_selection"):
		return {}
	var record: Variant = BuildInfo.call("read_selection")
	return record if record is Dictionary else {}


## The choice record while it is the running chosen build's, or {}.
func _mounted_record() -> Dictionary:
	var tag := chosen_tag()
	if tag.is_empty():
		return {}
	var record := _selection_record()
	return record if str(record.get("tag", "")) == tag else {}


## Where BuildInfo keeps chosen builds, read from its own constants so the two cannot
## disagree, or "" from a binary without them.
func _builds_dir() -> String:
	return _build_info_constant("BUILDS_DIR")


## BuildInfo's constant [param name], or "" from a binary without it.
func _build_info_constant(name: String) -> String:
	var script := BuildInfo.get_script() as Script
	if script == null:
		return ""
	var constants := script.get_script_constant_map()
	return str(constants.get(name, ""))


## Whether a build that needs another app build can be switched to in the app (#137): the
## game leaves LauncherConfig.switch_app_builds on, and this platform installs app builds
## in the app, as Windows, Linux and Android do. Otherwise the launcher says which app build
## the build needs and offers its release page. Not from an app built before launcher 2.19.0:
## its config has no field to turn this off with, and a game must be able to.
func switches_app_builds() -> bool:
	var config := BuildInfo.config
	if not "switch_app_builds" in config or not bool(config.get("switch_app_builds")):
		return false
	return BuildInfo.is_android() or OS.get_name() in ["Windows", "Linux"]


## Whether a build of [param branch] that needs another app build comes with another app
## (#137). A branch build is an app of its own: on Windows and Linux it keeps its own saves
## and settings, and on Android it is installed beside the release app, not over it. A build
## of the app's own stream comes with this app, and so does one of a branch the game's
## LauncherConfig.app_identities makes the same app as it (#148).
func is_other_app(branch: String) -> bool:
	var android := BuildInfo.is_android()
	return _app_key(app_identity(branch), android) != _app_key(own_app_identity(), android)


## This app's own name among the apps the game's branches make (#148): the one stamped into
## it, which no content update changes, as none changes its package id or save directory; from
## an app built before launcher 2.22.0, the one the config gives its own stream.
func own_app_identity() -> String:
	return str(_identity_stamp) if _identity_stamp is String else app_identity(own_stream_branch())


## APP_IDENTITY in the build stamp the app was built with, or null. Read by name: an app
## stamped before launcher 2.22.0 has none.
func _stamped_identity() -> Variant:
	var script := BuildInfo.get_script() as Script
	var stamp: Variant = script.get_script_constant_map().get("BuildVersion") if script != null else null
	if stamp is Script and (stamp as Script).get_script_constant_map().has("APP_IDENTITY"):
		return str((stamp as Script).get_script_constant_map()["APP_IDENTITY"])
	return null


## What tells two app names apart once ci/prepare_build.sh has made them an Android package
## id's segment ([param android]) or a directory name: neither case nor a run of anything
## but letters and digits counts, so names it makes one are one app here too (#148).
static func _app_key(identity: String, android: bool) -> String:
	if identity.is_empty():
		return ""
	var joiner := "_" if android else "-"
	var key := RegEx.create_from_string("[^a-z0-9]+").sub(identity.to_lower(), joiner, true)
	key = key.lstrip(joiner).rstrip(joiner)
	if key.is_empty():
		key = "branch"
	if android and not (key.unicode_at(0) >= 97 and key.unicode_at(0) <= 122):
		key = "b" + key
	return key


## Whether Android may refuse to install, over this app, the app build of a build of
## [param branch], of content [param content] and app build [param app_build]: it refuses an
## older versionCode, which the template's pipeline makes each build's content version, and
## branches that are one app (#148) number theirs apart. Without a content version, as from a
## manifest that gives none, by the app build.
func app_build_may_be_refused(branch: String, app_build: int, content: int) -> bool:
	if is_other_app(branch):
		return false
	if content >= 0:
		return content < BuildInfo.base_content_version
	return app_build < BuildInfo.binary_version


## The installed app the builds of [param branch] are (#148): "" for the default branch's,
## which are the release app; otherwise the name LauncherConfig.app_identities maps the
## branch to, or the branch's own. Builds of one name are one app: one Android package id,
## one save directory, as ci/prepare_build.sh gives them from the same field.
func app_identity(branch: String) -> String:
	# Every one of them, with catalog_is_one_app (#159): an app built as it is that app, and one
	# built otherwise, the production app say, or a branch's own from before, another.
	var one: Variant = _one_app_name()
	if one is String:
		return one
	if branch == default_branch():
		return ""
	var name: Variant = _app_identities().get(branch)
	if name is String and not (name as String).is_empty():
		return name
	return branch


## LauncherConfig.app_identities, from a text config: ci/prepare_build.sh cannot read a binary
## .res one, so every branch is an app of its own then, here as there (#148). {} from an app
## whose config has no such field.
func _app_identities() -> Dictionary:
	var config := BuildInfo.config
	var identities: Variant = config.get("app_identities") if "app_identities" in config else null
	if not identities is Dictionary or (identities as Dictionary).is_empty():
		return {}
	return identities if _config_is_text("app_identities") else {}


## The one app every build in the catalog is, when LauncherConfig.catalog_is_one_app says so
## (#159): the single name app_identities gives, or "" with none, as ci/prepare_build.sh gives
## it every branch build. null when the field is off, or not readable as the pipeline reads it
## (a .res config, or app_identities naming two apps, which the pipeline refuses).
func _one_app_name() -> Variant:
	var config := BuildInfo.config
	if not "catalog_is_one_app" in config or not bool(config.get("catalog_is_one_app")):
		return null
	if not _config_is_text("catalog_is_one_app"):
		return null
	var names := {}
	for name: Variant in _app_identities().values():
		names[str(name)] = true
	if names.size() > 1:
		return null
	return names.keys()[0] if names.size() == 1 else ""


## Whether the config is a .tres, the one kind ci/prepare_build.sh reads [param field] from.
## Otherwise the field, set, is ignored here as it is there, and said so once.
func _config_is_text(field: String) -> bool:
	var path := str(ProjectSettings.get_setting(_build_info_constant("CONFIG_PATH_SETTING"),
			_build_info_constant("DEFAULT_CONFIG_PATH")))
	if path.get_extension() == "tres":
		return true
	if not _warned_identities.has(field):
		_warned_identities[field] = true
		push_warning("[Launcher] %s is set in %s, which is not a .tres: ci/prepare_build.sh cannot read it there, so it is not used. Save the config as a .tres." % [field, path])
	return false


## The switch the pending app build is for (#137): {branch, tag, version_name, other_app,
## content_version} while the update pending is a build's app build, its catalog branch, its
## tag, whether it is another app (is_other_app()), and the build's content version, which
## that app build carries as its own (#149); {} for an ordinary app update, and with nothing
## pending.
func pending_app_switch() -> Dictionary:
	return _app_switch.duplicate() if pending_kind == "binary" else {}


## Whether [param object] has a method [param method] that takes [param argc]
## arguments.
static func _accepts(object: Object, method: String, argc: int) -> bool:
	for info: Dictionary in object.get_method_list():
		if info.name == method:
			var total: int = info.args.size()
			return argc <= total and argc >= total - info.default_args.size()
	return false


# ---------------------------------------------------------------------------
# Checking
# ---------------------------------------------------------------------------

## Fetches the manifest and works out whether anything newer exists.
## Safe to call fire-and-forget; listen to [signal check_completed].
func check_for_updates() -> State:
	if _busy:
		return state
	# A script error ends this function without reaching _finish() or _fail(), and
	# GDScript cannot catch one. In practice it is code from a content pack calling
	# something the installed binary lacks (#24), and it left the bar on "Checking
	# for updates…" with its button disabled until the app was reinstalled. The
	# deadline is a timer outside this function, so it fires whatever happens here.
	_check_serial += 1
	var serial := _check_serial
	_check_deadline = _arm_check_deadline(serial)
	manual_download_needed = false
	_manual_download_url = ""
	# A choice of build made this session mounts at the next launch. Until then a check
	# would compare against the build still mounted, and offer what is already chosen.
	if _choice_awaits_restart:
		return _finish(State.RESTART_REQUIRED, "")
	# Nor an update of the own stream downloaded this session, which mounts at the next
	# launch: a check would offer it again, to be downloaded twice (#145).
	if _staged_this_session():
		return _finish(State.RESTART_REQUIRED, "")
	# The new app build is in place, and this process is the old one: the check would
	# offer the build already installed (#140).
	if _app_build_installed:
		return _finish(State.UNAVAILABLE, tr("The new app build is installed. Start the game again to run it."))
	# Reports a bad branch stamp as well as a missing update_repo. updates_enabled()
	# stays keyed on update_repo alone, so a misconfigured branch surfaces as an
	# error the player can see rather than hiding the update bar entirely.
	var branch := _release_branch()
	var config_error := _config_error(branch)
	if not config_error.is_empty():
		return _finish(State.UNAVAILABLE, config_error)

	# A game that copied the demo's config would poll the launcher template and
	# try to install the demo over itself. Refuse rather than do that.
	var source := _launcher_source()
	if not source.is_empty() and BuildInfo.config.update_repo == source:
		return _finish(State.UNAVAILABLE,
			tr("update_repo still points at the launcher template. Set it to this game's own repository."))
	_busy = true
	_set_state(State.CHECKING)
	if _settled_serial == serial:
		# Cancelled by a listener of that state change.
		return state
	last_error = ""

	# A chosen build (#118, #119) is checked against its branch in the catalog, not
	# against the app's own stream, which it has left.
	if not chosen_tag().is_empty() and can_choose_builds():
		_catalog_serial += 1
		var catalog_serial := _catalog_serial
		var catalog_response := await _request(_fresh_url(_catalog_url()), "")
		var newer := _settle_chosen_check(serial, catalog_response, catalog_serial)
		if newer.is_empty():
			return state
		var build: Dictionary = newer["build"]
		# A second request: give it its own deadline, as the first had.
		_check_deadline = _arm_check_deadline(serial)
		var manifest_response := await _request(_fresh_url(str(build["manifest_url"])), "")
		return _settle_chosen_offer(serial, newer, manifest_response)

	# GitHub's CDN caches release download paths and ignores Cache-Control on them,
	# so a plain request can be answered with the previous manifest for a while
	# after a new one goes out. A unique query defeats that. It matters more on a
	# branch's rolling tag than on /releases/latest/: there the tag never changes,
	# so every build of the branch is served from the same cached path.
	# The branch comes from the build stamp, never from the config: it is the same
	# value that decided this build's package id and user:// directory, so what it
	# polls cannot disagree with which app it is.
	var response := await _request(_fresh_url(_manifest_url(branch)), "")
	return _settle_check(serial, response)


## What check [param serial] makes of the manifest request's [param response].
func _settle_check(serial: int, response: Dictionary) -> State:
	if serial != _check_serial or _settled_serial == serial:
		# Given up on by its deadline. The bar has said so and _busy is released, so
		# a newer check or a download may own the state now. Trying again is the
		# way back, not this late answer.
		return state
	_busy = false

	if not response.ok:
		if response.code == 404:
			return _fail(tr("No release has been published yet."))
		return _fail(response.error)

	var parsed: Variant = JSON.parse_string(response.body.get_string_from_utf8())
	if not parsed is Dictionary:
		return _fail(tr("The update manifest is malformed."))

	manifest = parsed
	return _interpret_manifest()


## Works out what the manifest in [member manifest] means for this build.
func _interpret_manifest() -> State:
	_app_switch = {}
	var schema := int(manifest.get("schema", 0))
	if schema > SUPPORTED_SCHEMA:
		# Neither cached nor shown: a feed this build cannot read must not add to the history it
		# can, on disk or in this session (full_changelog() starts from the manifest's own).
		manifest.erase("changelog")
		return _finish(State.UNAVAILABLE,
			tr("This build is too old to understand the update feed. Please reinstall from GitHub."))
	_cache_changelog()

	var platform := BuildInfo.platform_key()
	var artifacts: Dictionary = manifest.get("artifacts", {})
	var remote_binary := int(manifest.get("binary_version", 0))
	var remote_content := int(manifest.get("content_version", 0))

	# A new binary wins: it carries its own content, so there is no point
	# downloading a content pack that the install would immediately supersede.
	if remote_binary > BuildInfo.binary_version:
		var binary_artifact := _artifact_for(artifacts, "binary", platform)
		if not binary_artifact.is_empty() and not _runs_on_this_machine(platform, binary_artifact):
			# A build for another architecture is none at all for this player.
			binary_artifact = {}
		if binary_artifact.is_empty():
			# tr() before %, not after: auto-translation only ever sees the finished
			# string, which matches no msgid once a version number is in it.
			if platform in MANUAL_BINARY_PLATFORMS:
				# Nothing is "not published yet" here: CI builds no app for macOS, nor
				# for Linux without a "Linux" export preset, so send the player to the
				# release page rather than imply the build is merely late.
				manual_download_needed = true
				return _finish(State.UNAVAILABLE,
					tr("Version %s needs a new build for %s. Open the releases page to download it.") % [
						manifest.get("version_name", "?"), platform])
			return _finish(State.UNAVAILABLE,
				tr("Version %s needs a new app build, but none is published for %s yet.") % [
					manifest.get("version_name", "?"), platform])
		pending_kind = "binary"
		pending_artifact = binary_artifact
		pending_version = remote_binary
		return _finish(State.BINARY_READY, "")

	if remote_content > BuildInfo.content_version:
		var content_artifact := _artifact_for(artifacts, "content", platform)
		if content_artifact.is_empty():
			return _finish(State.UNAVAILABLE, tr("No content pack published for %s.") % platform)
		pending_kind = "content"
		pending_artifact = content_artifact
		pending_version = remote_content
		return _finish(State.CONTENT_READY, "")

	pending_kind = ""
	pending_artifact = {}
	pending_version = 0
	return _finish(State.UP_TO_DATE, "")


## Whether [param entry], the app build published for [param platform], runs on this
## machine. A Linux executable's extension names its architecture: Godot exports
## Game.x86_64 or Game.arm64, and the release pipeline publishes Game.x86_64. A player on
## a build exported by hand for another architecture is sent to the releases page rather
## than swapped onto one that cannot start (#140).
static func _runs_on_this_machine(platform: String, entry: Dictionary) -> bool:
	if platform != "linux":
		return true
	return str(entry.get("file", "")).get_extension() == Engine.get_architecture_name()


func _artifact_for(artifacts: Dictionary, kind: String, platform: String) -> Dictionary:
	var by_platform: Variant = artifacts.get(kind, {})
	if not by_platform is Dictionary:
		return {}
	var entry: Variant = by_platform.get(platform, {})
	if not entry is Dictionary or not entry.has("url"):
		return {}
	return entry


# ---------------------------------------------------------------------------
# Applying
# ---------------------------------------------------------------------------

## Opens the release page for this build's stream, or for the build the last check
## or switch found needs another app build. Returns false when the config cannot name
## one, so the caller can say so rather than do nothing.
func open_releases_page() -> bool:
	var url := _manual_download_url
	if url.is_empty():
		url = _releases_url(_release_branch())
	if url.is_empty():
		return false
	OS.shell_open(url)
	return true


## True while a check or download is under way, including one whose code
## stopped partway and left the updater marked busy (#24).
func is_busy() -> bool:
	return _busy or state in [State.CHECKING, State.DOWNLOADING, State.VERIFYING]


## Stops whatever the updater is busy with (#25). A check ends on FAILED; a
## download goes back to its offer, to be taken up again later; switching to a
## chosen build ends on FAILED, and the choice can be made again. Does nothing
## when the updater is not busy.
##
## The transfer stops at once, however slow or silent the server: requests are
## not threaded (see _new_request()), so cancel_request() has no read to wait for.
func cancel() -> State:
	if not is_busy():
		return state
	_generation += 1
	var http := _active_request
	if http != null:
		# request_completed never fires after this, so nothing awaiting it
		# resumes; Godot removes the partial file.
		http.cancel_request()
		_teardown_request(http)
	elif not _download_part.is_empty():
		# Stopped after its transfer, as by a script error (#24): nothing will
		# move these bytes into place now.
		DirAccess.remove_absolute(_download_part)
	_download_part = ""
	_busy = false
	if _switching:
		# A newer build the check offered goes back to being offered; a build chosen in
		# the list is just not switched to, and can be chosen again.
		if bool(_pending_choice.get("offer", false)):
			return _finish(State.CONTENT_READY, "")
		_clear_pending()
		return _fail(tr("Switching builds cancelled."))
	if state == State.CHECKING or pending_artifact.is_empty():
		return _fail(tr("Update check cancelled."))
	return _finish(State.BINARY_READY if pending_kind == "binary" else State.CONTENT_READY, "")


## Downloads and applies whatever the last check turned up.
func apply_pending_update() -> State:
	if _busy:
		return state
	# The update offered is downloaded and staged already, for the restart: not again (#145).
	if pending_kind == "content" and _staged_this_session() and _staged_own_version() >= pending_version:
		return state if state == State.RESTART_REQUIRED else _finish(State.RESTART_REQUIRED, "")
	if pending_kind == "chosen":
		if _pending_choice.is_empty():
			return state
		return await _switch_to(_pending_choice)
	if pending_artifact.is_empty():
		return state
	if pending_kind == "binary":
		return await _apply_binary()
	return await _apply_content()


func _apply_content() -> State:
	_busy = true
	var url := str(pending_artifact.get("url", ""))
	var version := pending_version

	DirAccess.make_dir_recursive_absolute(BuildInfo.STAGING_DIR)
	DirAccess.make_dir_recursive_absolute(BuildInfo.CONTENT_DIR)

	# Per-version filename: the pack mounted by this process stays locked on
	# Windows, so a new one must never try to overwrite it.
	var final_path := BuildInfo.CONTENT_DIR.path_join("content-%d.pck" % version)
	var generation := _generation
	var download_state := await _download_verified(url, final_path)
	if generation != _generation:
		return state
	if download_state != State.VERIFYING:
		_busy = false
		return download_state

	var size := 0
	var probe := FileAccess.open(final_path, FileAccess.READ)
	if probe != null:
		size = probe.get_length()

	# An update staged now ends any choice an app build left aside (#137).
	_drop_left_choice()
	BuildInfo.write_state({
		"content_version": version,
		# Which build stream staged it, so a build following another one refuses to
		# mount it even if the two ever end up sharing a user:// directory.
		"branch": _release_branch(),
		"pack_path": final_path,
		"size": size,
		"sha256": str(pending_artifact.get("sha256", "")),
		"version_name": str(manifest.get("version_name", "")),
		"installed_at": Time.get_datetime_string_from_system(true),
	})

	_busy = false
	return _finish(State.RESTART_REQUIRED, "")


func _apply_binary() -> State:
	_busy = true
	var url := str(pending_artifact.get("url", ""))

	if BuildInfo.is_android():
		DirAccess.make_dir_recursive_absolute(BuildInfo.STAGING_DIR)
		var apk_path := BuildInfo.STAGING_DIR.path_join("update-%d.apk" % pending_version)

		# Backing out of the system installer leaves a good APK on disk. Re-hash
		# it rather than pulling ~50 MB down again -- cheap, and it keeps the
		# "never install anything unverified" rule intact.
		if _matches_pending_checksum(apk_path):
			_verified_apk_path = apk_path
			_busy = false
			return _hand_off_to_installer()

		var generation := _generation
		var download_state := await _download_verified(url, apk_path)
		if generation != _generation:
			return state
		if download_state != State.VERIFYING:
			_busy = false
			return download_state

		_verified_apk_path = apk_path
		_busy = false
		return _hand_off_to_installer()

	if OS.get_name() in ["Windows", "Linux"]:
		var generation := _generation
		var result := await _apply_desktop_binary()
		if generation != _generation:
			return state
		_busy = false
		return result

	# Nothing safe to automate here: point at the release page.
	_busy = false
	OS.shell_open(_releases_url(_release_branch()))
	return _finish(State.UNAVAILABLE, tr("Download the new build from the GitHub releases page."))


## Hands the already-downloaded, already-verified APK to the system installer.
##
## Split out from the download so that granting the install permission and
## trying again does not mean fetching ~50 MB a second time.
func _hand_off_to_installer() -> State:
	if _verified_apk_path.is_empty() or not FileAccess.file_exists(_verified_apk_path):
		# Staging was cleared from under us; fall back to downloading again.
		_verified_apk_path = ""
		return _finish(State.BINARY_READY, "")

	if not AndroidBridge.can_install_packages():
		AndroidBridge.open_install_settings()
		return _finish(State.NEEDS_PERMISSION,
			tr("Allow %s to install unknown apps, then tap Install.") % BuildInfo.config.game_title)

	var left := _leave_for_app_build()
	if not AndroidBridge.install_apk(_verified_apk_path):
		_restore_files(left)
		# The APK sits in private storage, so there is nothing the user could
		# open by hand. Send them to the release page instead -- a browser
		# download lands somewhere they can install from. For a build's app
		# build (#137), that build's own release.
		OS.shell_open(_manual_download_url if not _app_switch.is_empty() and not _manual_download_url.is_empty()
			else _releases_url(_release_branch()))
		return _fail(tr("Could not open the installer. Opened the releases page so you can download the APK directly."))

	return _finish(State.INSTALL_HANDOFF, "")


## Retries the install after the user has granted the permission.
func retry_install() -> State:
	if _busy:
		return state
	if _verified_apk_path.is_empty():
		return await apply_pending_update()
	return _hand_off_to_installer()


# ---------------------------------------------------------------------------
# Choosing a build (#118, #119)
# ---------------------------------------------------------------------------
#
# A game that publishes a build catalog (LauncherConfig.build_catalog_url) lets a
# player run another branch's build, or an older one, instead of the app's own
# stream. The catalog only lists builds; each is still a release of update_repo,
# found and verified through its own manifest exactly as an update is. BuildInfo
# mounts the choice at launch, from user://build_selection.json, which this side
# writes last, once the pack is downloaded and verified.

## Reads a build catalog: {"schema": 1, "branches": {"<branch>": [{tag, manifest_url,
## content_version, version_name, released_at, ...}, ...]}}, each branch's builds newest
## first. A build is its tag. One whose manifest_url is not a release download of
## [param repo] is left out, as is one missing a tag or a content_version, and a branch
## left with no builds. Keys this does not know are ignored.
##
## Returns {error, branches}. error is "" when [param data] is a catalog this can read,
## "schema" when it is from a newer format, and "malformed" otherwise. branches are the
## catalog's, [param default_branch] first and marked default when it has builds, then the
## rest in the catalog's order: [{name, default, title, builds: [{tag, manifest_url,
## content_version, version_name, released_at}, ...]}]. Nothing the catalog does not
## list: the branch an app was built from is listed as any other, and not at all once the
## catalog drops it (#132).
##
## A branch has a title only when the catalog's optional "titles": {"<branch>": "<title>"}
## gives it one that is text and not its name (#138). Beside "branches", so a launcher from
## before titles, which reads only "schema" and "branches", reads the catalog as before.
static func parse_catalog(data: Variant, repo: String, default_branch: String) -> Dictionary:
	var malformed := {"error": "malformed", "branches": []}
	if not data is Dictionary or repo.is_empty():
		return malformed
	var schema: Variant = data.get("schema")
	if not _is_number(schema):
		return malformed
	if int(schema) > SUPPORTED_CATALOG_SCHEMA:
		return {"error": "schema", "branches": []}
	var listed: Variant = data.get("branches")
	if not listed is Dictionary:
		return malformed
	var prefix := "https://github.com/%s/releases/download/" % repo
	var titles: Variant = data.get("titles", {})
	if not titles is Dictionary:
		titles = {}
	var first: Array = []
	var others: Array = []
	for key: Variant in listed:
		# JSON keys are always strings; the name is never part of a path.
		var name := str(key)
		var entries: Variant = listed[key]
		if name.strip_edges().is_empty() or not entries is Array:
			continue
		var builds: Array = []
		var seen := {}
		for entry: Variant in entries:
			var build := _catalog_build(entry, prefix)
			if not build.is_empty() and not seen.has(build["tag"]):
				seen[build["tag"]] = true
				builds.append(build)
		if builds.is_empty():
			continue
		var branch := {"name": name, "default": name == default_branch, "builds": builds}
		var title := _catalog_title((titles as Dictionary).get(key))
		if not title.is_empty() and title != name:
			branch["title"] = title
		if name == default_branch:
			first.append(branch)
		else:
			others.append(branch)
	return {"error": "", "branches": first + others}


## One catalog entry as a build, or {} when it is not one this app may fetch. The
## catalog is data on some branch of the game's repository; the trust root stays
## update_repo's releases, as it is for every update: the manifest must be a release
## download of that repository, [param prefix] then the tag and the file, and nothing
## that could climb out of it.
static func _catalog_build(entry: Variant, prefix: String) -> Dictionary:
	if not entry is Dictionary:
		return {}
	var tag: Variant = entry.get("tag")
	var url: Variant = entry.get("manifest_url")
	var content: Variant = entry.get("content_version")
	if not (tag is String and url is String and _is_number(content)) or (tag as String).is_empty():
		return {}
	if not (url as String).begins_with(prefix):
		return {}
	var parts := (url as String).substr(prefix.length()).split("/")
	if parts.size() != 2:
		return {}
	for part: String in parts:
		# Decoded too, since the server decodes it: %2e%2e is "..", and %2F a separator. The
		# pipeline writes tags escaped (a + as %2B), so escapes as such are fine.
		var decoded: Variant = _percent_decoded(part)
		if decoded == null or part.contains("?") or part.contains("#") or _has_control_or_space(part):
			return {}
		var segment: String = decoded
		# A % left after decoding could decode again on the way. A line break would be sent
		# as it is, into the request line.
		if segment.is_empty() or segment in [".", ".."] or segment.contains("/") or segment.contains("\\") \
				or segment.contains("%") or _has_control_or_space(segment):
			return {}
	var name: Variant = entry.get("version_name", "")
	var released: Variant = entry.get("released_at", "")
	return {
		"tag": tag,
		"manifest_url": url,
		"content_version": int(content),
		"version_name": name if name is String else "",
		"released_at": released if released is String else "",
	}


## [param text] with its %XX escapes decoded, in either case, or null when one is
## malformed. Not String.uri_decode(), which in Godot 4.7 decodes only upper-case escapes
## and drops the % from the rest, so "%2e%2e" read as "2e2e".
static func _percent_decoded(text: String) -> Variant:
	var bytes := PackedByteArray()
	var i := 0
	while i < text.length():
		if text[i] != "%":
			bytes.append_array(text[i].to_utf8_buffer())
			i += 1
			continue
		var hex := text.substr(i + 1, 2).to_lower()
		if hex.length() != 2 or not hex.lstrip("0123456789abcdef").is_empty():
			return null
		bytes.append(hex.hex_to_int())
		i += 3
	return bytes.get_string_from_utf8()


## A branch's title as the catalog gives it, on one line, or "" when it gives none: a line
## break, a control character or any space is a space, so a title cannot add lines to its
## row, and an invisible character that reorders or hides text is dropped. Its first
## CATALOG_TITLE_MAX characters.
static func _catalog_title(value: Variant) -> String:
	if not value is String:
		return ""
	var text := (value as String).left(CATALOG_TITLE_MAX)
	var title := ""
	for i in text.length():
		var code := text.unicode_at(i)
		# Not the zero-width non-joiner and joiner, U+200C and U+200D: Persian, Indic
		# scripts and emoji sequences need them.
		if code == 0x200b or code == 0x200e or code == 0x200f or code == 0x061c \
				or (code >= 0x202a and code <= 0x202e) or (code >= 0x2060 and code <= 0x2069) \
				or code == 0xfeff or code == 0xad:
			continue
		# Blank fillers too, so a title of nothing else is none.
		var space := code < 0x20 or (code >= 0x7f and code <= 0xa0) or code == 0x1680 \
				or (code >= 0x2000 and code <= 0x200a) or code == 0x2028 or code == 0x2029 \
				or code == 0x202f or code == 0x205f or code == 0x3000 or code == 0x115f \
				or code == 0x1160 or code == 0x2800 or code == 0x3164 or code == 0xffa0
		title += " " if space else String.chr(code)
	return " ".join(title.split(" ", false))


## Whether [param text] holds a space, a control character or DEL. HTTPRequest sends a URL's
## path as it is given, so none of them can be in one.
static func _has_control_or_space(text: String) -> bool:
	for i in text.length():
		var code := text.unicode_at(i)
		if code <= 0x20 or code == 0x7f:
			return true
	return false


static func _is_number(value: Variant) -> bool:
	return value is int or value is float


## Fetches the game's build catalog into [member catalog_branches], for choosing a
## build, and keeps a copy for when there is no network. Falls back to that copy when
## the catalog cannot be fetched or read.
##
## Returns {ok, cached, error}: ok when catalog_branches now holds a catalog, cached
## when that is the stored copy, and error saying why a fresh one could not be had.
## Leaves the update state alone, so it can run while a check or download does.
func fetch_catalog() -> Dictionary:
	if not can_choose_builds():
		return {"ok": false, "cached": false, "error": tr("This app cannot switch builds.")}
	_catalog_serial += 1
	var mine := _catalog_serial
	var response := await _request(_fresh_url(_catalog_url()), "", false)
	if mine < _catalog_kept_serial:
		# An answer to a later request is kept already, and is the list to show.
		return {"ok": not catalog_branches.is_empty(), "cached": false, "error": ""}
	var error := ""
	if response.ok:
		var problem := str(_read_catalog(JSON.parse_string(response.body.get_string_from_utf8()), true, mine)["error"])
		if problem.is_empty():
			return {"ok": true, "cached": false, "error": ""}
		error = _catalog_problem_text(problem)
	else:
		error = tr("The build catalog was not found.") if response.code == 404 else str(response.error)
	var cached: Variant = _read_cached_catalog()
	if cached != null and _take_catalog(cached, false).is_empty():
		return {"ok": true, "cached": true, "error": error}
	return {"ok": false, "cached": false, "error": error}


## Reads [param data] into [member catalog_branches], and with [param cache] stores it
## for offline use. Returns "" or what parse_catalog() found wrong with it.
func _take_catalog(data: Variant, cache: bool) -> String:
	return str(_read_catalog(data, cache, -1)["error"])


## Reads [param data] as the catalog: parse_catalog()'s {error, branches}. Keeps it, in
## [member catalog_branches] and with [param cache] on disk, unless it answers request
## [param request_serial] and an answer to a later request is kept already; -1 is no
## request, and always kept.
func _read_catalog(data: Variant, cache: bool, request_serial: int) -> Dictionary:
	var catalog := parse_catalog(data, BuildInfo.config.update_repo, default_branch())
	if not str(catalog["error"]).is_empty():
		return catalog
	if request_serial >= 0:
		if request_serial < _catalog_kept_serial:
			return catalog
		_catalog_kept_serial = request_serial
	catalog_branches = catalog["branches"]
	_catalog_read = true
	if cache:
		_write_json(CATALOG_CACHE_PATH, {
			"cached_at": Time.get_datetime_string_from_system(true),
			"url": _catalog_url(),
			"catalog": data,
		})
	return catalog


func _catalog_problem_text(problem: String) -> String:
	if problem == "schema":
		return tr("This build is too old to understand the build catalog.")
	return tr("The build catalog is malformed.")


## The cached catalog, or null when there is none for the catalog the config names now.
func _read_cached_catalog() -> Variant:
	if not FileAccess.file_exists(CATALOG_CACHE_PATH):
		return null
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(CATALOG_CACHE_PATH))
	if not parsed is Dictionary or str(parsed.get("url", "")) != _catalog_url():
		return null
	return parsed.get("catalog")


## What switching to [param build] would fetch, read from its manifest with nothing
## changed, for the launcher to say before the player confirms: {ok, refused, size,
## on_device, app_build, error}. ok when the manifest was read; size is then the content
## pack's for this platform, 0 when unknown, on_device whether a pack of that size is on
## this device already (kept, #133), so the switch checks it instead of downloading, and
## app_build the app build the build needs, which may not be this one. Otherwise error
## says why. The switch reads the manifest again itself.
func inspect_build(build: Dictionary) -> Dictionary:
	var clean := _catalog_build(build, _downloads_prefix())
	if clean.is_empty():
		return {"ok": false, "refused": false, "size": 0, "on_device": false, "app_build": 0,
				"error": tr("That build is not one of this game's releases.")}
	var response := await _request(_fresh_url(str(clean["manifest_url"])), "", false)
	return _inspected(clean, response)


func _inspected(build: Dictionary, response: Dictionary) -> Dictionary:
	var read := _read_chosen_manifest(build, response)
	if read.has("binary"):
		return {"ok": true, "refused": false, "size": _app_build_size(read["binary"]), "on_device": false,
				"app_build": int(read["app_build"]), "app_switch": true, "error": "",
				"content_version": int(read["content_version"])}
	if read.has("app_build"):
		return {"ok": true, "refused": false, "size": 0, "on_device": false, "app_build": int(read["app_build"]),
				"app_switch": false, "error": ""}
	if read.has("state"):
		# An answer the switch would refuse in the same way. A transfer that failed says
		# nothing about the build: the switch reads it again.
		var refused := bool(response.ok) or int(response.code) == 404
		return {"ok": false, "refused": refused, "size": 0, "on_device": false, "app_build": 0,
				"app_switch": false, "error": str(read["error"])}
	var size: Variant = (read["artifact"] as Dictionary).get("size")
	var bytes := int(size) if _is_number(size) else 0
	return {"ok": true, "refused": false, "size": bytes, "on_device": _has_pack(build, bytes),
			"app_build": BuildInfo.binary_version, "app_switch": false, "error": ""}


## Opens the release page of [param build], a catalog entry: where a build made for
## another app build is had. False when it is not one of update_repo's releases.
func open_build_release_page(build: Dictionary) -> bool:
	var clean := _catalog_build(build, _downloads_prefix())
	if clean.is_empty():
		return false
	OS.shell_open(_build_release_page(clean))
	return true


## Switches to [param build], one of [member catalog_branches]' builds of the branch
## named [param branch]: fetches its manifest, downloads and verifies its content pack,
## records the choice, and ends on RESTART_REQUIRED; it mounts from the next launch.
## With [param follow_latest] each later check offers the branch's newest build as an
## update; without, the choice is pinned to this build, and checks only say what is
## newer (PINNED).
##
## A build made for another app build is switched to by installing that app build (#137),
## but only the one [param app_build] names: the app build the player was told the switch
## installs, which inspect_build() gives with app_switch. One that turns out to need another,
## or any app build when [param app_build] is -1, ends on UNAVAILABLE, saying to choose it
## again; nothing is installed unconfirmed. Where this app cannot install it, it ends on
## UNAVAILABLE, with open_releases_page() leading to its release. Following the app's own
## stream, the default branch on a release app or its own branch on a branch build, is no
## choice at all: it ends the choice, as _return_to_own_stream() does.
## Choosing the build that is running now changes only its branch and how it continues,
## with no download.
func choose_build(branch: String, build: Dictionary, follow_latest: bool, app_build := -1) -> State:
	if _busy:
		return state
	# This process runs on from an app build replaced under it (#140): nothing it records
	# or installs now would be for the app build that runs next.
	if _app_build_installed:
		return _finish(State.UNAVAILABLE, tr("The new app build is installed. Start the game again to run it."))
	if not can_choose_builds():
		return _finish(State.UNAVAILABLE, tr("This app cannot switch builds."))
	# Following the app's own stream is going back to it: on a release app the default
	# branch, on a branch build its own branch, whose app builds then update in the app.
	if follow_latest and branch == own_stream_branch():
		return await _return_to_own_stream()
	# Checked again here, not only when the catalog was read: whatever calls this, the
	# trust root is update_repo's releases.
	var clean := _catalog_build(build, _downloads_prefix())
	if clean.is_empty():
		return _fail(tr("That build is not one of this game's releases."))
	if str(clean["tag"]) == chosen_tag() and not _launch_record.is_empty():
		if not _keep_running_build(branch, follow_latest):
			return _fail(tr("Could not record the chosen build."))
		return await check_for_updates()
	return await _switch_to({"branch": branch, "build": clean, "follow": follow_latest, "offer": false,
			"app_build": app_build})


## Goes back to following the default branch (#132). On an app whose own stream it is,
## that ends the choice of build: see _return_to_own_stream(). On a branch build it is a
## choice like any other, of the default branch's newest build, so it needs the catalog;
## without a build of that branch in it, nothing changes and this fails, saying why.
## [param app_build] is as for choose_build().
func return_to_default(app_build := -1) -> State:
	if _busy:
		return state
	if _app_build_installed:
		return _finish(State.UNAVAILABLE, tr("The new app build is installed. Start the game again to run it."))
	if default_is_own_stream():
		return await _return_to_own_stream()
	var build := default_build()
	if build.is_empty():
		return _fail(default_unavailable_reason())
	return await choose_build(default_branch(), build, true, app_build)


## Ends the choice of build: from the next launch the app runs its own stream again.
## Ends on RESTART_REQUIRED when a chosen build is running now; otherwise there is
## nothing to restart, and this checks the app's own stream.
func _return_to_own_stream() -> State:
	if _busy:
		return state
	_keep_builds_left([_launch_record, _selection_record()], "")
	if BuildInfo.has_method("clear_selection"):
		BuildInfo.call("clear_selection")
	_drop_left_choice()
	_clear_pending()
	chosen_branch_gone = false
	if not chosen_tag().is_empty():
		_choice_awaits_restart = true
		return _finish(State.RESTART_REQUIRED, "")
	_choice_awaits_restart = false
	# An update of the own stream downloaded already is what the restart runs: a check now
	# would compare against the build still mounted, and offer that update once more (#143).
	if _staged_own_version() > BuildInfo.content_version:
		return _finish(State.RESTART_REQUIRED, "")
	return await check_for_updates()


## Keeps the build running now, recorded under [param branch], following its newest build
## or pinned. It is mounted already, so nothing is downloaded and nothing restarts; a
## choice of another build made since, and waiting for a restart, is undone. False when
## the record could not be written.
func _keep_running_build(branch: String, follow_latest: bool) -> bool:
	var record := _launch_record.duplicate()
	# BuildInfo adds these afresh.
	record.erase("default_state_sha256")
	record.erase("app_binary_version")
	record["branch"] = branch
	record["follow"] = "latest" if follow_latest else "pinned"
	var undone := _selection_record()
	if not bool(BuildInfo.call("write_selection", record)):
		return false
	_drop_left_choice()
	_keep_builds_left([undone], str(record.get("tag", "")))
	_launch_record = record
	# What the version stamp reads, until the next launch sets them from the record.
	if "selected_branch" in BuildInfo:
		BuildInfo.set("selected_branch", branch)
	if "selection_follows_latest" in BuildInfo:
		BuildInfo.set("selection_follows_latest", follow_latest)
	_choice_awaits_restart = false
	_clear_pending()
	return true


## Fetches, verifies and records the build in [param choice] ({branch, build, follow,
## offer}). See choose_build().
func _switch_to(choice: Dictionary) -> State:
	# Numbered and given a deadline like a check: it starts as one, on the manifest.
	_check_serial += 1
	var serial := _check_serial
	_check_deadline = _arm_check_deadline(serial)
	manual_download_needed = false
	_manual_download_url = ""
	_busy = true
	_switching = true
	_pending_choice = choice
	pending_kind = "chosen"
	_app_switch = {}
	_set_state(State.CHECKING)
	if _settled_serial == serial:
		# Cancelled by a listener of that state change.
		return state
	last_error = ""

	var generation := _generation
	var build: Dictionary = choice["build"]
	var response := await _request(_fresh_url(str(build["manifest_url"])), "")
	return await _settle_choice(serial, generation, choice, response)


## What switch [param serial], started under [param generation], makes of the manifest
## request's [param response]: downloads the pack unless it is already there, and
## records the choice.
func _settle_choice(serial: int, generation: int, choice: Dictionary, response: Dictionary) -> State:
	if generation != _generation or serial != _check_serial or _settled_serial == serial:
		# Cancelled, or given up on by its deadline: something newer may own the state.
		return state
	var build: Dictionary = choice["build"]
	var read := _read_chosen_manifest(build, response)
	if read.has("state"):
		_clear_pending()
		return _settle_problem(read)
	if read.has("binary"):
		# Installed only as the player confirmed it: a page that promised a content pack, an
		# offer of one, or another app build never installs this one (#137).
		if int(choice.get("app_build", -1)) != int(read["app_build"]):
			_clear_pending()
			return _finish(State.UNAVAILABLE,
				tr("%s needs app build %d, and this is app build %d. Choose it again in Builds to switch to it.") % [
					_describe_build(build, str(build.get("tag", ""))), int(read["app_build"]), BuildInfo.binary_version])
		_take_app_switch(choice, read)
		var outcome := await _apply_binary()
		# A switch that went no further than the download, or the check of what was
		# downloaded, is over, as a content switch is: the build is chosen again. One handed
		# to Android's installer stays pending, for retry_install().
		if generation == _generation and outcome in [State.FAILED, State.UNAVAILABLE]:
			_clear_pending()
		return outcome
	pending_artifact = read["artifact"]
	pending_version = int(read["content_version"])

	# Named for the tag, never by it: a branch or tag name is never part of a path. Never
	# the running build's directory either, whose pack is locked on Windows: choosing
	# that build again is _keep_running_build().
	var tag := str(build["tag"])
	var dir := _builds_dir().path_join(tag.sha256_text().substr(0, 16))
	DirAccess.make_dir_recursive_absolute(dir)
	DirAccess.make_dir_recursive_absolute(BuildInfo.STAGING_DIR)
	var pack := dir.path_join("content.pck")
	# On the device already: kept (#133), or chosen and left this session. Used only if it
	# matches this manifest, read afresh for this switch.
	if not _matches_pending_checksum(pack):
		var download_state := await _download_verified(str(pending_artifact.get("url", "")), pack,
				tr("%s has been removed from the releases.") % _describe_build(build, tag))
		if generation != _generation:
			return state
		if download_state != State.VERIFYING:
			_clear_pending()
			return download_state

	var chosen_manifest: Dictionary = read["manifest"]
	var changes: Variant = chosen_manifest.get("changelog", [])
	if changes is Array and not changes.is_empty():
		# Beside the pack, not in the app's own cache, which is the app's stream's.
		_write_json(dir.path_join("changelog.json"), {
			"cached_at": Time.get_datetime_string_from_system(true),
			"changelog": changes,
		})
	var size := 0
	var probe := FileAccess.open(pack, FileAccess.READ)
	if probe != null:
		size = probe.get_length()
		probe.close()
	var version_name: Variant = chosen_manifest.get("version_name")
	var record := {
		"branch": str(choice["branch"]),
		"follow": "latest" if bool(choice["follow"]) else "pinned",
		"tag": tag,
		"manifest_url": str(build["manifest_url"]),
		"binary_version": BuildInfo.binary_version,
		"content_version": pending_version,
		"version_name": version_name if version_name is String else str(build.get("version_name", "")),
		"pack_path": pack,
		"size": size,
		"sha256": str(pending_artifact.get("sha256", "")).strip_edges().to_lower(),
		"chosen_at": Time.get_datetime_string_from_system(true),
	}
	var superseded := _selection_record()
	# Last: BuildInfo fingerprints update_state.json as it stands now, so writing anything
	# after this could end the choice at the next launch. The kept builds' list is not it.
	if not bool(BuildInfo.call("write_selection", record)):
		_clear_pending()
		return _fail(tr("Could not record the chosen build."))
	_drop_left_choice()
	# What the game leaves stays on the device, within the player's limit: the build running
	# now, and one chosen before this, whose restart has not come (#133).
	_keep_builds_left([_launch_record, superseded], tag)
	_choice_awaits_restart = true
	_clear_pending()
	return _finish(State.RESTART_REQUIRED, "")


## What check [param serial] makes of the catalog, for the chosen build running now.
## Returns the newer build to offer on the branch it follows, as a choice whose
## manifest the check fetches next; or {} once the check is settled.
func _settle_chosen_check(serial: int, response: Dictionary, catalog_serial := -1) -> Dictionary:
	if serial != _check_serial or _settled_serial == serial:
		return {}
	chosen_branch_gone = false
	if not response.ok:
		_fail(tr("The build catalog was not found.") if response.code == 404 else str(response.error))
		return {}
	# Decided on this answer, whether or not a later one is kept already.
	var catalog := _read_catalog(JSON.parse_string(response.body.get_string_from_utf8()), true, catalog_serial)
	var problem := str(catalog["error"])
	if not problem.is_empty():
		if problem == "schema":
			_finish(State.UNAVAILABLE, _catalog_problem_text(problem))
		else:
			_fail(_catalog_problem_text(problem))
		return {}

	var tag := chosen_tag()
	var name := chosen_branch()
	var branch := _branch_named(catalog["branches"], name)
	var builds: Array = branch.get("builds", [])
	_clear_pending()
	# Any branch can be gone, the default one too: the catalog lists only what it has (#132).
	if branch.is_empty():
		# It keeps running, offline too; the player decides when to leave it. Return to default
		# build is the way on only where the Builds dialog offers it (#132): not on a branch
		# build whose catalog has no build of the default branch, whether the branch gone is
		# the default one it followed or another. A release app's way back needs no catalog.
		chosen_branch_gone = true
		if can_return_to_default() and default_unavailable_reason().is_empty():
			_finish(State.UNAVAILABLE,
				tr("%s is no longer in the build catalog. Return to the default build to keep getting updates.") % name)
		else:
			_finish(State.UNAVAILABLE,
				tr("%s is no longer in the build catalog. Choose another build in Builds to keep getting updates.") % name)
		return {}
	if not chosen_follows_latest():
		# Updates on their own never go anywhere but forward along the app's stream; a
		# pinned build moves only when the player chooses another.
		var pinned := _describe_build(_build_in(builds, tag), tag)
		if builds.is_empty():
			_finish(State.PINNED, tr("Pinned to %s.") % pinned)
		elif str(builds[0]["tag"]) == tag:
			_finish(State.PINNED, tr("Pinned to %s, the latest build.") % pinned)
		else:
			var latest := _describe_build(builds[0], "")
			if latest == pinned:
				# A force-push can give two builds the same name and number.
				pinned += " (%s)" % tag
				latest += " (%s)" % str(builds[0]["tag"])
			_finish(State.PINNED, tr("Pinned to %s  ·  latest is %s") % [pinned, latest])
		return {}
	# Newer means another tag at the top of the branch, not a higher number: numbers
	# collide across branches and after a force-push.
	if builds.is_empty() or str(builds[0]["tag"]) == tag:
		_finish(State.UP_TO_DATE, "")
		return {}
	return {"branch": name, "build": builds[0], "follow": true, "offer": true}


## What check [param serial] makes of the manifest of [param choice], the newer build
## on the branch the running build follows.
func _settle_chosen_offer(serial: int, choice: Dictionary, response: Dictionary) -> State:
	if serial != _check_serial or _settled_serial == serial:
		return state
	var read := _read_chosen_manifest(choice["build"], response)
	if read.has("state"):
		return _settle_problem(read)
	# The bar's offer reads these, as for an update of the app's own stream. Not cached:
	# the app's changelog cache is its own stream's.
	manifest = read["manifest"]
	if read.has("binary"):
		# The branch has moved to another app build (#137): offered as an app update is.
		_take_app_switch(choice, read)
		return _finish(State.BINARY_READY, "")
	pending_kind = "chosen"
	pending_artifact = read["artifact"]
	pending_version = int(read["content_version"])
	_pending_choice = choice
	return _finish(State.CONTENT_READY, "")


## Reads the manifest of [param build] from [param response]: {manifest, artifact,
## content_version} when this app can switch to it, or {state, error} saying why not.
## A build made for another app build adds app_build and release_page, which
## _settle_problem() hands to open_releases_page(); or, when this app can install that app
## build itself (#137), is {manifest, app_build, binary, content_version, version_name}, binary
## being the manifest's entry for this platform.
func _read_chosen_manifest(build: Dictionary, response: Dictionary) -> Dictionary:
	var tag := str(build.get("tag", ""))
	var label := _describe_build(build, tag)
	if not response.ok:
		if response.code == 404:
			return {"state": State.FAILED, "error": tr("%s has been removed from the releases.") % label}
		return {"state": State.FAILED, "error": str(response.error)}
	var parsed: Variant = JSON.parse_string(response.body.get_string_from_utf8())
	if not parsed is Dictionary:
		return {"state": State.FAILED, "error": tr("The update manifest is malformed.")}
	# int() of anything but a number is a script error, which a debug build stops on.
	var schema: Variant = parsed.get("schema", 0)
	var binary: Variant = parsed.get("binary_version")
	var content: Variant = parsed.get("content_version")
	if not (_is_number(schema) and _is_number(binary) and _is_number(content)):
		return {"state": State.FAILED, "error": tr("The update manifest is malformed.")}
	if int(schema) > SUPPORTED_SCHEMA:
		return {"state": State.UNAVAILABLE,
			"error": tr("This build is too old to understand the update feed. Please reinstall from GitHub.")}
	# The build the catalog lists, and no other: a release whose manifest is another build's
	# would be recorded under this tag and run as that one, its checksum passing all the same
	# (#150). Refused before anything is downloaded or the choice changed.
	var listed: Variant = build.get("content_version")
	if _is_number(listed) and int(listed) != int(content):
		return {"state": State.FAILED,
			"error": tr("The build catalog lists %s as build %d, but its release is build %d, so it is not installed. The catalog needs correcting.") % [
				tag, int(listed), int(content)]}
	# A pack mounts only on the app build it was made for. Another one is installed in the
	# app when it can be (#137), and that app build carries the build's own content.
	if int(binary) != BuildInfo.binary_version:
		var entry := _app_build_entry(parsed)
		if not entry.is_empty():
			var name: Variant = parsed.get("version_name")
			return {"manifest": parsed, "app_build": int(binary), "binary": entry, "content_version": int(content),
					"version_name": name if name is String else str(build.get("version_name", ""))}
		return {"state": State.UNAVAILABLE, "app_build": int(binary), "release_page": _build_release_page(build),
			"error": tr("%s needs app build %d, and this is app build %d. Open its release page to get it.") % [
				label, int(binary), BuildInfo.binary_version]}
	var platform := BuildInfo.platform_key()
	var artifacts: Variant = parsed.get("artifacts", {})
	var artifact := _artifact_for(artifacts if artifacts is Dictionary else {}, "content", platform)
	if artifact.is_empty():
		return {"state": State.UNAVAILABLE, "error": tr("No content pack published for %s.") % platform}
	if not artifact.get("url") is String or not artifact.get("sha256") is String \
			or str(artifact["sha256"]).strip_edges().is_empty():
		# Refuse before downloading what could not be authenticated.
		return {"state": State.FAILED, "error": tr("The manifest is missing a checksum for this download.")}
	return {"manifest": parsed, "artifact": artifact, "content_version": int(content)}


## Makes the app build in [param read], the manifest of [param choice]'s build, the pending
## update (#137). Installing it is installing an app update: that app build carries the build's
## own content, so it runs that build once it starts.
func _take_app_switch(choice: Dictionary, read: Dictionary) -> void:
	var branch := str(choice["branch"])
	_pending_choice = choice
	pending_kind = "binary"
	pending_artifact = read["binary"]
	pending_version = int(read["app_build"])
	_app_switch = {"branch": branch, "tag": str((choice["build"] as Dictionary).get("tag", "")),
			"version_name": str(read["version_name"]), "other_app": is_other_app(branch),
			"content_version": int(read["content_version"])}
	# Where it can be had by hand, should installing it here fail.
	_manual_download_url = _build_release_page(choice["build"])


## Drops what this app has staged and chosen, just before another build's app build is
## swapped in for it or handed to the installer (#137). That app build runs its own build.
## BuildInfo mounts a staged pack newer than an app build's own content without asking which
## app build it was made for, so one left for this app build could mount on that one, here or
## when the player comes back to this app. A choice made on this app build would be refused
## with an error at that one's launch, or mounted again on coming back, though the player
## left it. Nothing on an ordinary app update, whose stream's content only moves forward, nor
## for an Android app installed beside this one, which leaves this one as it is. Returns the
## files it removed, for _restore_files() should installing fail. With [param defer], as the
## Windows helper deletes them once the new app build is in place, it returns the same files
## and removes none. [param move_pack] is whether the staged update's pack is moved aside, as
## it is on Android.
##
## Leaving for an app build of this app's own stream, the staged update stays where it is when
## that app build's own content is at or above it: that app build discards it at launch as
## stale, and this app, should it start again instead, still runs it, whatever launcher it was
## built with (#149). So does a choice, then, when that app build is newer than this one: it
## drops a choice made on an older app build silently, as every BuildInfo since #121 does, and
## this app, started again, still runs it. A staged update that would mount on that app build
## is set aside, and on
## Android, where nothing of this app may run between the installer and the next launch, its
## pack is put out of the content directory that launch would empty: copied while it is the
## pack running, which Godot reads from by its path for as long as the game runs, else moved. A choice is set aside
## too, with its pack kept on the device within the player's limit. Should that app build
## never go in, _recover_left_choice() puts them back. Another app's, the player has left
## this one, and nothing comes back on returning.
func _leave_for_app_build(defer := false, move_pack: bool = BuildInfo.is_android()) -> Dictionary:
	var other_app := bool(_app_switch.get("other_app", false))
	if _app_switch.is_empty() or (BuildInfo.is_android() and other_app):
		return {}
	var paths := _left_paths()
	_kept_before_leaving = {}
	var leaving: Array = paths.duplicate()
	if not other_app and paths.size() == 2:
		var staged := BuildInfo.read_state() if FileAccess.file_exists(paths[0]) else {}
		var state_stays := staged.is_empty() or _switch_discards(staged)
		if state_stays:
			leaving.erase(paths[0])
			# The choice's record stays fingerprinted against the staged update in place.
			if pending_version > BuildInfo.binary_version:
				leaving.erase(paths[1])
		var choice := leaving.has(paths[1]) and FileAccess.file_exists(paths[1])
		var state_leaves := leaving.has(paths[0]) and FileAccess.file_exists(paths[0])
		if FileAccess.file_exists(paths[0]) or FileAccess.file_exists(paths[1]):
			# One set at a time: what is in place now is the player's, whatever an earlier
			# leave set aside. A retry of Android's installer finds nothing in place, and
			# keeps what its first try set aside.
			_drop_left_choice()
		if choice:
			_kept_before_leaving = _kept_record().duplicate(true) if not _kept_builds_path().is_empty() else {}
			# The choice first, so that a limit of one keeps the build that would come back.
			_keep_builds_left([_selection_record(), _launch_record], "")
		for path: String in leaving:
			if FileAccess.file_exists(path) and (choice or path == paths[0]):
				DirAccess.copy_absolute(path, path + LEFT_SUFFIX + str(BuildInfo.binary_version))
		var pack := str(staged.get("pack_path", ""))
		if state_leaves and move_pack and not defer and FileAccess.file_exists(pack):
			var aside := _left_pack_path(pack, BuildInfo.binary_version)
			DirAccess.make_dir_recursive_absolute(LEFT_PACK_DIR)
			if pack == BuildInfo.active_pack_path:
				if DirAccess.copy_absolute(pack, aside) != OK:
					DirAccess.remove_absolute(aside)
			elif DirAccess.rename_absolute(pack, aside) == OK:
				_moved_pack = [pack, aside]
	var removed := {}
	for path: String in leaving:
		if not FileAccess.file_exists(path):
			continue
		removed[path] = FileAccess.get_file_as_bytes(path)
		if not defer:
			DirAccess.remove_absolute(path)
	return removed


## Whether the app build being switched to (#137) discards [param staged], this app's staged
## update, at its launch, as BuildInfo discards a pack at or below the app build's own content,
## which is the switched-to build's (#149), and one staged by another branch's build, as a
## build of another branch that is this same app finds this app's (#148). The default branch's
## app build is stamped "" when its builds are the game's releases, and with its name when they
## are branch builds, as a test edition's default may be (#159): the branch alone rules the
## update out only when it matches neither.
func _switch_discards(staged: Dictionary) -> bool:
	var branch := str(_app_switch.get("branch", ""))
	var staged_branch := str(staged.get("branch", ""))
	if staged_branch != branch and not (branch == default_branch() and staged_branch.is_empty()):
		return true
	var own: Variant = _app_switch.get("content_version")
	var version: Variant = staged.get("content_version")
	return _is_number(own) and _is_number(version) and int(version) <= int(own)


## Where _leave_for_app_build() moves the pack at [param pack_path] on leaving app build
## [param binary] (#149).
static func _left_pack_path(pack_path: String, binary: int) -> String:
	return LEFT_PACK_DIR.path_join(pack_path.get_file() + LEFT_SUFFIX + str(binary))


## BuildInfo's staged update and choice records, [state, selection], or [] from a binary
## without the constants for them.
func _left_paths() -> Array:
	var state_path := _build_info_constant("STATE_PATH")
	var selection_path := _build_info_constant("SELECTION_PATH")
	if state_path.is_empty() or selection_path.is_empty():
		return []
	return [state_path, selection_path]


## Puts back the files _leave_for_app_build() removed, as they were, and drops what it set
## aside: nothing was installed. Given nothing, as by a retry of Android's installer, whose
## first try removed them, it leaves what that try set aside alone.
func _restore_files(removed: Dictionary) -> void:
	if removed.is_empty():
		return
	# Before the asides are dropped, the pack moved among them.
	if _moved_pack.size() == 2 and FileAccess.file_exists(_moved_pack[1]) and not FileAccess.file_exists(_moved_pack[0]):
		DirAccess.rename_absolute(_moved_pack[1], _moved_pack[0])
	_moved_pack = []
	for path: String in removed:
		var file := FileAccess.open(path, FileAccess.WRITE)
		if file != null:
			file.store_buffer(removed[path])
			file.close()
	_drop_left_choice()
	if not _kept_before_leaving.is_empty():
		_save_kept(_kept_before_leaving)
	_kept_before_leaving = {}


## Removes every choice _leave_for_app_build() set aside: once this session records or ends
## a choice, or stages an update, what was left before is no longer the player's choice.
func _drop_left_choice() -> void:
	for aside: String in _left_asides():
		DirAccess.remove_absolute(aside)
	if DirAccess.dir_exists_absolute(LEFT_PACK_DIR) and DirAccess.get_files_at(LEFT_PACK_DIR).is_empty():
		DirAccess.remove_absolute(LEFT_PACK_DIR)
	_moved_pack = []


## The files _leave_for_app_build() set aside, for any app build: the records beside their own
## files, and the packs it moved on Android (#149).
func _left_asides() -> Array:
	var asides: Array = []
	for path: String in _left_paths():
		var dir := DirAccess.open(path.get_base_dir())
		if dir == null:
			continue
		for name: String in dir.get_files():
			if name.begins_with(path.get_file() + LEFT_SUFFIX):
				asides.append(path.get_base_dir().path_join(name))
	var packs := DirAccess.open(LEFT_PACK_DIR)
	if packs != null:
		for name: String in packs.get_files():
			if name.contains(LEFT_SUFFIX):
				asides.append(LEFT_PACK_DIR.path_join(name))
	return asides


## Puts back what _leave_for_app_build() set aside for an app build of this app's own stream
## that never went in (#137, #149): the player declined Android's installer, Android refused
## the app build, or the Windows swap failed once the game had closed. This launch ran without
## it; it mounts from the next one, which the bar asks for.
##
## A choice comes back with the staged update its record is fingerprinted against: the one
## set aside with it, or the one left in place. It is dropped instead when another app build
## set it aside (that one went in), when it is a day old or more, when its pack is gone (a
## launch sweeps the packs of a player who keeps none), when that staged update is not there,
## or when a choice or a staged update has been recorded or ended since: _drop_left_choice()
## removes it then, and the files it would put back are checked to be absent all the same.
## A staged update comes back with its pack, from where Android's leave put it, whenever this
## app has staged and chosen nothing since, however long after: set aside for this app build,
## it can only be this app build's, and BuildInfo checks it again as it mounts it. A launcher
## before 2.21.5, which put the record back without the pack, leaves it named in place: the pack
## goes back to it. Should neither come back because the switch never began, as when the
## Windows helper could not swap, the choice still in place is no longer among the builds kept.
## Whether it put a staged update back, which mounts at the next launch. [param now] is for tests.
func _recover_left_choice(now: int = -1) -> bool:
	var paths := _left_paths()
	var asides := _left_asides()
	if asides.is_empty():
		return false
	if now < 0:
		now = int(Time.get_unix_time_from_system())
	var own := LEFT_SUFFIX + str(BuildInfo.binary_version)
	var fresh := func(path: String) -> bool:
		return FileAccess.file_exists(path) and now - int(FileAccess.get_modified_time(path)) < LEFT_MAX_AGE
	var state_aside: String = paths[0] + own
	var selection_aside: String = paths[1] + own
	var record: Variant = JSON.parse_string(FileAccess.get_file_as_string(selection_aside)) \
			if fresh.call(selection_aside) else null
	var staged: Variant = JSON.parse_string(FileAccess.get_file_as_string(state_aside)) \
			if FileAccess.file_exists(state_aside) else null
	if not staged is Dictionary and FileAccess.file_exists(paths[0]):
		staged = BuildInfo.read_state()
	var pack := str(staged.get("pack_path", "")) if staged is Dictionary else ""
	var moved := _left_pack_path(pack, BuildInfo.binary_version) if not pack.is_empty() else ""
	# The staged update the choice was recorded against: the one set aside with it, which comes
	# back only into an app that has staged none since, or the one left in place.
	var against := ""
	var state_clear := true
	if FileAccess.file_exists(state_aside):
		against = FileAccess.get_sha256(state_aside)
		state_clear = not FileAccess.file_exists(paths[0])
	elif FileAccess.file_exists(paths[0]):
		against = FileAccess.get_sha256(paths[0])
	var choice_back := record is Dictionary and record.get("pack_path") is String \
			and str(record.get("default_state_sha256", "")) == against and state_clear \
			and FileAccess.file_exists(str(record["pack_path"])) and not FileAccess.file_exists(paths[1])
	var state_back := not choice_back and staged is Dictionary and not pack.is_empty() \
			and not FileAccess.file_exists(paths[0]) and not FileAccess.file_exists(paths[1]) \
			and (FileAccess.file_exists(pack) or FileAccess.file_exists(moved))
	var named_in_place := FileAccess.file_exists(paths[0]) and not FileAccess.file_exists(state_aside)
	if choice_back or state_back or named_in_place:
		if not moved.is_empty() and FileAccess.file_exists(moved) and not FileAccess.file_exists(pack):
			DirAccess.make_dir_recursive_absolute(pack.get_base_dir())
			DirAccess.rename_absolute(moved, pack)
	var state_put_back := (choice_back or state_back) and FileAccess.file_exists(state_aside)
	if state_put_back:
		DirAccess.rename_absolute(state_aside, paths[0])
	if choice_back:
		DirAccess.rename_absolute(selection_aside, paths[1])
	if choice_back:
		# Chosen again, so no longer among the builds kept.
		_keep_builds_left([], str(record.get("tag", "")))
		_choice_awaits_restart = true
	elif record is Dictionary and not str(record.get("tag", "")).is_empty() \
			and str(_selection_record().get("tag", "")) == str(record.get("tag", "")):
		_keep_builds_left([], str(record.get("tag", "")))
	_drop_left_choice()
	return state_put_back


## What was staged as this process started, so an update downloaded since is told apart, and
## then what a switch that never went in left (#137): noted first, so that a staged update
## _recover_left_choice() puts back, which mounts at the next launch, is told apart too (#149).
func _note_launch_staged() -> void:
	_staged_at_launch = _staged_own_version()
	# A staged update in place all along, whose pack it only moved back, was this launch's.
	if not _recover_left_choice():
		_staged_at_launch = _staged_own_version()


## The app build that [param parsed], a build's manifest, publishes for this platform, when
## this app can install it in place of its own (#137); {} when switching app builds is off,
## or there is none this app could install, and the build's release page is the way to it.
## Checked as an app update's would be before anything is downloaded: a Linux build for
## another processor, a checksum missing, or files listed that cannot be installed rule it out.
func _app_build_entry(parsed: Dictionary) -> Dictionary:
	if not switches_app_builds():
		return {}
	var platform := BuildInfo.platform_key()
	var artifacts: Variant = parsed.get("artifacts", {})
	var entry := _artifact_for(artifacts if artifacts is Dictionary else {}, "binary", platform)
	if entry.is_empty() or not _runs_on_this_machine(platform, entry):
		return {}
	if not entry.get("url") is String or not entry.get("sha256") is String \
			or str(entry["sha256"]).strip_edges().length() != 64:
		return {}
	if not BuildInfo.is_android() and app_build_files(entry) == null:
		return {}
	return entry


func _settle_problem(read: Dictionary) -> State:
	if read.has("release_page"):
		manual_download_needed = true
		_manual_download_url = str(read["release_page"])
	if read["state"] == State.FAILED:
		return _fail(str(read["error"]))
	return _finish(read["state"], str(read["error"]))


## The build as the player knows it, "v<name> (build <n>)", or [param tag] when the
## catalog no longer lists it.
func _describe_build(build: Dictionary, tag: String) -> String:
	if build.is_empty():
		return tag
	var version_name := str(build.get("version_name", ""))
	if version_name.is_empty():
		return tr("build %d") % int(build["content_version"])
	return tr("v%s (build %d)") % [version_name, int(build["content_version"])]


# The Builds dialog's view of the catalog. Here rather than in the launcher so the tests
# reach it.

## Whether a choice of build is running or recorded, and no return to the app's own stream
## is due already. Return to default build asks can_return_to_default() instead (#132).
func has_choice() -> bool:
	if pending_switch() == "return":
		return false
	return not chosen_tag().is_empty() or not _selection_record().is_empty()


## Whether Return to default build means anything now (#132): the app does not follow the
## default branch's newest build already, nor will once the restart that is due is done.
## Whether it can be done as well is default_unavailable_reason().
func can_return_to_default() -> bool:
	return _follow_state_of(default_branch()).is_empty()


## The default branch's newest build, which a branch build returns to, or {} when the
## catalog read has none.
func default_build() -> Dictionary:
	var builds: Array = _catalog_branch(default_branch()).get("builds", [])
	return builds[0] if not builds.is_empty() else {}


## Why returning to the default branch cannot be done now, or "" when it can. Only a branch
## build needs the catalog for it: an app that follows the latest release returns to its
## own stream.
func default_unavailable_reason() -> String:
	if default_is_own_stream() or not default_build().is_empty():
		return ""
	if catalog_branches.is_empty() and not _catalog_read:
		return tr("Returning to %s, the default branch, needs the list of builds.") % default_branch()
	return tr("The build catalog has no build of %s, the default branch, to return to.") % default_branch()


## What the restart that is due will do: "switch" to a build chosen this session,
## "return" to the app's own stream, or "" when it is for an ordinary update, or
## none is due.
func pending_switch() -> String:
	if not _choice_awaits_restart:
		return ""
	return "switch" if not _selection_record().is_empty() else "return"


## Whether [param build], of the catalog branch [param branch], is the one running now.
## With nothing chosen, the app's own stream is running, at its content version.
func is_running_build(branch: Dictionary, build: Dictionary) -> bool:
	var tag := chosen_tag()
	if not tag.is_empty():
		return str(build.get("tag", "")) == tag
	return str(branch.get("name", "")) == own_stream_branch() \
		and int(build.get("content_version", -1)) == BuildInfo.content_version


## The catalog branch the app keeps to now: the chosen build's, or with nothing chosen,
## its own stream's.
func running_branch() -> String:
	return own_stream_branch() if chosen_tag().is_empty() else chosen_branch()


## Whether [param branch] is what the app keeps to now. See running_branch().
func is_running_branch(branch: Dictionary) -> bool:
	return str(branch.get("name", "")) == running_branch()


## Whether [param build] is older than the content this app was installed with. Below
## it, a build may come from before builds could be chosen, and have no way back of
## its own but the update it offers.
func is_older_than_app(build: Dictionary) -> bool:
	var base := BuildInfo.content_version
	if "base_content_version" in BuildInfo:
		base = int(BuildInfo.get("base_content_version"))
	return int(build.get("content_version", 0)) < base


## Whether [param build] is older than the content running now, so it may not read saves
## that the running build, or another newer one, made.
func is_older_than_running(build: Dictionary) -> bool:
	return int(build.get("content_version", 0)) < BuildInfo.content_version


## Whether the app's own stream is older than the chosen build running now: what ending the
## choice goes back to, by Return to default build on an app whose own stream is the default
## branch, or by following a branch build's own branch. It is the app's own content, or the
## update it has installed for its own stream, whichever is newer, as BuildInfo mounts it.
## On a branch build Return to default build is a switch to the default branch's newest
## build instead, measured by is_older_than_running().
func is_default_older_than_running() -> bool:
	if chosen_tag().is_empty() or not "base_content_version" in BuildInfo:
		return false
	var default := maxi(int(BuildInfo.get("base_content_version")), _staged_own_version())
	return default < BuildInfo.content_version


## Whether an update of the own stream has been downloaded and staged since this process
## started, newer than what runs: the next launch mounts it (#145). One staged before stays
## unmounted while a chosen build runs, and is not one.
func _staged_this_session() -> bool:
	var staged := _staged_own_version()
	return staged > BuildInfo.content_version and staged != _staged_at_launch


## The content version of the update the app has installed for its own stream, as BuildInfo
## would mount it at the next launch, or 0 when there is none: for this branch, and with its
## pack there.
func _staged_own_version() -> int:
	var state: Dictionary = BuildInfo.read_state()
	var installed: Variant = state.get("content_version")
	if _is_number(installed) and str(state.get("branch", "")) == _release_branch() \
			and FileAccess.file_exists(str(state.get("pack_path", ""))):
		return int(installed)
	return 0


## [param build] as the Builds dialog lists it: "v<name> (build <n>)  ·  <released>", with
## its tag when another of [param builds] would read the same, and when it was released as
## release_time_text() says it.
func build_label(build: Dictionary, builds: Array) -> String:
	var label := build_name(build, builds)
	var date := release_time_text(str(build.get("released_at", "")))
	# TRANSLATORS: a build's name, then when it was released.
	return label if date.is_empty() else tr("%s  ·  %s") % [label, date]


## How the Builds dialog names [param branch]: its title from the catalog, or its name (#138).
func branch_title(branch: Dictionary) -> String:
	var title := str(branch.get("title", ""))
	return title if not title.is_empty() else str(branch.get("name", ""))


## The second line of [param branch]'s row in the Builds dialog (#138): its name when the
## catalog gives it a title, then, with builds_show_newest, its newest build and when that
## was released. "" when there is none of these.
func branch_detail(branch: Dictionary) -> String:
	var parts := PackedStringArray()
	if not str(branch.get("title", "")).is_empty():
		parts.append(str(branch.get("name", "")))
	var builds: Array = branch.get("builds", [])
	if _config_on("builds_show_newest") and not builds.is_empty():
		var newest: Dictionary = builds[0]
		parts.append(_short_build_name(newest))
		var released := release_time_text(str(newest.get("released_at", "")))
		if not released.is_empty():
			# On one line: a time split from its day is hard to read.
			parts.append(released.replace(" ", "\u00a0"))
	# A no-break space before each dot, so a wrapped line never starts with one.
	return "\u00a0· ".join(parts)


## [param build], a catalog entry, in short: "v<name>", or "build <n>" without a name.
func _short_build_name(build: Dictionary) -> String:
	var version_name := str(build.get("version_name", ""))
	if version_name.is_empty():
		return tr("build %d") % int(build.get("content_version", 0))
	# TRANSLATORS: a build's version name, e.g. "v0.3.1".
	return tr("v%s") % version_name


## When a build was released, from the catalog's released_at, as the Builds dialog says it.
## With builds_local_time, "15 Dec, 15:35" in the device's time zone (#138). Otherwise, or
## when released_at is not a date this reads, its first ten characters: the UTC date.
func release_time_text(released_at: String) -> String:
	if _config_on("builds_local_time"):
		var now := int(Time.get_unix_time_from_system())
		var local := _local_release_time(released_at, _device_utc_offset(), now)
		if not local.is_empty():
			return local
	return released_at.left(10)


## How many minutes the device's clock is ahead of UTC now, daylight saving included.
## From the local time rather than get_time_zone_from_system(), whose bias is wrong in
## zones half an hour off the hour behind UTC, such as Newfoundland's.
static func _device_utc_offset() -> int:
	var now := int(Time.get_unix_time_from_system())
	var local := Time.get_unix_time_from_datetime_dict(Time.get_datetime_dict_from_system(false))
	return roundi((local - now) / 60.0)


## [param text], an ISO 8601 date and time, said in a time zone [param bias] minutes ahead
## of UTC, "15 Dec, 15:35"; with its year when it is more than half a year from
## [param now], "15 Dec 2025, 15:35", so that last December's builds need no year in
## January. A date alone is that day, which no time zone moves: "15 Dec". A time without a
## zone is UTC. "" when [param text] is neither.
func _local_release_time(text: String, bias: int, now: int) -> String:
	var parsed := _parse_release_time(text)
	if parsed.is_empty():
		return ""
	var has_time: bool = parsed["has_time"]
	var moment := Time.get_datetime_dict_from_unix_time(int(parsed["unix"]) + (bias * 60 if has_time else 0))
	var with_year := absi(int(parsed["unix"]) - now) > RELEASE_YEAR_AFTER
	var values := {
		"day": int(moment["day"]),
		"month": _month_name(int(moment["month"])),
		"year": int(moment["year"]),
		"time": "%02d:%02d" % [int(moment["hour"]), int(moment["minute"])],
	}
	var pattern := ""
	if has_time and not with_year:
		# TRANSLATORS: when a build was released: {day} of the month, {month} its short name, {time} as 24-hour hh:mm. Reorder as your language does.
		pattern = tr("{day} {month}, {time}")
	elif has_time:
		# TRANSLATORS: as "{day} {month}, {time}", for a build more than half a year old.
		pattern = tr("{day} {month} {year}, {time}")
	elif not with_year:
		# TRANSLATORS: the day a build was released: {day} of the month, {month} its short name.
		pattern = tr("{day} {month}")
	else:
		# TRANSLATORS: as "{day} {month}", for a build more than half a year old.
		pattern = tr("{day} {month} {year}")
	return pattern.format(values)


## [param text] read as an ISO 8601 date, "2026-12-15", or date and time,
## "2026-12-15T15:35:00Z", "2026-12-15T17:35+02:00": {unix, has_time}, with unix in UTC and a
## time without a zone taken as UTC. {} when it is neither, or no such day.
static func _parse_release_time(text: String) -> Dictionary:
	var pattern := RegEx.create_from_string(
		"^(\\d{4})-(\\d{2})-(\\d{2})(?:[T ](\\d{2}):(\\d{2})(?::(\\d{2})(?:\\.\\d+)?)?\\s*(Z|z|[+-]\\d{2}(?::?\\d{2})?)?)?$")
	var found := pattern.search(text.strip_edges())
	if found == null:
		return {}
	var has_time := not found.get_string(4).is_empty()
	var when := {
		"year": int(found.get_string(1)), "month": int(found.get_string(2)), "day": int(found.get_string(3)),
		"hour": int(found.get_string(4)), "minute": int(found.get_string(5)), "second": int(found.get_string(6)),
	}
	if when["month"] < 1 or when["month"] > 12 or when["hour"] > 23 or when["minute"] > 59 or when["second"] > 59:
		return {}
	# No 31 February, which Time would log as an error.
	var year: int = when["year"]
	var leap := year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)
	var days: int = [31, 29 if leap else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][when["month"] - 1]
	if when["day"] < 1 or when["day"] > days:
		return {}
	var unix := Time.get_unix_time_from_datetime_dict(when)
	var zone := found.get_string(7)
	if zone.length() > 1:
		var digits := zone.substr(1).replace(":", "")
		var hours := int(digits.left(2))
		var minutes := int(digits.substr(2)) if digits.length() > 2 else 0
		if hours > 23 or minutes > 59:
			return {}
		var offset := hours * 60 + minutes
		unix -= (offset if zone.begins_with("+") else -offset) * 60
	return {"unix": unix, "has_time": has_time}


## Month [param month], 1 to 12, by its short name.
func _month_name(month: int) -> String:
	match month:
		1: return tr("Jan", "month")
		2: return tr("Feb", "month")
		3: return tr("Mar", "month")
		4: return tr("Apr", "month")
		5: return tr("May", "month")
		6: return tr("Jun", "month")
		7: return tr("Jul", "month")
		8: return tr("Aug", "month")
		9: return tr("Sep", "month")
		10: return tr("Oct", "month")
		11: return tr("Nov", "month")
		_: return tr("Dec", "month")


## Whether the Builds dialog offers Install latest beside each branch: builds_install_latest
## (#143).
func shows_install_latest() -> bool:
	return _config_on("builds_install_latest")


## How the Builds dialog shows Install latest for [param branch] (#143), or "" when
## installing its newest build would change something:
## - "running": its newest build runs now, with no restart due to change that, or the
##   branch has no builds;
## - "next": the restart due runs it;
## - "restart": nothing can be installed before the restart due, which does not run it:
##   the app build replaced under this process (#140), or the end of a choice, after
##   which the own stream's update checks offer it;
## - "busy": it is downloading now.
func install_latest_state(branch: Dictionary) -> String:
	var builds: Array = branch.get("builds", [])
	if builds.is_empty():
		return "running"
	if _app_build_installed:
		return "restart"
	var newest: Dictionary = builds[0]
	var tag := str(newest.get("tag", ""))
	var own := str(branch.get("name", "")) == own_stream_branch()
	var version := int(newest.get("content_version", 0))
	if _downloading_newest(own, tag):
		return "busy"
	match pending_switch():
		"switch":
			return "next" if next_launch_tag() == tag else ""
		"return":
			if not own:
				return ""
			# The restart runs the own stream at its own content, or the update it has
			# downloaded for it, whichever is newer.
			var base := BuildInfo.content_version
			if "base_content_version" in BuildInfo:
				base = int(BuildInfo.get("base_content_version"))
			return "next" if maxi(base, _staged_own_version()) >= version else "restart"
	if not chosen_tag().is_empty():
		return "running" if is_running_build(branch, newest) else ""
	if not own:
		return ""
	# The app's own stream: at the content it runs, or has downloaded for its next launch.
	# A catalog behind the stream's own releases has nothing newer to install. An update
	# downloaded and staged is never checked for again before the restart: a check would
	# offer it once more, comparing against the build still mounted.
	if BuildInfo.content_version >= version:
		return "running"
	var staged := _staged_own_version()
	if staged > BuildInfo.content_version or state == State.RESTART_REQUIRED:
		return "next" if staged >= version else "restart"
	return ""


## Whether the download under way is of [param tag], or, on the app's own stream
## ([param own]) with nothing chosen, its update.
func _downloading_newest(own: bool, tag: String) -> bool:
	if not _busy or not (state == State.DOWNLOADING or state == State.VERIFYING):
		return false
	if _switching:
		return str((_pending_choice.get("build", {}) as Dictionary).get("tag", "")) == tag
	return own and chosen_tag().is_empty() and pending_kind in ["content", "binary"] and _app_switch.is_empty()


## Whether the last update check offers an update of the app's own stream, with nothing
## chosen: what Install latest on that stream installs (#143). Not a build of the branch a
## chosen build follows, which choosing installs ("chosen"), nor an app build another
## build needs (#137).
func stream_update_offered() -> bool:
	return (state == State.CONTENT_READY or state == State.BINARY_READY) and not _busy \
		and pending_kind in ["content", "binary"] and _app_switch.is_empty() \
		and chosen_tag().is_empty() and not pending_artifact.is_empty()


## Whether an update check of the app's own stream is under way, rather than the manifest
## read that starts a switch of build.
func is_checking_stream() -> bool:
	return _busy and state == State.CHECKING and not _switching


## Whether the Builds dialog draws a line between its branches and its settings row:
## builds_divider (#138). The launcher draws it only where the screen's dialog has a
## %DialogDivider.
func shows_builds_divider() -> bool:
	return _config_on("builds_divider")


## Whether the config's [param field] is on: off from an app built before the field, which
## cannot be set there, so that a game can always turn off what such a field turns on.
func _config_on(field: String) -> bool:
	var config := BuildInfo.config
	return field in config and bool(config.get(field))


## Whether following the newest build of [param branch] is how the app continues now:
## with nothing chosen, on its own stream; otherwise on the running build's branch, when
## that follows rather than pins.
func is_following(branch: Dictionary) -> bool:
	return _is_following(str(branch.get("name", "")))


func _is_following(branch_name: String) -> bool:
	if chosen_tag().is_empty():
		return branch_name == own_stream_branch()
	return chosen_follows_latest() and branch_name == chosen_branch()


## Whether [param build] is running now, pinned: choosing it pinned again changes nothing.
func is_pinned_build(branch: Dictionary, build: Dictionary) -> bool:
	return not chosen_tag().is_empty() and not chosen_follows_latest() \
		and str(branch.get("name", "")) == chosen_branch() and is_running_build(branch, build)


## The tag of the build chosen this session that the next launch mounts, or "".
func next_launch_tag() -> String:
	if pending_switch() != "switch":
		return ""
	return str(_selection_record().get("tag", ""))


## The build chosen this session that the next launch mounts, as the Builds dialog names
## it, or "".
func next_launch_label() -> String:
	var tag := next_launch_tag()
	if tag.is_empty():
		return ""
	var record := _selection_record()
	return tr("%s from %s") % [_describe_build(record, tag), str(record.get("branch", ""))]


## How the Builds dialog shows following the newest build of [param branch]: "current"
## when that is how the app goes on now, with no restart due to change it; "next" when
## the restart due makes it so; or "". Either way, choosing it again changes nothing.
func follow_state(branch: Dictionary) -> String:
	return _follow_state_of(str(branch.get("name", "")))


func _follow_state_of(branch_name: String) -> String:
	match pending_switch():
		"return":
			return "next" if branch_name == own_stream_branch() else ""
		"switch":
			var record := _selection_record()
			return "next" if str(record.get("follow", "")) == "latest" \
				and str(record.get("branch", "")) == branch_name else ""
	return "current" if _is_following(branch_name) else ""


## As follow_state(), for pinning [param build] of [param branch].
func pinned_state(branch: Dictionary, build: Dictionary) -> String:
	match pending_switch():
		"return":
			return ""
		"switch":
			var record := _selection_record()
			return "next" if str(record.get("follow", "")) != "latest" \
				and str(record.get("branch", "")) == str(branch.get("name", "")) \
				and str(record.get("tag", "")) == str(build.get("tag", "")) else ""
	return "current" if is_pinned_build(branch, build) else ""


## Whether the branch the app keeps to now is in [member catalog_branches]: the running
## chosen build's, or with nothing chosen, the app's own stream's, which a branch build's
## catalog may have dropped (#132).
func running_branch_listed() -> bool:
	return not _catalog_branch(running_branch()).is_empty()


## The catalog branch of the build that pending_kind "chosen" offers, or whose app build
## pending_kind "binary" is (#137), or "".
func pending_branch() -> String:
	if pending_kind == "binary" and not _app_switch.is_empty():
		return str(_app_switch["branch"])
	return str(_pending_choice.get("branch", "")) if pending_kind == "chosen" else ""


## [param build], a catalog entry, as the player knows it: "v<name> (build <n>)", with
## its tag when another of [param builds] would read the same.
func build_name(build: Dictionary, builds: Array = []) -> String:
	var label := _describe_build(build, str(build.get("tag", "")))
	for other: Dictionary in builds:
		if str(other.get("tag", "")) != str(build.get("tag", "")) \
				and _describe_build(other, str(other.get("tag", ""))) == label:
			return "%s (%s)" % [label, str(build.get("tag", ""))]
	return label


## What the Builds dialog marks [param build] with, the [param index]th of [param branch]'s
## builds, newest first.
func build_markers(branch: Dictionary, build: Dictionary, index: int) -> PackedStringArray:
	var marks := PackedStringArray()
	if is_running_build(branch, build):
		marks.append(tr("running"))
		if is_pinned_build(branch, build):
			marks.append(tr("pinned"))
	var next := next_launch_tag()
	if not next.is_empty() and next != chosen_tag() and str(build.get("tag", "")) == next:
		marks.append(tr("after restart"))
	if index == 0:
		marks.append(tr("latest"))
	# On the device already: switching to it needs no download (#133).
	if not is_running_build(branch, build) and is_kept(build):
		marks.append(tr("kept"))
	return marks


## The build running now, as the Builds dialog names it.
func running_build_label() -> String:
	var tag := chosen_tag()
	if not tag.is_empty():
		return _describe_build(_build_in(_catalog_branch(chosen_branch()).get("builds", []), tag), tag)
	# The app's own stream, at whatever content it has updated to. Named as its catalog
	# entry names it when it has one; BuildInfo.version_name is the app build's.
	for build: Dictionary in _catalog_branch(own_stream_branch()).get("builds", []):
		if int(build["content_version"]) == BuildInfo.content_version:
			return _describe_build(build, str(build["tag"]))
	return tr("build %d") % BuildInfo.content_version


func _catalog_branch(name: String) -> Dictionary:
	return _branch_named(catalog_branches, name)


static func _branch_named(branches: Array, name: String) -> Dictionary:
	for branch: Dictionary in branches:
		if str(branch["name"]) == name:
			return branch
	return {}


static func _build_in(builds: Array, tag: String) -> Dictionary:
	for build: Dictionary in builds:
		if str(build["tag"]) == tag:
			return build
	return {}


func _clear_pending() -> void:
	pending_kind = ""
	pending_artifact = {}
	pending_version = 0
	_pending_choice = {}
	_app_switch = {}


# ---------------------------------------------------------------------------
# Builds kept on the device (#133)
# ---------------------------------------------------------------------------
#
# A build the game switches away from stays in BUILDS_DIR, so switching back to it needs
# no download: _settle_choice() finds its pack there, checks it against the manifest, and
# uses it. The list in BuildInfo.KEPT_BUILDS_PATH says which stay, most recently used first,
# and a launch removes the rest. This only edits that list: a build dropped from it goes at
# the next launch, never while this session may still run it or switch to it.

## Where BuildInfo reads the kept builds from, or "" from a binary that removes every chosen
## build but the mounted one at launch, for which keeping one would only mislead.
func _kept_builds_path() -> String:
	var script := BuildInfo.get_script() as Script
	if script == null:
		return ""
	return str(script.get_script_constant_map().get("KEPT_BUILDS_PATH", ""))


## Whether builds the game switches away from can stay on this device: it can choose builds,
## and its binary spares them at launch.
func can_keep_builds() -> bool:
	return can_choose_builds() and not _kept_builds_path().is_empty()


## How many builds stay on this device once the game has switched away from them: the
## player's choice, else the game's kept_builds, else 1.
func kept_builds_limit() -> int:
	var limit: Variant = _kept_record().get("limit")
	if not _is_number(limit):
		var config := BuildInfo.config
		limit = config.get("kept_builds") if "kept_builds" in config else 1
	return clampi(int(limit) if _is_number(limit) else 1, 0, MAX_KEPT_BUILDS)


## Sets how many builds stay on this device, as the player's choice over the game's. Those
## beyond it leave the list now, and the device at the next launch.
func set_kept_builds_limit(limit: int) -> void:
	if _kept_builds_path().is_empty():
		return
	var record := _kept_record()
	record["limit"] = clampi(limit, 0, MAX_KEPT_BUILDS)
	_save_kept(record)


## The builds kept on this device, most recently used first: [{dir, tag, branch,
## binary_version, content_version, version_name, size, used_at}, ...]. Those the next
## launch spares: within the limit.
func kept_builds() -> Array:
	return (_kept_record()["builds"] as Array).slice(0, kept_builds_limit())


## The space the kept builds' packs take, in bytes.
func kept_builds_size() -> int:
	var total := 0
	for entry: Dictionary in kept_builds():
		var size: Variant = entry.get("size")
		total += maxi(int(size), 0) if _is_number(size) else 0
	return total


## Whether [param build], a catalog entry, is kept on this device.
func is_kept(build: Dictionary) -> bool:
	var tag := str(build.get("tag", ""))
	for entry: Dictionary in kept_builds():
		if str(entry["tag"]) == tag:
			return true
	return false


## Whether [param build]'s pack is on this device at [param size], the manifest's: kept, or
## chosen and left this session. _settle_choice() then checks its checksum and uses it.
func _has_pack(build: Dictionary, size: int) -> bool:
	var dir := _builds_dir()
	if dir.is_empty() or size <= 0:
		return false
	var pack := dir.path_join(str(build.get("tag", "")).sha256_text().substr(0, 16)).path_join("content.pck")
	return FileAccess.file_exists(pack) and _file_size(pack) == size


## The kept builds' record: {builds} and, once the player has chosen one, {limit}. Read once,
## then kept up to date in memory. What can no longer be switched back to is dropped from the
## file as it is read, so the next launch removes it: a build whose pack is gone, one made
## for another app build, and those beyond a limit the game has lowered since. So is the
## chosen build running now, whose pack a launch keeps as the choice's (_read_kept_file()).
func _kept_record() -> Dictionary:
	if _kept == null:
		var listed := {"count": 0}
		_kept = _read_kept_file(listed)
		if int(listed["count"]) > mini((_kept["builds"] as Array).size(), kept_builds_limit()):
			_save_kept(_kept)
	return _kept


## The record as the file holds it, those builds left out. [param listed]["count"] is set to
## how many builds the file listed.
##
## A build about to run is taken off the list as it is chosen (_keep_builds_left()), but not
## by an updater from before launcher 2.17.0, which knows no list. One such, running from a
## build the player had switched to, can choose a kept build again: that one then runs while
## still listed, and would count as its own spare, in the number, the size and the limit
## (#136). Not once the player has chosen another build or the default: it is kept then.
func _read_kept_file(listed: Dictionary) -> Dictionary:
	var record := {"builds": []}
	var running := _build_dir_of(_mounted_record())
	var path := _kept_builds_path()
	if path.is_empty() or not FileAccess.file_exists(path):
		return record
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not parsed is Dictionary:
		return record
	var limit: Variant = parsed.get("limit")
	if _is_number(limit):
		record["limit"] = clampi(int(limit), 0, MAX_KEPT_BUILDS)
	var builds: Variant = parsed.get("builds")
	if not builds is Array:
		return record
	listed["count"] = (builds as Array).size()
	for entry: Variant in builds:
		if not entry is Dictionary:
			continue
		var dir: Variant = entry.get("dir")
		var binary: Variant = entry.get("binary_version")
		if dir is String and _is_build_dir_name(dir) and dir != running and entry.get("tag") is String \
				and _is_number(binary) and int(binary) == BuildInfo.binary_version \
				and FileAccess.file_exists(_builds_dir().path_join(dir).path_join("content.pck")):
			record["builds"].append(entry)
	return record


## Writes [param record], its builds cut to the limit, as the list BuildInfo spares. The
## copy in memory keeps those past the limit, up to MAX_KEPT_BUILDS: their packs stay until
## the next launch, so a limit raised again before then keeps them after all.
func _save_kept(record: Dictionary) -> void:
	var builds: Array = record["builds"]
	if builds.size() > MAX_KEPT_BUILDS:
		record["builds"] = builds.slice(0, MAX_KEPT_BUILDS)
	_kept = record
	var written := record.duplicate()
	written["builds"] = (record["builds"] as Array).slice(0, kept_builds_limit())
	_write_json(_kept_builds_path(), written)


## Puts [param leaving], the choice records of builds the game is switching away from, at
## the top of the kept builds, and takes the build tagged [param staying] off them: one about
## to run is the choice's, not kept. A record that is empty, or for that build, or not of a
## pack the updater placed, is passed over.
func _keep_builds_left(leaving: Array, staying: String) -> void:
	if _kept_builds_path().is_empty():
		return
	var record := _kept_record()
	var builds: Array = record["builds"]
	var now := int(Time.get_unix_time_from_system())
	# The first one given ends up on top: callers name the build running now first.
	var added := 0
	for index in range(leaving.size() - 1, -1, -1):
		var left: Dictionary = leaving[index]
		var tag := str(left.get("tag", ""))
		var dir := _build_dir_of(left)
		# A record from another app build is one no switch can go back to.
		var binary: Variant = left.get("binary_version")
		if tag.is_empty() or tag == staying or dir.is_empty() \
				or not _is_number(binary) or int(binary) != BuildInfo.binary_version:
			continue
		builds = builds.filter(func(entry: Dictionary) -> bool: return str(entry["dir"]) != dir)
		builds.push_front({
			"dir": dir,
			"tag": tag,
			"branch": str(left.get("branch", "")),
			"binary_version": BuildInfo.binary_version,
			"content_version": int(left.get("content_version", 0)) if _is_number(left.get("content_version")) else 0,
			"version_name": str(left.get("version_name", "")),
			"size": int(left.get("size", 0)) if _is_number(left.get("size")) else 0,
			"used_at": now,
		})
		added += 1
	var kept_count := builds.size()
	builds = builds.filter(func(entry: Dictionary) -> bool: return str(entry["tag"]) != staying)
	if added == 0 and builds.size() == kept_count:
		return
	record["builds"] = builds
	_save_kept(record)


## The directory under BUILDS_DIR of the pack a choice record names, or "" when it names
## none the updater placed.
func _build_dir_of(record: Dictionary) -> String:
	var pack := str(record.get("pack_path", ""))
	var prefix := _builds_dir() + "/"
	if _builds_dir().is_empty() or not pack.begins_with(prefix):
		return ""
	var parts := pack.trim_prefix(prefix).split("/")
	if parts.size() != 2 or parts[1] != "content.pck" or not _is_build_dir_name(parts[0]):
		return ""
	return parts[0]


## As BuildInfo names a chosen build's directory: the first 16 hex digits of its tag's SHA-256.
static func _is_build_dir_name(name: String) -> bool:
	return name.length() == 16 and name.lstrip("0123456789abcdef").is_empty()


## Where every manifest this app fetches must be: update_repo's release downloads.
func _downloads_prefix() -> String:
	return "https://github.com/%s/releases/download/" % BuildInfo.config.update_repo


func _release_page(tag: String) -> String:
	return "https://github.com/%s/releases/tag/%s" % [BuildInfo.config.update_repo, tag.uri_encode()]


## The release page of [param build], a catalog entry: of the release its manifest_url
## is in, which _catalog_build() checked, rather than of its tag, which it did not.
func _build_release_page(build: Dictionary) -> String:
	var url := str(build.get("manifest_url", ""))
	var prefix := _downloads_prefix()
	if url.begins_with(prefix):
		var release: Variant = _percent_decoded(url.substr(prefix.length()).get_slice("/", 0))
		if release is String and not (release as String).is_empty():
			return _release_page(release)
	return _release_page(str(build.get("tag", "")))


## [param url] made unique, so a CDN cannot answer with an earlier copy.
func _fresh_url(url: String) -> String:
	return "%s%sts=%d" % [url, "&" if url.contains("?") else "?", Time.get_unix_time_from_system()]


func _write_json(path: String, data: Variant) -> bool:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return false
	# Keys in the order they were given, not sorted, which JSON.stringify() does by
	# default: the cached catalog's branches are listed in its own order (#146).
	file.store_string(JSON.stringify(data, "\t", false))
	return true


# ---------------------------------------------------------------------------
# Transfer helpers
# ---------------------------------------------------------------------------

## Downloads [param url], checks it against the manifest hash and moves it to
## [param dest]. Returns State.VERIFYING on success, or a failure state. A
## caller whose download was cancelled finds _generation changed, and must then
## leave the state alone.
##
## [param missing], when given, is what a 404 says instead of the bare status.
##
## The bytes arrive in a staging file named for this attempt (_part_path()), and
## only verified bytes reach dest. A transfer whose end was already on its way
## when cancel() stopped it removes its own file, which must never be the one a
## newer attempt is filling.
func _download_verified(url: String, dest: String, missing := "", checksum := "") -> State:
	if url.is_empty():
		return _fail(tr("The manifest entry has no download URL."))

	var generation := _generation
	var part := _part_path(dest)
	_download_part = part
	_set_state(State.DOWNLOADING)
	if generation != _generation:
		# Cancelled by a listener of that state change, before anything started.
		return state
	var response := await _request(url, part)
	if generation != _generation:
		# Cancelled while it ran. _request() has removed what it fetched.
		return state
	if not response.ok:
		DirAccess.remove_absolute(part)
		return _fail(missing if response.code == 404 and not missing.is_empty() else str(response.error))

	_set_state(State.VERIFYING)
	if generation != _generation:
		# Cancelled by a listener of that state change, which removed the file.
		return state
	var expected := (checksum if not checksum.is_empty() else str(pending_artifact.get("sha256", ""))) \
		.strip_edges().to_lower()
	if expected.is_empty():
		# Refuse to install something we cannot authenticate.
		DirAccess.remove_absolute(part)
		return _fail(tr("The manifest is missing a checksum for this download."))

	var actual := FileAccess.get_sha256(part).to_lower()
	if actual != expected:
		DirAccess.remove_absolute(part)
		return _fail(tr("The download is corrupted (checksum mismatch) and was discarded."))

	if FileAccess.file_exists(dest):
		DirAccess.remove_absolute(dest)
	if DirAccess.rename_absolute(part, dest) != OK:
		DirAccess.remove_absolute(part)
		return _fail(tr("Could not move the download into place."))
	_download_part = ""
	return State.VERIFYING


## Where a download for [param dest] is staged: in the staging directory, named
## for this attempt, and ending in .part, which a launch's staging sweep removes
## once it has sat idle.
func _part_path(dest: String) -> String:
	return BuildInfo.STAGING_DIR.path_join("%s.%d.part" % [dest.get_file(), _generation])


## True when [param path] already holds exactly the bytes the manifest expects.
func _matches_pending_checksum(path: String) -> bool:
	return _matches_checksum(path, pending_artifact)


## True when [param path] holds exactly the bytes [param artifact], a manifest entry,
## describes.
func _matches_checksum(path: String, artifact: Dictionary) -> bool:
	var expected := str(artifact.get("sha256", "")).strip_edges().to_lower()
	if expected.is_empty() or not FileAccess.file_exists(path):
		return false
	# A pack kept on the device (#133) is checked against the manifest's size first: a
	# cheap answer for one cut short, before reading all of it.
	var size: Variant = artifact.get("size")
	if _is_number(size) and int(size) > 0 and _file_size(path) != int(size):
		return false
	return FileAccess.get_sha256(path).to_lower() == expected


## The size of the file at [param path], or -1 when it cannot be read.
static func _file_size(path: String) -> int:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return -1
	var length := file.get_length()
	file.close()
	return length


## The request _request() makes, not yet started or in the tree.
func _new_request(download_to: String) -> HTTPRequest:
	var http := HTTPRequest.new()
	# download_to is set only for artifacts, so it is also the signal for which
	# budget applies -- the one call site that streams to a file is the one that
	# needs the long one.
	http.timeout = DOWNLOAD_TIMEOUT if not download_to.is_empty() else MANIFEST_TIMEOUT
	# Not threaded. A threaded request reads in blocking chunks, and
	# cancel_request() -- the player's Cancel, the timeout, freeing the node on
	# quit -- waits on the main thread for the read under way, which a slow or
	# silent server can make a minute or forever (#25, #33). Unthreaded, the
	# request is polled each frame and stops the moment it is told to. The price
	# is that it moves only while the main loop runs: a download pauses while the
	# app is in the background or a frame is held up. A frame reads at most one
	# chunk, so the large chunk raises that cap to 1 MiB a frame; processing
	# always keeps a game that pauses its tree from pausing a download.
	http.use_threads = false
	http.download_chunk_size = 1 << 20
	http.process_mode = Node.PROCESS_MODE_ALWAYS
	# GitHub serves release assets from a redirect to a signed CDN URL.
	http.max_redirects = 8
	if not download_to.is_empty():
		http.download_file = download_to
	return http


## One HTTP GET. When [param download_to] is set the body is streamed to that
## file instead of being kept in memory.
##
## A [param tracked] request is the updater's own work: cancel() stops it, and a
## download's progress is reported. An untracked one runs beside that work, as
## fetch_catalog() does, and touches none of it.
func _request(url: String, download_to: String, tracked := true) -> Dictionary:
	var http := _new_request(download_to)
	add_child(http)

	if tracked:
		_active_request = http
		set_process(true)
	var generation := _generation

	var headers := PackedStringArray([
		"User-Agent: " + USER_AGENT,
		"Accept: */*",
		"Cache-Control: no-cache",
	])

	var error := http.request(url, headers, HTTPClient.METHOD_GET)
	if error != OK:
		_teardown_request(http)
		return {
			"ok": false, "code": 0, "body": PackedByteArray(),
			"error": tr("Could not start the request (error %d). Check your connection.") % error,
		}

	var result: Array = await http.request_completed
	_teardown_request(http)
	if tracked and generation != _generation:
		# Ended in the same frame as a cancel(). Nobody wants it.
		if not download_to.is_empty():
			DirAccess.remove_absolute(download_to)
		return {"ok": false, "code": 0, "body": PackedByteArray(), "error": ""}

	var outcome := int(result[0])
	var code := int(result[1])
	var body: PackedByteArray = result[3]

	if outcome != HTTPRequest.RESULT_SUCCESS:
		return {"ok": false, "code": code, "body": body, "error": _describe_transfer_failure(outcome)}
	if code < 200 or code >= 300:
		return {"ok": false, "code": code, "body": body, "error": tr("The server answered with HTTP %d.") % code}

	return {"ok": true, "code": code, "body": body, "error": ""}


func _teardown_request(http: HTTPRequest) -> void:
	# A check given up on by its deadline can still finish later, during a newer
	# request. It must not stop that one's progress reports.
	if _active_request == http:
		_active_request = null
		set_process(false)
	http.queue_free()


func _describe_transfer_failure(outcome: int) -> String:
	match outcome:
		HTTPRequest.RESULT_CANT_CONNECT, HTTPRequest.RESULT_CANT_RESOLVE:
			return tr("Could not reach GitHub. Check your connection.")
		HTTPRequest.RESULT_TIMEOUT:
			return tr("The connection timed out.")
		# A peer that stalls and then drops surfaces here rather than as
		# RESULT_TIMEOUT once the deadline is long enough not to fire first --
		# same cause as far as the player is concerned, so say the same thing
		# instead of falling through to a bare error number.
		HTTPRequest.RESULT_CONNECTION_ERROR:
			return tr("The connection dropped part-way through. Try again.")
		HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR:
			return tr("Secure connection failed.")
		HTTPRequest.RESULT_DOWNLOAD_FILE_CANT_OPEN, HTTPRequest.RESULT_DOWNLOAD_FILE_WRITE_ERROR:
			return tr("Could not write the download to storage. Is the device full?")
		_:
			return tr("The download failed (error %d).") % outcome


# ---------------------------------------------------------------------------
# Restarting
# ---------------------------------------------------------------------------

## Relaunches the app so a staged content pack gets mounted.
## Returns false if the caller has to ask the user to do it by hand.
func restart_app() -> bool:
	if BuildInfo.is_android():
		return AndroidBridge.restart_app()

	if OS.has_feature("editor"):
		# get_executable_path() is the editor binary here, so relaunching it
		# would open the editor rather than the game.
		return false

	var executable := OS.get_executable_path()
	if executable.is_empty():
		return false
	if OS.create_process(executable, []) <= 0:
		return false
	get_tree().quit()
	return true


# ---------------------------------------------------------------------------
# Desktop app builds (#140)
# ---------------------------------------------------------------------------
#
# A desktop app build is its executable and whatever its export put beside it, such as
# a GDExtension's libraries, which Godot cannot load from a pack. The manifest lists
# them as "files" and carries them in a "package", a zip of the executable and those
# files (ci/package_app_build.py). Without a package the build is the executable alone,
# downloaded from "url", as before #140.
#
# Every file is written beside the running executable as <name>.launcher-new and checked
# against the manifest first. Only then are they swapped in, each by two renames, with
# the files they replace kept as <name>.launcher-old until all are in place, and put back
# if any rename fails: an executable never starts beside another build's libraries.
# Linux swaps them at once, as a running file can be renamed and replaced there.
# Windows cannot replace the running .exe, so a helper swaps them once this process
# has exited, then starts the game again.

## Why [param path] cannot be installed beside the executable, or "" when it can: a
## relative path with "/" between its parts, none of them empty, "." or "..", and nothing
## Windows reads differently from Linux. The release pipeline refuses the same paths
## (unsafe_reason() in ci/package_app_build.py and ci/make_manifest.py).
static func install_path_problem(path: String) -> String:
	if path.is_empty() or path.begins_with("/"):
		return "it is not a relative path"
	for part: String in path.split("/"):
		if part in ["", ".", ".."]:
			return "it has an empty, '.' or '..' part"
		for c: String in part:
			if c in "\\:*?\"<>|" or c.unicode_at(0) < 32 or c.unicode_at(0) == 127:
				return "it has a character Windows does not allow in a file name"
		if part.ends_with(".") or part.ends_with(" "):
			return "a part ends with '.' or a space, which Windows drops"
	if path.ends_with(NEW_SUFFIX) or path.ends_with(OLD_SUFFIX):
		return "it ends like a file the launcher leaves while it swaps a build in"
	return ""


## The files [param entry], a desktop binary entry, lists beside its executable, each
## {path, size, sha256}; [] for an executable alone. null when the entry is malformed or
## names a path that cannot be installed: nothing of it may be installed then.
static func app_build_files(entry: Dictionary) -> Variant:
	var listed: Variant = entry.get("files", [])
	if not listed is Array:
		return null
	var files: Array = []
	# The executable is among the files the swap renames.
	var seen := {str(entry.get("file", "")).to_lower(): true}
	for item: Variant in listed:
		if not item is Dictionary:
			return null
		var path: Variant = item.get("path")
		var sha: Variant = item.get("sha256")
		var size: Variant = item.get("size")
		if not path is String or not sha is String or not _is_number(size):
			return null
		# Case folded: Windows sees one file where Linux sees two.
		if not install_path_problem(path).is_empty() or seen.has(str(path).to_lower()):
			return null
		if str(sha).strip_edges().length() != 64 or int(size) < 0:
			return null
		seen[str(path).to_lower()] = true
		files.append({"path": path, "size": int(size), "sha256": str(sha).strip_edges().to_lower()})
	var package: Variant = entry.get("package")
	if not files.is_empty() and not package is Dictionary:
		# Listed files with nothing to bring them: installing the executable alone would
		# start it without them.
		return null
	if package is Dictionary and (str(package.get("url", "")).is_empty()
			or str(package.get("sha256", "")).strip_edges().length() != 64):
		# Refused before downloading it: nothing unauthenticated is installed.
		return null
	return files


## Downloads the app build the last check found, writes it beside the executable and
## swaps it in. Called on Windows and Linux.
func _apply_desktop_binary() -> State:
	# Read once, before anything is renamed: on Linux the path of the running file is
	# read from /proc each time, and follows it to its .launcher-old name.
	var executable := OS.get_executable_path()
	var files: Variant = app_build_files(pending_artifact)
	if files != null:
		# The running executable may be named otherwise than the manifest's: a listed file
		# of its name would be swapped in twice, and the old executable lost.
		for item: Dictionary in files:
			if str(item["path"]).to_lower() == executable.get_file().to_lower():
				files = null
				break
	if files == null:
		return _fail(tr("The update manifest lists files this app cannot install."))
	var package: Variant = pending_artifact.get("package")
	var source := pending_artifact
	var staged := BuildInfo.STAGING_DIR.path_join("update-%d.exe" % pending_version)
	if package is Dictionary:
		source = package
		staged = BuildInfo.STAGING_DIR.path_join("update-%d.zip" % pending_version)
	elif OS.get_name() == "Linux":
		staged = BuildInfo.STAGING_DIR.path_join("update-%d.x86_64" % pending_version)
	DirAccess.make_dir_recursive_absolute(BuildInfo.STAGING_DIR)

	# A download kept from an attempt that went no further is used again, once checked.
	if not _matches_checksum(staged, source):
		var generation := _generation
		var download_state := await _download_verified(str(source.get("url", "")), staged, "",
			str(source.get("sha256", "")))
		if generation != _generation or download_state != State.VERIFYING:
			return download_state

	if OS.has_feature("editor"):
		# The executable here is the editor's own.
		return _finish(State.UNAVAILABLE,
			tr("Running from the editor — the new build was saved to %s.") %
				ProjectSettings.globalize_path(staged))

	var targets := _app_build_targets(executable, files as Array)
	var problem := _write_beside(staged, package is Dictionary, str(pending_artifact.get("file", "")),
		str(pending_artifact.get("sha256", "")),
		int(pending_artifact["size"]) if _is_number(pending_artifact.get("size")) else -1, executable, files as Array)
	if not problem.is_empty():
		_remove_new_files(targets)
		manual_download_needed = true
		return _finish(State.UNAVAILABLE, problem)

	var on_windows := OS.get_name() == "Windows"
	var left := _leave_for_app_build(on_windows)
	if on_windows:
		if not _spawn_windows_swap(targets, executable, _helper_leave_order(left.keys())):
			_restore_files(left)
			_remove_new_files(targets)
			return _fail(tr("Could not start the updater. The new build is at %s.") %
				ProjectSettings.globalize_path(staged))
		get_tree().quit()
		return _finish(State.INSTALL_HANDOFF, "")

	if not _swap_in(targets):
		_restore_files(left)
		manual_download_needed = true
		return _finish(State.UNAVAILABLE,
			tr("Could not replace the game's files. Download the new build from the releases page."))
	# This process runs on, from the replaced file: nothing more may be installed by it.
	_app_build_installed = true
	_clear_pending()
	if OS.create_process(executable, []) <= 0:
		return _finish(State.UNAVAILABLE, tr("The new app build is installed. Start the game again to run it."))
	get_tree().quit()
	return _finish(State.INSTALL_HANDOFF, "")


## How many bytes taking up the pending update downloads: a desktop app build with files
## beside its executable comes as its package, the zip of them all (#140).
func pending_download_size() -> int:
	return _app_build_size(pending_artifact)


## How many bytes downloading [param entry] takes: its package's size when it has one, as a
## desktop app build with files beside its executable does (#140), its own otherwise.
static func _app_build_size(entry: Dictionary) -> int:
	var package: Variant = entry.get("package")
	var size: Variant = package.get("size") if package is Dictionary else entry.get("size")
	return int(size) if _is_number(size) else 0


## Sweeps update-N.zip and update-N.x86_64 from the staging directory by the rules
## BuildInfo._sweep_staging_dir() applies to update-N.exe (#140): gone once this app
## build is at N or past it, or once one has sat untouched for a day. BuildInfo is built
## into the app, and apps from before #140 know no other names. [param now] is for tests.
func _sweep_app_build_downloads(now: int = -1) -> void:
	var dir := DirAccess.open(BuildInfo.STAGING_DIR)
	if dir == null:
		return
	if now < 0:
		now = int(Time.get_unix_time_from_system())
	for file in dir.get_files():
		if not file.begins_with("update-") or file.get_extension() not in ["zip", "x86_64"]:
			continue
		var number := file.get_basename().trim_prefix("update-")
		if not number.is_valid_int() or int(number) < 0:
			continue
		var modified := int(FileAccess.get_modified_time(BuildInfo.STAGING_DIR.path_join(file)))
		# 0 means the time could not be read: keep the file rather than guess its age.
		var idle := modified > 0 and now - modified > APP_BUILD_DOWNLOAD_MAX_AGE
		if int(number) <= BuildInfo.binary_version or idle:
			dir.remove(file)


## The absolute path of each file of the app build beside [param executable], the
## executable last: a swap that stops partway has then not replaced it.
static func _app_build_targets(executable: String, files: Array) -> PackedStringArray:
	var targets := PackedStringArray()
	for item: Dictionary in files:
		targets.append(executable.get_base_dir().path_join(str(item["path"])))
	targets.append(executable)
	return targets


## Writes the app build in [param staged] beside [param executable], each file as
## <name>.launcher-new, checking each against the manifest. [param staged] is the zip of
## it when [param is_package], else the executable alone. Returns what went wrong, for
## the player, or "" when every file is written; what it wrote is left for the caller.
func _write_beside(staged: String, is_package: bool, executable_name: String, executable_sha: String,
		executable_size: int, executable: String, files: Array) -> String:
	var cannot_write := tr("This game's folder cannot be written to, so the new build cannot install itself. Download it from the releases page.")
	var corrupted := tr("The download is corrupted (checksum mismatch) and was discarded.")
	var wanted: Array = []
	for item: Dictionary in files:
		wanted.append([str(item["path"]), executable.get_base_dir().path_join(str(item["path"])),
			str(item["sha256"]), int(item["size"])])
	wanted.append([executable_name, executable, executable_sha.strip_edges().to_lower(), executable_size])

	if not is_package:
		# The executable alone, already checked by its download, and checked again as
		# written: a full disk can cut a copy short with no error.
		if DirAccess.copy_absolute(staged, executable + NEW_SUFFIX) != OK \
				or not _holds(executable + NEW_SUFFIX, executable_size, wanted[-1][2]):
			return cannot_write
		_make_executable(executable + NEW_SUFFIX)
		return ""

	var zip := ZIPReader.new()
	if zip.open(staged) != OK:
		DirAccess.remove_absolute(staged)
		return corrupted
	var held := {}
	for name: String in zip.get_files():
		held[name] = true
	for want: Array in wanted:
		if not held.has(want[0]):
			zip.close()
			DirAccess.remove_absolute(staged)
			return corrupted
		var bytes := zip.read_file(want[0])
		var hashing := HashingContext.new()
		hashing.start(HashingContext.HASH_SHA256)
		if not bytes.is_empty():
			# An empty chunk is an error to update(); an empty file hashes as nothing.
			hashing.update(bytes)
		if (want[3] >= 0 and bytes.size() != want[3]) or hashing.finish().hex_encode() != want[2]:
			zip.close()
			DirAccess.remove_absolute(staged)
			return corrupted
		var target: String = want[1] + NEW_SUFFIX
		DirAccess.make_dir_recursive_absolute(target.get_base_dir())
		var file := FileAccess.open(target, FileAccess.WRITE)
		if file == null:
			zip.close()
			return cannot_write
		file.store_buffer(bytes)
		var written_ok := file.get_error() == OK
		file.close()
		# Read back: the last bytes reach the disk at close(), which reports nothing.
		if not written_ok or not _holds(target, bytes.size(), want[2]):
			zip.close()
			return cannot_write
		if want[1] == executable or _is_program(bytes):
			_make_executable(target)
	zip.close()
	return ""


## True when the file at [param path] is [param size] bytes long (any size when -1)
## and hashes to [param sha256].
static func _holds(path: String, size: int, sha256: String) -> bool:
	if size >= 0 and _file_size(path) != size:
		return false
	return FileAccess.get_sha256(path).to_lower() == sha256


## True for an ELF file or a script, which run only when marked executable: a helper
## program a GDExtension ships beside the game, such as a crash handler.
static func _is_program(bytes: PackedByteArray) -> bool:
	if bytes.size() >= 4 and bytes[0] == 0x7f and bytes[1] == 0x45 and bytes[2] == 0x4c and bytes[3] == 0x46:
		return true
	return bytes.size() >= 2 and bytes[0] == 0x23 and bytes[1] == 0x21


## Marks [param path] executable on Linux, as an unzipped or copied file is not.
static func _make_executable(path: String) -> void:
	if OS.get_name() != "Windows":
		FileAccess.set_unix_permissions(path, FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER
			| FileAccess.UNIX_EXECUTE_OWNER | FileAccess.UNIX_READ_GROUP | FileAccess.UNIX_EXECUTE_GROUP
			| FileAccess.UNIX_READ_OTHER | FileAccess.UNIX_EXECUTE_OTHER)


## Removes what _write_beside() wrote for [param targets].
static func _remove_new_files(targets: PackedStringArray) -> void:
	for target in targets:
		if FileAccess.file_exists(target + NEW_SUFFIX):
			DirAccess.remove_absolute(target + NEW_SUFFIX)


## Swaps each target's <name>.launcher-new in, in order. Should a rename fail, puts back
## every file it had replaced, removes what it had added, and returns false: the build
## that was there stays whole. On Linux, from the running process.
static func _swap_in(targets: PackedStringArray) -> bool:
	# One file twice would have its .launcher-old, the only copy of the file it replaced,
	# removed by its second turn.
	var unique := {}
	for target in targets:
		if unique.has(target.to_lower()):
			_remove_new_files(targets)
			return false
		unique[target.to_lower()] = true
	var done: Array = []
	var ok := true
	for target in targets:
		var had := FileAccess.file_exists(target)
		if FileAccess.file_exists(target + OLD_SUFFIX):
			DirAccess.remove_absolute(target + OLD_SUFFIX)
		if had and DirAccess.rename_absolute(target, target + OLD_SUFFIX) != OK:
			ok = false
			break
		done.append([target, had])
		if DirAccess.rename_absolute(target + NEW_SUFFIX, target) != OK:
			ok = false
			break
	if ok:
		for item: Array in done:
			if item[1]:
				DirAccess.remove_absolute(item[0] + OLD_SUFFIX)
		return true
	done.reverse()
	for item: Array in done:
		var target: String = item[0]
		if item[1]:
			if FileAccess.file_exists(target + OLD_SUFFIX):
				if FileAccess.file_exists(target):
					DirAccess.remove_absolute(target)
				DirAccess.rename_absolute(target + OLD_SUFFIX, target)
		elif FileAccess.file_exists(target):
			DirAccess.remove_absolute(target)
	_remove_new_files(targets)
	return false


## The helper that swaps an app build in on Windows, once the game has exited: the same
## steps as _swap_in(), then it starts the game again, on whichever build it ended with.
## The records _leave_for_app_build() would have dropped, it deletes only once the swap has
## worked: should it fail, the game starts again on the build it had, with its staged update
## and its choice (#149). One it cannot delete undoes the swap as a failed move does: the old
## build is safe with its records, the new one is not. Paths come in as arguments, which reach PowerShell in full Unicode;
## "|", which no Windows path holds, separates them.
static func _windows_swap_script() -> PackedStringArray:
	# $PID is a reserved automatic variable in PowerShell, hence $OwnerPid.
	return PackedStringArray([
		"param([int]$OwnerPid, [string]$Executable, [string]$Targets, [string]$Leave = '')",
		"$ErrorActionPreference = 'Stop'",
		"try { Wait-Process -Id $OwnerPid -Timeout 60 -ErrorAction SilentlyContinue } catch {}",
		"Start-Sleep -Milliseconds 750",
		"$list = $Targets.Split('|')",
		"$done = New-Object System.Collections.ArrayList",
		"try {",
		"  foreach ($t in $list) {",
		"    if (Test-Path -LiteralPath ($t + '%s')) { Remove-Item -LiteralPath ($t + '%s') -Force }" % [OLD_SUFFIX, OLD_SUFFIX],
		"    $had = Test-Path -LiteralPath $t",
		"    if ($had) { Move-Item -LiteralPath $t -Destination ($t + '%s') }" % OLD_SUFFIX,
		"    [void]$done.Add(@($t, $had))",
		"    Move-Item -LiteralPath ($t + '%s') -Destination $t" % NEW_SUFFIX,
		"  }",
		"  if ($Leave) { foreach ($l in $Leave.Split('|')) { if (Test-Path -LiteralPath $l) { Remove-Item -LiteralPath $l -Force } } }",
		"  foreach ($d in $done) { if ($d[1]) { Remove-Item -LiteralPath ($d[0] + '%s') -Force -ErrorAction SilentlyContinue } }" % OLD_SUFFIX,
		"} catch {",
		"  for ($i = $done.Count - 1; $i -ge 0; $i--) {",
		"    $t = $done[$i][0]",
		"    try {",
		"      if ($done[$i][1]) {",
		"        if (Test-Path -LiteralPath ($t + '%s')) {" % OLD_SUFFIX,
		"          if (Test-Path -LiteralPath $t) { Remove-Item -LiteralPath $t -Force }",
		"          Move-Item -LiteralPath ($t + '%s') -Destination $t" % OLD_SUFFIX,
		"        }",
		"      } elseif (Test-Path -LiteralPath $t) { Remove-Item -LiteralPath $t -Force }",
		"    } catch {}",
		"  }",
		"  foreach ($t in $list) { Remove-Item -LiteralPath ($t + '%s') -Force -ErrorAction SilentlyContinue }" % NEW_SUFFIX,
		"}",
		"Start-Process -FilePath $Executable -WorkingDirectory (Split-Path -Parent $Executable)",
	])


## The order the Windows helper deletes [param paths] in, _leave_for_app_build()'s records:
## the choice before the staged update, so that a deletion that fails partway, which undoes
## the swap, leaves the old build its staged update, whose pack the launch would otherwise
## sweep away (#149). A choice lost that way is still among the builds kept.
static func _helper_leave_order(paths: Array) -> Array:
	var ordered := paths.duplicate()
	ordered.sort_custom(func(a: String, b: String) -> bool:
		return a.get_file().begins_with("build_selection") and not b.get_file().begins_with("build_selection"))
	return ordered


func _spawn_windows_swap(targets: PackedStringArray, executable: String, leave: Array = []) -> bool:
	var script_res_path := BuildInfo.STAGING_DIR.path_join("apply_update.ps1")
	var script := FileAccess.open(script_res_path, FileAccess.WRITE)
	if script == null:
		return false
	script.store_string("\r\n".join(_windows_swap_script()) + "\r\n")
	script.close()

	var arguments := [
		"-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
		"-File", ProjectSettings.globalize_path(script_res_path),
		"-OwnerPid", str(OS.get_process_id()),
		"-Executable", executable,
		"-Targets", "|".join(targets),
	]
	# Left out when empty: an empty argument may not reach PowerShell at all, and -Leave
	# without its value would stop the script before it swaps anything.
	if not leave.is_empty():
		arguments.append_array(["-Leave", "|".join(PackedStringArray(leave.map(func(path: String) -> String:
			return ProjectSettings.globalize_path(path))))])
	return OS.create_process("powershell.exe", PackedStringArray(arguments)) > 0


# ---------------------------------------------------------------------------
# State plumbing
# ---------------------------------------------------------------------------

func _set_state(next: State) -> void:
	state = next
	state_changed.emit(state)


## Starts the deadline for check [param serial]. From the main loop rather than
## get_tree(), which is null until this node is inside the tree: arming the
## deadline must not be what fails.
func _arm_check_deadline(serial: int) -> SceneTreeTimer:
	# One deadline at a time. A check that makes a second request re-arms it, and the
	# first timer must not end that request early: each gets the whole deadline.
	if _check_deadline != null:
		for connection: Dictionary in _check_deadline.timeout.get_connections():
			_check_deadline.timeout.disconnect(connection["callable"])
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	# In real time, as the request it bounds runs: with Engine.time_scale at 0, a check
	# stuck on CHECKING would never be ended (#106).
	var timer := tree.create_timer(CHECK_DEADLINE, true, false, true)
	timer.timeout.connect(_on_check_overdue.bind(serial))
	return timer


## Ends a check its deadline found still on CHECKING. Reads nothing but this
## script's own state, so whatever stopped the check cannot stop this as well.
func _on_check_overdue(serial: int) -> void:
	# Only a check stuck on CHECKING. One that died before getting there left the
	# state as it was, and that state may since have become a download.
	if serial != _check_serial or _settled_serial == serial or state != State.CHECKING:
		return
	_busy = false
	_fail(tr("The update check did not finish. Try again, and if this keeps happening, reinstall the app."))


func _fail(message: String) -> State:
	# Before the state changes: whoever hears of it asks is_busy(), which must
	# already say the work is over.
	_busy = false
	_switching = false
	_settled_serial = _check_serial
	last_error = message
	push_warning("[UpdateService] " + message)
	_set_state(State.FAILED)
	check_completed.emit(state)
	return state


func _finish(next: State, message: String) -> State:
	_busy = false
	_switching = false
	_settled_serial = _check_serial
	last_error = message
	_set_state(next)
	check_completed.emit(state)
	return state


## Every release this app knows about, newest first.
##
## The manifest from the current session, continued with the cached copy of what earlier
## checks found (see _continued()), and always the running build's own notes -- so the
## history is readable offline and on a fresh install that has never reached the network.
##
## A chosen build's history is its own, kept beside its pack, and the notes built into the
## app are not its notes. A manifest read while it runs is another build's, so it is shown
## in place of that history, when it has any notes, and never joined with it.
func full_changelog() -> Array:
	var releases := _releases_in(manifest.get("changelog"))
	var cached := _releases_in(_read_cached_changelog(_changelog_cache_path()))
	if not chosen_tag().is_empty():
		return _newest_first(releases if _any_changes(releases) else cached)

	releases = _continued(releases, cached)
	# The app build's notes, so under its own version: with a content update mounted,
	# content_version is the update's.
	var own: int = BuildInfo.base_content_version
	if not BuildInfo.own_changes.is_empty() and not _entry_has_changes(releases.get(own, {})) \
			and not (own != BuildInfo.content_version and not _release_branch().is_empty() and _any_changes(releases)):
		releases[own] = {
			"content_version": own,
			"version_name": BuildInfo.version_name,
			"released_at": BuildInfo.built_at,
			"changes": BuildInfo.own_changes,
		}
	return _newest_first(releases)


## The releases listed in [param changelog], a manifest's or a cache's, by content version.
## The first of two with the same one stands, and one that _version_readable() refuses is
## left out.
func _releases_in(changelog: Variant) -> Dictionary:
	var releases := {}
	if changelog is Array:
		for entry: Variant in changelog:
			if entry is Dictionary and _version_readable(entry):
				var version := int(entry.get("content_version", -1))
				if not releases.has(version):
					releases[version] = entry
	return releases


func _newest_first(releases: Dictionary) -> Array:
	var versions := releases.keys()
	versions.sort()
	versions.reverse()
	return versions.map(func(version: int) -> Dictionary: return releases[version])


## A manifest's [param releases], continued with the [param cached] ones.
##
## A manifest carries the history of the one before it, unless its release could not read
## that one. Then it starts again from its own release alone, which a chore-only one leaves
## with no notes at all, and the ones after it carry on from there. Taking it for the whole
## history lost everything older, on screen and in the cache (#51).
##
## The manifest is still the word on what it covers, so the cache adds only:
##   - releases older than the oldest it lists, up to MAX_CACHED_RELEASES with notes. One
##     it leaves out of its own range was withdrawn, or its history was rewritten;
##   - the notes of a release it lists with none, as running a release again can publish.
##
## A branch build's notes repeat the ones of its earlier builds, everything on the branch
## since the latest release. So with any notes in the manifest, those are left out: the
## cached entries _cache_changelog() marked with their branch.
func _continued(releases: Dictionary, cached: Dictionary) -> Dictionary:
	if releases.is_empty():
		return cached
	var repeats := _any_changes(releases)
	var known := releases.duplicate()
	var with_notes := known.values().filter(_entry_has_changes).size()
	# Real releases only, from 1 up: an entry with no version says nothing about the range.
	var oldest: Variant = known.keys().filter(func(version: int) -> bool: return version > 0).min()
	for entry: Dictionary in _newest_first(cached):
		var version := int(entry.get("content_version", -1))
		var listed := known.has(version)
		# Below 1 is no release: always the oldest, it would never leave the cache.
		if version < 1 or not _entry_has_changes(entry) or (listed and _entry_has_changes(known[version])):
			continue
		if repeats and entry.has("branch"):
			continue
		if listed or ((oldest == null or version < oldest) and with_notes < MAX_CACHED_RELEASES):
			known[version] = entry
			with_notes += 1
	return known


func _any_changes(releases: Dictionary) -> bool:
	return releases.values().any(_entry_has_changes)


## Whether int() can read [param entry]'s content version, as it can a number, a string,
## a bool, or none at all. Not null, a Dictionary or an Array, from a cache written
## partway or a manifest edited by hand: int() of one is a script error, which ended the
## loop reading the history and lost all of it (#50). full_changelog() and
## pending_changelog() leave such an entry out, so what reads their entries after them,
## _format_entries(), never meets one.
static func _version_readable(entry: Dictionary) -> bool:
	var version: Variant = entry.get("content_version", 0)
	return version is int or version is float or version is String or version is bool


## The patch notes covering everything between the installed build and the
## release on offer, newest first.
##
## Entries at or below the installed content version are already in this build,
## so they are dropped -- the player only sees what they are about to get.
func pending_changelog() -> Array:
	var entries: Variant = manifest.get("changelog", [])
	if not entries is Array:
		return []

	var result: Array = []
	for entry: Variant in entries:
		if entry is Dictionary and _version_readable(entry) \
				and int(entry.get("content_version", 0)) > BuildInfo.content_version:
			result.append(entry)
	return result


## The pending patch notes as display text, capped so the prompt stays a summary;
## the whole history is under "What's new". Empty when there is nothing to show.
##
## The cap counts lines of text, not lines drawn: one change can wrap to several.
## So it cannot keep the dialog on screen, which is the launcher's job; see
## _fit_overlay() in launcher.gd.
func pending_notes_text(max_lines: int = 12) -> String:
	return _format_entries(pending_changelog(), max_lines, false)


## The whole known history, with the running build marked. Shown on demand, so
## it is allowed to be long -- the dialog scrolls.
func history_text(max_lines: int = 400) -> String:
	return _format_entries(full_changelog(), max_lines, true)


## Whether history_text() would render anything -- the question to ask before
## offering to show it.
##
## Not the same question as full_changelog().is_empty(). That counts entries;
## the formatter skips any with nothing to say, so a history of nothing but
## chore-only releases is non-empty by one test and renders as "" by the other.
## ci/collect_changes.sh drops chore/ci/bump/wip/revert subjects and
## ci/make_manifest.py emits the release entry regardless, so "changes": [] is
## something the pipeline really ships.
##
## Cheaper than formatting the history to find out: one full_changelog() plus a
## scan that stops at the first entry with content, rather than building every
## line of every entry and measuring the result.
##
## Exact for history_text() at any max_lines of 1 or more, which is every call
## it has -- a max_lines of 0 would drop even the first heading and render "".
func has_notes() -> bool:
	for entry: Dictionary in full_changelog():
		if _entry_has_changes(entry):
			return true
	return false


## Whether an entry contributes anything to rendered notes.
##
## Shared so the gate and the formatter cannot answer it differently -- them
## disagreeing is what made the "What's new" button open a dialog with nothing
## in it. "changes" missing, not an Array, or empty all mean the same thing.
func _entry_has_changes(entry: Dictionary) -> bool:
	var changes: Variant = entry.get("changes", [])
	return changes is Array and not changes.is_empty()


## How many changes one line of notes stands for when it is left out. A release
## past CI's cap ends in a line counting the rest, "…and 2982 more changes."
## (ci/collect_changes.sh), which stands for that many, not one.
func _changes_in(change: Variant) -> int:
	if change is String:
		# At most nine digits, so the count cannot overflow the int it is added to.
		var found := RegEx.create_from_string("^…and (\\d{1,9}) more changes?\\.$").search(change)
		if found != null:
			return maxi(int(found.get_string(1)), 1)
	return 1


func _format_entries(entries: Array, max_lines: int, mark_installed: bool) -> String:
	var lines: PackedStringArray = []
	var dropped := 0

	for entry: Dictionary in entries:
		if not _entry_has_changes(entry):
			continue
		var changes: Array = entry.get("changes", [])

		var version := int(entry.get("content_version", 0))
		var heading := tr("v%s  ·  build %d") % [entry.get("version_name", "?"), version]
		if mark_installed and version == BuildInfo.content_version:
			# "<-" and not "←": the bundled theme uses Godot's built-in font, which
			# has no glyph for U+2190 -- it measured zero width and drew nothing.
			heading += tr("     <- installed")

		# An entry starts only where its heading and at least one of its changes fit, after
		# the blank line that separates it from the one before: a heading left with nothing
		# under it said a release had no notes (#75). The first is let start on its
		# heading alone, so that some heading is drawn at any cap of one line or more.
		var needs := 1 if lines.is_empty() else 3
		if lines.size() + needs > max_lines:
			for change: Variant in changes:
				dropped += _changes_in(change)
			continue

		if not lines.is_empty():
			lines.append("")
		lines.append(heading)

		for change: Variant in changes:
			if lines.size() >= max_lines:
				dropped += _changes_in(change)
			else:
				lines.append("  •  %s" % str(change))

	if lines.is_empty():
		return ""
	if dropped > 0:
		lines.append("")
		# tr_n(), not tr(): the old form appended an English "s", which no language
		# with different plural rules can express. A translator gets both forms and
		# gettext picks by its own rules.
		lines.append(tr_n("…and %d more change.", "…and %d more changes.", dropped) % dropped)
	return "\n".join(lines)


# ---------------------------------------------------------------------------
# Changelog cache
# ---------------------------------------------------------------------------

## Keeps the changelog of the app's own stream on disk so the history stays readable with
## no network -- on a plane, or simply before the first check of a session. The manifest's
## continues what is there already rather than replacing it: see _continued(). One with no
## notes to add to a cache without any is not written.
func _cache_changelog() -> void:
	# This path and not _changelog_cache_path(), which is a chosen build's while one runs.
	var releases := _continued(_releases_in(manifest.get("changelog")),
			_releases_in(_read_cached_changelog(CHANGELOG_CACHE_PATH)))
	if not _any_changes(releases):
		return
	# On a branch the manifest is one of its builds, and the rest it lists are releases.
	var build := int(manifest.get("content_version", -1)) if _is_number(manifest.get("content_version")) else -1
	if not _release_branch().is_empty() and releases.has(build):
		releases[build] = (releases[build] as Dictionary).merged({"branch": _release_branch()}, true)
	_write_json(CHANGELOG_CACHE_PATH, {
		"cached_at": Time.get_datetime_string_from_system(true),
		"branch": _release_branch(),
		"changelog": _newest_first(releases),
	})


## The changelog cached at [param path], or [] when there is none for this app to read.
func _read_cached_changelog(path: String) -> Array:
	if not FileAccess.file_exists(path):
		return []
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return []
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	if not parsed is Dictionary or not parsed.get("changelog") is Array:
		return []
	# Builds of several branches can be one app with one user:// (LauncherConfig's
	# app_identities), and another branch's history is not this one's. A cache that names no
	# branch is a chosen build's own, or an earlier launcher's, taken for this stream's.
	if parsed.has("branch") and str(parsed["branch"]) != _release_branch():
		return []
	if not parsed.has("branch") and not _release_branch().is_empty():
		# Which of an earlier launcher's are builds of the branch is not known: any may be.
		for entry: Variant in parsed["changelog"]:
			if entry is Dictionary:
				entry["branch"] = _release_branch()
	return parsed["changelog"]


## Where the running build's changelog is cached: for a chosen build, beside its pack
## (see _switch_to()), and otherwise CHANGELOG_CACHE_PATH, the app's own stream's.
func _changelog_cache_path() -> String:
	if chosen_tag().is_empty() or not "active_pack_path" in BuildInfo:
		return CHANGELOG_CACHE_PATH
	var pack := str(BuildInfo.get("active_pack_path"))
	return pack.get_base_dir().path_join("changelog.json") if not pack.is_empty() else CHANGELOG_CACHE_PATH


## One line describing where the updater currently stands, for the menu.
func status_text() -> String:
	match state:
		State.IDLE:
			return tr("Not checked yet.")
		State.CHECKING:
			return tr("Checking for updates…")
		State.UP_TO_DATE:
			return tr("Up to date.")
		State.DOWNLOADING:
			return tr("Downloading…")
		State.VERIFYING:
			return tr("Verifying download…")
		State.CONTENT_READY:
			if pending_kind == "chosen":
				return tr("New build on %s available (v%s).") % [
					_pending_choice.get("branch", "?"), manifest.get("version_name", pending_version)]
			return tr("Content update available (v%s).") % manifest.get("version_name", pending_version)
		State.BINARY_READY:
			if not _app_switch.is_empty():
				return tr("New build on %s available (v%s).") % [_app_switch["branch"], _app_switch["version_name"]]
			return tr("New app version available (v%s).") % manifest.get("version_name", pending_version)
		State.RESTART_REQUIRED:
			if _choice_awaits_restart:
				return tr("Restart to switch builds.")
			return tr("Update ready — restart to finish.")
		State.INSTALL_HANDOFF:
			return tr("Handed over to the installer.")
		State.NEEDS_PERMISSION, State.UNAVAILABLE, State.FAILED, State.PINNED:
			return last_error
		_:
			return ""
