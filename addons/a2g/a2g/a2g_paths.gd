@tool
extends RefCounted
## Project folders and setting keys that changed with the rename to A2G.

const DOWNLOAD_ROOT := "res://a2g_assets"
const LEGACY_DOWNLOAD_ROOT := "res://Assets2Godot"
const SETTINGS_PREFIX := "a2g/"
const LEGACY_SETTINGS_PREFIX := "assets2godot/"


## The shared parent of all provider downloads. Projects that downloaded
## under the old folder keep it: their scenes reference those paths.
static func download_root() -> String:
	return LEGACY_DOWNLOAD_ROOT if DirAccess.dir_exists_absolute(LEGACY_DOWNLOAD_ROOT) \
		else DOWNLOAD_ROOT


## One settings section: values move to the a2g/ prefix (already-set
## a2g values win), then the legacy keys are erased — editor settings
## are shared across projects, but every A2G version that knows the
## a2g/ keys re-migrates on load, so nothing is lost. The daemon-client
## keys likewise move from the upstream blendkit/ namespace, and
## in-prefix cruft (browser_view, superseded by browser_display_mode)
## drops out.
static func migrate_settings(settings: Object) -> void:
	var keys := []
	for property in settings.get_property_list():
		keys.append(str(property.name))
	migrate_keys(settings, keys)


## The migration proper, split from the property-list read so tests can
## drive it with an explicit key set (a mock can't override Object's
## native get_property_list — static typing binds the native method).
static func migrate_keys(settings: Object, keys: Array) -> void:
	var erase := []
	for key_name in keys:
		var old: String = key_name
		var key := ""
		if old.begins_with(LEGACY_SETTINGS_PREFIX):
			key = SETTINGS_PREFIX + old.trim_prefix(LEGACY_SETTINGS_PREFIX)
		elif old.begins_with("blendkit/client/"):
			key = SETTINGS_PREFIX + old.trim_prefix("blendkit/")
		elif old == "a2g/browser_view":
			key = "a2g/browser_display_mode"
		if key.is_empty():
			continue
		if not settings.has_setting(key):
			settings.set_setting(key, settings.get_setting(old))
		erase.append(old)
	for old in erase:
		if settings.has_method("erase"):
			settings.erase(old)
