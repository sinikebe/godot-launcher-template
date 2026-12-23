extends RefCounted
## The version of the launcher that is running: the one a content update brings, and not
## always the one the app was built with, which BuildInfo.launcher_version() names (#43,
## #44). For UpdateService, which loads this script once the update is mounted.
##
## These are constants because GDScript works those out as it compiles this script, from
## the files as they are by then. Reading launcher_version.gd itself later gives the app's
## instead: load() returns the copy BuildInfo preloaded before the mount. And
## CACHE_MODE_IGNORE is no way round it: it makes no second copy, but reloads that one in
## place, under every script that holds it. So nothing may load this script earlier.
##
## A script of its own, because launcher_version.gd is edited by hand and by the sync: with
## a mistake in it this one does not compile, and only the version is unknown. In
## UpdateService the same mistake left players without an updater, and so without the
## update that would have put it right.
const Running := preload("res://addons/launcher/launcher_version.gd")
const VERSION: String = Running.VERSION
const COMMIT: String = Running.COMMIT
