@tool
extends Node
## Session-wide freshness hub for material files. The surfaces that show
## material variations (card dots, the quick-download carousel and the
## details preview) should not each learn editor plumbing: they listen to
## this one debounced signal and re-request their own size of preview.
##
## Two sources count as an edit:
## - the Inspector dock's property_edited signal for the inspected
##   material (covers slider/color edits and inspector undo/redo);
## - EditorResourcePreview.preview_invalidated for file/import changes
##   (covers saves and external file replacement).
##
## The signal carries the live in-memory resource, not just a path:
## unsaved inspector state is exactly what resource_path-based disk
## caches cannot represent.

signal material_preview_dirty(path: String, material: Material)

const HUB_NAME := "A2GMaterialPreviews"
const SCRIPT_PATH := "res://addons/assets2godot/a2g/a2g_material_previews.gd"
const DEBOUNCE_MS := 450
const MATERIAL_EXTS := ["tres", "res", "material"]

static var _hub_ref: WeakRef = null


## Returns the session singleton. The plugin normally owns it as a child;
## standalone tests and dynamically created cards may ask for it first,
## in which case it parks under the editor base control. A stale weakref
## after a plugin reload is discarded rather than reused.
static func hub() -> Node:
	if _hub_ref != null:
		var existing: Object = _hub_ref.get_ref()
		if is_instance_valid(existing):
			return existing as Node
	var base := EditorInterface.get_base_control()
	if base != null:
		var found := base.find_child(HUB_NAME, true, false)
		if found != null and found.get_script() != null \
				and found.get_script().resource_path == SCRIPT_PATH:
			_hub_ref = weakref(found)
			return found
	var inst: Node = new()
	inst.name = HUB_NAME
	if base != null:
		base.add_child(inst)
	_hub_ref = weakref(inst)
	return inst


## The already-live hub without creating one — teardown code must never
## resurrect the singleton while the plugin is being dismantled.
static func existing_hub() -> Node:
	if _hub_ref == null:
		return null
	var existing: Object = _hub_ref.get_ref()
	return existing as Node if is_instance_valid(existing) else null


var _inspector: EditorInspector = null
var _previewer: EditorResourcePreview = null
## path -> {due:int, material:WeakRef}; the deadline moves with every edit.
var _pending := {}


func _ready() -> void:
	_hub_ref = weakref(self)
	_connect_sources()
	set_process(false)


func _exit_tree() -> void:
	if _hub_ref != null and _hub_ref.get_ref() == self:
		_hub_ref = null
	if _inspector != null and is_instance_valid(_inspector) \
			and _inspector.property_edited.is_connected(_on_inspector_property_edited):
		_inspector.property_edited.disconnect(_on_inspector_property_edited)
	if _previewer != null and is_instance_valid(_previewer) \
			and _previewer.preview_invalidated.is_connected(_on_preview_invalidated):
		_previewer.preview_invalidated.disconnect(_on_preview_invalidated)
	_inspector = null
	_previewer = null
	_pending.clear()
	set_process(false)


func _connect_sources() -> void:
	_inspector = EditorInterface.get_inspector()
	if _inspector != null and not _inspector.property_edited.is_connected(_on_inspector_property_edited):
		_inspector.property_edited.connect(_on_inspector_property_edited)
	_previewer = EditorInterface.get_resource_previewer()
	if _previewer != null and _previewer.has_signal("preview_invalidated") \
			and not _previewer.preview_invalidated.is_connected(_on_preview_invalidated):
		_previewer.preview_invalidated.connect(_on_preview_invalidated)


func _on_inspector_property_edited(property: String) -> void:
	if _inspector == null or not is_instance_valid(_inspector):
		return
	var obj: Object = _inspector.get_edited_object()
	var mat := obj as Material
	# Material slots inside a node inspector keep the node as the edited
	# object. The common direct slot shape (material_override, surface
	# materials) still exposes the material as the edited property value;
	# nested editor-only property paths simply fall through to the next
	# direct edit of the material resource itself.
	if mat == null and obj != null and property != "":
		var v: Variant = obj.get(property)
		mat = v as Material
	if mat != null:
		# Inspector edits do not reliably bump the edited-version counter for
		# external resource files in 4.7. queue_edited_resource_preview keys its
		# freshness hash on exactly that counter, so mark it ourselves before
		# anybody re-requests the preview.
		if ClassDB.class_has_method("EditorInterface", "set_object_edited"):
			EditorInterface.call("set_object_edited", mat, true)
		_note_material(mat)
		return
	# Nested material edits are reported against the node/mesh being
	# inspected, with inspector-specific subresource path syntax in
	# `property` that Object.get() cannot resolve. Scanning the object's
	# direct resource slots is broader than the one edited property, but
	# only file-backed materials pass _note_material(); listeners filter
	# their own family, so an occasional extra candidate is harmless and
	# far better than missing material_override/surface-slot edits.
	if obj != null:
		_note_materials_in(obj)


func _note_materials_in(obj: Object) -> void:
	for p in obj.get_property_list():
		if int(p.get("usage", 0)) & PROPERTY_USAGE_STORAGE == 0:
			continue
		var v: Variant = obj.get(str(p.get("name", "")))
		_note_variant_material(v)


func _note_variant_material(v: Variant) -> void:
	if v is Material:
		_note_material(v)
	elif v is Array:
		for item in v:
			_note_variant_material(item)
	elif v is Dictionary:
		for item in v.values():
			_note_variant_material(item)


func _on_preview_invalidated(path: String) -> void:
	if path.get_extension().to_lower() not in MATERIAL_EXTS:
		return
	_queue_path(path, null)


func _note_material(mat: Material) -> void:
	if mat == null:
		return
	var path := mat.resource_path
	if path == "" or path.get_extension().to_lower() not in MATERIAL_EXTS:
		return
	_queue_path(path, mat)


func _queue_path(path: String, mat: Material) -> void:
	_pending[path] = {
		"due": Time.get_ticks_msec() + DEBOUNCE_MS,
		"material": weakref(mat) if mat != null else null,
	}
	set_process(true)


func _process(_delta: float) -> void:
	if _pending.is_empty():
		set_process(false)
		return
	var now := Time.get_ticks_msec()
	var due: Array = []
	for path in _pending.keys():
		if int(_pending[path].get("due", 0)) <= now:
			due.append(path)
	for path in due:
		var rec: Dictionary = _pending.get(path, {})
		_pending.erase(path)
		var mat: Material = null
		var wr: WeakRef = rec.get("material")
		if wr != null:
			mat = wr.get_ref() as Material
		if mat == null and FileAccess.file_exists(path):
			mat = ResourceLoader.load(path) as Material
		# Edited previews live under an instance-ID key, not the file path.
		# Asking the native previewer to check that key makes it compare the
		# resource's edited-version hash and evict the old sphere; a following
		# queue_edited_resource_preview then regenerates instead of serving it.
		if mat != null and _previewer != null and is_instance_valid(_previewer):
			_previewer.check_for_invalidation("ID:%d" % mat.get_instance_id())
		material_preview_dirty.emit(path, mat)
	if _pending.is_empty():
		set_process(false)
