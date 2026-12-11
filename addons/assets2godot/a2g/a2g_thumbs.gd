@tool
extends Node
## On-demand thumbnail renderer for asset files the EditorResourcePreview
## can't reach — anything outside res:// (vault caches, local roots).
## Images are decoded and fit at card size; .tres/.tscn resources load
## and stage; .glb/.gltf go through GLTFDocument, .fbx through
## FBXDocument (4.3+). Staged content renders in a hidden SubViewport
## using the same rig the engine's own preview plugins
## (EditorMeshPreviewPlugin & co.) use: transparent background, fov-45
## camera at z=3, key light + 0.7-gray fill, AABB normalized to 0.5
## units, rounded corners r=min/32 — rendered at 2× and downscaled,
## the same supersample the engine applies (128 → 64).
##
## Rendered thumbs persist to <editor cache>/a2g/thumbs/<md5(path)>-<size>
## .png + .json {mtime, md5} — the editor's own resthumb invalidation
## scheme — so each file renders exactly once per content change.
##
## Usage: thumbs.request(payload, "/abs/path.glb") -> rendered(payload, tex)
## or failed(payload, path) when nothing renderable came out — the rig
## runs as the fallback behind the native preview queue (a2g_browser's
## `staged` route), so `failed` ends the chain at the kind icon.

signal rendered(payload: Variant, texture: Texture2D)
signal failed(payload: Variant, path: String)

const DEFAULT_SIZE := 256
const SETTING_SIZE := "assets2godot/thumb_size"
const A2GUI = preload("res://addons/assets2godot/a2g/a2g_ui.gd")
const Conversions = preload("res://addons/assets2godot/conversions.gd")
const PER_FRAME := 1
const CACHE_MAX := 256
const CACHE_DIR := "a2g/thumbs"
## Bump when the visual rig/framing changes; disk entries from older
## algorithms are invalid even when the source file is unchanged.
const RENDER_VERSION := 4
const IMAGE_EXTS := ["png", "jpg", "jpeg", "tga", "bmp", "webp", "exr", "hdr", "svg"]
const SHARED_NAME := "A2GSharedThumbs"
const SCRIPT_PATH := "res://addons/assets2godot/a2g/a2g_thumbs.gd"

static var _shared_ref: WeakRef = null


## Session-wide renderer for high-fanout surfaces such as card variation
## dots. One SubViewport rig can serve every payload because callers already
## receive their payload back; creating one rig per card multiplies GPU
## resources and editor-tree cost by the number of downloaded materials.
static func shared() -> Node:
	if _shared_ref != null:
		var existing: Object = _shared_ref.get_ref()
		if is_instance_valid(existing):
			return existing as Node
	var base := EditorInterface.get_base_control()
	if base != null:
		var found := base.find_child(SHARED_NAME, true, false)
		if found != null and found.get_script() != null \
				and found.get_script().resource_path == SCRIPT_PATH:
			_shared_ref = weakref(found)
			return found
	var inst: Node = new()
	inst.name = SHARED_NAME
	if base != null:
		base.add_child(inst)
	_shared_ref = weakref(inst)
	return inst


## The already-live shared rig without creating one — teardown code must
## never resurrect it while the plugin is being dismantled.
static func existing_shared() -> Node:
	if _shared_ref == null:
		return null
	var existing: Object = _shared_ref.get_ref()
	return existing as Node if is_instance_valid(existing) else null

var _viewport: SubViewport
var _camera: Camera3D
var _holder: Node3D
var _queue: Array = []
## path → rendered texture. A rebuild re-requests every card — without a
## cache each one re-runs GLTFDocument, which makes the editor's importer
## log "can't reimport" noise for every external file every time.
var _cache := {}
var _size := DEFAULT_SIZE


func _ready() -> void:
	# Render size is an editor setting (Settings → Assets2Godot → Thumb
	# size); a missing value means this code ran outside the plugin.
	_size = DEFAULT_SIZE
	if Engine.is_editor_hint():
		var es := EditorInterface.get_editor_settings()
		if es and es.has_setting(SETTING_SIZE):
			_size = int(es.get_setting(SETTING_SIZE))
	_viewport = SubViewport.new()
	# Render at 2× and downscale in _finish — the engine supersamples its
	# previews the same way (renders 128, ships 64), which is what makes
	# the native thumbs look smooth. Rendering 1:1 left visible jaggies.
	_viewport.size = Vector2i(_size * 2, _size * 2)
	_viewport.own_world_3d = true
	_viewport.transparent_bg = true   # editor rig: transparent, no env
	_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	add_child(_viewport)

	# Two directional lights verbatim from editor_preview_plugins.cpp:
	# white key looking at (-1,-1,-1), 0.7-gray fill at +Y.
	var key := DirectionalLight3D.new()
	key.transform = Transform3D().looking_at(Vector3(-1, -1, -1), Vector3.UP)
	_viewport.add_child(key)
	var fill := DirectionalLight3D.new()
	fill.light_color = Color(0.7, 0.7, 0.7)
	fill.transform = Transform3D().looking_at(Vector3(0, 1, 0), Vector3(0, 0, 1))
	_viewport.add_child(fill)

	_camera = Camera3D.new()
	_camera.fov = 45                  # native preview fov (was 40)
	_camera.position = Vector3(0, 0, 3)
	_camera.near = 0.1
	_camera.far = 10.0
	_camera.current = true
	_viewport.add_child(_camera)

	_holder = Node3D.new()
	_viewport.add_child(_holder)

	set_process(false)


## Queues a thumbnail render for an absolute filesystem path. Emits
## rendered() once done; files with no renderable content are skipped
## silently (the card keeps its placeholder).
func request(payload: Variant, path: String) -> void:
	_queue_request(payload, path, false, false)


## Material-aware request used by the variation surfaces. A material open
## in the Inspector can carry unsaved state; that state is newer than both
## the path-keyed memory cache and the file-state disk cache. Dirty
## resources therefore bypass the disk cache and their render is kept in
## memory only until the resource is saved. [param force_refresh] is the
## hub's edit notification: it drops an older same-path render/queue entry
## so a slow previous answer cannot overwrite the newer edit.
func request_material(payload: Variant, path: String, force_refresh := false, render_size := 0, defer_state := false) -> void:
	# Material lookup needs the same content signature for the unsaved check,
	# memory hit and disk hit. Interactive surfaces pay it synchronously so a
	# warm click can answer in the same frame; high-fanout card grids pass
	# defer_state and pay one signature per frame instead of hitching the grid.
	if force_refresh:
		invalidate(path)
	if defer_state:
		_queue_material_state(payload, path, force_refresh, render_size)
		return
	var state := _material_state(path)
	var live := bool(state.get("live", false))
	_queue_request(payload, path, force_refresh or live, live, str(state.get("tag", "")), render_size)


## Resolution-stage material request. The expensive content signature is
## computed when the queue reaches the item, never in the caller's input or
## rebuild frame; cache hits still answer synchronously once resolution runs.
func _queue_material_state(payload: Variant, path: String, force_refresh := false, render_size := 0) -> void:
	_sync_size()
	if render_size <= 0:
		render_size = _size
	for it in _queue:
		if it["path"] != path or int(it.get("size", _size)) != render_size or not bool(it.get("resolve_state", false)):
			continue
		it["payload"] = payload
		it["force"] = bool(it.get("force", false)) or force_refresh
		return
	_queue.append({"payload": payload, "path": path, "size": render_size,
		"resolve_state": true, "force": force_refresh})
	set_process(true)


func _cache_key(path: String, content_tag := "", render_size := 0) -> String:
	if content_tag == "":
		content_tag = _content_tag(path)
	if render_size <= 0:
		render_size = _size
	return "%s#rv%d#s%d#%s" % [path, RENDER_VERSION, render_size, content_tag]


## Materials need a live-state signature, not just mtime: inspector edits can
## be unsaved (mtime unchanged) and are not reliably exposed through the
## editor's dirty flag in 4.7. Hashing the material's storable scalar/resource
## property values catches tiling, blending, colors and shader parameters for
## every request while remaining cheap compared with even one viewport render.
func _content_tag(path: String) -> String:
	if path.get_extension().to_lower() not in ["tres", "res", "material"]:
		return "m%d" % FileAccess.get_modified_time(path)
	var res := ResourceLoader.load(path)
	if not (res is Material):
		return "m%d" % FileAccess.get_modified_time(path)
	return _resource_content_tag(res)


## The saved-file signature of the same material. ResourceLoader's normal
## cache returns the live object (including unsaved Inspector edits), so the
## unsaved check needs a CACHE_MODE_IGNORE copy. The result is memoized by
## file mtime+md5; parsing a small .tres is far cheaper than a viewport render.
var _saved_tag_cache := {}

func _saved_content_tag(path: String, live_tag := "") -> String:
	if path.get_extension().to_lower() not in ["tres", "res", "material"]:
		return "m%d" % FileAccess.get_modified_time(path)
	var mtime := FileAccess.get_modified_time(path)
	var md5 := FileAccess.get_md5(path)
	# The live tag is part of the memo key on purpose: it already carries the
	# mtimes of referenced texture files. Without it, editing only such a
	# dependency would leave a stale saved signature cached and the material
	# would be mistaken for unsaved forever.
	var hit: Variant = _saved_tag_cache.get(path)
	if hit is Array and hit.size() == 4 and int(hit[0]) == mtime and str(hit[1]) == md5 \
			and str(hit[2]) == live_tag:
		return str(hit[3])
	var res := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	if not (res is Material):
		return "m%d" % mtime
	var tag := _resource_content_tag(res)
	_saved_tag_cache[path] = [mtime, md5, live_tag, tag]
	return tag


func _resource_content_tag(res: Resource) -> String:
	var parts: Array[String] = []
	for p in res.get_property_list():
		var name := str(p.get("name", ""))
		if name in ["resource_path", "resource_local_to_scene", "script"] \
				or int(p.get("usage", 0)) & PROPERTY_USAGE_STORAGE == 0:
			continue
		parts.append(name + "=" + _variant_tag(res.get(name)))
	return str(parts.hash())


## 4.7 does not reliably expose every Inspector mutation through the dirty
## object API. Compare the live resource signature with the saved file's
## signature instead; any mismatch is session state and must neither hit nor
## overwrite the persistent path cache.
## One material lookup for both freshness decisions: the live signature is
## needed to compare saved-vs-live state and then again as the cache key.
## Returning them together avoids hashing every stored material property
## repeatedly for each warm preview request. Dirty resources need no tag:
## they bypass both persistent lookup layers anyway.
func _material_state(path: String) -> Dictionary:
	if path.get_extension().to_lower() not in ["tres", "res", "material"]:
		return {"live": false, "tag": _content_tag(path)}
	if not Engine.is_editor_hint() or not FileAccess.file_exists(path):
		return {"live": false, "tag": _content_tag(path)}
	var res := ResourceLoader.load(path)
	if not (res is Material):
		return {"live": false, "tag": _content_tag(path)}
	if ClassDB.class_has_method("EditorInterface", "is_object_edited") \
			and bool(EditorInterface.call("is_object_edited", res)):
		return {"live": true, "tag": ""}
	var live_tag := _resource_content_tag(res)
	return {"live": live_tag != _saved_content_tag(path, live_tag), "tag": live_tag}


func _material_has_unsaved_state(path: String) -> bool:
	return bool(_material_state(path).get("live", false))

func _variant_tag(v: Variant) -> String:
	return _variant_tag_seen(v, {})


func _variant_tag_seen(v: Variant, seen: Dictionary) -> String:
	if v is Resource:
		var r := v as Resource
		if r.resource_path != "":
			return r.get_class() + ":" + r.resource_path + ":m" + str(FileAccess.get_modified_time(r.resource_path))
		return _nested_resource_tag(r, seen)
	if v is Array:
		var a: Array[String] = []
		for item in v:
			a.append(_variant_tag_seen(item, seen))
		return str(a)
	if v is Dictionary:
		var keys: Array = v.keys()
		keys.sort()
		var d: Array[String] = []
		for k in keys:
			d.append(str(k) + ":" + _variant_tag_seen(v[k], seen))
		return str(d)
	return var_to_str(v)


## Embedded resources (noise textures, shader subresources, curves...) have
## no path and no stable identity across a CACHE_MODE_IGNORE copy. Serialize
## their stored content recursively; instance ids would make every fresh
## copy falsely look unsaved. The seen table breaks reference cycles.
func _nested_resource_tag(r: Resource, seen: Dictionary) -> String:
	var id := r.get_instance_id()
	if seen.has(id):
		return r.get_class() + ":cycle"
	seen[id] = true
	var parts: Array[String] = []
	for p in r.get_property_list():
		var name := str(p.get("name", ""))
		if name in ["resource_path", "resource_local_to_scene", "script"] \
				or int(p.get("usage", 0)) & PROPERTY_USAGE_STORAGE == 0:
			continue
		parts.append(name + "=" + _variant_tag_seen(r.get(name), seen))
	return r.get_class() + "{" + str(parts.hash()) + "}"


func invalidate(path: String) -> void:
	for key in _cache.keys():
		if str(key).begins_with(path + "#rv"):
			_cache.erase(key)
	for i in range(_queue.size() - 1, -1, -1):
		if str(_queue[i].get("path", "")) == path:
			_queue.remove_at(i)


func _queue_request(payload: Variant, path: String, bypass_disk: bool, live_resource: bool, content_tag := "", render_size := 0) -> void:
	_sync_size()
	if render_size <= 0:
		render_size = _size
	if not live_resource:
		var key := _cache_key(path, content_tag, render_size)
		if _cache.has(key):
			rendered.emit(payload, _cache[key])
			return
	if not bypass_disk:
		var disk := _disk_lookup(path, content_tag, render_size)
		if disk != null:
			_cache_store(path, disk, content_tag, render_size)
			rendered.emit(payload, disk)
			return
	for it in _queue:
		if it["path"] == path and int(it.get("size", _size)) == render_size:
			# Coalesce same-path requests: the render loads at execution time,
			# so the older entry cannot contain a newer resource snapshot than
			# the replacement. The newest payload wins.
			it["payload"] = payload
			it["live"] = it.get("live", false) or live_resource
			return
	_queue.append({"payload": payload, "path": path, "live": live_resource, "size": render_size})
	set_process(true)


func _process(_delta: float) -> void:
	for i in mini(PER_FRAME, _queue.size()):
		var item: Dictionary = _queue.pop_front()
		var path: String = item["path"]
		if bool(item.get("resolve_state", false)):
			var state := _material_state(path)
			var live := bool(state.get("live", false))
			var force := bool(item.get("force", false))
			_queue_request(item["payload"], path, force or live, live,
				str(state.get("tag", "")), int(item.get("size", 0)))
			continue
		var ext := path.get_extension().to_lower()
		if ext in IMAGE_EXTS:
			_handle_image(item)
		else:
			var img := _render_path(path, int(item.get("size", 0)))
			if img != null:
				_finish(path, img, item["payload"], not bool(item.get("live", false)), int(item.get("size", 0)))
			else:
				failed.emit(item["payload"], path)
	if _queue.is_empty():
		set_process(false)


## Image files: decode and finish directly at card size — the edited
## previewer would have fit them natively too, but only at 64px.
func _handle_image(item: Dictionary) -> void:
	var path: String = item["path"]
	var img := _decode_image(path)
	if img == null:
		failed.emit(item["payload"], path)
		return
	_finish(path, img, item["payload"], true, int(item.get("size", 0)))


## Picks up a changed thumb_size setting: resizes the render viewport
## and drops in-memory hits — the disk cache re-keys itself via the
## render size baked into filename and meta, so stale-size files never
## count as hits.
func _sync_size() -> void:
	var es := EditorInterface.get_editor_settings()
	var want := _size
	if es and es.has_setting(SETTING_SIZE):
		want = int(es.get_setting(SETTING_SIZE))
	if want == _size:
		return
	_size = want
	_viewport.size = Vector2i(_size * 2, _size * 2)
	_cache.clear()


## Any load() path on a res:// file routes through the resource loader
## and logs "will not work on export" for EVERY decode — a full-grid
## refill floods + redraws the console. Buffer decode sidesteps it.
func _decode_image(path: String) -> Image:
	var bytes := FileAccess.get_file_as_bytes(path)
	if bytes.is_empty():
		return null
	var img := Image.new()
	var err := OK
	# The payload decides, not the suffix — provider files can carry the
	# wrong extension (BlendKit ships JPEG bytes under .exr names). Only
	# formats without magic (tga) and text (svg) fall back to it.
	var fmt := _sniff(bytes)
	if fmt == "":
		fmt = path.get_extension().to_lower()
	match fmt:
		"png": err = img.load_png_from_buffer(bytes)
		"jpg", "jpeg": err = img.load_jpg_from_buffer(bytes)
		"webp": err = img.load_webp_from_buffer(bytes)
		"tga": err = img.load_tga_from_buffer(bytes)
		"bmp": err = img.load_bmp_from_buffer(bytes)
		"exr":
			# Header peek first — tinyexr errors on non-EXR payloads,
			# multi-part files and the compressions it can't read
			# (BlendKit's DWAA), once per grid refill each.
			var hdr := Conversions.exr_header(path)
			if hdr.get("compression", -1) not in Conversions.EXR_READABLE_COMPRESSIONS:
				return null
			err = img.load_exr_from_buffer(bytes)
		# SVGs rasterize tiny by default — bump the scale so they
		# survive at card size.
		"svg": err = img.load_svg_from_buffer(bytes, 4.0)
		_: return null
	return img if err == OK else null


## The payload's real format from its magic bytes, "" when nothing
## matches — Radiance .hdr and .tga have none, .svg is text.
static func _sniff(bytes: PackedByteArray) -> String:
	if bytes.size() < 4:
		return ""
	if bytes[0] == 0x89 and bytes[1] == 0x50 and bytes[2] == 0x4E and bytes[3] == 0x47:
		return "png"
	if bytes[0] == 0xFF and bytes[1] == 0xD8:
		return "jpg"
	if bytes[0] == 0x76 and bytes[1] == 0x2F and bytes[2] == 0x31 and bytes[3] == 0x01:
		return "exr"
	if bytes[0] == 0x42 and bytes[1] == 0x4D:
		return "bmp"
	if bytes.size() >= 12 and bytes.slice(0, 4).get_string_from_ascii() == "RIFF" \
			and bytes.slice(8, 12).get_string_from_ascii() == "WEBP":
		return "webp"
	return ""


## Staged renders: loads the file, stages a Node3D, renders one frame in
## the hidden viewport and returns the captured Image (or null).
func _render_path(path: String, render_size := 0) -> Image:
	if render_size <= 0:
		render_size = _size
	var target := Vector2i(render_size * 2, render_size * 2)
	if _viewport.size != target:
		_viewport.size = target
	if not FileAccess.file_exists(path):
		return null
	var res: Resource = null
	var node: Node3D = null
	match path.get_extension().to_lower():
		"tres", "res", "tscn", "scn":
			res = ResourceLoader.load(path)
		"glb", "gltf":
			var doc := GLTFDocument.new()
			var state := GLTFState.new()
			if doc.append_from_file(path, state) == OK:
				node = doc.generate_scene(state) as Node3D
		"fbx":
			# ufbx runtime path (4.3+, Experimental) — the
			# EditorSceneFormatImporter* classes are a verified dead end.
			if ClassDB.class_exists("FBXDocument") and ClassDB.class_exists("FBXState"):
				var doc = ClassDB.instantiate("FBXDocument")
				var state = ClassDB.instantiate("FBXState")
				if doc != null and state != null and doc.append_from_file(path, state) == OK:
					node = doc.generate_scene(state) as Node3D
	if res is Texture2D:
		return res.get_image()
	if res is Image:
		return res
	if res is Mesh:
		var inst := MeshInstance3D.new()
		inst.mesh = res
		node = inst
	elif res is Material:
		var inst := MeshInstance3D.new()
		var sphere := SphereMesh.new()
		# EditorMaterialPreviewPlugin vocabulary: a unit sphere centered at
		# the origin. Materials deliberately do NOT use the generic mesh
		# framing below — that framing pulls objects back by their depth and
		# shrinks the ball to less than half the preview width.
		sphere.radius = 0.95
		sphere.height = 1.9
		sphere.radial_segments = 32
		inst.mesh = sphere
		inst.material_override = res
		# Slightly under native unit-sphere size: catalog cards are composed
		# a touch smaller than Godot's inspector preview, and the tiles must
		# align pixel-for-pixel with them. 0.96 lands in that shared visual
		# band without returning to the old undersized mesh framing.
		inst.scale = Vector3.ONE * 0.96
		node = inst
	elif res is PackedScene:
		node = res.instantiate() as Node3D

	if node != null:
		node = _resolve_importer_meshes(node) as Node3D
	if node == null:
		return null
	_holder.add_child(node)
	var aabb := _world_aabb(node)
	var ok := true
	if not (res is Material):
		ok = _frame(aabb, node)
	var img: Image = null
	if ok:
		_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
		RenderingServer.force_draw()
		img = _viewport.get_texture().get_image()
	_holder.remove_child(node)
	node.queue_free()
	return img


## GLTFDocument/FBXDocument generate_scene() yields ImporterMeshInstance3D
## nodes in the editor — Node3D subclasses that draw nothing. Shared with
## the drop overlay's placement via A2GUI.resolve_importer_meshes.
func _resolve_importer_meshes(root: Node) -> Node:
	return A2GUI.resolve_importer_meshes(root)


## Combined AABB of the staged subtree — A2GUI.world_aabb accumulates
## local transforms, identical to the old global_transform math here
## (the holder sits at identity, so staged space IS world space).
func _world_aabb(root: Node) -> AABB:
	return A2GUI.world_aabb(root)


## Verbatim framing from EditorMeshPreviewPlugin::generate — rotate the
## content into the fixed -22.5° yaw / +22.5° pitch preview basis, scale
## its largest rotated half-extent to 0.5 units, recenter on origin, pull
## back ~2× the rotated depth. Camera stays fixed at (0,0,3), fov 45.
func _frame(aabb: AABB, node: Node3D) -> bool:
	var ofs := aabb.get_center()
	aabb.position -= ofs
	var xform := Transform3D()
	xform.basis = Basis().rotated(Vector3(0, 1, 0), -PI * 0.125)
	xform.basis = Basis().rotated(Vector3(1, 0, 0), PI * 0.125) * xform.basis
	var rot_aabb := xform * aabb
	var m := maxf(rot_aabb.size.x, rot_aabb.size.y) * 0.5
	if m == 0:
		return false
	m = (1.0 / m) * 0.5
	xform.basis = xform.basis.scaled(Vector3(m, m, m))
	xform.origin = -(xform.basis * ofs)
	xform.origin.z -= rot_aabb.size.z * 2
	node.transform = xform
	return true


## The editor's post_process_preview: alpha-out the four corners with
## radius min(w,h)/32 — every native preview gets subtle rounded corners.
func _post_process(img: Image) -> void:
	var w := img.get_width()
	var h := img.get_height()
	img.convert(Image.FORMAT_RGBA8)
	var r := mini(w, h) / 32
	if r <= 0:
		return
	var rf := float(r)
	for c in [[0, 0], [w - 1, 0], [0, h - 1], [w - 1, h - 1]]:
		var cx: int = c[0]
		var cy: int = c[1]
		for y in range(maxi(0, cy - r), mini(h - 1, cy + r) + 1):
			for x in range(maxi(0, cx - r), mini(w - 1, cx + r) + 1):
				# Circle center sits at the corner itself; pixels farther
				# than r get cleared.
				var dx := absf(x - cx)
				var dy := absf(y - cy)
				if dx * dx + dy * dy > rf * rf:
					img.set_pixel(x, y, Color(0, 0, 0, 0))


## Post-processes, persists and emits a staged/decoded Image. Every
## image is brought down to _size on its long side first — the rig
## renders at 2× (supersample) and decoded images can be huge — and
## never upscaled, matching the native previews.
func _finish(path: String, img: Image, payload: Variant, persist := true, render_size := 0) -> void:
	if render_size <= 0:
		render_size = _size
	var s := maxf(img.get_width(), img.get_height())
	if s > render_size:
		img.resize(maxi(1, int(img.get_width() * render_size / s)),
			maxi(1, int(img.get_height() * render_size / s)), Image.INTERPOLATE_LANCZOS)
	_post_process(img)
	if persist:
		_disk_store(path, img, render_size)
	var tex := ImageTexture.create_from_image(img)
	_cache_store(path, tex, "", render_size)
	rendered.emit(payload, tex)


func _cache_store(path: String, tex: Texture2D, content_tag := "", render_size := 0) -> void:
	if _cache.size() >= CACHE_MAX:
		_cache.clear()
	_cache[_cache_key(path, content_tag, render_size)] = tex


## MARK: persistent disk cache — mirrors the editor's resthumb scheme:
## <md5(path)>-<size>.png plus a .json sidecar {mtime, md5}; an mtime
## match is a hit, an mtime miss falls back to a content md5 compare
## (equal → refresh sidecar, different → regen).

func _disk_root() -> String:
	if not Engine.is_editor_hint():
		return ""
	var ep := EditorInterface.get_editor_paths()
	if ep == null or not ep.has_method("get_cache_dir"):
		return ""
	var root: String = ep.get_cache_dir().path_join(CACHE_DIR)
	DirAccess.make_dir_recursive_absolute(root)
	return root


func _disk_paths(path: String, render_size := 0) -> PackedStringArray:
	var root := _disk_root()
	if root == "":
		return PackedStringArray()
	if render_size <= 0:
		render_size = _size
	var base := root.path_join("%s-%d" % [path.md5_text(), render_size])
	return PackedStringArray([base + ".png", base + ".json"])


func _disk_lookup(path: String, content_tag := "", render_size := 0) -> Texture2D:
	var dp := _disk_paths(path, render_size)
	if dp.is_empty() or not FileAccess.file_exists(dp[0]) or not FileAccess.file_exists(dp[1]):
		return null
	var meta: Variant = JSON.parse_string(FileAccess.get_file_as_string(dp[1]))
	if not (meta is Dictionary):
		return null
	# Entries written before the supersample pass carry no "render" tag —
	# regenerate them instead of serving soft 1:1 renders.
	if int(meta.get("render", -1)) != (render_size if render_size > 0 else _size) * 2 			or int(meta.get("version", -1)) != RENDER_VERSION:
		return null
	# Path+mtime alone cannot represent a material: Inspector state can be
	# newer than the file, and texture dependencies can change underneath an
	# unchanged .tres. The entry must have been rendered for exactly the same
	# live content signature the request sees now.
	if str(meta.get("tag", "")) != (content_tag if content_tag != "" else _content_tag(path)):
		return null
	if int(meta.get("mtime", -1)) != FileAccess.get_modified_time(path):
		if str(meta.get("md5", "")) != FileAccess.get_md5(path):
			return null
		# Content identical, only mtime drifted — refresh the sidecar.
		_disk_write_meta(dp[1], path, render_size)
	var img := Image.new()
	if img.load(dp[0]) != OK:
		return null
	return ImageTexture.create_from_image(img)


func _disk_store(path: String, img: Image, render_size := 0) -> void:
	var dp := _disk_paths(path, render_size)
	if dp.is_empty():
		return
	# Multiple renderer instances can answer the same material concurrently.
	# Never expose a half-written shared PNG: write a per-instance temporary
	# file first, then move it into place in one filesystem operation.
	var tmp := "%s.%d.tmp" % [dp[0], get_instance_id()]
	if img.save_png(tmp) != OK:
		return
	if FileAccess.file_exists(dp[0]):
		DirAccess.remove_absolute(dp[0])
	if DirAccess.rename_absolute(tmp, dp[0]) == OK:
		_disk_write_meta(dp[1], path, render_size)
	else:
		DirAccess.remove_absolute(tmp)


func _disk_write_meta(meta_path: String, src_path: String, render_size := 0) -> void:
	var f := FileAccess.open(meta_path, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify({
			"mtime": FileAccess.get_modified_time(src_path),
			"md5": FileAccess.get_md5(src_path),
			"render": (render_size if render_size > 0 else _size) * 2,
			"version": RENDER_VERSION,
			"tag": _content_tag(src_path),
		}))
		f.close()
