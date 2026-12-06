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


## Zoom belongs to detailed content. Provider fallback artwork is the one
## ambiguous case: catalog cards can be tiny while streamed primary renders
## are large, so the texture size participates in the decision there.
static func zoom_enabled_for_state(state: String, texture_size := 0) -> bool:
	var kind := str(parse_state(state).get("kind", ""))
	if kind in ["map", "view", STATE_VARIATION]:
		return true
	if kind == STATE_PROVIDER_FALLBACK:
		return texture_size >= 768
	return false


## Transparent pressed/hover-pressed selection: outline only, never the
## editor accent fill that obscures small media thumbs.
static func selection_outline_style(accent: Color, width := 2, radius := 4) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0, 0, 0, 0)
	style.border_color = accent
	style.set_border_width_all(width)
	style.set_corner_radius_all(radius)
	style.content_margin_left = 2.0
	style.content_margin_top = 2.0
	style.content_margin_right = 2.0
	style.content_margin_bottom = 2.0
	return style


static func apply_outline_selection(button: Button, accent: Color) -> void:
	# Gallery slots are image tiles, not rectangular editor buttons. Normal
	# states stay transparent; hover/focus/selection communicate only through
	# the same kind of subtle outline the asset cards use.
	var empty := StyleBoxEmpty.new()
	button.add_theme_stylebox_override("normal", empty)
	button.add_theme_stylebox_override("disabled", empty)
	var hover_accent := Color(accent.r, accent.g, accent.b, 0.45)
	button.add_theme_stylebox_override("hover", selection_outline_style(hover_accent, 1))
	button.add_theme_stylebox_override("focus", selection_outline_style(accent, 1))
	var style := selection_outline_style(accent)
	button.add_theme_stylebox_override("pressed", style)
	button.add_theme_stylebox_override("hover_pressed", style)


## Link-enabled canonical Maps value for the metadata grid. Links use the
## editor accent and explicit underline, consistent with the popup's other
## textual metadata links while making their clickability unambiguous.
static func map_links(entries: Dictionary, order: Array, accent: Color, on_activate: Callable) -> RichTextLabel:
	var links := RichTextLabel.new()
	links.bbcode_enabled = true
	links.fit_content = true
	links.scroll_active = false
	links.meta_underlined = false
	links.mouse_filter = Control.MOUSE_FILTER_STOP
	links.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	links.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
	links.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	var parts := PackedStringArray()
	var color := accent.to_html(false)
	for state in order:
		if not str(state).begins_with("map:") or not entries.has(state):
			continue
		var label := str(entries[state].get("label", map_label(str(state).trim_prefix("map:"))))
		label = label.replace("[", "[lb]")
		parts.append("[url=%s][color=#%s][u]%s[/u][/color][/url]" % [state, color, label])
	links.text = ", ".join(parts)
	links.meta_clicked.connect(func(meta): on_activate.call(str(meta)))
	return links
