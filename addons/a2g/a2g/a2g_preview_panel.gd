@tool
extends PanelContainer
## Layout owner for the A2G preview overlay. The editor surface is not
## canvas-stretched like a running game, so its custom pixel geometry
## follows EditorInterface's scale; runtime keeps the authored base units
## and the root viewport's stretch transform scales the overlay visually.

const BASE_LEFT := 12.0
const BASE_TOP := -352.0
const BASE_RIGHT := 276.0
const BASE_BOTTOM := -12.0
const BASE_PANEL_WIDTH := 264.0
const BASE_PANEL_HEIGHT := 340.0
const BASE_MARGIN := 10.0
const BASE_WIDTH_SLACK := 10.0
const BASE_HEIGHT_SLACK := 8.0
const BASE_VBOX_SEPARATION := 6.0
const BASE_SEPARATOR_GAP := 8.0
const BASE_SEPARATOR_THICKNESS := 1.0
const BASE_SLIDER_WIDTH := 90.0
const BASE_SKY_VALUE_WIDTH := 48.0
const BASE_UV_SPIN_WIDTH := 56.0
const BASE_BUTTON_SEPARATION := 8.0


static func layout_scale() -> float:
	return EditorInterface.get_editor_scale() if Engine.is_editor_hint() else 1.0


func _ready() -> void:
	_apply_scale_metrics()
	_fit_to_host()
	call_deferred(&"_fit_to_host")
	var host := get_parent() as Control
	if host != null and not host.resized.is_connected(_fit_to_host):
		host.resized.connect(_fit_to_host)
	elif not Engine.is_editor_hint() and get_viewport() != null \
			and not get_viewport().size_changed.is_connected(_fit_to_host):
		get_viewport().size_changed.connect(_fit_to_host)


## The host can be smaller than the scaled overlay. Clamp the floating
## rect into it; the ScrollContainer inside the margin keeps every control
## reachable instead of shrinking text or magnifying the whole control tree.
func _fit_to_host() -> void:
	var host_size := Vector2.ZERO
	var host := get_parent() as Control
	if host != null:
		host_size = host.size
	elif not Engine.is_editor_hint() and get_viewport() != null:
		host_size = get_viewport_rect().size
	else:
		return
	var factor := layout_scale()
	var outside := BASE_LEFT * factor
	var desired := Vector2(BASE_PANEL_WIDTH, BASE_PANEL_HEIGHT) * factor
	var margin := get_node_or_null(^"Margin") as MarginContainer
	var vb := get_node_or_null(^"Margin/Scroll/VBox") as VBoxContainer
	if margin != null and vb != null:
		var inner := Vector2(
			margin.get_theme_constant(&"margin_left") + margin.get_theme_constant(&"margin_right"),
			margin.get_theme_constant(&"margin_top") + margin.get_theme_constant(&"margin_bottom"))
		var content_min := vb.get_combined_minimum_size() + inner
		content_min.x += BASE_WIDTH_SLACK * factor
		content_min.y += BASE_HEIGHT_SLACK * factor
		desired = desired.max(content_min)
	var width := minf(desired.x, maxf(0.0, host_size.x - outside * 2.0))
	var height := minf(desired.y, maxf(0.0, host_size.y - outside * 2.0))
	var scroll := get_node_or_null(^"Margin/Scroll") as ScrollContainer
	if scroll != null and vb != null:
		var overflows := width + 0.5 < desired.x or height + 0.5 < desired.y
		var mode := ScrollContainer.SCROLL_MODE_AUTO if overflows else ScrollContainer.SCROLL_MODE_SHOW_NEVER
		scroll.horizontal_scroll_mode = mode
		scroll.vertical_scroll_mode = mode
	offset_left = outside
	offset_right = outside + width
	offset_top = -outside - height
	offset_bottom = -outside


func _apply_scale_metrics() -> void:
	var factor := layout_scale()
	offset_left = BASE_LEFT * factor
	offset_top = BASE_TOP * factor
	offset_right = BASE_RIGHT * factor
	offset_bottom = BASE_BOTTOM * factor

	var margin := get_node_or_null(^"Margin") as MarginContainer
	if margin != null:
		for side in [&"margin_left", &"margin_top", &"margin_right", &"margin_bottom"]:
			margin.add_theme_constant_override(side, int(BASE_MARGIN * factor))
	var vb := get_node_or_null(^"Margin/Scroll/VBox") as VBoxContainer
	if vb == null:
		return
	vb.add_theme_constant_override(&"separation", int(BASE_VBOX_SEPARATION * factor))
	for sep_path in [^"Sep", ^"Sep2", ^"Sep3"]:
		var sep := vb.get_node_or_null(sep_path) as HSeparator
		if sep == null:
			continue
		sep.add_theme_constant_override(&"separation", int(BASE_SEPARATOR_GAP * factor))
		var line := sep.get_theme_stylebox(&"separator")
		if line != null:
			var scaled := line.duplicate()
			scaled.set(&"thickness", maxf(1.0, BASE_SEPARATOR_THICKNESS * factor))
			sep.add_theme_stylebox_override(&"separator", scaled)
	for path in [^"SkyRow/SkySlider", ^"UvRow/UvSlider"]:
		var slider := vb.get_node_or_null(path) as Control
		if slider != null:
			slider.custom_minimum_size.x = BASE_SLIDER_WIDTH * factor
	var sky_value := vb.get_node_or_null(^"SkyRow/SkyVal") as Control
	if sky_value != null:
		sky_value.custom_minimum_size.x = BASE_SKY_VALUE_WIDTH * factor
	var uv_spin := vb.get_node_or_null(^"UvRow/UvVal") as Control
	if uv_spin != null:
		uv_spin.custom_minimum_size.x = BASE_UV_SPIN_WIDTH * factor
	var buttons := vb.get_node_or_null(^"BtnRow") as HBoxContainer
	if buttons != null:
		buttons.add_theme_constant_override(&"separation", int(BASE_BUTTON_SEPARATION * factor))
