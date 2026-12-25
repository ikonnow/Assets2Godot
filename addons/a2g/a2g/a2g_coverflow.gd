@tool
extends Node3D
## CoverFlow for materials — shader balls arranged like the classic
## album flow, but in 3D: the active ball large at the front center,
## the rest cascading back on both sides with shrinking scale. Each
## ball sits on a dark pedestal disc — the pedestal carries the
## coverflow "angled card" read that a bare sphere cannot show.
##
## v0: static arrangement driven by the active_index export, content
## scanned once from real materials on disk (roots + their instance
## families grouped adjacently). Interaction/animation comes next.

const A2GPaths = preload("res://addons/a2g/a2g/a2g_paths.gd")
const MatInst := preload("res://addons/a2g/a2g/a2g_material_instances.gd")

## Scan root for material files — instance families grouped.
@export var scan_root := A2GPaths.download_root().path_join("ambientcg/materials"):
	set(v):
		scan_root = v
		_rebuild()
## How many flow items at most.
@export_range(3, 21, 2) var max_items := 9:
	set(v):
		max_items = v
		_rebuild()
## The front-center item. Setter re-arranges without rebuilding.
@export var active_index := 0:
	set(v):
		active_index = clampi(v, 0, maxi(0, _items.size() - 1))
		_arrange()

## Side spacing compressed per cascade step.
const X_STEP := 1.35
## Depth pushed back per step.
const Z_STEP := 0.62
## Scale decay per step.
const SCALE_STEP := 0.86
## Pedestal yaw per side step — the angled-card read.
const YAW_STEP := 48.0
const BALL_R := 0.55

## [{path, material}] in flow order — families adjacent.
var _items: Array = []
var _balls: Array = []


func _ready() -> void:
	_rebuild()


## Scan → group families → cap to max_items with the richest family
## kept near the center. Roots sort alphabetically; instances slot
## right behind their root so variants read as a group.
func _scan() -> Array:
	if not DirAccess.dir_exists_absolute(scan_root):
		return []
	var roots: Array = []
	for type_dir in DirAccess.get_directories_at(scan_root):
		var dir := scan_root.path_join(type_dir)
		for f in DirAccess.get_files_at(dir):
			var p := dir.path_join(f)
			if MatInst.is_material_file(p) and not MatInst.is_instance_path(p):
				roots.append(p)
	roots.sort()
	# Family expansion: [root, inst.2, inst.3, …] per root, flat.
	var grouped: Array = []
	for r in roots:
		var fam := [r]
		var n := 2
		while true:
			var ipath: String = r.get_base_dir().path_join(
				MatInst.instance_name_for(r, n))
			if FileAccess.file_exists(ipath):
				fam.append(ipath)
				n += 1
			else:
				break
		grouped.append(fam)
	# Richest family first (most members), then the rest alphabetically.
	grouped.sort_custom(func(a, b): return a.size() > b.size())
	var out: Array = []
	for fam in grouped:
		for path in fam:
			out.append(path)
	return out.slice(0, max_items)


func _rebuild() -> void:
	if not is_inside_tree():
		return
	for b in _balls:
		if is_instance_valid(b):
			b.queue_free()
	_balls.clear()
	_items.clear()
	var mats: Array = []
	for path in _scan():
		var res: Variant = ResourceLoader.load(path)
		if res is Material:
			mats.append({"path": path, "material": res})
	if mats.is_empty():
		return
	_items = mats
	for i in mats.size():
		_balls.append(_make_ball(mats[i]["material"], mats[i]["path"]))
	active_index = clampi(active_index, 0, _items.size() - 1)
	_arrange()


## Ball + pedestal as one assembly. The pedestal is a low cylinder in
## dark neutral — its yaw is what sells the flow angle, since the
## sphere's own rotation is texture-only.
func _make_ball(mat: Material, path: String) -> Node3D:
	var holder := Node3D.new()
	holder.name = "Flow_" + path.get_file().get_basename()
	var ball := MeshInstance3D.new()
	var sphere := SphereMesh.new()
	sphere.radius = BALL_R
	sphere.height = BALL_R * 2.0
	sphere.radial_segments = 48
	sphere.rings = 24
	ball.mesh = sphere
	ball.material_override = mat
	ball.position = Vector3(0, BALL_R + 0.18, 0)
	holder.add_child(ball)
	var ped := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = BALL_R * 1.15
	cyl.bottom_radius = BALL_R * 1.3
	cyl.height = 0.14
	ped.mesh = cyl
	var pm := StandardMaterial3D.new()
	pm.albedo_color = Color(0.16, 0.16, 0.17)
	pm.roughness = 0.35
	pm.metallic = 0.6
	ped.material_override = pm
	ped.position = Vector3(0, 0.07, 0)
	holder.add_child(ped)
	# Ownerless on purpose: the balls are regenerated per scan, never
	# serialized into the .tscn — same transience rule as the provider
	# stage's populated columns.
	add_child(holder)
	return holder


## CoverFlow formation: active large at front center; side items step
## out compressed, push back, shrink, and yaw away from center —
## right side positive yaw, left mirrored.
func _arrange() -> void:
	if _balls.is_empty():
		return
	for i in _balls.size():
		var h: Node3D = _balls[i]
		var off: int = i - active_index
		var side := signi(off)
		var step := absi(off)
		var x: float = side * X_STEP * (float(step) * 0.92 + 0.08 * step * step)
		var z: float = -Z_STEP * step
		var s: float = pow(SCALE_STEP, step)
		var yaw: float = side * minf(YAW_STEP * step, 70.0)
		if off == 0:
			x = 0.0
			z = 0.35
			s = 1.0
			yaw = 0.0
		h.position = Vector3(x, 0, z)
		h.rotation_degrees = Vector3(0, yaw, 0)
		h.scale = Vector3.ONE * s
		h.visible = step <= 4
