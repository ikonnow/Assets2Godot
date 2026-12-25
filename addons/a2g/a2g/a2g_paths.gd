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


## Copies settings to the new prefix, keeping values already set there. The
## old keys stay: editor settings are shared with projects on older versions.
static func migrate_settings(settings: Object) -> void:
	for property in settings.get_property_list():
		var old: String = property.name
		if not old.begins_with(LEGACY_SETTINGS_PREFIX):
			continue
		var key := SETTINGS_PREFIX + old.trim_prefix(LEGACY_SETTINGS_PREFIX)
		if not settings.has_setting(key):
			settings.set_setting(key, settings.get_setting(old))
