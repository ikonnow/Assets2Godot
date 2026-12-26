@tool
extends "res://addons/a2g/a2g/a2g_asset_details.gd"
## The ambientCG asset popup — a thin adapter over the shared details
## base: ambientCG metadata rows with the color swatches, the substance
## workflow callout and Player doors, server-side media extraction and
## the support/web links. Login, plans and ratings don't exist at
## ambientcg.com — everything is CC0, so there is no gate.

const AcgApi = preload("res://addons/a2g/a2g/ambientcg_api.gd")

var _hint: PanelContainer
var _hint_text: RichTextLabel
var _get_player: Button
var _open_sbsar: Button
var _gen_material: Button


func _rows() -> Array:
	var rows := []
	var dims := AcgApi.dimensions_text(asset)
	if not dims.is_empty():
		rows.append(["Physical size", dims])
	var maps: Array = asset.get("maps", [])
	if not maps.is_empty():
		rows.append(["Maps", ", ".join(maps.map(func(m): return AcgApi.map_label(str(m))))])
	var tech := AcgApi.technique_label(str(asset.get("technique", "")))
	if not tech.is_empty():
		rows.append(["Technique", tech])
	if not asset.get("colors", []).is_empty():
		rows.append(["Colors", ""])
	var cols: Array = asset.get("collections", [])
	if not cols.is_empty():
		rows.append(["Collections", ", ".join(cols.map(func(c): return str(c)))])
	if int(asset.get("downloads_total", 0)) > 0:
		rows.append(["Downloads", _thousands(int(asset.downloads_total))])
	rows.append(["License", "CC0"])
	var released := _date(str(asset.get("release_date", "")))
	if not released.is_empty():
		rows.append(["Released", released])
	return rows


func _description_text() -> String:
	# Site parity: the long description falls back to the short one —
	# both are often empty on ambientCG, then the label just hides.
	var desc_text := str(asset.get("long_description", "")).strip_edges()
	if desc_text.is_empty():
		desc_text = str(asset.get("short_description", "")).strip_edges()
	return desc_text


func _type_text(type: String) -> String:
	return AcgApi.type_label(type)


func _ua_header() -> String:
	return AcgApi.UA_HEADER


func _preview_url() -> String:
	return str(asset.get("preview_url", ""))


func _media_map_entries() -> Array:
	return AcgApi.texture_media_entries(asset)


func _media_view_entries() -> Array:
	return AcgApi.surface_preview_view_entries(asset)


func _default_file_pick(res_hint: String) -> int:
	return AcgApi.pick_default(_files, res_hint, _fmt_hint)


func _reveal_provider() -> String:
	return "ambientcg"


func _support_url() -> String:
	return "https://patreon.com/ambientcg"


func _support_tooltip() -> String:
	return "Support ambientCG — it is one person funded by Patreon."


func _web_url(slug: String) -> String:
	return AcgApi.web_url(slug)


func _web_tooltip() -> String:
	return "Open this asset on ambientcg.com"


func _thumb_is_preview_duplicate() -> bool:
	return true


func _param_custom_value(row: Array) -> Control:
	if row[0] == "Colors":
		return _swatches(asset.get("colors", []))
	return null


## The site's dominant-color palette as little swatches — hex on hover.
func _swatches(colors: Array) -> Control:
	var h := HBoxContainer.new()
	var edscale := EditorInterface.get_editor_scale()
	h.add_theme_constant_override("separation", int(4 * edscale))
	for c in colors:
		var sw := ColorRect.new()
		sw.color = Color(str(c))
		sw.custom_minimum_size = Vector2.ONE * 16 * edscale
		sw.tooltip_text = "#%s" % str(c)
		sw.mouse_default_cursor_shape = Control.CURSOR_HELP
		h.add_child(sw)
	return h


## Callout box for workflow hints (e.g. substance → Player export):
## tinted panel with a left accent bar + info icon + wrapped text —
## the inspector-style admonition pattern, hidden unless filled.
func _setup_right_extras() -> void:
	var edscale := EditorInterface.get_editor_scale()
	_hint = PanelContainer.new()
	var hint_box := StyleBoxFlat.new()
	var accent := get_theme_color("accent_color", "Editor")
	hint_box.bg_color = Color(accent, 0.08)
	hint_box.border_color = Color(accent, 0.45)
	hint_box.border_width_left = int(3 * edscale)
	hint_box.set_corner_radius_all(int(4 * edscale))
	hint_box.set_content_margin_all(int(8 * edscale))
	hint_box.content_margin_left = int(10 * edscale)
	_hint.add_theme_stylebox_override("panel", hint_box)
	_hint.visible = false
	var hint_row := HBoxContainer.new()
	hint_row.add_theme_constant_override("separation", int(8 * edscale))
	_hint.add_child(hint_row)
	var hint_icon := TextureRect.new()
	if has_theme_icon("NodeInfo", "EditorIcons"):
		hint_icon.texture = get_theme_icon("NodeInfo", "EditorIcons")
	hint_icon.modulate = accent
	hint_icon.custom_minimum_size = Vector2.ONE * int(16 * edscale)
	hint_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	hint_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	hint_icon.size_flags_vertical = 0
	hint_row.add_child(hint_icon)
	_hint_text = RichTextLabel.new()
	_hint_text.bbcode_enabled = true
	_hint_text.fit_content = true
	_hint_text.scroll_active = false
	_hint_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_hint_text.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
	_hint_text.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	_hint_text.add_theme_color_override("default_color", get_theme_color("font_color", "Label"))
	_hint_text.meta_clicked.connect(func(meta): OS.shell_open(str(meta)))
	hint_row.add_child(_hint_text)
	_right.add_child(_hint)


## SBSAR has no Godot importer — substance assets get the workflow
## callout on the right pane instead of a silent dead end.
func _update_type_callout() -> void:
	_hint.visible = str(asset.get("type", "")) == "substance"
	if _hint.visible:
		_hint_text.text = "SBSAR can't be loaded in Godot. Open it in " \
			+ "[url=%s]Substance 3D Player[/url] (free), " % AcgApi.PLAYER_URL \
			+ "tune the parameters and export the maps into the asset's folder — " \
			+ "they land in the index as a regular map set."


## Same width-fitting as the description: without it the callout reports
## a height for its minimum width and the dialog opens ballooned.
func _extra_text_widths(pane: float) -> void:
	var hint_box := _hint.get_theme_stylebox("panel")
	var hint_row := _hint_text.get_parent() as Container
	_set_text_width(_hint_text, pane \
		- hint_box.get_margin(SIDE_LEFT) - hint_box.get_margin(SIDE_RIGHT) \
		- hint_row.get_theme_constant("separation") \
		- 16 * EditorInterface.get_editor_scale())


## Substance-only actions (refresh_state gates them): Player missing
## → the official page; .sbsar on disk → open it through the OS
## association (resolves to Player when installed).
func _setup_footer_extras(right_box: HBoxContainer) -> void:
	_get_player = Button.new()
	_get_player.text = "Get Substance Player"
	_get_player.tooltip_text = "Free .sbsar renderer — exports the maps Godot can use."
	_get_player.visible = false
	_get_player.pressed.connect(func(): OS.shell_open(AcgApi.PLAYER_URL))
	right_box.add_child(_get_player)
	_open_sbsar = Button.new()
	_open_sbsar.visible = false
	_open_sbsar.pressed.connect(func():
		var st: Dictionary = state_getter.call() if state_getter.is_valid() else {}
		var sbsar := AcgApi.find_sbsar(str(st.get("dir", "")))
		if sbsar != "":
			_open_in_player(sbsar))
	right_box.add_child(_open_sbsar)
	_gen_material = Button.new()
	_gen_material.visible = false
	_gen_material.pressed.connect(func():
		var st: Dictionary = state_getter.call() if state_getter.is_valid() else {}
		_on_gen_material(str(st.get("dir", ""))))
	right_box.add_child(_gen_material)


func _refresh_extras(st: Dictionary, dir: String) -> void:
	# Substance actions: Player detection picks which door is offered —
	# none installed → "Get"; .sbsar on disk → "Open in" via association.
	var is_sub := str(asset.get("type", "")) == "substance"
	var player_found := AcgApi.substance_player_path() != ""
	_get_player.visible = is_sub and not player_found
	_open_sbsar.visible = is_sub and AcgApi.find_sbsar(dir) != ""
	_open_sbsar.text = "Open in Substance Player" if player_found else "Open .sbsar file"
	# Material actions, shared across types: a .tres in the asset folder
	# gets Show Material; substances without one get Generate instead once
	# the Player's bitmap export is there. Regenerating is never offered —
	# it would overwrite inspector edits.
	var mat_file := MatInst.material_file_in(dir) if dir != "" else ""
	if mat_file != "":
		_gen_material.visible = true
		_gen_material.text = "Show Material"
		_gen_material.tooltip_text = "Select the material in the FileSystem dock."
	elif is_sub and dir != "" and not AcgApi.find_exported_maps(dir).is_empty():
		_gen_material.visible = true
		_gen_material.text = "Generate Material"
		_gen_material.tooltip_text = "Wire the exported bitmaps into a StandardMaterial3D .tres next to them."
	else:
		_gen_material.visible = false


## Launch the .sbsar in Substance Player directly — the file association
## belongs to whatever registered last (Designer and Sampler both take it),
## while the button promises the Player. The registry's own verb proves the
## exe takes the archive path as its plain argument. shell_open stays the
## fallback when no player is detected at all.
func _open_in_player(sbsar: String) -> void:
	var player := AcgApi.substance_player_path()
	if player != "":
		var global_sbsar := ProjectSettings.globalize_path(sbsar)
		OS.create_process(player, [global_sbsar])
	else:
		OS.shell_open(sbsar)


## The material button's two duties: an existing .tres is revealed, a
## missing one generated from the exported bitmaps first. The refresh
## flips the button to its Open state once the file exists.
func _on_gen_material(dir: String) -> void:
	if dir == "":
		return
	var path := MatInst.material_file_in(dir)
	if path == "":
		path = AcgApi.generate_substance_material(dir)
		if path == "":
			return
		refresh_state()
	FileReveal.reveal(path, "ambientcg")


## "05 Nov 2026" from the API's ISO date, or "".
static func _date(iso: String) -> String:
	var parts := iso.split("-")
	if parts.size() != 3 or not parts[0].is_valid_int():
		return ""
	return "%02d %s %s" % [int(parts[2]), MONTHS[clampi(int(parts[1]), 1, 12) - 1], parts[0]]
