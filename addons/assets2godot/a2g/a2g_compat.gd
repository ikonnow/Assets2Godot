@tool
extends RefCounted
## Runtime feature probes for version-dependent editor/import APIs.
##
## Every probe inspects the real class/member surface through strings and
## ClassDB, never a static type reference: the plugin must keep parsing on
## Godot versions where the probed class does not exist. Version numbers are
## intentionally not part of the decisions — experimental APIs can differ
## from their documentation, and a missing member means the feature is off.

const SETTING_TEXTURE_STREAMING := "rendering/textures/streaming/enabled"
const SETTING_CONTACT_SHADOWS := "rendering/lights_and_shadows/contact_shadow/enabled"


static func _class_has_method(type_name: String, method_name: String) -> bool:
	if not ClassDB.class_exists(type_name):
		return false
	for method in ClassDB.class_get_method_list(type_name, true):
		if str(method.get("name", "")) == method_name:
			return true
	return false


static func _class_has_property(type_name: String, property_name: String) -> bool:
	if not ClassDB.class_exists(type_name):
		return false
	for property in ClassDB.class_get_property_list(type_name, true):
		if str(property.get("name", "")) == property_name:
			return true
	return false


static func _class_has_constant(type_name: String, constant_name: String) -> bool:
	if not ClassDB.class_exists(type_name):
		return false
	for constant in ClassDB.class_get_integer_constant_list(type_name, true):
		if str(constant) == constant_name:
			return true
	return false


## Whether the native main-screen EditorDock surface is really available.
## Godot 4.6/4.7 already know EditorDock for ordinary side/bottom docks, but
## only the 4.8 surface carries the main-screen layout/slot, the screen-focus
## policy property and EditorInterface.get_dock_by_name. Instantiation is
## probed because editor-only classes report can_instantiate() as false even
## when an editor plugin may create them.
static func native_main_dock_supported() -> bool:
	const CLASS := "EditorDock"
	if not ClassDB.class_exists(CLASS) or not Engine.is_editor_hint():
		return false
	for constant in [
		"DOCK_LAYOUT_VERTICAL", "DOCK_LAYOUT_HORIZONTAL",
		"DOCK_LAYOUT_FLOATING", "DOCK_LAYOUT_MAIN_SCREEN",
		"DOCK_SLOT_BOTTOM", "DOCK_SLOT_MAIN_SCREEN",
	]:
		if not _class_has_constant(CLASS, constant):
			return false
	for property in [
		"title", "layout_key", "global", "closable", "allow_switch_screen",
		"dock_icon", "force_show_icon", "default_slot", "available_layouts",
	]:
		if not _class_has_property(CLASS, property):
			return false
	for method in ["open", "make_visible", "close"]:
		if not _class_has_method(CLASS, method):
			return false
	for method in ["add_dock", "remove_dock"]:
		if not _class_has_method("EditorPlugin", method):
			return false
	if not _class_has_method("EditorInterface", "get_dock_by_name"):
		return false
	var probe = ClassDB.instantiate(CLASS)
	if probe == null:
		return false
	probe.free()
	return true


## Whether this build exposes streamed texture resources and their importer.
static func streamed_texture_import_supported() -> bool:
	if not ClassDB.class_exists("StreamedTexture2D") \
			or not ClassDB.class_exists("ResourceImporterStreamedTexture"):
		return false
	if not _class_has_method("StreamedTexture2D", "load") \
			or not _class_has_property("StreamedTexture2D", "load_path"):
		return false
	return ProjectSettings.has_setting(SETTING_TEXTURE_STREAMING)


## Whether the exact-first fuzzy helper can use the native fuzzy API.
static func fuzzy_search_supported() -> bool:
	if not ClassDB.class_exists("FuzzySearch") \
			or not ClassDB.class_exists("FuzzySearchMatch"):
		return false
	if not _class_has_method("FuzzySearch", "search_all"):
		return false
	for property in ["case_sensitive", "max_results"]:
		if not _class_has_property("FuzzySearch", property):
			return false
	if not _class_has_property("FuzzySearchMatch", "original_index"):
		return false
	var probe = ClassDB.instantiate("FuzzySearch")
	# FuzzySearch is RefCounted — no manual free(); the local reference is
	# enough to prove instantiation and releases itself at return.
	return probe != null


## Whether the project exposes the 4.8 contact-shadow renderer switch.
static func contact_shadows_supported() -> bool:
	return ProjectSettings.has_setting(SETTING_CONTACT_SHADOWS)


## Integer constants stay dynamic too: EditorDock does not exist before 4.6,
## and MAIN_SCREEN joins only with the native main-screen surface.
static func editor_dock_constant(constant_name: String, fallback := 0) -> int:
	if _class_has_constant("EditorDock", constant_name):
		return int(ClassDB.class_get_integer_constant("EditorDock", constant_name))
	return fallback


static func dock_layout_vertical() -> int:
	return editor_dock_constant("DOCK_LAYOUT_VERTICAL", 1)


static func dock_layout_horizontal() -> int:
	return editor_dock_constant("DOCK_LAYOUT_HORIZONTAL", 2)


static func dock_layout_floating() -> int:
	return editor_dock_constant("DOCK_LAYOUT_FLOATING", 4)


static func dock_layout_main_screen() -> int:
	return editor_dock_constant("DOCK_LAYOUT_MAIN_SCREEN", 8)


static func dock_layouts_legacy_dock() -> int:
	return dock_layout_vertical() | dock_layout_horizontal() | dock_layout_floating()


static func dock_layouts_native_main() -> int:
	return dock_layouts_legacy_dock() | dock_layout_main_screen()


static func dock_slot_bottom() -> int:
	return editor_dock_constant("DOCK_SLOT_BOTTOM", 8)


static func dock_slot_main_screen() -> int:
	return editor_dock_constant("DOCK_SLOT_MAIN_SCREEN", 11)
