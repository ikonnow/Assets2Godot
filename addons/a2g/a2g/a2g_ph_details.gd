@tool
extends "res://addons/a2g/a2g/a2g_asset_details.gd"
## The Polyhaven asset popup — a thin adapter over the shared details
## base: polyhaven metadata rows, the authors link row, /files-tree media
## extraction, the ext/format-aware default pick and the support/web
## links. Login, plans and ratings don't exist at polyhaven.com —
## everything is CC0, so there is no gate.

const PhApi = preload("res://addons/a2g/a2g/polyhaven_api.gd")

var _show_material: Button
var _author_links: Control = null
var _selected_author := ""


func _rows() -> Array:
	var rows := []
	var cat := str(asset.get("category", ""))
	if not cat.is_empty():
		rows.append(["Category", cat])
	if int(asset.get("polycount", 0)) > 0:
		rows.append(["Polygons", _thousands(int(asset.polycount))])
	var dims: Array = asset.get("dimensions", [])
	# millimeters in the API, meters on the site — 3 values for models,
	# 2 for the physical size of textures.
	if dims.size() == 3:
		rows.append(["Dimensions", "%.2f × %.2f × %.2f m" % \
			[float(dims[0]) / 1000.0, float(dims[1]) / 1000.0, float(dims[2]) / 1000.0]])
	elif dims.size() == 2:
		rows.append(["Size", "%.2f × %.2f m" % [float(dims[0]) / 1000.0, float(dims[1]) / 1000.0]])
	if float(asset.get("texel_density", 0.0)) > 0.0:
		rows.append(["Texel density", "%d px/m" % int(asset.texel_density)])
	var maxres: Array = asset.get("max_resolution", [])
	if maxres.size() == 2:
		rows.append(["Resolution", "%d × %d px" % [int(maxres[0]), int(maxres[1])]])
	for state in _media_entry_order:
		if str(state).begins_with("map:"):
			rows.append(["Maps", ""])
			break
	if int(asset.get("evs_cap", 0)) > 0:
		rows.append(["Dynamic range", "%d EVs" % int(asset.evs_cap)])
	if int(asset.get("whitebalance", 0)) > 0:
		rows.append(["White balance", "%dK" % int(asset.whitebalance)])
	for k in asset.get("attributes", {}):
		# values come as a single string on HDRIs, an array on models
		var v = asset.attributes[k]
		var vals: Array = v if v is Array else [v]
		if not vals.is_empty():
			rows.append([str(k).capitalize(), ", ".join(vals.map(func(x): return str(x)))])
	var coords: Array = asset.get("coords", [])
	if coords.size() == 2:
		rows.append(["Location", "%.2f°, %.2f°" % [float(coords[0]), float(coords[1])]])
	if int(asset.get("download_count", 0)) > 0:
		rows.append(["Downloads", _thousands(int(asset.download_count))])
	rows.append(["License", "CC0"])
	var published := _date(int(asset.get("date_published", 0)))
	if not published.is_empty():
		rows.append(["Published", published])
	var taken := _date(int(asset.get("date_taken", 0)))
	if not taken.is_empty() and taken != published:
		rows.append(["Taken", taken])
	return rows


func _description_text() -> String:
	# Site parity: the description, then the optional markdown info note
	# ("Edited version of [X](url)") rendered as a bbcode link.
	var desc_text := str(asset.get("description", "")).strip_edges()
	var info := str(asset.get("info", "")).strip_edges()
	if not info.is_empty():
		desc_text += "\n\n" + PhApi.md_to_bbcode(info)
	return desc_text


func _description_bbcode() -> bool:
	return true


func _ua_header() -> String:
	return PhApi.UA_HEADER


func _preview_url() -> String:
	return PhApi.preview_url(str(asset.get("slug", "")), 2048)


func _media_map_entries() -> Array:
	if _raw_files is Dictionary:
		return PhApi.texture_media_entries(_raw_files, PhApi.img_version(asset))
	return []


func _media_view_entries() -> Array:
	if _raw_files is Dictionary:
		return PhApi.supplemental_view_entries(asset, _raw_files)
	return []


func _default_file_pick(res_hint: String) -> int:
	return PhApi.pick_default(_files, res_hint,
		PhApi.fmt_hint_for(str(asset.get("type", "")), _files), _fmt_hint)


func _reveal_provider() -> String:
	return "polyhaven"


func _support_url() -> String:
	return "https://www.patreon.com/polyhaven"


func _support_tooltip() -> String:
	return "Support Polyhaven — it lives off Patreon."


func _web_url(slug: String) -> String:
	return PhApi.web_url(slug)


func _web_tooltip() -> String:
	return "Open this asset on polyhaven.com"


## A .tres in the downloaded folder gets the same Show Material the
## ambientCG popup offers — the file itself is what Show File already
## reveals, the material is the usable asset.
func _setup_footer_extras(right_box: HBoxContainer) -> void:
	_show_material = Button.new()
	_show_material.visible = false
	_show_material.text = "Show Material"
	_show_material.tooltip_text = "Select the material in the FileSystem dock."
	_show_material.pressed.connect(func():
		var st: Dictionary = state_getter.call() if state_getter.is_valid() else {}
		var mat := MatInst.material_file_in(str(st.get("dir", "")))
		if mat != "":
			FileReveal.reveal(mat, "polyhaven"))
	right_box.add_child(_show_material)


func _refresh_extras(st: Dictionary, dir: String) -> void:
	_show_material.visible = not st.get("downloading", false) \
		and dir != "" and MatInst.material_file_in(dir) != ""


## The author row sits above the metadata rows — one toggleable link per
## author, roles in parentheses unless they did everything.
func _fill_params_lead(dim: Color) -> void:
	var authors: Dictionary = asset.get("authors", {})
	if authors.is_empty():
		return
	var key := Label.new()
	key.text = "Author"
	key.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	key.add_theme_color_override("font_color", dim)
	_params.add_child(key)
	var names := []
	for name in authors:
		var role := str(authors[name])
		names.append(str(name) if role == "All" else "%s (%s)" % [name, role])
	var accent := get_theme_color("accent_color", "Editor")
	_author_links = PreviewMedia.author_links(names, accent,
		Callable(self, "_on_author_link"), get_theme_color("font_color", "Label"),
		get_theme_font("font", "Label"), get_theme_font_size("font_size", "Label"))
	_params.add_child(_author_links)


func _reset_author_selection() -> void:
	_selected_author = ""
	PreviewMedia.mark_author_links(_author_links, "")


func _on_author_link(author: String) -> void:
	_selected_author = author
	_selected_tag_index = -1
	_selected_tag_indices.clear()
	_fill_tags()
	PreviewMedia.mark_author_links(_author_links, author)
	author_selected.emit(author)


## "07 Oct 2026" from a unix timestamp, or "".
static func _date(ts: int) -> String:
	if ts <= 0:
		return ""
	var d := Time.get_datetime_dict_from_unix_time(ts)
	return "%02d %s %04d" % [d.day, MONTHS[int(d.month) - 1], d.year]
