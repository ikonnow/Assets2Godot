@tool
extends RefCounted
## Material instances — small .tres variations of a root material, living
## next to it in the same folder: <stem>.<variant>.tres beside
## <stem>.tres. An instance is a full property copy of the material it
## was created from (textures stay shared ext_resource references — a few
## KB per instance, no shader cost beyond the first copy), linked to its
## ROOT by the serialized metadata key a2g_instance_of. Families are
## flat: instancing an instance resolves to the root, so instances of
## instances never exist. See docs/research/material_instances_*.md for
## why this is the Godot-native equivalent of Unreal's material instances.
##
## Naming: the dot is the marker — resolution siblings (_1K/_2K) and
## texture maps never carry one, so wood_1K.2.tres reads as "instance 2
## of wood_1K.tres" and sorts right under its root in the FileSystem
## dock. Renaming instances natively is fine as long as the dot stays.

const META_KEY := "a2g_instance_of"

const MATERIAL_EXTS := ["tres", "res", "material"]


## Whether [param path] reads as an instance by the dot convention:
## the basename before the extension carries at least one dot
## (wood_1K.2.tres). Heuristic for badges/warnings — the linkage truth
## is the metadata key, never the name.
static func is_instance_path(path: String) -> bool:
	var file := path.get_file()
	if file.get_extension().to_lower() not in MATERIAL_EXTS:
		return false
	return "." in file.get_basename()


## The instance name for variant [param n] of the material at
## [param root_path]: <stem>.<n>.<ext> in the root's folder.
static func instance_name_for(root_path: String, n: int) -> String:
	var stem := root_path.get_file().get_basename()
	return "%s.%d.%s" % [stem, n, root_path.get_extension()]


## The root material of [param path]'s family: the metadata target when
## the file carries a valid one, else the path itself. Reads the .tres
## text (a few KB) instead of loading the resource — no cache side
## effects, works for files the importer hasn't seen yet.
static func root_for(path: String) -> String:
	var parent := instance_parent(path)
	if parent != "" and parent != path and FileAccess.file_exists(parent):
		return parent
	return path


## The raw metadata linkage of the file at [param path]: the
## a2g_instance_of value as written, "" when absent/unreadable.
static func instance_parent(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var text := FileAccess.get_file_as_string(path)
	if text.is_empty():
		return ""
	var prefix := "metadata/%s = \"" % META_KEY
	for line in text.split("\n"):
		if line.begins_with(prefix):
			return line.substr(prefix.length()).strip_edges().trim_suffix("\"")
	return ""


## The lowest free variant path for the family of [param root_path]:
## <stem>.2.<ext>, <stem>.3.<ext>, … — .1 is skipped so the number never
## reads as a version of the root itself.
static func next_variant_path(root_path: String) -> String:
	var dir := root_path.get_base_dir()
	var n := 2
	while FileAccess.file_exists(dir.path_join(instance_name_for(root_path, n))):
		n += 1
	return dir.path_join(instance_name_for(root_path, n))


## Instance files under [param dir] (recursive, dot convention), as
## res://-ish paths matching the input's form. For the delete warning
## and future grouping UI — cheap filename scan, no file reads.
static func instances_in(dir: String) -> Array:
	var out := []
	var stack := [dir]
	while not stack.is_empty():
		var d: String = stack.pop_back()
		var da := DirAccess.open(d)
		if da == null:
			continue
		da.list_dir_begin()
		var f := da.get_next()
		while not f.is_empty():
			var p := d.path_join(f)
			if da.current_is_dir():
				if not f.begins_with("."):
					stack.append(p)
			elif is_instance_path(p):
				out.append(p)
			f = da.get_next()
		da.list_dir_end()
	return out


## Create a flat-family instance of the material at [param parent_path]:
## copy the parent's CURRENT property values (so instancing a tweaked
## instance carries the tweaks) but link the new file to the family root
## (root_for). Returns the new res:// path, "" on failure. Caller owns
## the filesystem scan/reveal — this only writes the file.
static func create_instance(parent_path: String) -> String:
	var path := parent_path
	if not path.begins_with("res://"):
		path = ProjectSettings.localize_path(path)
	if not path.begins_with("res://") or not FileAccess.file_exists(path):
		return ""
	var src := ResourceLoader.load(path)
	if not src is Material:
		return ""
	var root := root_for(path)
	# Shallow duplicate: texture properties keep referencing the shared
	# imported files — the instance is the small settings snippet the
	# feature exists for. (Deep would clone subresources into memory
	# copies; nothing in a provider material needs that.)
	var inst: Material = (src as Material).duplicate(false)
	if inst == null:
		return ""
	inst.set_meta(META_KEY, root)
	var target := next_variant_path(root)
	if target == "":
		return ""
	var err := ResourceSaver.save(inst, target)
	if err != OK or not FileAccess.file_exists(target):
		return ""
	_ping_listeners(root)
	return target


## The first material file under [param dir] (recursive) — res:// paths
## win (the importer's version), "" when nothing matches. Extracted from
## A2GUI._material_file_for's walk so the quick-download tile can use it
## without a circular preload (a2g_ui already preloads the tile).
static func material_file_in(dir: String) -> String:
	if dir == "":
		return ""
	# Full walk, root materials win: once instances exist the first hit
	# could be wood.2.tres, but the family's entry point is the root —
	# the active-variation state (active_for) carries the user's pick.
	# Instance-only folders (root deleted) fall back to the first hit.
	var first := ""
	var stack := [dir]
	while not stack.is_empty():
		var d: String = stack.pop_back()
		var da := DirAccess.open(d)
		if da == null:
			continue
		da.list_dir_begin()
		var f := da.get_next()
		while not f.is_empty():
			var p := d.path_join(f)
			if da.current_is_dir():
				stack.append(p)
			elif f.get_extension().to_lower() in MATERIAL_EXTS:
				var res := p if p.begins_with("res://") 					else ProjectSettings.localize_path(p)
				if res.begins_with("res://"):
					if not is_instance_path(res):
						da.list_dir_end()
						return res
					if first == "":
						first = res
			f = da.get_next()
		da.list_dir_end()
	return first


## Whether [param path] is a material resource file — extension plus a
## cheap content check: .tres files read the gd_resource type line
## (every material class carries "Material" in it), binary .res/.material
## fall back to the loader's typed existence check. No resource load, no
## cache side effects.
static func is_material_file(path: String) -> bool:
	var ext := path.get_extension().to_lower()
	if ext not in MATERIAL_EXTS:
		return false
	if ext == "tres":
		if not FileAccess.file_exists(path):
			return false
		var f := FileAccess.open(path, FileAccess.READ)
		if f == null:
			return false
		var line := f.get_line()
		f = null
		return line.begins_with("[gd_resource") and "Material" in line
	return ResourceLoader.exists(path, "Material")

## Open a material exactly as a FileSystem double-click would. The public
## editor API keeps normal selection semantics: the next selected object
## replaces the resource in the inspector again.
static func open_in_editor(path: String) -> void:
	var mat_path := active_for(path)
	var res: Resource = ResourceLoader.load(mat_path)
	if res is Material:
		# Public editor API, matching the FileSystem dock double-click exactly.
		# edit_resource() deliberately does not pin the inspector: selecting
		# another node or object replaces it again, unlike sub-inspector
		# resource_selected emission, which hijacks the inspector breadcrumb.
		EditorInterface.edit_resource(res)


# MARK: families + active variation
#
# The active variation is the UI-wide answer to "which member of this
# family does a card represent right now" — the dot gallery and the
# quick tile's arrows both write it, the drag payload reads it. Session
# state, not file state: nothing serializes the pick.

## root path -> active member path. Missing entries mean the root.
static var _active := {}
## Callables taking the root path, pinged by set_active. Cards and the
## tile register to redraw; invalid callables (freed controls) prune.
static var _listeners: Array = []


## The family [param path] belongs to, ordered root-first then by
## variant number: [root, <stem>.2, <stem>.3, …]. Members are the
## instances whose metadata links THEM to this root — a folder can hold
## several families, and dot-named strays without linkage stay out.
static func family_of(path: String) -> PackedStringArray:
	var root := root_for(path)
	var members := PackedStringArray([root])
	var numbered := []
	# Families are flat by contract: instances are siblings of their root.
	# Scan only that one directory here — the recursive instances_in() walk
	# is for delete warnings, and repeating it per card would price texture
	# subfolders into every UI refresh.
	var dir := root.get_base_dir()
	var da := DirAccess.open(dir)
	if da != null:
		da.list_dir_begin()
		var f := da.get_next()
		while not f.is_empty():
			var inst := dir.path_join(f)
			if not da.current_is_dir() and is_instance_path(inst) \
					and instance_parent(inst) == root:
				numbered.append([variant_number(inst, root), inst])
			f = da.get_next()
		da.list_dir_end()
	numbered.sort_custom(func(a, b): return a[0] < b[0])
	for pair in numbered:
		members.append(pair[1])
	return members


## The variant number of [param path] within the family of
## [param root_path]: the digits after the root stem's dot — 2 for
## wood_1K.2.tres. 0 when the pattern doesn't parse (sorts first).
static func variant_number(path: String, root_path: String) -> int:
	var stem := root_path.get_file().get_basename()
	var base := path.get_file().get_basename()
	if not base.begins_with(stem + "."):
		return 0
	return base.substr(stem.length() + 1).to_int()


## The member of [param path]'s family a drag or assignment should use:
## the user's pick when it still exists, else the root. Accepts any
## family member path.
static func active_for(path: String) -> String:
	var root := root_for(path)
	var pick: String = _active.get(root, "")
	if pick != "" and FileAccess.file_exists(pick):
		return pick
	return root


## Point the family of [param root_path] at [param member] — root itself
## included (switching "back"). Not a member, not a file: no-op.
static func set_active(root_path: String, member: String) -> void:
	if member != root_path and instance_parent(member) != root_path:
		return
	if not FileAccess.file_exists(member):
		return
	if member == root_path:
		_active.erase(root_path)
	else:
		_active[root_path] = member
	_ping_listeners(root_path)


## Family-shape and active-pick changes share the same UI invalidation:
## every listener re-reads family_of()/active_for() for the root it shows.
static func _ping_listeners(root_path: String) -> void:
	for i in range(_listeners.size() - 1, -1, -1):
		var cb: Callable = _listeners[i]
		if cb.is_valid():
			cb.call(root_path)
		else:
			_listeners.remove_at(i)


static func add_listener(cb: Callable) -> void:
	if cb not in _listeners:
		_listeners.append(cb)


static func has_listener(cb: Callable) -> bool:
	return cb in _listeners


static func remove_listener(cb: Callable) -> void:
	_listeners.erase(cb)


## The visible dot window for a family of [param size] with the active
## member at [param active_idx]: [first_index, count], at most 3 dots,
## the active one centered unless the edges clamp. Pure — the card and
## the tests share it.
static func window3(size: int, active_idx: int, count := 3) -> Array:
	if size <= count:
		return [0, size]
	var first := clampi(active_idx - count / 2, 0, size - count)
	return [first, count]
