@tool
extends Control
## Invisible drop target for remote-provider payloads on surfaces the
## editor already owns: a full-rect, MOUSE_FILTER_PASS child parked
## inside the 3D viewport's input "surface" (scene mode) or a
## FileSystem dock Tree (filesystem mode).
##
## The engine's drop walk asks the topmost control under the cursor
## first — that's this overlay. A remote_* payload (what provider cards
## emit via set_drag_forwarding) answers true and drives the
## download → ghost → place/assign/HDRI flow; every other payload
## answers false so the walk continues to the surface/Tree and the
## editor's native drop runs unchanged. PASS keeps normal mouse input
## falling through to the surface — the viewport stays fully native.
##
## The scene ghost is a self-drawn MeshInstance3D (progress-fill
## shader + wireframe edges), an INTERNAL child of the edited scene
## root — never EditorSelection, which would hang the transform gizmo
## on it — and the host is re-resolved periodically because editor
## internals can be rebuilt.

const A2GUI = preload("res://addons/a2g/a2g/a2g_ui.gd")
const AcgTerrain = preload("res://addons/a2g/a2g/a2g_terrain.gd")
const Conversions = preload("res://addons/a2g/conversions.gd")

enum Mode { SCENE, FILESYSTEM, INSPECTOR }

## Unshaded gradient — one 12-triangle box, no lighting/fog/depth
## pipeline, one `progress` uniform per tick. Below `progress` the fill
## color shows, above it the empty tint; `sweep_dir`/`sweep_span`
## normalize the fill coordinate along the sweep axis.
const GHOST_SHADER := """
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_test_disabled, depth_draw_never;

uniform vec4 fill_col : source_color = vec4(0.25, 0.6, 1.0, 0.35);
uniform vec4 empty_col : source_color = vec4(0.25, 0.6, 1.0, 0.06);
uniform float progress : hint_range(0.0, 1.0) = 1.0;
// Fill sweep direction in mesh-local units + the mesh's extent along
// it. Vertical (0,1,0)/span 1 = bottom-to-top; flat payloads sweep
// horizontally instead (front-to-back from the camera) — a thin
// slab's vertical fill crosses in a flash and reads as nothing.
uniform vec3 sweep_dir = vec3(0.0, 1.0, 0.0);
uniform float sweep_span = 1.0;
// Fill-coordinate shift — 0.5 centers the sweep on the mesh (boxes:
// bottom-to-top), 0.0 starts it at the mesh middle (the sky dome:
// horizon-to-zenith, nothing wasted underground).
uniform float sweep_offset = 0.5;

varying float h;

void vertex() {
	h = dot(VERTEX, sweep_dir) / sweep_span + sweep_offset;
}

void fragment() {
	float filled = 1.0 - smoothstep(progress - 0.03, progress, h);
	vec4 c = mix(empty_col, fill_col, filled);
	ALBEDO = c.rgb;
	ALPHA = c.a;
}
"""

## Exact assign surfaces need the opposite depth contract from the proxy
## box: they are coplanar with real geometry, so x-ray rendering makes
## front/back/interior triangles collapse into a seemingly offset shell.
## Depth testing plus a tiny clip-space bias keeps the visible skin readable
## without z-fighting or moving the highlight on screen; occluded triangles
## stay occluded.
const SURFACE_GHOST_SHADER := """
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never, fog_disabled;

uniform vec4 fill_col : source_color = vec4(1.0, 0.55, 0.2, 0.35);
uniform vec4 empty_col : source_color = vec4(1.0, 0.55, 0.2, 0.06);
uniform float progress : hint_range(0.0, 1.0) = 1.0;
uniform vec3 sweep_dir = vec3(0.0, 1.0, 0.0);
uniform float sweep_span = 1.0;
uniform float sweep_offset = 0.5;
uniform float depth_bias = 0.00001;

varying float h;

void vertex() {
	h = dot(VERTEX, sweep_dir) / sweep_span + sweep_offset;
	vec4 clip_position = PROJECTION_MATRIX * MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	clip_position.z += depth_bias * clip_position.w;
	POSITION = clip_position;
}

void fragment() {
	float filled = 1.0 - smoothstep(progress - 0.03, progress, h);
	vec4 c = mix(empty_col, fill_col, filled);
	ALBEDO = c.rgb;
	ALPHA = c.a;
}
"""

const RAY_LEN := 4000.0
## Frames without a remote_dir/progress before a busy-looking provider
## is treated as a rejected start (queue full, plan-gated, …).
const ABORT_FRAMES := 240
const HOST_RECHECK := 30
## The import wait's insurance scan cadence. A scan that STARTED before
## the provider finished writing never detects the files, and scan()
## while another scan runs is a silent no-op — so while nothing scans,
## the wait re-scans on this cadence. Redundant scans cost little:
## threaded, incremental, and a scan joining after the import finds
## nothing new.
const IMPORT_NUDGE_MS := 4000
## Hard failure ceiling of the import wait — a ceiling, never the
## expectation: the gate clears the moment the maps load. Godot 4.x
## runs the scan-triggered reimport entirely OUTSIDE is_scanning()
## (the scan thread sets scanning=false, then the main thread's join
## calls reimport_files) while EditorProgress steps pump main-loop
## frames — so neither scanning nor idle time say anything about
## import progress, and VRAM compression of a texture set takes
## seconds to minutes depending on size and machine.
const IMPORT_WAIT_MS := 120000
## A download that showed life (progress > 0 or a payload folder) and
## then reports the same numbers for this long is stalled — the poll
## would otherwise pin "Downloading A2G" on screen forever.
const STALL_MS := 20000
## The same check before any sign of life: prog=-1 + no dir is the
## provider's queue wait ("busy elsewhere or total unknown"), which is
## legitimate for a while — but not forever.
const STALL_IDLE_MS := 45000

const PLACE_COLOR := Color(0.25, 0.6, 1.0, 0.35)
const PLACE_EMPTY := Color(0.25, 0.6, 1.0, 0.06)
const ASSIGN_COLOR := Color(1.0, 0.55, 0.2, 0.35)
const ASSIGN_EMPTY := Color(1.0, 0.55, 0.2, 0.06)
const HDRI_COLOR := Color(0.5, 0.9, 0.5, 0.35)
const HDRI_EMPTY := Color(0.5, 0.9, 0.5, 0.06)
## The HDRI ghost is a dome around the drop point, not the payload
## AABB — a sky's placement is global, so the box's footprint meant
## nothing. The fill sweeps as a rising horizon: progress = sky loaded.
const DOME_RADIUS := 16.0
## Height under this fraction of the larger horizontal extent = flat
## slab — the download fill sweeps horizontally instead of vertically.
const SWEEP_FLAT_RATIO := 0.3
## Positive clip z moves scene geometry closer in all Godot 4.x scene
## renderers. Compatibility does not get reverse-Z's precision benefit from
## its fixed-point depth buffer, but its scene projection still flips clip z —
## so this sign must not be renderer-dependent.
const SURFACE_DEPTH_BIAS := 0.00001

## Decal default footprint when the provider ships no real dimensions —
## wall-grime strips read at about a meter across.
const DECAL_DEFAULT_WIDTH := 1.0
## Projection depth stays shallow — the volume must straddle the
## surface, not swallow the room. upper/lower fade are off for surface
## decals, so the caps can sit close.
const DECAL_DEPTH_RATIO := 0.25
const DECAL_DEPTH_MIN := 0.05
const DECAL_DEPTH_MAX := 0.5
## Provider dimensions are catalog values — a malformed gigameter
## entry must not swallow the scene.
const DECAL_MAX_SIZE := 20.0

const PLACE_EXTS := ["glb", "gltf", "fbx", "obj", "tscn", "blend"]
const HDRI_EXTS := ["hdr", "exr"]
const MAT_EXTS := ["tres", "res", "material"]

## Auto-exposure for dropped skies — the target mean luminance of the
## sky's diffuse contribution. HDR panoramas aren't absolutely
## calibrated (a day sky measures ~2.5 sin-weighted, an overcast one
## ~0.7), so a raw drop at exposure 1.0 overexposes and every engine
## leaves the compensation to the user. Here the photographer's
## exposure step is automated instead: energy = TARGET / mean,
## attenuate-only — never amplified past 1.0, an evening sky stays an
## evening sky. 0.5 is where an 18%-gray reference reads as middle
## gray under the stage's exposure (DaySkyHDRI008B validates at
## ×0.2 — 0.5 / 2.5).
const SKY_EXPOSURE_TARGET := 0.5
const SKY_ENERGY_MIN := 0.02
## The A2G menu's "Auto-expose dropped skies" switch — default on.
const SETTING_HDRI_AUTO := "a2g/hdri_auto_exposure"
## The A2G menu's "Sync sun to dropped skies" switch — default on.
const SETTING_HDRI_SUN := "a2g/hdri_sun_sync"
const PREVIEW_SCENE_PATH := \
	"res://addons/a2g/a2g/a2g_preview_scene.tscn"

var mode := Mode.SCENE
## Fallback parent while the real host doesn't exist yet (hidden
## parking spot — the overlay still processes for the remote poll).
var parking: Control
## INSPECTOR mode: the picker assign button this overlay lives in.
## Set by the inspector installer before add_child — pinned overlays
## never auto-discover a host.
var pinned_host: Control
## The EditorResourcePicker this overlay serves (INSPECTOR mode).
var picker: Object

var _ghost: MeshInstance3D
var _ghost_mat: ShaderMaterial
var _surface_ghost_mat: ShaderMaterial
var _edge_mat: StandardMaterial3D
var _surface_edge_mat: ShaderMaterial
var _ghost_dome := false
var _shader: Shader
var _surface_shader: Shader
var _status: Label
var _mat_cache := {}
var _sky_cache := {}
var _visuals: Array[Node3D] = []
var _remote := {}
var _remote_kind := ""
var _remote_target: MeshInstance3D
var _remote_picker: Object
var _hover_accept := false
var _remote_surface := -1
var _remote_point := Vector3.ZERO
## Orientation of the surface hit at drop time — decal commits project
## along it. ZERO means "no surface info" (fallback pick, empty scene).
var _remote_normal := Vector3.ZERO
## The one-time decal texture preparation per drop — ORM pack + alpha
## bake of legacy downloads — and its result for commit/reuse.
var _decal_prepared := false
var _decal_set := {}
var _remote_wait := 0
var _import_wait_since := 0
var _import_last_nudge := 0
var _last_prog := -2.0
var _last_dir := "__none__"
var _last_label := ""
var _remote_saw_life := false
var _prog_stall_ms := 0
var _host_tick := 0


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_PASS


func _ready() -> void:
	set_process(true)
	_attach_host()
	_status = Label.new()
	_status.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status.hide()
	add_child(_status)
	_style_status()


## The status look — small bold tracked caps centered just under the
## viewport toolbar. Applied in _show_status too, not only _ready:
## an overlay instance created before a script reload keeps its old
## label geometry (its _ready never re-runs), so the visible path
## must re-assert the style itself.
func _style_status() -> void:
	if _status == null:
		return
	var edscale := EditorInterface.get_editor_scale()
	_status.add_theme_color_override("font_color", Color.WHITE)
	# Faint dark shadow so the white caps stay readable over bright sky
	# — low alpha keeps it a soft halo, not a hard offset copy.
	_status.add_theme_color_override("font_shadow_color",
		Color(0.0, 0.0, 0.0, 0.3))
	_status.add_theme_constant_override("shadow_offset_x", maxi(1, int(1.0 * edscale)))
	_status.add_theme_constant_override("shadow_offset_y", maxi(1, int(1.0 * edscale)))
	_status.add_theme_font_size_override("font_size", int(10.0 * edscale))
	var tracked := FontVariation.new()
	# Editor font names shifted in 4.8 (MSDF variants); has_theme_font
	# resolves them inconsistently with get_theme_font, so walk the
	# candidates newest-first and take the first that actually resolves.
	for fname in [&"main_bold_msdf", &"main_bold", &"main"]:
		if not has_theme_font(fname, "EditorFonts"):
			continue
		var f := get_theme_font(fname, "EditorFonts")
		if f != null:
			tracked.base_font = f
			break
	tracked.variation_embolden = 0.8
	tracked.spacing_glyph = int(2.0 * edscale)
	tracked.spacing_space = int(4.0 * edscale)
	if tracked.base_font != null:
		# No base font at all → keep the theme default (a FontVariation
		# with no base renders nothing).
		_status.add_theme_font_override("font", tracked)
	_status.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	_status.offset_top = 28.0 * edscale


func _notification(what: int) -> void:
	match what:
		NOTIFICATION_MOUSE_EXIT:
			# A drag leaving the surface unpins the hover ghost; a
			# running remote download keeps its pinned box.
			if _remote.is_empty():
				_clear_ghost()
			if _hover_accept:
				_hover_accept = false
				queue_redraw()
		NOTIFICATION_DRAG_BEGIN:
			_visuals = _collect_visuals()
			_tri_cache.clear()
			_tri_surf_cache.clear()
			_ext_aabb_cache.clear()
			_surface_ghost_cache.clear()
		NOTIFICATION_DRAG_END:
			if _hover_accept:
				_hover_accept = false
				queue_redraw()
			_visuals.clear()
			_tri_cache.clear()
			_tri_surf_cache.clear()
			_ext_aabb_cache.clear()
			_surface_ghost_cache.clear()
			# A drop pins the ghost for the remote download — same rule as
			# MOUSE_EXIT: only the hover ghost leaves with the drag.
			if _remote.is_empty():
				_clear_ghost()


func _process(_dt: float) -> void:
	_host_tick += 1
	if _host_tick >= HOST_RECHECK:
		_host_tick = 0
		_attach_host()
	if not _remote.is_empty():
		_poll_remote()
		if mode == Mode.INSPECTOR:
			queue_redraw()


## Keeps the overlay parked inside the live host — viewport surface or
## FileSystem Tree may be rebuilt by the editor at any time.
func _attach_host() -> void:
	var want: Control
	if pinned_host != null:
		if not is_instance_valid(pinned_host):
			# The button died without taking us along — a pinned
			# overlay must never fall back to viewport discovery.
			queue_free()
			return
		want = pinned_host
	elif mode == Mode.SCENE:
		want = find_3d_surface()
	else:
		want = _find_fs_target()
	if want == null:
		want = parking
	if want != null:
		if get_parent() != want:
			reparent(want)
		# Unconditional: a pinned overlay is added straight into its
		# final parent, so the reparent path never fires for it — and
		# buttons don't arrange children, leaving it zero-sized.
		set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


## INSPECTOR-mode self-draw: an orange accept border while a remote
## material hovers, a progress underline while its download runs —
## the button is far too small for the viewport's status label.
func _draw() -> void:
	if mode != Mode.INSPECTOR:
		return
	if not _remote.is_empty():
		var frac := 0.15
		if _last_prog >= 0.0:
			frac = 0.15 + 0.85 * clampf(_last_prog, 0.0, 1.0)
		draw_rect(Rect2(0.0, size.y - 2.0, size.x * frac, 2.0),
			Color(1.0, 0.55, 0.2, 0.9))
	elif _hover_accept:
		draw_rect(Rect2(Vector2.ZERO, size), Color(1.0, 0.55, 0.2, 0.85),
			false, 2.0)


# MARK: drop contract

func _can_drop_data(at: Vector2, data: Variant) -> bool:
	var kind := _drop_kind(data)
	if kind == "":
		_clear_ghost()
		if _hover_accept:
			_hover_accept = false
			queue_redraw()
		return false
	if mode == Mode.INSPECTOR:
		# Only remote material payloads — everything else declines so
		# the walk reaches the assign button's own (native) handling.
		var ok := kind == "remote_assign"
		if ok != _hover_accept:
			_hover_accept = ok
			queue_redraw()
		return ok
	if mode == Mode.FILESYSTEM:
		return kind.begins_with("remote")
	if EditorInterface.get_edited_scene_root() == null:
		# No scene yet — the drop itself creates a Node3D root (same
		# result as the editor's own scene-file drop), so placeable
		# kinds still accept. No ghost though: it needs a root to hang
		# from, and assign kinds need a live mesh to hit.
		if kind in ["remote", "remote_terrain", "remote_hdri", "local_hdri",
				"local_sky", "local_place_external"]:
			return true
		_clear_ghost()
		return false
	var hit := _pick_hit(at)
	if hit.is_empty():
		_clear_ghost()
		return false
	match kind:
		"remote_file":
			# Download-only payload — no scene placement, no ghost.
			_clear_ghost()
			return false
		"local_place_external":
			_show_ghost(_external_aabb(str(data["files"][0])), hit.get("point"), kind)
		"remote", "remote_hdri", "local_hdri", "local_sky":
			_show_ghost(_payload_aabb(data), hit.get("point"), kind)
		"remote_terrain":
			_show_ghost(_terrain_aabb(data), hit.get("point"), kind)
		"remote_decal":
			_show_ghost(_decal_aabb(data), hit.get("point"), kind, null, null,
				_decal_basis(hit.get("normal", Vector3.UP)))
		"remote_assign", "local_assign":
			var mi := _assign_target(hit.get("node"))
			if mi == null:
				_clear_ghost()
				return false
			var surf := -1 if Input.is_key_pressed(KEY_SHIFT) \
				else int(hit.get("surface", -1))
			_show_assign_ghost(mi, surf, kind)
	return true


func _drop_data(at: Vector2, data: Variant) -> void:
	var kind := _drop_kind(data)
	if mode == Mode.INSPECTOR:
		_hover_accept = false
		queue_redraw()
		if kind == "remote_assign" and picker != null \
				and is_instance_valid(picker):
			_remote_picker = picker
			_start_remote(data, kind, Vector3.ZERO, null)
		return
	if mode == Mode.FILESYSTEM:
		if kind.begins_with("remote"):
			_start_download_fs(data)
		return
	var hit := _pick_hit(at)
	match kind:
		"remote", "remote_assign", "remote_hdri", "remote_terrain", "remote_decal":
			if not _ensure_scene_root():
				_show_status("couldn't create a scene")
				return
			var point: Vector3 = hit.get("point", _ghost_bottom())
			_remote_normal = hit.get("normal", Vector3.ZERO)
			# Shift = all surfaces — resolved HERE, at drop time: the
			# commit of a remote download fires seconds later, when the
			# key state no longer reflects the user's intent.
			_remote_surface = -1 if Input.is_key_pressed(KEY_SHIFT) 				else int(hit.get("surface", -1))
			_start_remote(data, kind, point, _assign_target(hit.get("node")))
		"local_assign":
			var mi := _assign_target(hit.get("node"))
			var mat := _load_material(str(data["files"][0]))
			var surf := -1 if Input.is_key_pressed(KEY_SHIFT) 				else int(hit.get("surface", -1))
			if mi != null and mat != null:
				_commit_assign(mat, mi, surf)
			_clear_ghost()
		"local_place_external":
			if _ensure_scene_root():
				_commit_external_place(str(data["files"][0]).replace("\\", "/"),
					hit.get("point", _ghost_bottom()))
			_clear_ghost()
		"local_hdri":
			if _ensure_scene_root():
				_commit_hdri(str(data["files"][0]))
			_clear_ghost()
		"local_sky":
			if _ensure_scene_root():
				_commit_sky_resource(str(data["files"][0]))
			_clear_ghost()


## What a payload wants: remote_* dicts route by remote_kind, native
## "files" drags only answer for what the editor can't do itself
## (.hdr/.exr → sky, Material resources → assign) — scenes/meshes stay
## on the editor's own drop path.
func _drop_kind(data: Variant) -> String:
	if not data is Dictionary:
		return ""
	var d: Dictionary = data
	if str(d.get("remote_slug", "")) != "":
		var kind := str(d.get("remote_kind", "")).to_lower()
		if kind in ["hdri", "hdr", "hdri-element"]:
			return "remote_hdri"
		if kind in ["material", "texture"]:
			return "remote_assign"
		# A decal is a projection, not geometry: alpha-carrying texture
		# sets orient along the surface normal as a Decal node (or its
		# fallback), never a flat terrain plane.
		if kind == "decal":
			return "remote_decal"
		# Map-set kinds carry no geometry — a terrain/atlas is a
		# stack of images, so it places a textured plane, not a model.
		if kind in ["terrain", "atlas", "plain-image", "brush"]:
			return "remote_terrain"
		# File-only payloads: .sbsar has no Godot importer or runtime —
		# the FileSystem-dock drop still downloads it (external pipeline
		# use), a scene drop refuses instead of downloading then
		# aborting on "no usable asset".
		if kind == "substance":
			return "remote_file"
		return "remote"
	if str(d.get("type", "")) == "files" and d.get("files") is Array \
			and not d["files"].is_empty():
		var path := str(d["files"][0]).replace("\\", "/")
		var ext := path.get_extension().to_lower()
		if ext in HDRI_EXTS:
			return "local_hdri"
		if ext in MAT_EXTS:
			# A downloaded Sky resource (ambientCG ships hdris as a
			# ready .tres) applies to the scene sky instead of dying
			# on the material route it doesn't fit.
			if _is_sky_file(path):
				return "local_sky"
			if _is_material_file(path):
				return "local_assign"
		# External indexed models (absolute non-res paths) stage into the
		# project on drop — the editor's own drop path can't touch them.
		# res:// models stay declined: the native drop instances them.
		if ext in ["glb", "gltf", "fbx"] and not path.begins_with("res://") \
				and path.is_absolute_path():
			return "local_place_external"
	return ""


## The ghost box for a payload: provider dimensions when the catalog
## ships real meters, otherwise a unit box — for HDRIs the position is
## cosmetic, the sky is global. Provider data can be malformed, so a
## 1 km cap keeps a bad value from swallowing the whole viewport.
func _payload_aabb(data: Variant) -> AABB:
	var dims: Variant = (data as Dictionary).get("remote_dimensions")
	if dims is Callable:
		# Providers may answer dims lazily (a /info fetch kicked on the
		# first drag frame) — can_drop_data re-reads this every move, so
		# the ghost adopts the real box as soon as it lands.
		dims = dims.call()
	if dims is Vector3 and dims.x > 0.0:
		for i in 3:
			dims[i] = minf(dims[i], 1000.0)
		return AABB(-dims * 0.5, dims)
	return AABB(Vector3(-0.5, -0.5, -0.5), Vector3.ONE)


## Terrain ghosts are flat slabs, not cubes — the placed plane's real
## footprint. A real terrain previews at its configured extent/relief
## (the box it will actually occupy); provider dims still win when
## present. Decals/atlases keep the 4×4 map-set slab.
func _terrain_aabb(data: Variant) -> AABB:
	var box := _payload_aabb(data)
	if box.size != Vector3.ONE:
		box.size.y = maxf(box.size.y, 0.05)
		return box
	var d: Dictionary = data if data is Dictionary else {}
	if str(d.get("remote_kind", "")).to_lower() == "terrain":
		var e: float = AcgTerrain.extent_for("")
		var r: float = AcgTerrain.relief_for("")
		return AABB(Vector3(-e * 0.5, 0.0, -e * 0.5), Vector3(e, r, e))
	return AABB(Vector3(-2.0, 0.0, -2.0), Vector3(4.0, 0.05, 4.0))


## Ghost box for an external model file — cached per drag, unit box
## for fbx/unparseable input. No geometry parsing on the hover path:
## glTF POSITION accessors carry min/max in the JSON, so merging them
## across accessors approximates the model's bounds cheaply (node
## transforms ignored — close enough for a ghost). .glb stores the
## same JSON as its first chunk.
func _external_aabb(path: String) -> AABB:
	path = path.replace("\\", "/")
	if _ext_aabb_cache.has(path):
		return _ext_aabb_cache[path]
	var box := AABB(Vector3(-0.5, -0.5, -0.5), Vector3.ONE)
	var parsed := _gltf_bounds(path)
	if parsed != null:
		box = parsed
		for i in 3:
			box.size[i] = minf(maxf(box.size[i], 0.05), 1000.0)
	_ext_aabb_cache[path] = box
	return box


## Merged POSITION accessor bounds from a .gltf/.glb's JSON — null
## when the file can't be read or carries no bounds. Accessors without
## min/max (normals, uvs) are skipped by presence, so no type check is
## needed: glTF requires min/max exactly on POSITION.
static func _gltf_bounds(path: String) -> Variant:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return null
	var json_text := ""
	if path.get_extension().to_lower() == "glb":
		if f.get_length() < 20 or f.get_32() != 0x46546C67:  # "glTF"
			f.close()
			return null
		f.get_32()  # version
		f.get_32()  # total length
		var chunk_len := f.get_32()
		if f.get_32() != 0x4E4F534A or chunk_len <= 0:  # "JSON"
			f.close()
			return null
		json_text = f.get_buffer(chunk_len).get_string_from_utf8()
	else:
		json_text = f.get_as_text()
	f.close()
	var data: Variant = JSON.parse_string(json_text)
	if not data is Dictionary:
		return null
	var aabb := AABB()
	var found := false
	for acc in data.get("accessors", []):
		if not acc is Dictionary:
			continue
		var mn: Variant = acc.get("min")
		var mx: Variant = acc.get("max")
		if mn is Array and mx is Array and mn.size() == 3 and mx.size() == 3:
			var box := AABB(
				Vector3(float(mn[0]), float(mn[1]), float(mn[2])),
				Vector3(float(mx[0]) - float(mn[0]),
					float(mx[1]) - float(mn[1]),
					float(mx[2]) - float(mn[2])))
			aabb = box if not found else aabb.merge(box)
			found = true
	return aabb if found else null


# MARK: picking — physics first, then the nearest VisualInstance3D
## AABB, so collider-less scene assets are still hit (the editor's own
## selection works the same way); y=0 is the last resort.
func _pick_hit(at: Vector2) -> Dictionary:
	var vp := EditorInterface.get_editor_viewport_3d(0)
	var cam := vp.get_camera_3d() if vp != null else null
	if cam == null:
		return {}
	var origin := cam.project_ray_origin(at)
	var dir := cam.project_ray_normal(at)
	var far := origin + dir * RAY_LEN
	var best := INF
	var out := {}
	if vp.world_3d != null:
		var space := vp.world_3d.direct_space_state
		var q := PhysicsRayQueryParameters3D.create(origin, far)
		var hit: Dictionary = space.intersect_ray(q)
		if not hit.is_empty():
			best = origin.distance_to(hit["position"])
			out = {"point": hit["position"], "node": hit.get("collider"), "dist": best}
			if hit.has("normal"):
				out["normal"] = hit["normal"]
	var v := _ray_visuals(origin, far, best)
	if not v.is_empty():
		out = v
	# Note: no collider-shadow recovery here — verified empirically
	# 2026-11-27: the editor viewport's world_3d is null, the physics
	# branch above never fires in-editor, so visual triangle picking is
	# the only mechanism and always carries surface info already.
	if out.is_empty() and absf(dir.y) > 0.001:
		var t := -origin.y / dir.y
		if t > 0.0:
			out = {"point": origin + dir * t, "node": null, "normal": Vector3.UP}
	if out.is_empty():
		out = {"point": origin + dir * 10.0, "node": null}
	return out


## Visual nodes collected once per drag (DRAG_BEGIN) — a fresh scene
## walk per mouse move would be the expensive part of hovering. Only
## real surfaces count: every VisualInstance3D subclass is technically
## pickable, but lights/probes/decals/notifiers carry a RANGE volume as
## their AABB, not geometry — a scene-wide omni light would otherwise
## swallow every single pick. MeshInstance3D + CSG shapes + non-visual
## get_aabb nodes (GridMap) stay; anything queued for deletion can
## still sit in a drag-time snapshot (a fading ghost) — never pick it.
func _collect_visuals() -> Array[Node3D]:
	var out: Array[Node3D] = []
	var root := EditorInterface.get_edited_scene_root()
	if root == null:
		return out
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var n := stack.pop_back()
		var n3d := n as Node3D
		if n3d != null and not n3d.has_meta(&"a2g_no_drop") \
				and not n3d.is_queued_for_deletion() \
				and (n3d is MeshInstance3D or n3d is CSGShape3D
					or (not n3d is VisualInstance3D and n3d.has_method("get_aabb"))):
			out.append(n3d)
		# include_internal: the injected preview stage lives as
		# INTERNAL_MODE_BACK children — without this its drop
		# surfaces are invisible to picking in user scenes.
		stack.append_array(n.get_children(true))
	return out


## AABB entry order alone can't resolve nested/overlapping boxes — a
## 5 km ground-plane box wins entry distance over every wall inside
## it. Candidates therefore get a real triangle test, nearest world
## hit wins; candidates whose box entry lies past the found hit can
## never beat it, so the loop early-outs. Triangle arrays are cached
## for the drag (meshes are shared between instances) and a budget
## keeps pathological scenes responsive.
const MAX_PICK_CANDIDATES := 24
const MAX_PICK_TRIS := 400000

var _tri_cache := {}
# Mesh id → per-surface triangle ranges [[start, count, surface]...],
# parallel to _tri_cache — built in the same pass, read by the hit
# test for per-surface material drops.
var _tri_surf_cache := {}
# Ghost boxes of external model files, per drag — parsing even the
# cheap JSON header on every mouse-move would stutter the hover.
var _ext_aabb_cache := {}
# MeshInstance id + surface → extracted hover geometry, per drag.
var _surface_ghost_cache := {}


func _ray_visuals(origin: Vector3, far: Vector3, current_best: float) -> Dictionary:
	var best := current_best
	var out := {}
	var candidates := []
	for n3d in _visuals:
		if n3d == _ghost or n3d.get_parent() == _ghost \
				or n3d.is_queued_for_deletion() or n3d.has_meta(&"a2g_no_drop"):
			continue
		var box: Variant = null
		if n3d is VisualInstance3D:
			box = (n3d as VisualInstance3D).get_aabb()
		elif n3d.has_method("get_aabb"):
			var b: Variant = n3d.call("get_aabb")
			box = b if b is AABB else null
		if not box is AABB or not n3d.is_visible_in_tree():
			continue
		var wbox: AABB = n3d.global_transform * box
		var p: Variant = wbox.intersects_segment(origin, far)
		if p == null:
			continue
		candidates.append({"n": n3d, "d": origin.distance_to(p), "p": p, "box": wbox})
	candidates.sort_custom(func(a, b): return a["d"] < b["d"])
	if candidates.size() > MAX_PICK_CANDIDATES:
		candidates.resize(MAX_PICK_CANDIDATES)
	# Fair-share budget: one million-triangle mesh whose box the ray
	# merely clips must not starve every later candidate — each mesh
	# gets at most the remaining budget divided by the remaining
	# candidates, so small certain hits (a wall behind a scanned rock's
	# huge AABB) always complete. Underspent slices roll forward.
	var budget := MAX_PICK_TRIS
	var shares := candidates.size()
	for c in candidates:
		if c["d"] >= best or budget <= 0:
			break
		var mi := c["n"] as MeshInstance3D
		if mi == null or mi.mesh == null:
			best = c["d"]
			out = {"point": c["p"], "node": c["n"], "dist": c["d"],
				"normal": _box_face_normal(c["box"], c["p"], far - origin)}
			shares -= 1
			continue
		var slice: int = maxi(budget / maxi(shares, 1), 4000)
		var h := _mesh_hit(mi, origin, far, best, slice)
		budget -= int(h.get("tested", 0))
		shares -= 1
		if h.has("point"):
			best = h["dist"]
			out = {"point": h["point"], "node": mi, "dist": h["dist"]}
			if h.has("normal"):
				out["normal"] = h["normal"]
			if h.has("surface"):
				out["surface"] = h["surface"]
	return out


## Dominant-axis face normal of a world box at an entry point — the
## coarse orientation for nodes without triangle geometry (CSG shapes,
## GridMaps), flipped toward the ray origin so it faces the dropper.
func _box_face_normal(wbox: AABB, p: Vector3, ray: Vector3) -> Vector3:
	var n := Vector3.UP
	if wbox.size.x > 0.001 and wbox.size.y > 0.001 and wbox.size.z > 0.001:
		var rel := (p - wbox.get_center()) / (wbox.size * 0.5)
		if absf(rel.x) >= absf(rel.y) and absf(rel.x) >= absf(rel.z):
			n = Vector3(signf(rel.x), 0.0, 0.0)
		elif absf(rel.y) >= absf(rel.z):
			n = Vector3(0.0, signf(rel.y), 0.0)
		else:
			n = Vector3(0.0, 0.0, signf(rel.z))
	if n.dot(ray) > 0.0:
		n = -n
	return n


## Per-drag triangle soup per mesh: surface_get_arrays already hands
## shared PackedArrays (CoW) — expanding indices once per drag is the
## cheap part; the per-move cost is only the segment tests.
func _mesh_tris(mi: MeshInstance3D) -> PackedVector3Array:
	var key := mi.mesh.get_instance_id()
	if not _tri_cache.has(key):
		var out := PackedVector3Array()
		# Surface ownership as contiguous [start_tri, count, surface]
		# ranges — surfaces are appended in order, so a per-triangle
		# array (a 400k-entry copy of the same three integers) is pure
		# waste: same lookup correctness, ~zero memory, no fill loop.
		var ranges := []
		for s in mi.mesh.get_surface_count():
			var arr := mi.mesh.surface_get_arrays(s)
			var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
			var base: int = out.size() / 3
			if idx.is_empty():
				out.append_array(verts)
			else:
				for j in idx:
					out.append(verts[j])
			ranges.append([base, out.size() / 3 - base, s])
		_tri_cache[key] = out
		_tri_surf_cache[key] = ranges
	return _tri_cache[key]


## Möller–Trumbore via Geometry3D in the mesh's LOCAL space (one
## transform for the ray instead of one per vertex); the winner is
## re-measured in world space so scaled meshes compare correctly.
func _mesh_hit(mi: MeshInstance3D, origin: Vector3, far: Vector3,
		best: float, budget: int) -> Dictionary:
	var tris := _mesh_tris(mi)
	if tris.is_empty():
		return {"tested": 0}
	var xf := mi.global_transform
	var xf_inv := xf.affine_inverse()
	var o := xf_inv * origin
	var f := xf_inv * far
	var best_p: Variant = null
	var best_d := best
	var tested := 0
	var best_tri := -1
	for i in range(0, tris.size() - 2, 3):
		var p: Variant = Geometry3D.segment_intersects_triangle(o, f,
			tris[i], tris[i + 1], tris[i + 2])
		if p != null:
			var wp: Vector3 = xf * p
			var d := origin.distance_to(wp)
			if d < best_d:
				best_d = d
				best_p = wp
				best_tri = i / 3
		tested += 1
		if tested >= budget:
			break
	if best_p == null:
		return {"tested": tested}
	var out := {"point": best_p, "dist": best_d, "tested": tested}
	if best_tri >= 0:
		# World-space triangle normal (crossing transformed verts is the
		# inverse-transpose math exactly, incl. non-uniform scale),
		# flipped toward the ray origin — the orientation input decals
		# project along.
		var wa: Vector3 = xf * tris[best_tri * 3]
		var wb: Vector3 = xf * tris[best_tri * 3 + 1]
		var wc: Vector3 = xf * tris[best_tri * 3 + 2]
		var n := (wb - wa).cross(wc - wa)
		if n.length_squared() > 0.0000001:
			n = n.normalized()
			if n.dot(far - origin) > 0.0:
				n = -n
			out["normal"] = n
	var ranges: Array = _tri_surf_cache.get(mi.mesh.get_instance_id(), [])
	if best_tri >= 0:
		for r in ranges:
			if best_tri >= r[0] and best_tri < r[0] + r[1]:
				out["surface"] = r[2]
				break
	return out


## The MeshInstance3D an assign drop would touch: the hit itself, or a
## collider's subtree (meshes nested under a StaticBody3D are the
## common shape — a collider sitting beside its mesh still resolves
## through the parent). Any OTHER Node3D stays without a target:
## falling back to "first mesh in the parent's subtree" used to
## redirect every light/probe/box hit onto whatever mesh sorted first
## — material landed on a random object, not the aimed surface.
## `a2g_no_drop` opts a mesh out (the preview's logo mark is branding,
## not a material test surface — and the drop ghost itself).
func _assign_target(node: Variant) -> MeshInstance3D:
	if node is MeshInstance3D:
		return null if node.has_meta(&"a2g_no_drop") \
				or node.is_queued_for_deletion() else node
	if node is CollisionObject3D:
		var mi := _mesh_in_subtree(node)
		if mi != null:
			return mi
		var parent := (node as Node).get_parent()
		if parent != null:
			return _mesh_in_subtree(parent)
	return null


func _mesh_in_subtree(root: Node) -> MeshInstance3D:
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var n := stack.pop_back()
		if n is MeshInstance3D and not n.has_meta(&"a2g_no_drop") \
				and not n.is_queued_for_deletion():
			return n
		stack.append_array(n.get_children())
	return null


func _mesh_world_aabb(mi: MeshInstance3D) -> AABB:
	return mi.global_transform * mi.get_aabb()


## Assign-hover entry: a triangle hit surface gets an exact surface-shaped
## ghost; Shift/no-surface keeps the legacy whole-object box.
func _show_assign_ghost(mi: MeshInstance3D, surface: int, kind: String) -> void:
	if surface >= 0:
		var data := _surface_ghost_data(mi, surface)
		if not data.is_empty():
			_show_ghost(data["aabb"], mi.global_position, kind,
				data["mesh"], data["edges"])
			return
	_show_ghost(_mesh_world_aabb(mi), mi.global_position, kind)


## Stable quantization key for weld-equivalent mesh vertices. Position
## rather than index is deliberate: normal/UV splits still describe the
## same visual edge and must not draw as boundary noise.
func _surface_vertex_key(v: Vector3) -> String:
	return "%d:%d:%d" % [
		int(round(v.x * 10000.0)),
		int(round(v.y * 10000.0)),
		int(round(v.z * 10000.0))]


## Extract one mesh surface as hover geometry. Vertices are baked into
## world space, then normalized into the surface's own ±0.5 AABB so the
## existing ghost transform/progress shader keeps working unchanged —
## but only the triangles of the hit surface draw, never the whole object.
func _surface_ghost_data(mi: MeshInstance3D, surface: int) -> Dictionary:
	if mi == null or mi.mesh == null or surface < 0 \
			or surface >= mi.mesh.get_surface_count():
		return {}
	var key := "%x:%d" % [mi.get_instance_id(), surface]
	if _surface_ghost_cache.has(key):
		return _surface_ghost_cache[key]
	if not mi.mesh.has_method(&"surface_get_primitive_type") \
			or not mi.mesh.has_method(&"surface_get_arrays"):
		return {}
	if mi.mesh.surface_get_primitive_type(surface) != Mesh.PRIMITIVE_TRIANGLES:
		return {}
	var arr := mi.mesh.surface_get_arrays(surface)
	var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
	if verts.size() < 3:
		return {}
	var xf := mi.global_transform
	var world := PackedVector3Array()
	var conn := PackedInt32Array()
	if idx.is_empty():
		for i in verts.size():
			conn.append(i)
	else:
		conn = idx
	for j in conn:
		world.append(xf * verts[j])
	# Boundary edges only: count edges by quantized local endpoint
	# positions, not by expanded triangle-corner index. Indexed meshes,
	# non-indexed meshes and normal/UV-split duplicates therefore share
	# interior edges correctly; drawing every triangle edge would turn
	# dense production meshes into white noise.
	var edge_records := {}
	var tri_count: int = world.size() / 3
	for t in tri_count:
		var a := t * 3
		for pair in [[a, a + 1], [a + 1, a + 2], [a + 2, a]]:
			var ia: int = pair[0]
			var ib: int = pair[1]
			var ka := _surface_vertex_key(verts[conn[ia]])
			var kb := _surface_vertex_key(verts[conn[ib]])
			if ka == kb:
				continue
			var edge_key := "%s|%s" % [ka, kb] if ka < kb else "%s|%s" % [kb, ka]
			if not edge_records.has(edge_key):
				edge_records[edge_key] = {"count": 0, "a": ia, "b": ib}
			edge_records[edge_key]["count"] += 1
	if world.size() < 3:
		return {}
	var box := AABB(world[0], Vector3.ZERO)
	for p in world:
		box = box.expand(p)
	var center := box.get_center()
	var norm := PackedVector3Array()
	for p in world:
		var q := Vector3.ZERO
		if box.size.x > 0.0001:
			q.x = (p.x - center.x) / box.size.x
		if box.size.y > 0.0001:
			q.y = (p.y - center.y) / box.size.y
		if box.size.z > 0.0001:
			q.z = (p.z - center.z) / box.size.z
		norm.append(q)
	var mesh_arrays := []
	mesh_arrays.resize(Mesh.ARRAY_MAX)
	mesh_arrays[Mesh.ARRAY_VERTEX] = norm
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, mesh_arrays)
	var boundary := []
	for rec in edge_records.values():
		if rec["count"] == 1:
			boundary.append(rec)
	# A closed surface shell has no boundary — there the deduplicated
	# triangle edges are still better than no outline at all.
	if boundary.is_empty():
		boundary = edge_records.values()
	var edges := ImmediateMesh.new()
	edges.surface_begin(Mesh.PRIMITIVE_LINES)
	for rec in boundary:
		edges.surface_add_vertex(norm[rec["a"]])
		edges.surface_add_vertex(norm[rec["b"]])
	edges.surface_end()
	var out := {"aabb": box, "mesh": mesh, "edges": edges}
	_surface_ghost_cache[key] = out
	return out


## Empty editor → a bare Node3D root so the drop has somewhere to
## land, like the editor's own scene-file drop creating a scene.
## add_root_node covers both "no scene tabs" and "open but empty".
func _ensure_scene_root() -> bool:
	if EditorInterface.get_edited_scene_root() != null:
		return true
	# EditorInterface.add_root_node exists only on 4.5+ — call() keeps
	# the file parse-clean on 4.4, where the drop just reports no
	# landing spot instead of creating the bare root.
	if not EditorInterface.has_method(&"add_root_node"):
		return false
	var root := Node3D.new()
	root.name = "Node3D"
	EditorInterface.call(&"add_root_node", root)
	if EditorInterface.get_edited_scene_root() != null:
		return true
	root.free()
	return false


# MARK: ghost — self-drawn INTERNAL children of the scene root

func _ensure_ghost(kind: String) -> void:
	if _ghost != null:
		return
	if _shader == null:
		_shader = Shader.new()
		_shader.code = GHOST_SHADER
	if _surface_shader == null:
		_surface_shader = Shader.new()
		_surface_shader.code = SURFACE_GHOST_SHADER
	_ghost = MeshInstance3D.new()
	_ghost.name = "a2g_drop_ghost"
	# Ghost geometry is computed in world space. Keep it independent of a
	# transformed scene root instead of applying that transform twice.
	_ghost.top_level = true
	# The ghost is feedback, never a drop surface — a queued-but-still-
	# in-tree ghost snapshot can otherwise win a pick and swallow the
	# very material being assigned.
	_ghost.set_meta(&"a2g_no_drop", true)
	# Editor feedback must not alter the scene's lighting while it is visible.
	_ghost.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_ghost_dome = kind.ends_with("hdri") or kind == "local_sky"
	if _ghost_dome:
		# Hemisphere, not sphere: the dome rests its rim on the ground,
		# so no geometry exists below the horizon — the fill never
		# wastes half the progress range underground.
		var sm := SphereMesh.new()
		sm.is_hemisphere = true
		_ghost.mesh = sm
	else:
		_ghost.mesh = BoxMesh.new()
	_ghost_mat = ShaderMaterial.new()
	_ghost_mat.shader = _shader
	_surface_ghost_mat = ShaderMaterial.new()
	_surface_ghost_mat.shader = _surface_shader
	_surface_ghost_mat.set_shader_parameter("depth_bias", SURFACE_DEPTH_BIAS)
	_ghost.material_override = _ghost_mat
	var edges := MeshInstance3D.new()
	edges.name = "a2g_drop_edges"
	edges.set_meta(&"a2g_no_drop", true)
	edges.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	edges.mesh = _equator_mesh() if _ghost_dome else _edge_mesh()
	_edge_mat = StandardMaterial3D.new()
	_edge_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_edge_mat.albedo_color = Color(1.0, 1.0, 1.0, 0.9)
	_edge_mat.no_depth_test = true
	_edge_mat.disable_fog = true
	edges.material_override = _edge_mat
	_surface_edge_mat = ShaderMaterial.new()
	_surface_edge_mat.shader = _surface_shader
	_surface_edge_mat.set_shader_parameter("depth_bias", SURFACE_DEPTH_BIAS)
	_surface_edge_mat.set_shader_parameter("fill_col", Color(1.0, 1.0, 1.0, 0.9))
	_surface_edge_mat.set_shader_parameter("empty_col", Color(1.0, 1.0, 1.0, 0.9))
	_surface_edge_mat.set_shader_parameter("progress", 1.0)
	_ghost.add_child(edges)
	var root := EditorInterface.get_edited_scene_root()
	if root != null:
		root.add_child(_ghost, false, Node.INTERNAL_MODE_BACK)


## Unit box wireframe (±0.5 corners) — it scales with the ghost.
func _edge_mesh() -> ImmediateMesh:
	var c := []
	for x in [-0.5, 0.5]:
		for y in [-0.5, 0.5]:
			for z in [-0.5, 0.5]:
				c.append(Vector3(x, y, z))
	var pairs := [[0, 1], [0, 2], [0, 4], [1, 3], [1, 5], [2, 3],
		[2, 6], [3, 7], [4, 5], [4, 6], [5, 7], [6, 7]]
	var im := ImmediateMesh.new()
	im.surface_begin(Mesh.PRIMITIVE_LINES)
	for e in pairs:
		im.surface_add_vertex(c[e[0]])
		im.surface_add_vertex(c[e[1]])
	im.surface_end()
	return im


## Unit equator ring (radius 0.5 in XZ) — the dome's horizon cue at
## the height the fill sweeps past.
func _equator_mesh() -> ImmediateMesh:
	var im := ImmediateMesh.new()
	im.surface_begin(Mesh.PRIMITIVE_LINE_STRIP)
	for i in 33:
		var a := TAU * i / 32.0
		im.surface_add_vertex(Vector3(cos(a), 0.0, sin(a)) * 0.5)
	im.surface_end()
	return im


## Positions the ghost — for place kinds the bottom-center of the box
## rests on the picked point; for assign kinds it frames the target's
## own world AABB (slightly padded); HDRI kinds get the fixed-size
## dome centered on the hit (the sky is global — the point only
## anchors WHERE the horizon line shows).
func _show_ghost(box: AABB, at: Variant, kind: String,
		exact_mesh: Mesh = null, exact_edges: ImmediateMesh = null,
		orient: Basis = Basis()) -> void:
	var dome := kind.ends_with("hdri") or kind == "local_sky"
	if _ghost != null and _ghost_dome != dome:
		_clear_ghost()
	_ensure_ghost(kind)
	if _ghost == null:
		return
	var exact_active := not dome and exact_mesh != null
	_ghost.material_override = _surface_ghost_mat if exact_active else _ghost_mat
	if not dome:
		if exact_mesh != null:
			_ghost.mesh = exact_mesh
		elif not _ghost.mesh is BoxMesh:
			_ghost.mesh = BoxMesh.new()
		var edge_node := _ghost.get_node_or_null("a2g_drop_edges") as MeshInstance3D
		if edge_node != null:
			if exact_edges != null:
				edge_node.mesh = exact_edges
				edge_node.material_override = _surface_edge_mat
				edge_node.set_meta(&"a2g_exact_edges", true)
			elif bool(edge_node.get_meta(&"a2g_exact_edges", false)):
				edge_node.mesh = _edge_mesh()
				edge_node.material_override = _edge_mat
				edge_node.set_meta(&"a2g_exact_edges", false)
	var assign := kind.ends_with("assign")
	var pos: Vector3
	var sc: Vector3
	if dome:
		pos = at
		# Sky-scale, not object-scale: the radius grows with the
		# camera's distance so the dome reads as the environment it
		# will become (and the camera stays inside it), never as a
		# small bubble floating in the scene.
		var radius := maxf(DOME_RADIUS, _cam_distance(pos) * 1.25)
		sc = Vector3.ONE * radius * 2.0
	elif assign:
		pos = box.get_center()
		# Exact surface meshes already carry the target's shape in their
		# vertices. Padding or visibility clamping them multiplies into real
		# world-space offsets on large meshes; only the proxy box may pad.
		sc = box.size if exact_active else box.size * 1.03
	else:
		pos = at + orient * Vector3(0.0, box.size.y * 0.5, 0.0)
		sc = box.size
	var min_scale := 0.0001 if exact_active else 0.05
	for i in 3:
		sc[i] = maxf(sc[i], min_scale)
	_ghost.global_transform = Transform3D(orient * Basis.from_scale(sc), pos)
	var active_mat: ShaderMaterial = _surface_ghost_mat if exact_active else _ghost_mat
	var place := kind in ["remote", "remote_terrain", "remote_decal",
		"local_place_external"]
	var fill := PLACE_COLOR if place else \
		HDRI_COLOR if dome else ASSIGN_COLOR
	var empty := PLACE_EMPTY if place else \
		HDRI_EMPTY if dome else ASSIGN_EMPTY
	active_mat.set_shader_parameter("fill_col", fill)
	active_mat.set_shader_parameter("empty_col", empty)
	# Sweep: vertical bottom-to-top for everything upright — but a
	# flat slab (terrain plane, ground-cover map set, floor-like pad)
	# has almost no height for the fill to climb, so it sweeps
	# horizontally instead, front-to-back away from the camera.
	var dir := Vector3(0.0, 1.0, 0.0)
	if not dome and sc.y < SWEEP_FLAT_RATIO * maxf(sc.x, sc.z):
		dir = _horizontal_sweep_dir(pos, sc)
	# Both unit meshes (box, sphere) span ±0.5 per local axis — the
	# fill coordinate is exactly linear when sweep_span is the
	# projected range of the mesh along dir.
	var span := absf(dir.x) + absf(dir.y) + absf(dir.z)
	var offset := 0.5
	if dome:
		# Horizon-to-zenith: the hemisphere's local y runs 0 at the
		# rim to 0.5 at the top, so span 0.5 + offset 0 maps progress
		# exactly onto the visible sky — no half-range sunk underground.
		span = 0.5
		offset = 0.0
	active_mat.set_shader_parameter("sweep_dir", dir)
	active_mat.set_shader_parameter("sweep_span", span)
	active_mat.set_shader_parameter("sweep_offset", offset)
	# Drag-phase ghost: local payloads get the filled "ready" box,
	# remote ones only the wireframe — the fill then reads as literal
	# download progress instead of a 100% box for everything.
	active_mat.set_shader_parameter("progress",
		1.0 if _remote.is_empty() and not kind.begins_with("remote") else 0.0)


## Horizontal camera distance to a point — the dome-radius input.
func _cam_distance(pos: Vector3) -> float:
	var vp := EditorInterface.get_editor_viewport_3d(0)
	if vp == null or vp.get_camera_3d() == null:
		return 0.0
	return (pos - vp.get_camera_3d().global_position).length()


## View-axis horizontal direction for flat-slab sweeps: the fill
## travels exactly along the screen's depth axis — the camera forward
## projected onto the ground plane — so the wipe reads straight
## front-to-back no matter where the slab sits in the frame (the
## camera-to-object direction it replaces looked diagonal for any
## off-center drop). A near-overhead camera degenerates that
## projection — there screen-up IS the depth read, so the camera's
## up vector takes over; both failing means a horizontal view with a
## missing camera, and the box's longer horizontal axis is the last
## resort.
func _horizontal_sweep_dir(_pos: Vector3, sc: Vector3) -> Vector3:
	var dir := Vector3.ZERO
	var vp := EditorInterface.get_editor_viewport_3d(0)
	if vp != null:
		var cam := vp.get_camera_3d()
		if cam != null:
			dir = -cam.global_transform.basis.z
			dir.y = 0.0
			if dir.length() < 0.1:
				dir = cam.global_transform.basis.y
				dir.y = 0.0
	if dir.length() < 0.1:
		dir = Vector3(1.0, 0.0, 0.0) if sc.x >= sc.z else Vector3(0.0, 0.0, 1.0)
	return dir.normalized()


func _ghost_bottom() -> Vector3:
	if _ghost == null:
		return _remote_point
	return _ghost.global_position - Vector3(0.0, _ghost.scale.y * 0.5, 0.0)


func _clear_ghost() -> void:
	if _ghost != null:
		_ghost.queue_free()
		_ghost = null
		_ghost_mat = null
		_ghost_dome = false


func _show_status(text: String) -> void:
	if _status == null:
		return
	if mode == Mode.INSPECTOR:
		# The label is viewport-scale UI anchored inside a tiny button —
		# children draw unclipped (clip_children defaults DISABLED), so
		# it would overflow across the inspector. The underline/border
		# in _draw is the picker-mode feedback channel.
		_status.hide()
		return
	_style_status()
	_status.text = text.to_upper()
	_status.visible = not text.is_empty()


# MARK: remote flow — options → download → dir poll → commit

## Drops pin the ghost and kick the provider's own pipeline: options
## may need a fetch, so remote_download only fires once the option
## answer lands. Already-downloaded assets skip straight to commit.
func _start_remote(data: Dictionary, kind: String, point: Vector3,
		target: MeshInstance3D) -> void:
	_remote = data.duplicate()
	_remote_kind = kind
	_remote_target = target
	_remote_point = point
	_decal_prepared = false
	_decal_set = {}
	_remote_wait = 0
	_import_wait_since = 0
	_import_last_nudge = 0
	_last_prog = -2.0
	_last_dir = "__none__"
	_last_label = ""
	_remote_saw_life = false
	_prog_stall_ms = 0
	set_process(true)
	# "Already downloaded" = progress 1.0 AND the payload we'd commit
	# is actually there — a folder can exist while being useless
	# (aborted or wrong-option download), and those must fall through
	# to the download path, which skips existing files and completes
	# the set instead of aborting on an empty scan.
	var dir := _remote_dir_now()
	if dir != "" and _remote_progress_now() >= 1.0:
		# Downloaded, maps still importing (a drop right after another
		# surface's download): the poll commits once they resolve —
		# a wait, not a repair, so no second download.
		if _awaiting_import(dir):
			_show_status("Importing A2G…")
			return
		if _remote_payload_ready(dir):
			_finish_remote()
			return
	# Everything past this point starts a download for a payload that
	# isn't on disk yet — the opt-out gate lives here, after the
	# already-downloaded fast path, so downloaded assets keep dropping
	# unaffected. FileSystem-dock drops never consult the setting:
	# dragging onto the dock IS the download gesture.
	if not A2GUI.download_on_drop_enabled():
		_reset_remote()
		_show_status("auto-download on drop is off — download the asset first")
		return
	if _ghost != null:
		_ghost_mat.set_shader_parameter("progress", 0.0)
	_show_status("Fetching files…")
	var opt_cb: Variant = _remote.get("remote_options")
	if opt_cb is Callable:
		opt_cb.call(func(options, default_idx): _start_download(options, default_idx))
	else:
		_start_download([], -1)


## FileSystem drops carry no scene state — options → download, the
## provider's own surfaces (card badge, downloads pane) show progress.
func _start_download_fs(data: Dictionary) -> void:
	var dl: Variant = data.get("remote_download")
	if not dl is Callable:
		return
	var opt_cb: Variant = data.get("remote_options")
	if opt_cb is Callable:
		opt_cb.call(func(options, default_idx):
			var opt: Variant = null
			if default_idx >= 0 and default_idx < options.size():
				opt = options[default_idx]
			elif not options.is_empty():
				opt = options[0]
			dl.call(opt.get("data") if opt is Dictionary else null))
	else:
		dl.call(null)


func _start_download(options: Array, default_idx: int) -> void:
	if _remote.is_empty():
		return
	var opt: Variant = null
	if default_idx >= 0 and default_idx < options.size():
		opt = options[default_idx]
	elif not options.is_empty():
		opt = options[0]
	var data: Variant = opt.get("data") if opt is Dictionary else null
	var dl: Variant = _remote.get("remote_download")
	if dl is Callable:
		dl.call(data)
	else:
		_abort_remote("asset has no download action")


func _poll_remote() -> void:
	var prog := _remote_progress_now()
	var dir := _remote_dir_now()
	# Ahead of the payload gate: that one loads the .tres — mid-import
	# it passes (the Material loads, slots null) and logs one load
	# error per map, every frame.
	if dir != "" and prog >= 1.0 and _awaiting_import(dir):
		_remote_wait = 0
		if _ghost_mat != null:
			_ghost_mat.set_shader_parameter("progress", 1.0)
		var missing := _unimported_list(dir)
		_show_status("Importing A2G…" if missing.size() < 2 \
			else "Importing A2G… (%d left)" % missing.size())
		var efs := EditorInterface.get_resource_filesystem()
		match _import_step(efs.is_scanning(), Time.get_ticks_msec()):
			"nudge":
				efs.scan()
			"abort":
				var detail := " (%s)" % missing[0].get_file() \
					if not missing.is_empty() else ""
				_abort_remote("the editor did not import the dropped files in time" + detail)
		return
	# Stall watchdog: the label is pinned every poll, so a frozen
	# progress must die on its own instead of camping the viewport.
	# Sits after the import wait — that path owns its own clock and a
	# constant prog=1.0 there is the wait working, not a stall.
	# "Converting…" is the provider's own "alive but unmeasurable"
	# phase (Blender subprocess, no byte signal) — not a stall.
	var state := _remote_state_now()
	var label := str(state.get("label", "Downloading A2G"))
	if prog > 0.0 or dir != "":
		_remote_saw_life = true
	if prog != _last_prog or dir != _last_dir or label != _last_label:
		_last_prog = prog
		_last_dir = dir
		_last_label = label
		_prog_stall_ms = Time.get_ticks_msec()
	elif _prog_stall_ms != 0 and not label.begins_with("Converting") \
			and Time.get_ticks_msec() - _prog_stall_ms \
				> (STALL_MS if _remote_saw_life else STALL_IDLE_MS):
		_abort_remote("download stalled" if _remote_saw_life \
			else "download never started")
		return
	# remote_dir is a disk check on in-plugin providers — the dest
	# folder exists the moment the download STARTS, so dir != "" alone
	# fires mid-download and the place-scan sees an empty folder. And
	# progress 1.0 also covers old/partial folders, so the finish must
	# be gated on the payload being there, like the start gate.
	if dir != "" and prog >= 1.0 and _remote_payload_ready(dir):
		_finish_remote()
		return
	_remote_wait += 1
	if prog >= 0.0 and _ghost_mat != null:
		_ghost_mat.set_shader_parameter("progress", prog)
	if label.begins_with("Downloading"):
		label = "Downloading A2G"
	_show_status(label if prog < 0.0 else "%s %d%%" % [label, int(prog * 100.0)])
	# The provider refused the start (busy elsewhere, plan-gated, …):
	# its state reports disabled while progress stays indeterminate.
	if _remote_wait > ABORT_FRAMES and prog < 0.0 \
			and not bool(state.get("enabled", true)):
		_abort_remote("provider busy — drop aborted")
	# "Finished" progress with no payload and nothing running: a folder
	# that can't satisfy this drop — bail instead of polling forever.
	elif _remote_wait > ABORT_FRAMES and prog >= 1.0:
		_abort_remote("download produced no usable files")


func _finish_remote() -> void:
	var dir := _remote_dir_now()
	if dir == "":
		_abort_remote("download produced no files")
		return
	var point := _ghost_bottom()
	match _remote_kind:
		"remote":
			_commit_remote_place(dir, point)
		"remote_assign":
			_commit_remote_assign(dir)
		"remote_terrain":
			_commit_remote_terrain(dir, point)
		"remote_decal":
			# The exact surface hit, not the ghost's bottom edge — a
			# decal is flush on the surface by definition.
			_commit_remote_decal(dir, _remote_point, _remote_normal)
		"remote_hdri":
			var file := _scan_for(dir, HDRI_EXTS)
			if file.is_empty():
				_abort_remote("no HDRI file in download")
			else:
				_commit_hdri(file)
	_reset_remote()


func _abort_remote(why: String) -> void:
	push_warning("A2G drop: %s." % why)
	_reset_remote()


func _reset_remote() -> void:
	_remote = {}
	_remote_kind = ""
	_remote_target = null
	_remote_picker = null
	_remote_normal = Vector3.ZERO
	_decal_prepared = false
	_decal_set = {}
	_remote_wait = 0
	_import_wait_since = 0
	_import_last_nudge = 0
	_last_prog = -2.0
	_last_dir = "__none__"
	_last_label = ""
	_remote_saw_life = false
	_prog_stall_ms = 0
	_show_status("")
	_clear_ghost()


func _remote_dir_now() -> String:
	var cb: Variant = _remote.get("remote_dir")
	return str(cb.call()) if cb is Callable else ""


func _remote_progress_now() -> float:
	var cb: Variant = _remote.get("remote_progress")
	return float(cb.call()) if cb is Callable else -1.0


## Would _finish_remote find what it places? — the same scan the
## commit paths run, per kind. Keeps the early-exit honest: folder
## exists + progress says done, but the asset file itself missing
## means the download path gets a chance to repair.
func _remote_payload_ready(dir: String) -> bool:
	match _remote_kind:
		"remote":
			return _scan_for(dir, PLACE_EXTS) != ""
		"remote_assign":
			return _scan_material(dir) != null
		"remote_terrain":
			# A real terrain places displaced geometry — a maps-only
			# folder is no usable terrain payload. Requiring the
			# heightmap sends the drop through the repair download
			# (the bundle's EXR) instead of committing the flat plane.
			if str(_remote.get("remote_kind", "")).to_lower() == "terrain":
				return AcgTerrain.find_heightmap(dir) != ""
			return _terrain_material(dir) != null
		"remote_hdri":
			return _scan_for(dir, HDRI_EXTS) != ""
		"remote_decal":
			return not str(Conversions.decal_texture_set(dir) 				.get("albedo", "")).is_empty()
	return false


## Commits bound to an importable resource wait for the editor's
## import: a .tres whose maps aren't imported yet still loads — as a
## Material with null texture slots — and that instance stays cached
## while the mesh or the undo history holds it, so every later load
## hands the broken copy back. HDRIs get the same wait for a different
## reason: the raw-Image fallback decodes fine, but embeds a copy of
## the panorama into every saved scene (~68 MB for a 2K EXR) where the
## imported CompressedTexture2D saves as a ~1 KB reference. A fresh
## download sits in exactly that window: the provider calls scan() as
## progress reaches 1.0, the import lands frames later.
func _awaiting_import(dir: String) -> bool:
	if _remote_kind == "remote_decal" and not _decal_prepared:
		# One-time per drop: opacity baked into the albedo alpha and
		# ao/roughness/metallic packed ORM — download-time preparation
		# already covers fresh downloads, this is the legacy-folder
		# catch-up (idempotent). The files it writes then import through
		# the same gate as everything else.
		_decal_prepared = true
		var pre := Conversions.decal_texture_set(dir)
		_decal_set = Conversions.prepare_decal_textures(dir)
		# Files the preparation just wrote must be detected NOW — a scan
		# that starts before they exist never queues their reimport.
		if str(pre.get("alpha", "")) != str(_decal_set.get("alpha", "")) \
				or str(pre.get("orm", "")) != str(_decal_set.get("orm", "")):
			EditorInterface.get_resource_filesystem().scan()
	return not _unimported_list(dir).is_empty()


## The files the active drop still waits on — single source for the
## gate, the status count and the abort message. Kinds without an
## importable payload wait on nothing.
func _unimported_list(dir: String) -> Array:
	if _remote_kind == "remote_hdri":
		var f := _scan_for(dir, HDRI_EXTS)
		return [f] if _unimported(f) else []
	if _remote_kind == "remote_decal":
		var albedo := str(_decal_set.get("alpha", ""))
		if albedo.is_empty():
			albedo = str(_decal_set.get("albedo", ""))
		var out := []
		for f in [albedo, str(_decal_set.get("normal", "")),
				str(_decal_set.get("orm", ""))]:
			if not f.is_empty() and _unimported(f):
				out.append(f)
		return out
	if _remote_kind not in ["remote_assign", "remote_terrain"]:
		return []
	var file := _scan_for(dir, MAT_EXTS)
	if file.is_empty():
		return []
	var path := ProjectSettings.localize_path(file)
	if not path.begins_with("res://"):
		return []
	var out := []
	for dep in ResourceLoader.get_dependencies(path):
		# "uid://…::Type::res://…" or a bare path — the path is last.
		var p: String = dep.get_slice("::", dep.get_slice_count("::") - 1)
		if _unimported(p):
			out.append(p)
	return out


## On disk but not loadable = no .import yet (exists() turns true
## once the importer's remap lands). Files outside res:// never
## import — the raw-load fallback commits them right away.
func _unimported(path: String) -> bool:
	var p := path if path.begins_with("res://") \
		else ProjectSettings.localize_path(path)
	return p.begins_with("res://") and FileAccess.file_exists(p) \
			and not ResourceLoader.exists(p)


## The import wait's clock. Neither scanning nor idle say anything
## about import progress (see IMPORT_WAIT_MS) — the wait ends on the
## gate condition alone: maps loadable, or the deadline hit. While no
## scan runs it re-scans on the IMPORT_NUDGE_MS cadence as insurance
## against the detection race — a scan that started before the provider
## finished writing never queues the reimport, and scan() during
## another scan is a silent no-op, so the provider's own scan can be
## lost entirely.
func _import_step(scanning: bool, now: int) -> String:
	if _import_wait_since == 0:
		_import_wait_since = now
	if now - _import_wait_since >= IMPORT_WAIT_MS:
		return "abort"
	if scanning:
		return "wait"
	if now - _import_last_nudge >= IMPORT_NUDGE_MS:
		_import_last_nudge = now
		return "nudge"
	return "wait"


func _remote_state_now() -> Dictionary:
	var cb: Variant = _remote.get("remote_state")
	if cb is Callable:
		var r: Variant = cb.call(null)
		if r is Dictionary:
			return r
	return {}


# MARK: commits — undoable via the editor's own undo/redo manager

func _commit_remote_place(dir: String, point: Vector3) -> void:
	var file := _scan_for(dir, PLACE_EXTS)
	if file.is_empty():
		_abort_remote("no placeable file in download")
		return
	var node := A2GUI.instantiate_placeable(file)
	if node == null:
		_abort_remote("could not instantiate %s" % file.get_file())
		return
	node.name = str(_remote.get("remote_title",
		file.get_file().get_basename())).validate_node_name()
	var aabb := A2GUI.world_aabb(node)
	# world_aabb works pre-tree; global_position doesn't — it lands as a
	# do-method after add_child, when the node is inside the tree.
	var at := point - Vector3(aabb.get_center().x,
		aabb.position.y, aabb.get_center().z)
	var root := EditorInterface.get_edited_scene_root()
	_commit_add(node, root, "Drop %s" % node.name, at)


## External indexed model dropped into the scene: stage-copy into
## res://imported_assets/ first (the project must stay portable —
## instancing straight off the external path would break on any other
## machine), then place like a remote drop. instantiate_placeable raw-
## parses the staged copy, so placement doesn't wait for the import;
## scene_file_path points at the res:// path and the node becomes a
## real instance once the scan's import lands. Skip-identical staging
## makes repeat drops cost nothing.
func _commit_external_place(path: String, point: Vector3) -> void:
	if not FileAccess.file_exists(path):
		_show_status("file not found: %s" % path.get_file())
		return
	var res := A2GUI.stage_files([{"path": path}])
	if res["staged"].is_empty():
		var err := str(res["failed"][0]["error"]) if not res["failed"].is_empty() 			else "staging failed"
		_show_status(err)
		return
	var dst: String = res["staged"][0]["dst"]
	var node := A2GUI.instantiate_placeable(dst)
	if node == null:
		_show_status("could not instantiate %s" % dst.get_file())
		return
	node.name = dst.get_file().get_basename().validate_node_name()
	var aabb := A2GUI.world_aabb(node)
	var at := point - Vector3(aabb.get_center().x,
		aabb.position.y, aabb.get_center().z)
	var root := EditorInterface.get_edited_scene_root()
	_commit_add(node, root, "Drop %s" % node.name, at)
	# The import must land for the instance to resolve — stage_files
	# deliberately doesn't scan (batch callers write .import params
	# first); a single dropped file scans straight away.
	EditorInterface.get_resource_filesystem().scan()


func _commit_remote_assign(dir: String) -> void:
	var mat := _scan_material(dir)
	if mat == null:
		_abort_remote("no material resource in download")
		return
	if _remote_picker != null and is_instance_valid(_remote_picker):
		_commit_picker_assign(mat, _remote_picker)
		return
	if _remote_target == null:
		_abort_remote("no mesh under the drop point")
		return
	_commit_assign(mat, _remote_target, _remote_surface)


## Inspector target: write the material into the picker's slot.
## set_edited_resource does NOT emit resource_changed (verified in
## editor_resource_picker.cpp) — the undoable write-through into the
## inspected object only happens when the signal fires, so emit it.
func _commit_picker_assign(mat: Material, p: Object) -> void:
	p.set("edited_resource", mat)
	p.emit_signal(&"resource_changed", mat)


## Map-set drops place a textured plane — a shipped .tres when the
## download has one, otherwise an ad-hoc material bound from the maps.
## A real terrain (ambientCG's own type — the only provider carrying
## heightmap EXRs) takes the heightmap path when one landed instead:
## the flat plane is the fallback for decals/atlases and for terrain
## downloads that only carry maps.
func _commit_remote_terrain(dir: String, point: Vector3) -> void:
	if str(_remote.get("remote_kind", "")).to_lower() == "terrain":
		var heightmap := AcgTerrain.find_heightmap(dir)
		if not heightmap.is_empty():
			_commit_remote_heightmap(dir, heightmap, point)
			return
	var mat := _terrain_material(dir)
	if mat == null:
		_abort_remote("no usable material or maps in download")
		return
	var mi := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(4.0, 4.0)
	pm.subdivide_width = 63
	pm.subdivide_depth = 63
	mi.mesh = pm
	mi.material_override = mat
	mi.name = str(_remote.get("remote_title", "Terrain")).validate_node_name()
	var root := EditorInterface.get_edited_scene_root()
	_commit_add(mi, root, "Drop %s" % mi.name, point)


## A real terrain: the EXR heightmap becomes a displaced mesh in real
## meters (extent × relief — OBJ-derived when the download carries one,
## else the terrain_* editor settings) plus a HeightMapShape3D collision
## body. The build params ride as node metadata so the node can be
## re-baked or rescaled deliberately later.
func _commit_remote_heightmap(dir: String, heightmap: String, point: Vector3) -> void:
	var heights := AcgTerrain.load_heights(heightmap)
	if heights.is_empty():
		_abort_remote("heightmap unreadable: %s" % heightmap.get_file())
		return
	var extent := AcgTerrain.extent_for(dir)
	var relief := AcgTerrain.relief_for(dir)
	var mi := MeshInstance3D.new()
	mi.mesh = AcgTerrain.build_mesh(heights, extent, relief)
	var mat := _terrain_material(dir)
	if mat is StandardMaterial3D:
		# Real displacement carries the relief — a parallax heightmap on
		# top would double it. Duplicate: the loaded .tres is a shared
		# cached resource, mutating it would dirty the file on disk.
		mat = mat.duplicate()
		mat.heightmap_enabled = false
	mi.material_override = mat
	mi.add_child(AcgTerrain.build_collision(heights, extent, relief))
	mi.name = str(_remote.get("remote_title", "Terrain")).validate_node_name()
	mi.set_meta("terrain_heightmap", heightmap)
	mi.set_meta("terrain_extent_m", extent)
	mi.set_meta("terrain_relief_m", relief)
	var root := EditorInterface.get_edited_scene_root()
	_commit_add(mi, root, "Drop %s" % mi.name, point)


# MARK: decals — projection along the surface normal

## Decal nodes render in Forward+/Mobile natively and in Compatibility
## from Godot 4.8 on (merged engine support). Older runtimes on
## Compatibility get the oriented alpha-plane fallback instead of an
## invisible node — degraded, never broken.
static func _decal_supported() -> bool:
	if RenderingServer.get_current_rendering_method() != "gl_compatibility":
		return true
	var v: Dictionary = Engine.get_version_info()
	return int(v.get("major", 4)) > 4 or int(v.get("minor", 0)) >= 8


## Footprint (x width, z height in decal space) — provider dimensions
## when the catalog ships them nonzero (already meters), otherwise the
## default width scaled by the albedo's aspect ratio so a 4:1 leaking
## strip never lands square.
static func _decal_size(data: Dictionary, tex_size: Vector2) -> Vector2:
	var width := DECAL_DEFAULT_WIDTH
	var height := 0.0
	var dims: Variant = data.get("remote_dimensions")
	if dims is Callable:
		dims = dims.call()
	if dims is Vector3:
		if dims.x > 0.001:
			width = dims.x
		if dims.y > 0.001:
			height = dims.y
	if height <= 0.001 and tex_size.x > 0.0:
		height = width * tex_size.y / tex_size.x
	if height <= 0.001:
		height = width
	return Vector2(clampf(width, 0.05, DECAL_MAX_SIZE),
		clampf(height, 0.05, DECAL_MAX_SIZE))


## Ghost box in decal-local space: x/z the footprint, y the shallow
## projection depth.
static func _decal_aabb(data: Dictionary) -> AABB:
	var dims := _decal_size(data, Vector2.ZERO)
	var depth := clampf(dims.x * DECAL_DEPTH_RATIO, DECAL_DEPTH_MIN, DECAL_DEPTH_MAX)
	return AABB(-Vector3(dims.x, depth, dims.y) * 0.5,
		Vector3(dims.x, depth, dims.y))


## Decal orientation: +Y is the surface normal (Decal projects along
## local −Y, i.e. INTO the surface). The texture's vertical follows
## world-up projected into the tangent plane, so a grime strip's heavy
## image-bottom lands toward the floor; on floors/ceilings (degenerate
## projection) the camera's facing decides instead.
func _decal_basis(normal: Vector3) -> Basis:
	var y := normal
	if y.length_squared() < 0.25:
		y = Vector3.UP
	y = y.normalized()
	var up := Vector3.UP - y * Vector3.UP.dot(y)
	if up.length_squared() < 0.002:
		var vp := EditorInterface.get_editor_viewport_3d(0)
		var cam := vp.get_camera_3d() if vp != null else null
		var fwd := Vector3.FORWARD
		if cam != null:
			fwd = -cam.global_transform.basis.z
		up = fwd - y * fwd.dot(y)
		if up.length_squared() < 0.002:
			up = y.cross(Vector3.RIGHT)
	up = up.normalized()
	# Local +Z carries increasing texture v (image-down) — toward the
	# floor on a wall. x completes the right-handed frame.
	var z := -up
	var x := y.cross(z).normalized()
	z = x.cross(y).normalized()
	return Basis(x, y, z)


## The textures a decal drop commits with — the cached preparation
## result when the import wait ran, else a fresh scan.
func _decal_texture_set(dir: String) -> Dictionary:
	if not _decal_set.is_empty():
		return _decal_set
	return Conversions.decal_texture_set(dir)


## Texture load for committed decals — the import wait guarantees the
## imported resource, the Image fallback covers outside-res payloads.
static func _load_tex_file(path: String) -> Texture2D:
	var p := path if path.begins_with("res://") 		else ProjectSettings.localize_path(path)
	if ResourceLoader.exists(p):
		return load(p)
	var img := Image.load_from_file(path)
	return ImageTexture.create_from_image(img) if img != null else null


func _commit_remote_decal(dir: String, point: Vector3, normal: Vector3) -> void:
	var set := _decal_texture_set(dir)
	var albedo_file := str(set.get("alpha", ""))
	if albedo_file.is_empty():
		albedo_file = str(set.get("albedo", ""))
	if albedo_file.is_empty():
		_abort_remote("no usable albedo map in download")
		return
	var albedo := _load_tex_file(albedo_file)
	if albedo == null:
		_abort_remote("albedo map unreadable")
		return
	var dims := _decal_size(_remote,
		Vector2(albedo.get_width(), albedo.get_height()))
	var depth := clampf(dims.x * DECAL_DEPTH_RATIO, DECAL_DEPTH_MIN, DECAL_DEPTH_MAX)
	var title := str(_remote.get("remote_title", "Decal")).validate_node_name()
	var root := EditorInterface.get_edited_scene_root()
	if not _decal_supported():
		_commit_decal_plane(set, albedo, dims, point, normal, title, root)
		return
	var basis := _decal_basis(normal)
	# The volume straddles the surface: the +Y cap hovers a centimeter
	# off it, the rest reaches in — projections wrap onto whatever
	# geometry the box covers.
	var pos := point - basis.y * (depth * 0.5 - 0.01)
	var decal := Decal.new()
	decal.texture_albedo = albedo
	var normal_file := str(set.get("normal", ""))
	if not normal_file.is_empty():
		decal.texture_normal = _load_tex_file(normal_file)
	var orm_file := str(set.get("orm", ""))
	if not orm_file.is_empty():
		decal.texture_orm = _load_tex_file(orm_file)
	decal.size = Vector3(dims.x, depth, dims.y)
	# Surface decals sit flush — the default fade ramps would soften
	# the projection's caps for a distance effect this use never has.
	decal.upper_fade = 0.0
	decal.lower_fade = 0.0
	decal.name = title
	_commit_add(decal, root, "Drop %s" % title, null, Transform3D(basis, pos))


## Pre-4.8 Compatibility fallback: an oriented transparent quad flush
## on the surface. Same footprint, same orientation logic — a quad
## faces +Z with image-up toward +Y, so its frame is rebuilt rather
## than reused from the decal's.
func _commit_decal_plane(set: Dictionary, albedo: Texture2D, dims: Vector2,
		point: Vector3, normal: Vector3, title: String, root: Node) -> void:
	var decal_basis := _decal_basis(normal)
	var z := decal_basis.y
	var y := -decal_basis.z
	var x := y.cross(z).normalized()
	var basis := Basis(x, y, z)
	var mat := StandardMaterial3D.new()
	mat.albedo_texture = albedo
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
	if albedo.get_image() != null 			and albedo.get_image().detect_alpha() == Image.ALPHA_BLEND:
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	else:
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		mat.alpha_scissor_threshold = 0.5
	var normal_file := str(set.get("normal", ""))
	if not normal_file.is_empty():
		var ntex := _load_tex_file(normal_file)
		if ntex != null:
			mat.normal_enabled = true
			mat.normal_texture = ntex
	var mi := MeshInstance3D.new()
	var q := QuadMesh.new()
	q.size = dims
	mi.mesh = q
	mi.material_override = mat
	mi.name = title
	_commit_add(mi, root, "Drop %s" % title, null,
		Transform3D(basis, point + z * 0.01))


func _terrain_material(dir: String) -> Material:
	var mat := _scan_material(dir)
	return mat if mat != null else _assemble_material(dir)


## Bare map sets (ambientCG terrain zips ship Color/Protrusion/… jpgs,
## no .tres) get a StandardMaterial3D bound on the fly — the same slot
## map materialize_maps uses for .tres generation.
func _assemble_material(dir: String) -> StandardMaterial3D:
	var bound := {}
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
			elif not f.ends_with(".import"):
				var m := Conversions._map_parts(f, dir.get_file())
				var token := str(m.get("token", "")).to_lower()
				if token.begins_with("opacity") or token.begins_with("mask") \
						or token.begins_with("alpha"):
					if not bound.has("_opacity"):
						bound["_opacity"] = p
				else:
					for slot in Conversions.MAP_BINDINGS:
						if token in Conversions.MAP_BINDINGS[slot] \
								and not bound.has(slot):
							bound[slot] = p
							break
			f = da.get_next()
		da.list_dir_end()
	if bound.is_empty():
		return null
	var mat := StandardMaterial3D.new()
	if bound.has("albedo"):
		mat.albedo_texture = _load_tex(bound["albedo"])
	if bound.has("normal"):
		mat.normal_enabled = true
		mat.normal_texture = _load_tex(bound["normal"])
	if bound.has("roughness"):
		mat.roughness_texture = _load_tex(bound["roughness"])
	if bound.has("ao"):
		mat.ao_enabled = true
		mat.ao_texture = _load_tex(bound["ao"])
	if bound.has("height"):
		mat.heightmap_enabled = true
		mat.heightmap_texture = _load_tex(bound["height"])
		mat.heightmap_deep_parallax = true
	if bound.has("metallic"):
		mat.metallic = 1.0
		mat.metallic_texture = _load_tex(bound["metallic"])
	if bound.has("detail"):
		mat.detail_enabled = true
		mat.detail_albedo = _load_tex(bound["detail"])
	_apply_alpha(mat, bound)
	return mat


## Sets that never went through apply_alpha (a bare map folder dropped
## before/without materialize) still deserve transparency: the albedo's
## own alpha wins, else the set's opacity map bakes in — in-memory, the
## fallback writes no files. Same mode rule as Conversions.apply_alpha.
func _apply_alpha(mat: StandardMaterial3D, bound: Dictionary) -> void:
	var img: Image = null
	if bound.has("albedo"):
		var p := str(bound["albedo"])
		img = Image.load_from_file(p if not p.begins_with("res://") \
			else ProjectSettings.globalize_path(p))
	var mask: Image = null
	if bound.has("_opacity"):
		var p := str(bound["_opacity"])
		mask = Image.load_from_file(p if not p.begins_with("res://") \
			else ProjectSettings.globalize_path(p))
	if img != null and img.detect_alpha() == Image.ALPHA_NONE and mask != null:
		Conversions._bake_alpha(img, mask)
		mat.albedo_texture = ImageTexture.create_from_image(img)
		_scissor_or_blend(mat, Conversions._mask_mid_frac(mask))
	elif img != null:
		match img.detect_alpha():
			Image.ALPHA_BIT:
				_scissor_or_blend(mat, 0.0)
			Image.ALPHA_BLEND:
				_scissor_or_blend(mat, Conversions._alpha_mid_frac(img))


## The Conversions.apply_alpha mode rule on the live material: mostly
## binary → scissor cutout (two-sided), graded → blend for glass.
func _scissor_or_blend(mat: StandardMaterial3D, mid_frac: float) -> void:
	if mid_frac < Conversions.ALPHA_BLEND_MIN_FRAC:
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		mat.alpha_scissor_threshold = 0.5
		mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	else:
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA


## Textures bind res://-imported when the scan already ran, raw
## Image.load otherwise — the same dual-path _sky_texture uses.
func _load_tex(path: String) -> Texture2D:
	var p := path if path.begins_with("res://") \
		else ProjectSettings.localize_path(path)
	if ResourceLoader.exists(p):
		var res := ResourceLoader.load(p)
		if res is Texture2D:
			return res
	var img := Image.new()
	if img.load(path) != OK:
		return null
	return ImageTexture.create_from_image(img)


## Node add + owner = one undoable action — the same shape the editor
## uses for its own FileSystem → viewport drops.
func _commit_add(node: Node, parent: Node, action: String,
		global_pos: Variant = null, global_xform: Variant = null) -> void:
	var ur := EditorInterface.get_editor_undo_redo()
	var root := EditorInterface.get_edited_scene_root()
	ur.create_action(action)
	# force_readable_name=true matches the editor's own node creation:
	# repeated drops read as Lantern2/Lantern3, never @Lantern@17.
	ur.add_do_method(parent, "add_child", node, true)
	if global_xform is Transform3D:
		ur.add_do_method(node, "set_global_transform", global_xform)
	elif global_pos != null:
		ur.add_do_method(node, "set_global_position", global_pos)
	ur.add_do_method(self, "_own_tree", node, root)
	ur.add_do_reference(node)
	ur.add_undo_method(parent, "remove_child", node)
	ur.commit_action()


## Ownership recursively — the editor serializes only owned nodes.
## Instanced nodes (scene_file_path) own their children internally:
## re-owning them into the edited scene would flatten the instance
## into loose, individually-selectable nodes.
func _own_tree(node: Node, scene_root: Node) -> void:
	node.owner = scene_root
	if not node.scene_file_path.is_empty():
		return
	for c in node.get_children():
		_own_tree(c, scene_root)


## Material onto a mesh. With a known hit surface only that surface
## takes the override — the triangle hit test carries it through, so a
## multi-material object is painted exactly where the drop landed.
## surface < 0 (no triangle hit — AABB/collider picks — or Shift held)
## means the whole object: every surface override when the mesh has
## surfaces, material_override otherwise.
## surface >= 0 writes only that override slot; -1 writes all of
## them. Callers resolve Shift at drop time — reading the key here
## would sample commit time, wrong for deferred remote downloads.
func _commit_assign(mat: Material, mi: MeshInstance3D, surface: int = -1) -> void:
	var ur := EditorInterface.get_editor_undo_redo()
	var count := mi.get_surface_override_material_count()
	var mat_name := mat.resource_name if not mat.resource_name.is_empty() \
		else "Material"
	ur.create_action("Assign %s" % mat_name)
	if surface >= 0 and surface < count:
		ur.add_do_method(mi, "set_surface_override_material", surface, mat)
		ur.add_undo_method(mi, "set_surface_override_material", surface,
			mi.get_surface_override_material(surface))
	elif count > 0:
		for i in count:
			ur.add_do_method(mi, "set_surface_override_material", i, mat)
			ur.add_undo_method(mi, "set_surface_override_material", i,
				mi.get_surface_override_material(i))
	else:
		ur.add_do_property(mi, "material_override", mat)
		ur.add_undo_property(mi, "material_override", mi.material_override)
	ur.commit_action()


## HDRI → scene sky: decode once, measure for auto-exposure, then the
## shared sky commit. The texture builds from the same decode — a
## second read of a 2K EXR is the cost this ordering avoids.
func _commit_hdri(path: String) -> void:
	var img := _decode_sky_image(path)
	var tex: Texture2D = null
	if img != null:
		tex = _sky_texture_from_image(img)
	elif ResourceLoader.exists(path):
		# Undecodable payload — the imported resource is the fallback,
		# same as _sky_texture's tail.
		var res := ResourceLoader.load(path)
		if res is Texture2D:
			tex = res
	if tex == null:
		push_warning("A2G drop: can't load %s as a texture." % path.get_file())
		return
	var psm := PanoramaSkyMaterial.new()
	psm.panorama = tex
	_commit_sky_material(psm, img, "Set HDRI sky")


## A downloaded Sky resource (ambientCG ships hdris as a ready-made
## <asset>_2K.tres) → scene sky. The material is reused as-is — it
## already references the imported panorama, so nothing decodes and
## no image copy ever embeds into the saved scene.
func _commit_sky_resource(path: String) -> void:
	var p := path if path.begins_with("res://") \
		else ProjectSettings.localize_path(path)
	var res := ResourceLoader.load(p)
	if not res is Sky:
		return
	var sm: Material = (res as Sky).sky_material
	if sm == null:
		return
	# The measurement reads the imported texture back — lossless HDR
	# imports keep the float values the raw decode would have.
	var img: Image = null
	var psm := sm as PanoramaSkyMaterial
	if psm != null and psm.panorama != null:
		img = psm.panorama.get_image()
	_commit_sky_material(sm, img, "Set sky")


## Sky material → scene sky: an existing WorldEnvironment keeps its
## Environment (only the sky/material swaps, plus background_mode if
## it isn't SKY); without one a full WorldEnvironment+Environment+Sky
## is added — both as one undoable action. Auto-exposure rides in the
## same action when the switch is on and [param img] measured: the
## preview stage's sky_energy export when the target env lives in the
## stage (its setter propagates and the panel's slider shows it —
## writing the env directly would kip back at the next export touch),
## the env's background_energy_multiplier otherwise.
func _commit_sky_material(sky_mat: Material, img: Image, action: String) -> void:
	var root := EditorInterface.get_edited_scene_root()
	if root == null:
		return
	var auto := hdri_auto_exposure() and img != null
	var energy := _sky_energy_norm(img) if auto else 1.0
	var ur := EditorInterface.get_editor_undo_redo()
	ur.create_action(action)
	var we := _find_world_env(root)
	# Null only when no WorldEnvironment exists yet — the created one
	# is parentless at build time, which reads as foreign either way;
	# the real stage always ships its own, so this is exact in practice.
	var stage := _preview_stage_of(we) if we != null else null
	if we == null:
		var sky := Sky.new()
		sky.sky_material = sky_mat
		var env := Environment.new()
		env.sky = sky
		env.background_mode = Environment.BG_SKY
		env.tonemap_mode = Environment.TONE_MAPPER_AGX
		if auto:
			env.background_energy_multiplier = energy
		we = WorldEnvironment.new()
		we.name = "WorldEnvironment"
		we.environment = env
		ur.add_do_method(root, "add_child", we)
		ur.add_do_method(self, "_own_tree", we, root)
		ur.add_do_reference(we)
		ur.add_undo_method(root, "remove_child", we)
	else:
		var env := we.environment
		if env == null:
			var sky := Sky.new()
			sky.sky_material = sky_mat
			env = Environment.new()
			env.sky = sky
			env.background_mode = Environment.BG_SKY
			env.tonemap_mode = Environment.TONE_MAPPER_AGX
			if auto:
				env.background_energy_multiplier = energy
			ur.add_do_property(we, "environment", env)
			ur.add_do_reference(env)
			ur.add_undo_property(we, "environment", null)
		else:
			var sky := env.sky
			if sky == null:
				sky = Sky.new()
				sky.sky_material = sky_mat
				ur.add_do_property(env, "sky", sky)
				ur.add_do_reference(sky)
				ur.add_undo_property(env, "sky", null)
			else:
				ur.add_do_property(sky, "sky_material", sky_mat)
				ur.add_do_reference(sky_mat)
				ur.add_undo_property(sky, "sky_material", sky.sky_material)
			if stage != null:
				# Dropping a sky means seeing it — the checkbox the
				# user unchecked for the previous look stays honest
				# through the undo instead of hiding the fresh drop.
				if not bool(stage.get(&"activate_sky")):
					ur.add_do_property(stage, &"activate_sky", true)
					ur.add_undo_property(stage, &"activate_sky", false)
				if auto:
					ur.add_do_property(stage, &"sky_energy", energy)
					ur.add_undo_property(stage, &"sky_energy",
						stage.get(&"sky_energy"))
			elif env.background_mode != Environment.BG_SKY:
				ur.add_do_property(env, "background_mode", Environment.BG_SKY)
				ur.add_undo_property(env, "background_mode", env.background_mode)
			if auto and stage == null:
				ur.add_do_property(env, "background_energy_multiplier", energy)
				ur.add_undo_property(env, "background_energy_multiplier",
					env.background_energy_multiplier)
	# Sun sync rides the same action. Stage: rotate the stage's own
	# Sun onto the panorama's disc — eager basis, property-undo, so
	# the previous rotation restores exactly (diffuse skies fall back
	# to home inside _sun_basis_for). Foreign scenes: an existing
	# directional light is the scene's sun and realigns to the disc;
	# with none, one is added — IBL alone cannot cast shadows.
	if img != null and hdri_sun_sync():
		if stage != null:
			var sun := stage.get_node_or_null(^"Sun") as Node3D
			if sun != null and stage.has_method("_sun_basis_for"):
				var target: Basis = stage.call("_sun_basis_for", img)
				if target != sun.basis:
					ur.add_do_property(sun, "basis", target)
					ur.add_undo_property(sun, "basis", sun.basis)
		else:
			var dir := _sky_sun_direction(img)
			if dir != Vector3.ZERO:
				var up := Vector3.FORWARD if absf(dir.y) > 0.99 \
					else Vector3.UP
				# Emission runs along the light's -Z, photons travel
				# sun→scene.
				var b := Basis.looking_at(-dir, up)
				var sun := _find_directional(root)
				if sun != null:
					# The scene's own light IS its sun — a dropped sky
					# realigns it, undo brings the authored angle back.
					if sun.basis != b:
						ur.add_do_property(sun, "basis", b)
						ur.add_undo_property(sun, "basis", sun.basis)
				else:
					# IBL cannot shadow — the documented pairing adds
					# the missing sun.
					sun = DirectionalLight3D.new()
					sun.name = "Sun"
					sun.shadow_enabled = true
					sun.basis = b
					ur.add_do_method(root, "add_child", sun)
					ur.add_do_method(self, "_own_tree", sun, root)
					ur.add_do_reference(sun)
					ur.add_undo_method(root, "remove_child", sun)
	ur.commit_action()
	if auto and energy < 0.999:
		print("A2G: sky auto-exposed to energy %.2f (measured mean luminance %.2f) — toggle in ⋮ › Auto-expose dropped skies"
			% [energy, _sky_mean_luminance(img)])


## The preview-stage instance owning a WorldEnvironment, null when
## the env belongs to the scene itself. Both forms carry the scene
## path: the open preview tab IS the scene, the injected copy its
## instance.
func _preview_stage_of(we: WorldEnvironment) -> Node:
	var p: Node = we.get_parent()
	while p != null:
		if p.scene_file_path == PREVIEW_SCENE_PATH:
			return p
		p = p.get_parent()
	return null


func _find_directional(root: Node) -> DirectionalLight3D:
	for c in root.find_children("*", "DirectionalLight3D", true, false):
		return c
	return null


func _find_world_env(root: Node) -> WorldEnvironment:
	if root is WorldEnvironment:
		return root
	for c in root.find_children("*", "WorldEnvironment", true, false):
		return c
	return null


# MARK: files & resources

## The first file of a wanted kind inside a download dir — res:// paths
## preferred (the editor's importer works on them), absolute paths as
## fallback so a download that hasn't been scanned yet still places.
func _scan_for(dir: String, exts: Array) -> String:
	var found := {}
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
			else:
				var ext := f.get_extension().to_lower()
				if ext in exts and not f.ends_with(".part"):
					found[p] = ext
			f = da.get_next()
		da.list_dir_end()
	for ext in exts:
		for p in found:
			if found[p] == ext and p.begins_with("res://"):
				return p
		for p in found:
			if found[p] == ext:
				return p
	return ""


func _scan_material(dir: String) -> Material:
	var file := _scan_for(dir, MAT_EXTS)
	return null if file.is_empty() else _load_material(file)


func _load_material(path: String) -> Material:
	var p := path if path.begins_with("res://") \
		else ProjectSettings.localize_path(path)
	var res := ResourceLoader.load(p)
	return res if res is Material else null


func _is_material_file(path: String) -> bool:
	if not _mat_cache.has(path):
		_mat_cache[path] = ResourceLoader.load(path) is Material
	return _mat_cache[path]


## Cached like the material probe — _drop_kind re-asks on every drag
## frame, and the ResourceLoader cache makes the repeat cheap.
func _is_sky_file(path: String) -> bool:
	if not _sky_cache.has(path):
		_sky_cache[path] = ResourceLoader.load(path) is Sky
	return _sky_cache[path]


## Raw-decode a panorama file — null when the payload won't decode.
## The commit measures and builds its texture from this one decode.
## Raw decode FIRST is deliberate: the importer's default preset
## VRAM-compresses panoramas into low-quality BC6H — banding +
## clipped highlights, the JPEG look. A fresh .hdr/.exr decode keeps
## the full float range the sky needs for IBL.
static func _decode_sky_image(path: String) -> Image:
	var fs := path if not path.begins_with("res://") \
		else ProjectSettings.globalize_path(path)
	var img := Image.new()
	if img.load(fs) == OK:
		return img
	return null


## Renderer-adaptive texture from an already-decoded panorama.
## Forward+/Mobile want the real HDR floats; the Compatibility
## renderer has no HDR pipeline (the sky path expects sRGB LDR —
## issue #83788), so there the HDR is tonemapped + sRGB-encoded to
## LDR first. That reproduces the provider's preview look instead of
## dark mids + clipped sky.
static func _sky_texture_from_image(img: Image) -> Texture2D:
	if RenderingServer.get_current_rendering_method() \
			== "gl_compatibility":
		return _compat_sky_tex(img)
	return ImageTexture.create_from_image(img)


## Path wrapper over decode + build — the imported resource is the
## fallback only (a payload Image can't decode but an older import
## can).
static func _sky_texture(path: String) -> Texture2D:
	var img := _decode_sky_image(path)
	if img != null:
		return _sky_texture_from_image(img)
	if ResourceLoader.exists(path):
		var res := ResourceLoader.load(path)
		if res is Texture2D:
			return res
	return null


## The shared 64×32 RGBF probe every panorama statistic derives
## from. Downscale by repeated halving first — a straight bilinear
## resize samples sparsely at these ratios and loses the sun disc's
## energy, while bilinear at 2:1 is a close box filter.
static func _sky_probe(img: Image) -> Image:
	var small := img.duplicate() as Image
	if small == null:
		return null
	# Imported panoramas come back BC-compressed (BC6H for HDR) —
	# convert/resize reject compressed formats and the measurement
	# would silently read garbage.
	if small.is_compressed():
		small.decompress()
	small.convert(Image.FORMAT_RGBF)
	var halvings := 0
	while small.get_width() > 128 and halvings < 6:
		small.resize(maxi(small.get_width() / 2, 1),
			maxi(small.get_height() / 2, 1), Image.INTERPOLATE_BILINEAR)
		halvings += 1
	if small.get_width() != 64 or small.get_height() != 32:
		small.resize(64, 32, Image.INTERPOLATE_BILINEAR)
	return small


## The diffuse-lighting mean luminance of an equirect panorama —
## what the sky's IBL actually pumps into the scene. Rows are
## sin(θ)-weighted: the projection compresses the poles, but solid
## angle is what diffuse convolution integrates.
static func _sky_mean_luminance(img: Image) -> float:
	var small := _sky_probe(img)
	if small == null:
		return 0.0
	var sum := 0.0
	var wsum := 0.0
	for y in 32:
		var w := sin((float(y) + 0.5) / 32.0 * PI)
		for x in 64:
			var c := small.get_pixel(x, y)
			sum += (c.r * 0.2126 + c.g * 0.7152 + c.b * 0.0722) * w
		wsum += w * 64.0
	return sum / maxf(wsum, 0.0001)


## Peak-to-mean ratio a panorama must show before its brightest
## cluster counts as a sun disc. Sunny skies measure ~6.5 on the
## downsized probe image (downsampling smears the disc, the raw
## ratio is far higher); overcast and indoor skies stay diffuse.
const SUN_PEAK_RATIO := 4.0


## Direction towards the dominant light source in a panorama —
## the sun disc when there is one. The brightest cluster is found
## on the same downsized probe the luminance measurement uses,
## then centroided luminance-weighted (x circular, the panorama
## wraps). Returns Vector3.ZERO for diffuse skies without a peak
## — normalized directions never are. Pixel→direction uses the
## equirect inverse (v=0 zenith, u=0.5 towards +Z); azimuth
## handedness verified against the rendered sky.
static func _sky_sun_direction(img: Image) -> Vector3:
	var small := _sky_probe(img)
	if small == null:
		return Vector3.ZERO
	var peak := 0.0
	var mean := 0.0
	var lums: PackedFloat32Array = PackedFloat32Array()
	lums.resize(64 * 32)
	for y in 32:
		for x in 64:
			var c := small.get_pixel(x, y)
			var lum: float = c.r * 0.2126 + c.g * 0.7152 + c.b * 0.0722
			lums[y * 64 + x] = lum
			mean += lum
			peak = maxf(peak, lum)
	mean /= 64.0 * 32.0
	if peak < mean * SUN_PEAK_RATIO:
		return Vector3.ZERO
	# Centroid the sun cluster — pixels clearly above the diffuse
	# level, weighted by their excess. X is circular: a sun at the
	# wrap edge must not smear across the whole panorama.
	var floor_lum := mean * 2.0
	var wsum := 0.0
	var sin_x := 0.0
	var cos_x := 0.0
	var sum_y := 0.0
	for y in 32:
		for x in 64:
			var w := maxf(lums[y * 64 + x] - floor_lum, 0.0)
			if w <= 0.0:
				continue
			wsum += w
			var a := (float(x) + 0.5) / 64.0 * TAU
			sin_x += sin(a) * w
			cos_x += cos(a) * w
			sum_y += y * w
	if wsum <= 0.0:
		return Vector3.ZERO
	# a = (x+0.5)/64·TAU per pixel center and theta = a − π collapse
	# the pixel units out — the circular-mean angle converts directly.
	var theta := atan2(sin_x, cos_x) - PI
	var cy := sum_y / wsum
	var phi := (cy + 0.5) / 32.0 * PI
	return Vector3(sin(phi) * sin(theta), cos(phi),
		sin(phi) * cos(theta)).normalized()


## The exposure-compensated energy for a dropped sky — see
## SKY_EXPOSURE_TARGET. Attenuate-only: dark skies keep 1.0 rather
## than being amplified past their authored energy.
static func _sky_energy_norm(img: Image) -> float:
	return clampf(SKY_EXPOSURE_TARGET / maxf(_sky_mean_luminance(img), 0.0001),
		SKY_ENERGY_MIN, 1.0)


## The A2G menu's auto-exposure switch — default on.
static func hdri_auto_exposure() -> bool:
	var es := EditorInterface.get_editor_settings()
	if es and es.has_setting(SETTING_HDRI_AUTO):
		return bool(es.get_setting(SETTING_HDRI_AUTO))
	return true


static func hdri_sun_sync() -> bool:
	var es := EditorInterface.get_editor_settings()
	if es and es.has_setting(SETTING_HDRI_SUN):
		return bool(es.get_setting(SETTING_HDRI_SUN))
	return true


## Half-res tonemap bake for gl_compatibility — the sky is
## low-frequency, half size is invisible in practice and keeps the
## per-pixel curve pass around a second for a 2K source. Works on a
## duplicate: convert/resize mutate in place, and the caller's image
## is the auto-exposure measurement input — it must survive intact.
static func _compat_sky_tex(src: Image) -> Texture2D:
	var img := src.duplicate() as Image
	if img.is_compressed():
		img.decompress()
	img.convert(Image.FORMAT_RGBF)
	img.resize(img.get_width() / 2, img.get_height() / 2)
	var px: PackedFloat32Array = img.get_data().to_float32_array()
	var out := PackedByteArray()
	out.resize(px.size())
	for i in px.size():
		out[i] = int(clampf(_srgb(_aces(px[i])) * 255.0 + 0.5, 0, 255))
	var ldr := Image.create_from_data(img.get_width(), img.get_height(),
		false, Image.FORMAT_RGB8, out)
	return ImageTexture.create_from_image(ldr)


## Narkowicz ACES approx — soft highlight shoulder, keeps the sun
## from clamping while mids stay open.
static func _aces(x: float) -> float:
	return clampf((x * (2.51 * x + 0.03)) \
		/ (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0)


static func _srgb(v: float) -> float:
	return pow(maxf(v, 0.0), 1.0 / 2.2)


# MARK: host discovery — editor internals, duck-typed on purpose

## The 3D viewport's input surface: in Godot 4.7 a full-rect Control
## SIBLING of the SubViewportContainer (not an ancestor of the
## SubViewport), wired to the editor's _sinput via gui_input — the
## connection list is the reliable tell.
static func find_3d_surface() -> Control:
	var vp := EditorInterface.get_editor_viewport_3d(0)
	if vp == null:
		return null
	var container := vp.get_parent() as Control
	var host := container.get_parent() as Control if container else null
	if host == null:
		return null
	for c in host.get_children():
		var cc := c as Control
		if cc != null and cc != container \
				and not cc.get_signal_connection_list(&"gui_input").is_empty():
			return cc
	return null


## The FileSystem dock's file list — a Tree in details view, an
## ItemList in grid view. A remote drop there starts the provider
## download so the asset lands under A2G/<provider>; anything
## else declines and the native file drop runs.
func _find_fs_target() -> Control:
	var dock := EditorInterface.get_file_system_dock()
	if dock == null:
		return null
	for t in dock.find_children("*", "Tree", true, false):
		return t
	for l in dock.find_children("*", "ItemList", true, false):
		return l
	return null


func _exit_tree() -> void:
	_clear_ghost()
