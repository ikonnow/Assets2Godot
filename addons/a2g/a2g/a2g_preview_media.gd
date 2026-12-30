@tool
extends RefCounted
## Shared, network-free model for the provider-details preview switcher.
## Provider API scripts translate their catalog shapes into media entries;
## both detail popups consume the same canonical slots and state strings.

const STATE_VARIATION := "variation"
const STATE_PROVIDER_FALLBACK := "provider_fallback"

const MAP_ORDER: Array[String] = [
	"color", "normal", "roughness", "metal", "ao", "height", "opacity", "other",
]
const MAP_LABELS := {
	"color": "Color",
	"normal": "Normal",
	"roughness": "Roughness",
	"metal": "Metal",
	"ao": "AO",
	"height": "Height",
	"opacity": "Opacity",
	"other": "Other",
}
const MAP_ALIASES := {
	"color": ["color", "diffuse", "diff", "albedo", "basecolor", "base_color"],
	"normal": ["normal", "normalgl", "normaldx", "nor", "nor_gl", "nor_dx"],
	"roughness": ["roughness", "rough", "gloss", "specular"],
	"metal": ["metal", "metallic", "metalness"],
	"ao": ["ao", "ambientocclusion", "ambient_occlusion", "occlusion"],
	"height": ["height", "displacement", "disp", "bump"],
	"opacity": ["opacity", "alpha", "transparency", "mask"],
}


static func canonical_map_key(raw: Variant) -> String:
	var key := str(raw).strip_edges().to_lower().replace("-", "_").replace(" ", "_")
	for canonical in MAP_ORDER:
		if key == canonical:
			return canonical
		for alias in MAP_ALIASES.get(canonical, []):
			if key == str(alias):
				return canonical
	# Common suffixes from provider filenames: *_normaldx, *_diff, …
	for canonical in MAP_ORDER:
		for alias in MAP_ALIASES.get(canonical, []):
			var a := str(alias)
			if key.ends_with("_" + a) or key.ends_with(a):
				return canonical
	return "other"


static func map_label(key: String) -> String:
	return str(MAP_LABELS.get(key, key.capitalize()))


static func state_for_map(raw: Variant) -> String:
	return "map:" + canonical_map_key(raw)


static func state_for_view(id: Variant) -> String:
	var key := str(id)
	if key.begins_with("view_"):
		key = key.trim_prefix("view_")
	return "view:" + key


static func parse_state(state: String) -> Dictionary:
	if state == STATE_VARIATION:
		return {"kind": STATE_VARIATION, "key": ""}
	if state == STATE_PROVIDER_FALLBACK:
		return {"kind": STATE_PROVIDER_FALLBACK, "key": ""}
	if state.begins_with("map:"):
		return {"kind": "map", "key": state.trim_prefix("map:")}
	if state.begins_with("view:"):
		return {"kind": "view", "key": state.trim_prefix("view:")}
	return {"kind": "unknown", "key": state}


## Sort media entries by canonical map order; unknown keys go last but stay.
static func sort_map_entries(entries: Array) -> Array:
	var out := entries.duplicate(true)
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ai := MAP_ORDER.find(str(a.get("key", "other")))
		var bi := MAP_ORDER.find(str(b.get("key", "other")))
		if ai < 0:
			ai = MAP_ORDER.size()
		if bi < 0:
			bi = MAP_ORDER.size()
		if ai != bi:
			return ai < bi
		return str(a.get("id", "")) < str(b.get("id", "")))
	return out


## Drop exact duplicate media URLs and entries duplicating fallback artwork.
## Matching is exact after stripping whitespace: different backplate keys or
## resolutions are deliberately not collapsed away.
static func dedupe_entries(entries: Array, fallback_urls: Array = []) -> Array:
	var seen := {}
	for u in fallback_urls:
		var clean := str(u).strip_edges()
		if clean != "":
			seen[clean] = true
	var out: Array = []
	for e in entries:
		if not (e is Dictionary):
			continue
		var url := str(e.get("url", "")).strip_edges()
		if url == "" or seen.has(url):
			continue
		seen[url] = true
		out.append(e)
	return out


## Decode a provider image answer without probing decoders blind: PNG,
## JPEG and WebP all log editor errors when handed the wrong payload, so
## the magic bytes pick the one decoder that fits. Unknown/corrupt answers
## return null and let the caller drop the media slot quietly.
static func image_from_buffer(body: PackedByteArray) -> Image:
	if body.size() < 4:
		return null
	var img := Image.new()
	var err := ERR_UNAVAILABLE
	if body[0] == 0x89 and body[1] == 0x50 and body[2] == 0x4E and body[3] == 0x47:
		err = img.load_png_from_buffer(body)
	elif body[0] == 0xFF and body[1] == 0xD8:
		err = img.load_jpg_from_buffer(body)
	elif body.size() >= 12 and body.slice(0, 4).get_string_from_ascii() == "RIFF" \
			and body.slice(8, 12).get_string_from_ascii() == "WEBP":
		err = img.load_webp_from_buffer(body)
	return img if err == OK else null


static func texture_from_buffer(body: PackedByteArray) -> Texture2D:
	var img := image_from_buffer(body)
	return ImageTexture.create_from_image(img) if img != null else null


## Zoom belongs to detailed content. Provider fallback artwork is the one
## ambiguous case: catalog cards can be tiny while streamed primary renders
## are large, so the texture size participates in the decision there.
static func zoom_enabled_for_state(state: String, texture_size := 0) -> bool:
	var kind := str(parse_state(state).get("kind", ""))
	if kind in ["map", "view", STATE_VARIATION]:
		return true
	if kind == STATE_PROVIDER_FALLBACK:
		return true
	return false


## Transparent pressed/hover-pressed selection: outline only, never the
## editor accent fill that obscures small media thumbs.
static func selection_outline_style(accent: Color, width := 2, radius := 4) -> StyleBoxFlat:
	var edscale := EditorInterface.get_editor_scale()
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0, 0, 0, 0)
	style.border_color = accent
	style.set_border_width_all(maxi(1, int(width * edscale)))
	style.set_corner_radius_all(int(radius * edscale))
	style.content_margin_left = 2.0 * edscale
	style.content_margin_top = 2.0 * edscale
	style.content_margin_right = 2.0 * edscale
	style.content_margin_bottom = 2.0 * edscale
	return style


static func apply_outline_selection(button: Button, accent: Color,
		neutral_color := Color(1, 1, 1)) -> void:
	# Gallery slots are image tiles, not rectangular editor buttons. Normal
	# states stay transparent; hover/focus/selection communicate only through
	# the same kind of subtle outline the asset cards use. Godot's editor
	# button theme otherwise tints icons and text in pressed states.
	var empty := StyleBoxEmpty.new()
	button.add_theme_stylebox_override("normal", empty)
	button.add_theme_stylebox_override("disabled", empty)
	var hover_accent := Color(accent.r, accent.g, accent.b, 0.45)
	button.add_theme_stylebox_override("hover", selection_outline_style(hover_accent, 1))
	button.add_theme_stylebox_override("focus", selection_outline_style(accent, 1))
	var style := selection_outline_style(accent)
	button.add_theme_stylebox_override("pressed", style)
	button.add_theme_stylebox_override("hover_pressed", style)
	for color_name in [
		"icon_normal_color", "icon_pressed_color", "icon_hover_color",
		"icon_hover_pressed_color", "icon_focus_color", "icon_disabled_color",
	]:
		button.add_theme_color_override(color_name, Color(1, 1, 1))
	for font_name in [
		"font_color", "font_pressed_color", "font_hover_color",
		"font_hover_pressed_color", "font_focus_color", "font_disabled_color",
	]:
		button.add_theme_color_override(font_name, neutral_color)


## Canonical Maps as textual metadata links. Unselected entries keep normal
## text color, hover uses the editor accent like the popup's other metadata
## links, and only the selected entry keeps the accent + underline. They are
## Buttons semantically (focus/keyboard input) but every visible button chrome
## is removed.
static func map_links(entries: Dictionary, order: Array, accent: Color, on_activate: Callable,
		normal_color := Color(1, 1, 1), label_font: Font = null,
		label_font_size := 0) -> HFlowContainer:
	var box := HFlowContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	var edscale := EditorInterface.get_editor_scale()
	box.add_theme_constant_override("h_separation", int(4 * edscale))
	box.add_theme_constant_override("v_separation", int(2 * edscale))
	var states := []
	for state in order:
		if str(state).begins_with("map:") and entries.has(state):
			states.append(state)
	for i in states.size():
		var state: String = states[i]
		var label := str(entries[state].get("label", map_label(str(state).trim_prefix("map:"))))
		var b := Button.new()
		b.toggle_mode = true
		# Punctuation belongs to the preceding word. Keeping it in the same
		# flow item prevents orphaned commas and the huge gaps visible when
		# the row wraps.
		b.text = label + ("," if i < states.size() - 1 else "")
		b.tooltip_text = "Show %s map" % label
		b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		b.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
		b.set_meta("state", state)
		var empty := StyleBoxEmpty.new()
		b.add_theme_stylebox_override("normal", empty)
		b.add_theme_stylebox_override("disabled", empty)
		b.add_theme_stylebox_override("hover", empty)
		b.add_theme_stylebox_override("focus", empty)
		var selected := StyleBoxFlat.new()
		selected.bg_color = Color(0, 0, 0, 0)
		selected.border_color = accent
		selected.border_width_bottom = maxi(1, int(2 * edscale))
		selected.content_margin_bottom = 1.0 * edscale
		b.add_theme_stylebox_override("pressed", selected)
		b.add_theme_stylebox_override("hover_pressed", selected)
		if label_font != null:
			b.add_theme_font_override("font", label_font)
		if label_font_size > 0:
			b.add_theme_font_size_override("font_size", label_font_size)
		b.add_theme_color_override("font_color", normal_color)
		b.add_theme_color_override("font_disabled_color", normal_color)
		for font_state in ["font_hover_color", "font_pressed_color", "font_hover_pressed_color", "font_focus_color"]:
			b.add_theme_color_override(font_state, accent)
		b.pressed.connect(func(): on_activate.call(state))
		box.add_child(b)
	return box


## Keep the textual links synchronized with the explicit preview state. Only
## map states select a link; fallback, views and variation clear all of them.
static func mark_map_links(box: Control, selected_state: String) -> void:
	if box == null:
		return
	for c in box.get_children():
		if c is Button and c.has_meta("state"):
			c.set_pressed_no_signal(str(c.get_meta("state")) == selected_state)


## Metadata text-link behavior shared by author links: hover is accent only;
## clicking leaves accent + underline as the persistent selected state. The
## selected flag lives on the label because GDScript lambdas must not depend
## on mutable captured locals.
static func apply_text_link(label: Label, accent: Color, normal_color: Color,
		tooltip: String, on_click: Callable) -> void:
	label.tooltip_text = tooltip
	label.mouse_filter = Control.MOUSE_FILTER_STOP
	label.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	label.set_meta("selected", false)
	label.mouse_entered.connect(func(): label.add_theme_color_override("font_color", accent))
	label.mouse_exited.connect(func():
		if not bool(label.get_meta("selected", false)):
			label.remove_theme_color_override("font_color"))
	label.gui_input.connect(func(event: InputEvent):
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.is_released():
			label.set_meta("selected", true)
			label.add_theme_color_override("font_color", accent)
			var underline := StyleBoxFlat.new()
			underline.bg_color = Color(0, 0, 0, 0)
			underline.border_color = accent
			underline.border_width_bottom = maxi(1, int(2 * EditorInterface.get_editor_scale()))
			underline.content_margin_bottom = 1.0 * EditorInterface.get_editor_scale()
			label.add_theme_stylebox_override("normal", underline)
			on_click.call())


## Individual wrapping author links. Unlike one long Label, each underline is
## exactly as wide as its own text and long author lists wrap instead of
## widening the details dialog.
static func author_links(authors: Array, accent: Color, on_activate: Callable,
		normal_color := Color(1, 1, 1), label_font: Font = null,
		label_font_size := 0) -> HFlowContainer:
	var box := HFlowContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	var edscale := EditorInterface.get_editor_scale()
	box.add_theme_constant_override("h_separation", int(4 * edscale))
	box.add_theme_constant_override("v_separation", int(2 * edscale))
	for i in authors.size():
		var author := str(authors[i])
		var b := Button.new()
		b.toggle_mode = true
		b.text = author + ("," if i < authors.size() - 1 else "")
		b.tooltip_text = "Search for assets by %s" % author
		b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		b.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
		b.set_meta("author", author)
		var empty := StyleBoxEmpty.new()
		for st in ["normal", "hover", "focus", "disabled"]:
			b.add_theme_stylebox_override(st, empty)
		var selected := StyleBoxFlat.new()
		selected.bg_color = Color(0, 0, 0, 0)
		selected.border_color = accent
		selected.border_width_bottom = maxi(1, int(2 * edscale))
		selected.content_margin_bottom = 1.0 * edscale
		b.add_theme_stylebox_override("pressed", selected)
		b.add_theme_stylebox_override("hover_pressed", selected)
		if label_font != null:
			b.add_theme_font_override("font", label_font)
		if label_font_size > 0:
			b.add_theme_font_size_override("font_size", label_font_size)
		b.add_theme_color_override("font_color", normal_color)
		for fs in ["font_hover_color", "font_pressed_color", "font_hover_pressed_color", "font_focus_color"]:
			b.add_theme_color_override(fs, accent)
		b.pressed.connect(func(): on_activate.call(author))
		box.add_child(b)
	return box


static func mark_author_links(box: Control, selected_author: String) -> void:
	if box == null:
		return
	for c in box.get_children():
		if c is Button and c.has_meta("author"):
			c.set_pressed_no_signal(str(c.get_meta("author")) == selected_author)
