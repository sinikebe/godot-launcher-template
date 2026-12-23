@tool
class_name LauncherConfig
extends Resource
## Everything a project changes about its launcher, in one resource.
##
## Create one per game (`res://launcher_config.tres` by default) and point the
## `launcher/config_path` project setting at it if you keep it somewhere else.
## Nothing in addons/launcher/ should need editing to reskin a launcher -- that
## directory is overwritten wholesale whenever the launcher template updates.

# ---------------------------------------------------------------------------
@export_group("Identity")

## Shown large at the top of the launcher.
@export var game_title: String = "YOUR GAME"

## Line under the title. Supports two placeholders, filled in at runtime:
## [code]{build}[/code] -> content version, [code]{version}[/code] -> version name.
## Leave empty to hide the line entirely.
@export var tagline: String = "build {build} · updates itself"

# ---------------------------------------------------------------------------
@export_group("Background")

## Drawn behind everything. Takes priority over [member background_shader].
@export var background_texture: Texture2D

## Used when no texture is set. None by default, which leaves the flat
## [member background_color]; the template's own config uses the bundled
## organic shader, addons/launcher/shaders/organic_background.gdshader.
@export var background_shader: Shader

## Flat fill behind texture and shader; also the whole background if neither is set.
@export var background_color: Color = Color(0.023, 0.055, 0.05)

## How a background texture fills the screen. Defaults to a centred cover crop,
## which is almost always what you want for a full-bleed image.
@export_enum("Scale", "Tile", "Keep Centered", "Cover", "Contain")
var background_stretch: int = 3

## Black veil over the background, 0-1. Raise it when a busy photo is fighting
## the menu text for attention.
@export_range(0.0, 1.0, 0.01) var background_dim: float = 0.0

# ---------------------------------------------------------------------------
@export_group("Layout")

## Distance from the screen edge for the title, the menu and the update bar.
@export_range(0, 200) var edge_margin: int = 48

@export_enum("Left", "Center", "Right") var title_h_align: int = 0
@export_enum("Top", "Center", "Bottom") var title_v_align: int = 0

@export_enum("Left", "Center", "Right") var menu_h_align: int = 1
@export_enum("Top", "Center", "Bottom") var menu_v_align: int = 1

## Width of the button column. Ignored when the menu is horizontal.
@export_range(80, 800) var menu_width: int = 300

@export_enum("Vertical", "Horizontal") var menu_orientation: int = 0

## Gap between the menu's buttons, and the room the title and the menu keep from the
## update bar and from each other.
@export_range(0, 64) var menu_separation: int = 12

# ---------------------------------------------------------------------------
@export_group("Buttons")

@export var show_play: bool = true
@export var play_text: String = "Play"

@export var show_quit: bool = true
@export var quit_text: String = "Quit"

## Extra buttons, in order, by label. Pressing one emits
## [signal Launcher.custom_button_pressed] with that label, so a game can wire
## up Settings or Credits without touching the launcher.
@export var extra_buttons: PackedStringArray = PackedStringArray()

# ---------------------------------------------------------------------------
@export_group("Game")

## Scene that Play loads. While empty, Play explains itself instead of failing --
## unless the game has connected the launcher's play_requested signal, which then
## takes Play over.
@export_file("*.tscn") var play_scene: String = ""

## Seconds Play takes to fade the launcher out to background_color before it
## loads play_scene, and again to fade the game in. 0 cuts straight to the game.
## An app build from before this field fades for 0.3 s whatever the game sets.
@export_range(0.0, 2.0, 0.05, "suffix:s") var play_fade_seconds: float = 0.3

# ---------------------------------------------------------------------------
@export_group("Updates")

## GitHub repository publishing this game's releases, as "owner/name".
## This is the game's OWN repo, not the launcher template's. Leave empty to
## turn the updater off entirely.
@export var update_repo: String = ""

## Check for updates automatically when the launcher opens.
@export var check_on_launch: bool = true

## Show the status bar and its buttons along the bottom.
@export var show_update_bar: bool = true

## Off, the default: the installed app's copy of a file a content update no longer ships
## stays in sight until the next app build, so an old script or level can still run (#120).
## On, it is gone once the update runs, as it is from the project. Read from the content
## update's own config, or the app's when the update ships none, so the update that deletes
## a file can turn it on. Not for content packs of your own that leave out files the app
## already has: those would be hidden too. A build chosen in Builds hides them either way.
## Needs an app built with launcher 2.26.0 or later: an older one hides nothing. Read
## "Files a content update deletes" in docs/UPDATES.md first.
@export var hide_deleted_files: bool = false

## A public catalog of the builds this game keeps (#118, #119), as a URL. Set it and
## the launcher lets a player choose a branch, or an older build, to run instead of
## the latest release. Every build it lists must be a release download of
## update_repo; others are ignored. Empty, the default, leaves the update flow
## exactly as it is.
##
## This ships the choice to players: a release app can then run unreleased content
## its player picked. See docs/UPDATES.md. An app built before this field existed
## ignores it.
@export var build_catalog_url: String = ""

## The branch the Builds dialog calls default, and Return to default build follows, on
## every app, a branch build's too: the branch the game's releases are built from. A
## release app's own builds are filed under it in the catalog.
@export var build_catalog_default_branch: String = "main"

## How many builds chosen in Builds stay on the device once the game has switched away from
## them, so switching back to one needs no download (#133). The least recently used goes
## first. A player can change it in the Builds dialog, and their choice wins. 0 keeps none.
## Needs an app built with launcher 2.17.0 or later: an older one removes them at launch.
@export_range(0, 10) var kept_builds: int = 1

## When a build chosen in Builds, or the newest one on the branch a chosen build follows,
## needs another app build: download that app build, check it and install it, as an app
## update does, on Windows, Linux and Android (#137). The app then runs that build, as an
## ordinary install of its app build. Off, the launcher says which app build is needed
## and offers its release page instead, as before launcher 2.19.0. Needs an app built with
## launcher 2.19.0 or later: an older one cannot read this field, and offers the release page.
@export var switch_app_builds: bool = true

## Branches whose builds are one installed app (#148). Each branch named here maps to the
## name of the app its builds are, and branches mapped to the same name share one Android
## package id, one app name and one save directory: a build of one installs over a build of
## another, rather than beside it, and keeps its saves. A branch not named here is an app of
## its own, named after itself, as before launcher 2.22.0, so a branch joins another's app by
## being mapped to that branch's name. The default branch's builds are always the release
## app, which no branch can share. Names follow the rule for branch names
## (branch_is_valid()), and none is empty.
##
## ci/prepare_build.sh reads it to give a branch build its identity, and the launcher to tell
## whether a build it switches to (#137) is this app or another, both from a .tres config only:
## a binary .res one makes every branch an app of its own. Keep it the same on every branch:
## each builds from its own copy. A build's own name is stamped into it, so changing
## a branch's app makes its next build a new app, which needs a binary_version bump. Empty,
## the default, every branch is an app of its own. An app built before launcher 2.22.0
## treats every branch so.
@export var app_identities: Dictionary[String, String] = {}

## Every build in the build catalog is this one installed app (#159): the default branch's,
## every other branch's, and those of branches made after this app was built. For a test
## edition with a catalog of its own, whose builds all install over one Android package and
## keep one save directory, the production edition being distributed apart. A build switched
## to then replaces this app and keeps its saves, whichever branch it is on, and Return to
## default build still goes to build_catalog_default_branch. It wins over app_identities.
##
## ci/prepare_build.sh reads it too, and gives every branch build that one app's identity:
## the single name app_identities gives (a repository that also ships the production app
## names its test edition there), or with none, the app's own package id, name and save
## directory, as the release build has. An app built otherwise, the production app or a
## branch's own from before, sees every build in the catalog as that one app, another.
## Both read it from a .tres config only; turning it on or off needs a binary_version bump.
## Off, the default, each app is as app_identities makes it. An app built before launcher
## 2.23.0 ignores it.
@export var catalog_is_one_app: bool = false

## Each branch in Builds names, on a second line, its newest build and when it was released,
## so a tester sees which branches have moved without opening them (#138). Off, a branch's
## row shows the branch alone, as before launcher 2.20.0: its name, or a title the catalog
## gives it with its name under it. Needs an app built with launcher 2.20.0 or later: an
## older one cannot read this field, and shows the branch alone.
@export var builds_show_newest: bool = true

## Builds says when each build was released as a date and time in the device's time zone,
## "15 Dec, 15:35", with its year when more than half a year away, rather than the UTC date
## the catalog gives, "2026-12-15" (#138). Off, it shows that date, as before launcher
## 2.20.0. Needs an app built with launcher 2.20.0 or later: an older one cannot read this
## field, and shows the date.
@export var builds_local_time: bool = true

## Builds draws a line between its branches and its Kept on this device row, where the
## screen's dialog has a %DialogDivider to draw it with, as the launcher's own does (#138).
## Off, no line, as before launcher 2.20.0. Needs an app built with launcher 2.20.0 or
## later: an older one cannot read this field, and draws none.
@export var builds_divider: bool = true

## Each branch in Builds has an Install latest button beside it, which installs the
## branch's newest build, following the branch, without opening its list of builds (#143).
## It asks first, as choosing a build does. On the app's own stream, with nothing chosen, it
## checks for the usual update and offers what the check finds.
## Off, a branch is only its row, which opens its builds, as before launcher 2.21.0. Needs
## an app built with launcher 2.21.0 or later: an older one cannot read this field, and
## shows no button.
@export var builds_install_latest: bool = true

# ---------------------------------------------------------------------------
@export_group("Theme")

## Replaces the launcher's bundled theme, all but the text styles (LauncherTitle,
## OverlayBody and the rest) it does not define; see the README's Look. Leave empty
## to keep the bundled theme.
@export var theme_override: Theme


## True when [param branch] is empty, or is a name usable verbatim as a git tag
## suffix and as one URL path segment.
##
## Mirrors the identical check in ci/prepare_build.sh, which refuses to build for
## a branch this would reject -- so a branch that gets a build made for it is one
## the launcher can poll.
static func branch_is_valid(branch: String) -> bool:
	if branch.is_empty():
		return true
	# Git refuses all three outright, so the tag could never have been created.
	if branch.contains(".."):
		return false
	if branch.ends_with(".") or branch.ends_with(".lock"):
		return false
	for i in branch.length():
		var c := branch.unicode_at(i)
		var alnum := (c >= 48 and c <= 57) or (c >= 65 and c <= 90) or (c >= 97 and c <= 122)
		if i == 0:
			if not alnum:
				return false
		# . _ -
		elif not (alnum or c == 46 or c == 95 or c == 45):
			return false
	return true


## Why updates cannot run, or "" when they can.
##
## [param branch] is BuildInfo.release_branch: which release stream this binary
## was built to follow.
func update_config_error(branch: String = "") -> String:
	if update_repo.is_empty():
		return tr("No update repository configured (set update_repo in the launcher config).")
	if not branch_is_valid(branch):
		return tr("This build was stamped for branch \"%s\", which is not a usable branch name: letters, digits, dot, underscore and hyphen only, starting with a letter or digit.") % branch
	return ""


## Where the app polls for its update manifest.
##
## [param branch] is BuildInfo.release_branch -- the branch this binary was built
## for, stamped in by ci/prepare_build.sh. It is deliberately not a field on this
## resource:
##
##   A field here would travel with a merge. The way to use a branch build is to
##   merge the branch into main once it plays right, and that merge would carry
##   the setting to every player, pointing the shipped app at a prerelease.
##
##   This resource is also loaded *after* a content pack is mounted, so a pack
##   could ship a config naming a different stream and redirect the app. The
##   stamp is preloaded, resolved before any pack exists, and is the same value
##   that gave a branch build its own package id and its own user:// -- so it
##   cannot disagree with the app's identity.
##
## Empty -- the normal case -- polls /releases/latest/download/, which always
## redirects to the newest release, so a shipped build needs no release tag, no
## API call and no rate limit budget. With a branch, the URL is pinned to that
## branch's rolling tag; the tag rolls but never changes name, so the same
## reasoning holds.
##
## Returns "" for an unusable branch name. Deliberately not a fall back to
## /releases/latest/: that would have a branch build quietly start updating
## itself from the releases players get, which is the one thing it must not do.
func manifest_url(branch: String = "") -> String:
	if update_repo.is_empty() or not branch_is_valid(branch):
		return ""
	if branch.is_empty():
		return "https://github.com/%s/releases/latest/download/manifest.json" % update_repo
	return "https://github.com/%s/releases/download/branch-%s/manifest.json" % [update_repo, branch]


func releases_url(branch: String = "") -> String:
	if update_repo.is_empty() or not branch_is_valid(branch):
		return ""
	if branch.is_empty():
		return "https://github.com/%s/releases/latest" % update_repo
	return "https://github.com/%s/releases/tag/branch-%s" % [update_repo, branch]


func updates_enabled() -> bool:
	return not update_repo.is_empty()


## Fills the tagline placeholders. Returns "" when there is no tagline to show.
##
## The tagline is translated here, before the placeholders are filled, and not by
## the Label's own auto-translation. A tagline using {build} or {version} reaches
## the Label already substituted, so it matches no msgid -- which left a game
## unable to translate its own tagline, with the substitution in launcher-owned
## code it could not reach. The msgid a game puts in its .po is the tagline as
## written, placeholders and all.
##
## The launcher itself no longer calls this: it does the same in launcher.gd,
## which ships in content packs, because this class runs at the installed
## binary's version and older binaries never translated here.
func resolved_tagline(version_name: String, content_version: int) -> String:
	if tagline.is_empty():
		return ""
	return tr(tagline).replace("{build}", str(content_version)).replace("{version}", version_name)
