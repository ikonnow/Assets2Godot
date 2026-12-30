@tool
extends Control
## The variation switcher for a material family. Two layouts:
##
## ARC mode (cards, exclude_active): the flanks orbit the shaderball
## like coverflow around a sphere — positioned on the bottom arc of an
## imaginary circle hugging the card's material preview, nearest neighbors
## low at the bottom-center seam, outer ones rising along the curve with
## graduated size. The active variation is the card itself, so the row
## never carries it. Dots PERSIST across rebuilds: when the pick moves,
## each flank tweens along the arc to its new slot — real object constancy,
## you watch the clicked variation leave the arc and the others slide up.
## New arrivals fade in, a soft glow pulse answers the pick change.
##
## ROW mode (details popups): a plain left-aligned horizontal row at
## DETAILS_DOT_SIZE, the active member included with its glow.
##
## Every dot drags its own variation as a FileSystem-dock "files" payload.

const MatInst = preload("res://addons/a2g/a2g/a2g_material_instances.gd")
const MatPrev = preload("res://addons/a2g/a2g/a2g_material_previews.gd")

## Emitted after one of this switcher's own dots successfully requests a
## pick change. Details popups use this as a direct local fallback: the
## global listener bus is still the canonical cross-surface propagation,
## but a popup must never depend on it for clicks inside its own row.
signal variation_activated(root_path: String, member_path: String)

const DOT_SIZE := 48.0
const DETAILS_DOT_SIZE := 44.0
const STRIP_HEIGHT := 78.0
const STRIP_BOTTOM := 14.0
## Orbit geometry: a LYING ring around the shaderball — planets floating
## around their planet. The ellipse is wide and shallow (the perspective
## squash of a ring seen from slightly above); depth scales the flanks:
## front low and big because near, sides rising and smaller toward the
## ball's back. Spread is the orbit angle per flank step.
const ORBIT_RX := 0.40
const ORBIT_RY := 30.0
const ORBIT_SPREAD_DEG := 42.0

var dot_size := DOT_SIZE
var left_aligned := false
var max_visible := 3
var exclude_active := false

var _root := ""
## Late-bound family resolver for catalog cards that predate their download.
var _root_resolver := Callable()
## member path -> DotButton, persistent across rebuilds in arc mode.
var _dots := {}
var _listener := Callable()
var _preview_listener := Callable()
var _last_active := ""
var _ball_glow: TextureRect = null
var _card_thumbs: Node = null
## Active path whose current variation render already reached this card.
## Rebuilds must not re-pay the material-signature cost for a stable image;
## the dirty-preview hub force-refreshes it when content actually changes.
var _active_card_rendered := ""


class DotButton:
	extends Button
	const DRAG_PREVIEW_SIZE := 40.0
	var member_path := ""

	func drag_payload() -> Variant:
		if member_path == "" or not FileAccess.file_exists(member_path):
			return null
		return {"type": "files", "files": [member_path]}

	func _get_drag_data(_pos: Vector2) -> Variant:
		var data: Variant = drag_payload()
		if data == null:
			return null
		var tex: Texture2D = null
		if get_child_count() >= 2:
			tex = (get_child(1) as TextureRect).texture
		if tex != null and get_viewport() != null and get_viewport().gui_is_dragging():
			var preview := Control.new()
			var tr := TextureRect.new()
			tr.texture = tex
			tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			var edscale := EditorInterface.get_editor_scale()
			tr.custom_minimum_size = Vector2.ONE * DRAG_PREVIEW_SIZE * edscale
			preview.add_child(tr)
			tr.position = -Vector2.ONE * DRAG_PREVIEW_SIZE * 0.5 * edscale
			set_drag_preview(preview)
		return data


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	# Bottom-wide strip inside the card's ThumbClip; in container layouts
	# (details) the parent governs the rect instead.
	anchor_left = 0.0
	anchor_right = 1.0
	anchor_top = 1.0
	anchor_bottom = 1.0
	offset_left = 0.0
	offset_right = 0.0
	offset_top = -STRIP_HEIGHT * EditorInterface.get_editor_scale()
	offset_bottom = -STRIP_BOTTOM * EditorInterface.get_editor_scale()
	if not resized.is_connected(_on_resized):
		resized.connect(_on_resized)
	_listen()
	_rebuild()


func setup(root_path: String) -> void:
	_root = root_path
	_root_resolver = Callable()
	if root_path == "":
		visible = false
		for c in get_children():
			remove_child(c)
			c.queue_free()
		_dots.clear()
		_active_card_rendered = ""
		return
	if is_node_ready():
		_listen()
		_rebuild()


## Resolve the family root when it is needed, not when the card is built:
## provider catalog cards usually exist before the download they represent.
## The filesystem scan after the download then grows the hidden switcher on
## the same card instead of requiring a search or plugin reload recreation.
func setup_root_resolver(cb: Callable) -> void:
	_root_resolver = cb
	_root = ""
	if is_node_ready():
		_listen()
		_rebuild()


func _resolve_root() -> void:
	if not _root_resolver.is_valid():
		return
	var resolved := str(_root_resolver.call())
	if resolved != "" and resolved != _root:
		_root = resolved
		_last_active = ""
		_active_card_rendered = ""


func _exit_tree() -> void:
	if _listener.is_valid():
		MatInst.remove_listener(_listener)
	if _preview_listener.is_valid():
		var mat_hub := MatPrev.existing_hub()
		if mat_hub != null and mat_hub.material_preview_dirty.is_connected(_preview_listener):
			mat_hub.material_preview_dirty.disconnect(_preview_listener)
	if _card_thumbs != null and is_instance_valid(_card_thumbs) \
			and _card_thumbs.rendered.is_connected(_on_card_variation_rendered):
		_card_thumbs.rendered.disconnect(_on_card_variation_rendered)


func _listen() -> void:
	if _listener.is_valid():
		return
	_listener = func(changed_root: String):
		# A dormant catalog-card switcher has no root yet. Resolve before
		# comparing — creation of the first instance is exactly the event
		# that makes the late-bound family knowable.
		_resolve_root()
		if changed_root == _root:
			_rebuild()
	MatInst.add_listener(_listener)
	var efs := EditorInterface.get_resource_filesystem()
	if efs != null and not efs.filesystem_changed.is_connected(_on_fs_changed):
		efs.filesystem_changed.connect(_on_fs_changed)
	_preview_listener = func(path: String, _material: Material):
		# One edit notification refreshes every representation of that member.
		# Native edited-resource previews hash the live resource version, so a
		# repeat call after an inspector edit regenerates instead of serving
		# the old path-keyed file thumbnail.
		if _dots.has(path):
			_queue_member_preview(path)
		if exclude_active and path == MatInst.active_for(_root):
			_render_active_card(path, true)
	var mat_hub := MatPrev.hub()
	if mat_hub != null and not mat_hub.material_preview_dirty.is_connected(_preview_listener):
		mat_hub.material_preview_dirty.connect(_preview_listener)


func _on_resized() -> void:
	# the layout settled — geometry depends on our rect, so recompute it.
	# persistence makes this a gentle slide, never a recreation flicker.
	if visible and not _root.is_empty() and is_inside_tree():
		_rebuild()


func _on_fs_changed() -> void:
	if is_instance_valid(self):
		_rebuild()


func _rebuild() -> void:
	if not is_inside_tree():
		return
	_resolve_root()
	if _root == "":
		custom_minimum_size.x = 0.0
		visible = false
		return
	var family := MatInst.family_of(_root)
	visible = family.size() >= 2
	if not visible:
		custom_minimum_size.x = 0.0
		for c in get_children():
			remove_child(c)
			c.queue_free()
		_dots.clear()
		if _ball_glow != null and is_instance_valid(_ball_glow):
			_ball_glow.queue_free()
			_ball_glow = null
		return
	if exclude_active:
		_rebuild_arc(family)
	else:
		_rebuild_row(family)


## The arc layout: flanks orbit the shaderball bottom. Positions on the
## circle centered above the strip — signed step k lands at angle
## k*spread off the bottom point, so nearer flanks sit low by the seam
## and outer ones rise along the curve, shrinking with distance.
func _rebuild_arc(family: PackedStringArray) -> void:
	var active := MatInst.active_for(_root)
	var active_idx := maxi(family.find(active), 0)
	var idxs: Array[int] = []
	var step := 1
	while idxs.size() < 4 and step <= 2 and (active_idx - step >= 0 or active_idx + step < family.size()):
		if active_idx - step >= 0 and idxs.size() < 4:
			idxs.push_front(active_idx - step)
		if active_idx + step < family.size() and idxs.size() < 4:
			idxs.append(active_idx + step)
		step += 1
	var edscale: float = EditorInterface.get_editor_scale()
	var w := size.x
	if w <= 0.0:
		w = 200.0 * edscale
	# the ring's center sits inside the ball, above the strip; the front
	# of the ring dips to the strip's bottom where the nearest flank sits
	var rx := w * ORBIT_RX
	var ry := ORBIT_RY * edscale
	var center := Vector2(w / 2.0, size.y - 12.0 * edscale - ry)
	var px := dot_size * edscale
	var placed: Array = []
	for i in idxs:
		var path: String = family[i]
		var k := i - active_idx
		var theta := deg_to_rad(ORBIT_SPREAD_DEG * k)
		# depth 0 = front (nearest, biggest), 1 = back — the ring's whole
		# perspective story told by one cosine
		var depth := (1.0 - cos(theta)) / 2.0
		var pos := Vector2(
			center.x + sin(theta) * rx - px / 2.0,
			center.y + cos(theta) * ry - px / 2.0)
		var rest: float = lerpf(1.0, 0.55, depth)
		var alpha: float = lerpf(0.95, 0.6, depth)
		var b: Button = _dots.get(path)
		if b == null or not is_instance_valid(b):
			b = _make_dot(path, false, rest)
			add_child(b)
			b.position = pos
			b.scale = Vector2.ONE * rest * 0.5
			b.modulate.a = 0.0
			var tin := b.create_tween().set_parallel(true)
			tin.tween_property(b, "scale", Vector2.ONE * rest, 0.22).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
			tin.tween_property(b, "modulate:a", alpha, 0.22)
		else:
			var tw := b.create_tween().set_parallel(true)
			tw.tween_property(b, "position", pos, 0.25).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
			tw.tween_property(b, "scale", Vector2.ONE * rest, 0.25).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
			tw.tween_property(b, "modulate:a", alpha, 0.25)
		b.set_meta("rest_scale", rest)
		_queue_member_preview(path)
		placed.append([depth, path])
	# z-order follows depth: back flanks first, the front ones on top —
	# nearer planets occlude farther ones where the ring crosses itself
	placed.sort()
	var z := 0
	# Canvas drawing is child-order dependent: later children paint on top.
	# Feed the ring from back to front so the lowest/nearest planet is the
	# topmost one where flanks overlap.
	for pi in range(placed.size() - 1, -1, -1):
		var bz: Button = _dots.get(placed[pi][1])
		if bz != null and is_instance_valid(bz):
			move_child(bz, z)
			z += 1
	_flash_ball(active)
	_render_active_card(active)
	var keep: Array = []
	for i in idxs:
		keep.append(family[i])
	# departed members leave; the rest slide — never a hard vanish
	for path in _dots.keys():
		if path not in keep:
			var b: Button = _dots[path]
			_dots.erase(path)
			if is_instance_valid(b):
				remove_child(b)
				b.queue_free()
	_last_active = active


func _rebuild_row(family: PackedStringArray) -> void:
	for path in _dots.keys():
		var b: Button = _dots[path]
		_dots.erase(path)
		if is_instance_valid(b):
			remove_child(b)
			b.queue_free()
	var active := MatInst.active_for(_root)
	var active_idx := maxi(family.find(active), 0)
	var window := MatInst.window3(family.size(), active_idx, max_visible)
	var edscale: float = EditorInterface.get_editor_scale()
	var px := dot_size * edscale
	var gap := 8.0 * edscale
	var x := 0.0
	custom_minimum_size.y = px
	for i in range(window[0], window[0] + window[1]):
		var b := _make_dot(family[i], i == active_idx, 1.0)
		add_child(b)
		_queue_member_preview(family[i])
		b.position = Vector2(x, 0)
		x += px + gap
	# Row mode is used inside container layouts (details popups): publish the
	# exact width of the visible dots so a trailing action can occupy the next
	# variation slot instead of being pushed to the far end of the panel.
	custom_minimum_size.x = maxf(0.0, x - gap)
	_last_active = active


## Front planets live in the strip, far-side ones in the clip behind
## the thumbnail (index 0 — the ball glow shares that layer, fine: it is
## a flash, not a state). The strip rect inside the clip converts between
## the two coordinate frames.
func _orbit_layer(b: Button, behind: bool, strip_pos: Vector2) -> void:
	var clip := get_parent()
	if clip == null:
		return
	if behind and b.get_parent() == self:
		remove_child(b)
		clip.add_child(b)
		clip.move_child(b, 0)
		b.position = position + strip_pos
	elif behind and b.get_parent() == clip:
		b.position = position + strip_pos
	elif not behind and b.get_parent() == clip:
		clip.remove_child(b)
		add_child(b)
		b.position = strip_pos


## The ball flash: a sibling overlay in the ThumbClip wearing the exact
## same radial gradient as the dot glows, centered on the shaderball.
## On a real pick change it pops from small to full and fades — a pulse
## of possession, not a permanent state: the ball IS the active one.
func _flash_ball(active: String) -> void:
	if exclude_active == false or active == _last_active or _last_active == "":
		_last_active = active
		return
	_last_active = active
	if _ball_glow == null or not is_instance_valid(_ball_glow):
		var clip := get_parent()
		if clip == null:
			return
		_ball_glow = TextureRect.new()
		_ball_glow.texture = _glow_texture()
		_ball_glow.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_ball_glow.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_ball_glow.stretch_mode = TextureRect.STRETCH_SCALE
		clip.add_child(_ball_glow)
		clip.move_child(_ball_glow, 0)
	var clip_size: Vector2 = get_parent().size
	var d: float = minf(clip_size.x, clip_size.y) * 0.9
	_ball_glow.size = Vector2.ONE * d
	_ball_glow.position = (clip_size - Vector2.ONE * d) / 2.0
	_ball_glow.pivot_offset = Vector2.ONE * d / 2.0
	_ball_glow.scale = Vector2.ONE * 0.5
	_ball_glow.modulate.a = 0.0
	var tw := _ball_glow.create_tween()
	tw.set_parallel(true)
	tw.tween_property(_ball_glow, "scale", Vector2.ONE, 0.22).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	tw.tween_property(_ball_glow, "modulate:a", 0.55, 0.12)
	tw.chain().tween_property(_ball_glow, "modulate:a", 0.0, 0.6).set_delay(0.15)


func _make_dot(path: String, is_active: bool, rest: float) -> Button:
	var b := DotButton.new()
	b.member_path = path
	var edscale: float = EditorInterface.get_editor_scale()
	var px := dot_size * edscale
	b.custom_minimum_size = Vector2.ONE * px
	b.size = Vector2.ONE * px
	b.pivot_offset = Vector2.ONE * px / 2.0
	b.scale = Vector2.ONE * rest
	b.flat = true
	b.mouse_filter = Control.MOUSE_FILTER_STOP
	var empty := StyleBoxEmpty.new()
	for state in ["normal", "hover", "pressed", "hover_pressed", "focus", "disabled"]:
		b.add_theme_stylebox_override(state, empty)
	var display := path.get_file().get_basename()
	b.tooltip_text = display + (" — active variation" if is_active else "")
	b.modulate.a = 1.0 if is_active else 0.85
	var glow := TextureRect.new()
	glow.texture = _glow_texture()
	glow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	glow.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	glow.stretch_mode = TextureRect.STRETCH_SCALE
	var gs := px * 1.5
	glow.position = Vector2((px - gs) / 2.0, (px - gs) / 2.0)
	glow.size = Vector2.ONE * gs
	glow.modulate.a = 0.45 if is_active else 0.0
	b.add_child(glow)
	var thumb := TextureRect.new()
	thumb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	thumb.set_anchors_preset(Control.PRESET_FULL_RECT)
	# No editor type-icon placeholder here: in details popups it reads as a
	# multicolored cube flash before the real sphere arrives. Transparent
	# until the material render lands keeps card and details consistent.
	b.add_child(thumb)
	b.set_meta("glow", glow)
	b.set_meta("active", is_active)
	b.set_meta("rest_scale", rest)
	b.gui_input.connect(func(event: InputEvent):
		if event is InputEventMouseButton:
			if event.button_index == MOUSE_BUTTON_LEFT and event.pressed and event.double_click:
				MatInst.open_in_editor(path)
				b.accept_event())
	b.mouse_entered.connect(func(): _hover(b, true))
	b.mouse_exited.connect(func(): _hover(b, false))
	b.pressed.connect(func():
		MatInst.set_active(_root, path)
		variation_activated.emit(_root, path))
	_dots[path] = b
	return b


static func _hover(b: Button, hovered: bool) -> void:
	var glow: TextureRect = b.get_meta("glow", null)
	if glow == null or not is_instance_valid(glow):
		return
	var active := bool(b.get_meta("active"))
	var target_alpha := 0.0
	if active:
		target_alpha = 0.8 if hovered else 0.45
	elif hovered:
		target_alpha = 0.55
	glow.modulate.a = target_alpha
	var target := float(b.get_meta("rest_scale")) + (0.1 if hovered else 0.0)
	var tw := b.create_tween()
	tw.tween_property(b, "scale", Vector2.ONE * target, 0.08).set_trans(Tween.TRANS_QUAD)


static var _glow_tex: Texture2D = null

static func _glow_texture() -> Texture2D:
	if _glow_tex != null:
		return _glow_tex
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0.0, 0.55, 1.0])
	g.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0.55), Color(1, 1, 1, 0)])
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.fill = GradientTexture2D.FILL_RADIAL
	gt.fill_from = Vector2(0.5, 0.5)
	gt.fill_to = Vector2(1.0, 0.5)
	gt.width = 128
	gt.height = 128
	_glow_tex = gt
	return _glow_tex


func _queue_member_preview(path: String) -> void:
	if not path.begins_with("res://"):
		return
	var previewer := EditorInterface.get_resource_previewer()
	if previewer == null:
		return
	var res := ResourceLoader.load(path)
	if res is Material:
		previewer.queue_edited_resource_preview(res, self, "_on_preview", path)
	else:
		previewer.queue_resource_preview(path, self, "_on_preview", path)


## The active card image needs real card resolution: the native edited
## preview's large sphere is only 64px (and its small one 16px), visibly
## soft on a 200+px tile. The variation rig already renders editor-like
## material spheres at the configured thumb size with live/dirty-resource
## awareness, so the big card uses that while the small orbit dots keep
## the cheap native previews.
func _ensure_card_thumbs() -> void:
	if _card_thumbs != null and is_instance_valid(_card_thumbs):
		return
	# Runtime load, not preload: a2g_thumbs already depends on a2g_ui,
	# which in turn creates this switcher. A compile-time preload here would
	# close a script-dependency cycle. Cards share one session renderer:
	# payloads route the answers, one SubViewport rig serves every card.
	var thumbs_script: GDScript = load("res://addons/a2g/a2g/a2g_thumbs.gd")
	_card_thumbs = thumbs_script.shared()
	if _card_thumbs != null and not _card_thumbs.rendered.is_connected(_on_card_variation_rendered):
		_card_thumbs.rendered.connect(_on_card_variation_rendered)


func _render_active_card(path: String, force_refresh := false) -> void:
	if not exclude_active or path == "" or not path.begins_with("res://") \
			or not FileAccess.file_exists(path):
		return
	if not force_refresh and _active_card_rendered == path:
		return
	if force_refresh:
		_active_card_rendered = ""
	_ensure_card_thumbs()
	_card_thumbs.request_material(path, path, force_refresh, 0, true)


func _on_card_variation_rendered(payload: Variant, texture: Texture2D) -> void:
	if texture == null:
		return
	if payload is Dictionary and str(payload.get("dot", "")) != "":
		var dot_path := str(payload.get("dot", ""))
		var db: Button = _dots.get(dot_path)
		if db != null and is_instance_valid(db) and db.get_child_count() >= 2:
			(db.get_child(1) as TextureRect).texture = texture
		return
	if str(payload) != MatInst.active_for(_root):
		return
	var card := _owning_card()
	if card != null and is_instance_valid(card):
		card.set_meta("a2g_material_thumb", true)
		card.call("set_thumb_texture", texture, true)
		_active_card_rendered = str(payload)


func _owning_card() -> Control:
	var n := get_parent()
	while n != null:
		if n.has_method("set_thumb_texture"):
			return n
		n = n.get_parent()
	return null


func _on_preview(path: String, preview: Texture2D, thumbnail: Texture2D, userdata: Variant) -> void:
	var tex := preview if preview != null else thumbnail
	if tex == null:
		return
	var member := str(userdata)
	if userdata is Dictionary:
		member = str(userdata.get("path", ""))
	var b: Button = _dots.get(member)
	if b != null and is_instance_valid(b) and b.get_child_count() >= 2:
		(b.get_child(1) as TextureRect).texture = tex
