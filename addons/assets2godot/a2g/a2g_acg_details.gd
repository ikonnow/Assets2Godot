@tool
extends AcceptDialog
## The ambientCG asset popup — the tab's version of the gallery's
## asset_details: big render on the left, the type, title, parameter rows and clickable tags on
## the right, and a footer with the file picker + Download action plus
## the web/support links. Login, plans and ratings don't exist at
## ambientcg.com — everything is CC0, so there is no gate.
##
## The tab owns state: it passes the parsed asset and the flattened file
## options, answers "is it downloaded/downloading" through
## [member state_getter] and performs downloads off [signal download_requested].

signal download_requested(asset: Dictionary, option: Dictionary)
signal tag_selected(tag: String)
signal author_selected(author: String)

const AcgApi = preload("res://addons/assets2godot/a2g/ambientcg_api.gd")
const A2GUI = preload("res://addons/assets2godot/a2g/a2g_ui.gd")
const MatInst = preload("res://addons/assets2godot/a2g/a2g_material_instances.gd")
const MatPrev = preload("res://addons/assets2godot/a2g/a2g_material_previews.gd")
const InstDots = preload("res://addons/assets2godot/a2g/a2g_instance_dots.gd")
const FileReveal = preload("res://addons/assets2godot/ui/file_reveal.gd")
const ZoomView = preload("res://addons/assets2godot/a2g/a2g_zoom_view.gd")
const PreviewMedia = preload("res://addons/assets2godot/a2g/a2g_preview_media.gd")
const MONTHS := ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
const DESCRIPTION_MAX_HEIGHT := 200
## Details renders are on-demand and much larger than card/dot thumbs; the
## renderer keys memory and disk cache entries by this independent size.
const DETAILS_VARIATION_RENDER_SIZE := 768

var asset: Dictionary = {}
## Returns {"dir": "…" if downloaded else "", "downloading": bool}.
var state_getter := Callable()

var _preview: ZoomView
var _frame: PanelContainer
var _strip: HBoxContainer
var _strip_scroll: ScrollContainer
var _media_entries := {}
var _media_entry_order := []
var _textures := {}
var _shown_type := ""
## Explicit details preview state: variation, provider_fallback, map:<key>, view:<id>.
var preview_state := PreviewMedia.STATE_PROVIDER_FALLBACK
var _media_textures := {}
var _media_thumb_textures := {}
var _media_thumb_reqs := {}
var _media_req: HTTPRequest
var _media_token := 0
var _raw_files: Variant = null
var _description: RichTextLabel
var _type_label: Label
var _title_label: Label
var _heading: VBoxContainer
var _switcher
var _switcher_root := ""
var _add_instance_btn: Button
var _thumbs: Node
var _matinst_listener := Callable()
var _preview_listener := Callable()
var _panes: HBoxContainer
var _right: VBoxContainer
var _params: GridContainer
var _maps_links: Control = null
var _tags_row: HBoxContainer
var _tags_key: Label
var _tags: RichTextLabel
var _selected_tag_index := -1
var _selected_tag_indices: Array = []
var _note: Label
var _hint: PanelContainer
var _hint_text: RichTextLabel
var _get_player: Button
var _open_sbsar: Button
var _gen_material: Button
var _file_option: OptionButton
var _action: Button
var _files: Array = []
## The resolved texture-format hint ("" = none) — set by show_asset.
var _fmt_hint := ""
var _req: HTTPRequest
## Frame the dialog last opened — _close_if_outside ignores focus churn on
## that same frame (asset_details' guard against instant self-close).
var _shown_frame := -1


func _ready() -> void:
	var edscale := EditorInterface.get_editor_scale()
	title = "Asset"
	var content := VBoxContainer.new()
	content.add_theme_constant_override("separation", int(12 * edscale))
	add_child(content)

	_panes = HBoxContainer.new()
	_panes.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_panes.add_theme_constant_override("separation", int(16 * edscale))
	content.add_child(_panes)

	# Left: framed preview, a strip for the frames we
	# have (big render + the card thumb), the description under it.
	var left := VBoxContainer.new()
	left.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left.add_theme_constant_override("separation", int(8 * edscale))
	_panes.add_child(left)
	_frame = PanelContainer.new()
	_frame.clip_contents = true
	_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	# No panel override: asset_details' PreviewFrame is a plain
	# PanelContainer — the theme's own dark panel shows through the
	# render's transparent margins, never a white box.
	left.add_child(_frame)
	# ZoomView replaces the TextureRect — same letterboxed fit as
	# STRETCH_KEEP_ASPECT_CENTERED, plus wheel-zoom/drag-pan in place.
	_preview = ZoomView.new()
	_preview.custom_minimum_size = Vector2.ONE * 400 * edscale
	_preview.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_preview.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_frame.add_child(_preview)
	# The strip scrolls horizontally instead of widening the dialog:
	# one thumbnail per map type would otherwise stretch the popup far
	# past the preview baseline.
	_strip_scroll = ScrollContainer.new()
	_strip_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_strip_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_strip_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# Reserve the strip height up front — thumbs land after open;
	# without it the dialog grows mid-view.
	_strip_scroll.custom_minimum_size.y = 64 * edscale
	_strip_scroll.follow_focus = true
	_strip_scroll.gui_input.connect(_on_strip_scroll_input)
	left.add_child(_strip_scroll)
	_strip = HBoxContainer.new()
	_strip.alignment = BoxContainer.ALIGNMENT_CENTER
	_strip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_strip.custom_minimum_size.y = 64 * edscale
	_strip_scroll.add_child(_strip)
	_description = RichTextLabel.new()
	_description.fit_content = true
	_description.bbcode_enabled = true
	_description.selection_enabled = true
	_description.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
	_description.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	_description.add_theme_constant_override("line_separation", int(4 * edscale))
	_description.meta_clicked.connect(func(meta): OS.shell_open(str(meta)))
	left.add_child(_description)

	# Right: dimmed type over the big title, then the param rows and tags.
	_right = VBoxContainer.new()
	_right.custom_minimum_size.x = _preview.custom_minimum_size.x
	_panes.add_child(_right)
	_heading = VBoxContainer.new()
	_right.add_child(_heading)
	_type_label = Label.new()
	var dim := get_theme_color("font_disabled_color", "Editor")
	_type_label.add_theme_color_override("font_color", dim)
	_heading.add_child(_type_label)
	_title_label = Label.new()
	_title_label.theme_type_variation = &"HeaderMedium"
	_title_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	var title_size := get_theme_font_size("font_size", "Label") * 2
	_title_label.add_theme_font_size_override("font_size", title_size)
	_title_label.add_theme_constant_override("line_spacing", -int(title_size * 0.3))
	_heading.add_child(_title_label)
	_params = GridContainer.new()
	_params.columns = 2
	_params.add_theme_constant_override("h_separation", int(16 * edscale))
	_params.add_theme_constant_override("v_separation", 0)
	_right.add_child(_params)
	# The family switcher sits between heading and params: same dots as
	# the cards, same shared pick — a variation chosen here is the one
	# the next drag carries. Self-hides until the family has 2+ members.
	_switcher = InstDots.new()
	_switcher.dot_size = InstDots.DETAILS_DOT_SIZE
	_switcher.left_aligned = true
	_switcher.max_visible = 7  # the eighth grid slot belongs to the trailing + action
	_switcher.visible = false
	_add_instance_btn = Button.new()
	_add_instance_btn.flat = true
	_add_instance_btn.tooltip_text = "New material instance"
	_add_instance_btn.visible = false
	if has_theme_icon("Add", "EditorIcons"):
		_add_instance_btn.icon = get_theme_icon("Add", "EditorIcons")
	else:
		_add_instance_btn.text = "+"
	var plus_hover := StyleBoxFlat.new()
	plus_hover.bg_color = Color(1, 1, 1, 0.12)
	plus_hover.set_corner_radius_all(int(22 * edscale))
	plus_hover.shadow_color = Color(1, 1, 1, 0.48)
	plus_hover.shadow_size = int(10 * edscale)
	_add_instance_btn.add_theme_stylebox_override("hover", plus_hover)
	_add_instance_btn.add_theme_stylebox_override("hover_pressed", plus_hover)
	_add_instance_btn.pressed.connect(_create_material_instance)
	var switcher_row := HBoxContainer.new()
	switcher_row.add_theme_constant_override("separation", int(8 * edscale))
	switcher_row.add_child(_switcher)
	switcher_row.add_child(_add_instance_btn)
	var switcher_margin := MarginContainer.new()
	switcher_margin.add_theme_constant_override("margin_top", int(3 * edscale))
	switcher_margin.add_theme_constant_override("margin_bottom", int(6 * edscale))
	switcher_margin.add_child(switcher_row)
	_right.add_child(switcher_margin)
	_right.move_child(switcher_margin, _heading.get_index() + 1)
	_switcher.variation_activated.connect(_on_switcher_variation_activated)
	var A2GThumbs = preload("res://addons/assets2godot/a2g/a2g_thumbs.gd")
	_thumbs = A2GThumbs.new()
	add_child(_thumbs)
	_thumbs.rendered.connect(_on_variation_rendered)
	_ensure_matinst_listener()
	_preview_listener = func(path: String, _material: Material):
		if _switcher_root != "" and path == MatInst.active_for(_switcher_root):
			_render_active_variation(true)
	var mat_hub := MatPrev.hub()
	if mat_hub != null and not mat_hub.material_preview_dirty.is_connected(_preview_listener):
		mat_hub.material_preview_dirty.connect(_preview_listener)
	_tags_row = HBoxContainer.new()
	_tags_row.add_theme_constant_override("separation", int(16 * edscale))
	_right.add_child(_tags_row)
	_tags_key = Label.new()
	_tags_key.text = "Tags"
	_tags_key.size_flags_vertical = 0
	_tags_key.add_theme_color_override("font_color", dim)
	_tags_row.add_child(_tags_key)
	_tags = RichTextLabel.new()
	_tags.bbcode_enabled = true
	_tags.fit_content = true
	_tags.scroll_active = false
	_tags.meta_underlined = false
	_tags.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tags.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
	_tags.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	_tags.add_theme_color_override("default_color", get_theme_color("font_color", "Label"))
	_tags.meta_clicked.connect(func(meta):
		var tag_index := int(meta)
		var additive := Input.is_key_pressed(KEY_SHIFT) or Input.is_key_pressed(KEY_CTRL)
		if additive:
			if not tag_index in _selected_tag_indices:
				_selected_tag_indices.append(tag_index)
		else:
			_selected_tag_indices = [tag_index]
		_selected_tag_index = tag_index
		_fill_tags(_selected_tag_index)
		tag_selected.emit(_selected_tags_query()))
	_tags.meta_hover_started.connect(func(meta): _fill_tags(int(meta)))
	_tags.meta_hover_ended.connect(func(_meta): _fill_tags())
	_tags_row.add_child(_tags)
	# The type sits right above the title, eating the room the title font
	# keeps above its capitals — asset_details' own separation math.
	var label_box := _tags_key.get_theme_stylebox("normal")
	_heading.add_theme_constant_override("separation",
		-int(label_box.get_margin(SIDE_TOP) + label_box.get_margin(SIDE_BOTTOM) + title_size * 0.25))
	# The tags carry the key's margins so their baseline matches the rows.
	var tags_box := StyleBoxEmpty.new()
	for side in [SIDE_LEFT, SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]:
		tags_box.set_content_margin(side, label_box.get_margin(side))
	_tags.add_theme_stylebox_override("normal", tags_box)
	_tags.add_theme_stylebox_override("focus", tags_box)

	# Callout box for workflow hints (e.g. substance → Player export):
	# tinted panel with a left accent bar + info icon + wrapped text —
	# the inspector-style admonition pattern, hidden unless filled.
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

	_note = Label.new()
	_note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_note.visible = false
	content.add_child(_note)

	var footer := HBoxContainer.new()
	content.add_child(footer)
	var left_spacer := Control.new()
	left_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	footer.add_child(left_spacer)
	_file_option = OptionButton.new()
	_file_option.tooltip_text = "File to download — the Resolution dropdown in the filter row picks the default."
	footer.add_child(_file_option)
	_action = Button.new()
	_action.text = "Download"
	_action.pressed.connect(_on_action)
	footer.add_child(_action)
	var right_box := HBoxContainer.new()
	right_box.alignment = BoxContainer.ALIGNMENT_END
	right_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	footer.add_child(right_box)
	var support := Button.new()
	support.text = "♥"
	support.tooltip_text = "Support ambientCG — it is one person funded by Patreon."
	support.pressed.connect(func(): OS.shell_open("https://patreon.com/ambientcg"))
	right_box.add_child(support)
	var web := Button.new()
	web.text = "View online"
	web.tooltip_text = "Open this asset on ambientcg.com"
	web.pressed.connect(func(): OS.shell_open(AcgApi.web_url(str(asset.get("slug", "")))))
	right_box.add_child(web)
	# Substance-only actions (refresh_state gates them): Player missing
	# → the official page; .sbsar on disk → open it through the OS
	# association (resolves to Player when installed).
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

	get_ok_button().hide()
	add_theme_constant_override("buttons_separation", 0)
	exclusive = false
	get_tree().root.focus_entered.connect(_close_if_outside)
	focus_exited.connect(func(): _close_if_outside.call_deferred())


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


## Show [param new_asset] (parsed catalog entry) with the flattened file
## options and the thumbnail texture the card already had — the big still
## render streams in on top once fetched.
func show_asset(new_asset: Dictionary, options: Array, thumb: Texture2D, res_hint: String, fmt_hint := "") -> void:
	asset = new_asset
	_files = options
	_fmt_hint = fmt_hint
	var slug := str(asset.get("slug", ""))
	title = str(asset.get("name", slug))
	_title_label.text = title
	_type_label.text = AcgApi.type_label(str(asset.get("type", "")))
	_type_label.visible = not _type_label.text.is_empty()
	# Site parity: the long description falls back to the short one —
	# both are often empty on ambientCG, then the label just hides.
	var desc_text := str(asset.get("long_description", "")).strip_edges()
	if desc_text.is_empty():
		desc_text = str(asset.get("short_description", "")).strip_edges()
	_description.text = desc_text
	_description.visible = not _description.text.is_empty()
	# SBSAR has no Godot importer — substance assets get the workflow
	# callout on the right pane instead of a silent dead end.
	_hint.visible = str(asset.get("type", "")) == "substance"
	if _hint.visible:
		_hint_text.text = "SBSAR can't be loaded in Godot. Open it in " \
			+ "[url=%s]Substance 3D Player[/url] (free), " % AcgApi.PLAYER_URL \
			+ "tune the parameters and export the maps into the asset's folder — " \
			+ "they land in the index as a regular map set."
	_description.fit_content = true
	_description.custom_minimum_size.y = 0
	_configure_media_entries()
	_fill_params()
	_selected_tag_index = -1
	_selected_tag_indices.clear()
	_fill_tags()
	_fill_files(res_hint)

	_textures.clear()
	_shown_type = ""
	preview_state = PreviewMedia.STATE_PROVIDER_FALLBACK
	_media_token += 1
	_media_textures.clear()
	_media_thumb_textures.clear()
	for old_req in _media_thumb_reqs.values():
		if is_instance_valid(old_req):
			old_req.cancel_request()
			old_req.queue_free()
	_media_thumb_reqs.clear()
	_preview.texture = null
	_update_zoom_policy()
	if thumb != null:
		_textures["thumb"] = thumb
		_set_frame("thumb")
	_strip_scroll.scroll_horizontal = 0
	_rebuild_strip()
	_prefetch_media_thumbs()
	_fetch_preview(str(asset.get("preview_url", "")))
	refresh_state()
	# asset_details' opening math: wrapped text is as tall as it is at its
	# width, which it only gets once laid out — give it the width first so
	# the dialog opens as big as the content, not as tall as the text.
	_set_text_widths()
	var max_height := DESCRIPTION_MAX_HEIGHT * EditorInterface.get_editor_scale()
	if _description.get_content_height() > max_height:
		_description.fit_content = false
		_description.custom_minimum_size.y = max_height
	reset_size()
	_shown_frame = Engine.get_process_frames()
	A2GUI.popup_in_parent_window(self, 0.9)
	await get_tree().process_frame
	# The first layout pass can measure the wrapping texts before their
	# widths settle; a native window ratchets taller with a transient
	# minimum-height spike but never shrinks back, and the expanding
	# preview keeps the slack. The real content minimum stays correct, so
	# re-fitting after that first frame snaps a ballooned window back —
	# a no-op when the layout measured fine.
	var before_refit := Vector2i(size)
	reset_size()
	if Vector2i(size) != before_refit:
		A2GUI.popup_in_parent_window(self, 0.9)
	if visible and not _action.disabled:
		_action.grab_focus()



## The widths the panes give the wrapped text, before they are laid out —
## asset_details' math verbatim: content = two panes + the gap, each pane
## as wide as the preview, note spans the full row.
func _set_text_widths() -> void:
	var pane := _preview.custom_minimum_size.x
	var content_width := pane * 2 + _panes.get_theme_constant("separation")
	for box: Control in [_panes.get_parent(), _panes]:
		box.size.x = content_width
	for box: Control in [_description.get_parent(), _right, _heading, _params, _tags_row]:
		box.size.x = pane
	# Param values wrap inside whatever width the keys leave them: long
	# single-line metadata must not widen the right pane past the
	# preview baseline.
	var max_key_w := 0.0
	var param_kids := _params.get_children()
	for i in param_kids.size():
		if i % 2 == 0:
			max_key_w = maxf(max_key_w, param_kids[i].get_combined_minimum_size().x)
	var value_width := maxf(120.0, pane - max_key_w - _params.get_theme_constant("h_separation"))
	for i in param_kids.size():
		if i % 2 == 1:
			var c: Control = param_kids[i]
			if (c is Label and c.autowrap_mode != TextServer.AUTOWRAP_OFF) or c is HFlowContainer:
				_set_text_width(c, value_width)
	_set_text_width(_title_label, pane)
	_set_text_width(_description, pane)
	_set_text_width(_tags, pane - _tags_key.get_combined_minimum_size().x \
		- _tags_row.get_theme_constant("separation"))
	# Same treatment for the callout's wrapped text — without a width
	# fit_content reports a height for its minimum width and the whole
	# dialog opens at 90% screen height with empty space.
	var hint_box := _hint.get_theme_stylebox("panel")
	var hint_row := _hint_text.get_parent() as Container
	_set_text_width(_hint_text, pane \
		- hint_box.get_margin(SIDE_LEFT) - hint_box.get_margin(SIDE_RIGHT) \
		- hint_row.get_theme_constant("separation") \
		- 16 * EditorInterface.get_editor_scale())
	_set_text_width(_note, content_width)


## Measures [param control] again at [param width] only when asked, and
## drops the height it had at the old width, which would grow the dialog.
func _set_text_width(control: Control, width: float) -> void:
	control.size.x = width
	control.update_minimum_size()
	control.size.y = 0


func _fetch_preview(url: String) -> void:
	if url.is_empty():
		return
	if _req != null:
		_req.queue_free()
	_req = HTTPRequest.new()
	_req.timeout = 30.0
	get_tree().root.add_child(_req)
	var req := _req
	# The request hangs on the root and outlives this dialog — and
	# teardown frees the request while the signal is still queued.
	# Capture both weakly, bail on either death.
	var rw := weakref(req)
	var wr := weakref(self)
	req.request_completed.connect(func(_r, code, _h, body):
		var r = rw.get_ref()
		if r == null:
			return
		r.queue_free()
		var o = wr.get_ref()
		if o == null:
			return
		o._req = null
		if code != 200:
			return
		var img: Image = PreviewMedia.image_from_buffer(body)
		if img != null:
			o._primary_loaded(ImageTexture.create_from_image(img)))
	if _req.request(url, [AcgApi.UA_HEADER]) != OK:
		_req.queue_free()
		_req = null


## Accept the streamed provider render unless a variation is already in
## charge. Provider downloads are slower than the local material rig, so
## without this ordering rule the correct variation can flash first and then
## be overwritten by stale catalog art.
func _primary_loaded(texture: Texture2D) -> void:
	_textures["primary"] = texture
	# ambientCG's primary is the same shaderball at higher resolution: replace
	# the small catalog duplicate and continue the current shaderball frame there.
	_textures.erase("thumb")
	if preview_state == PreviewMedia.STATE_PROVIDER_FALLBACK:
		_set_frame("primary")
	_rebuild_strip()


## Keep gallery tiles and textual map links on the same explicit state.
## Only real map states select a link; variation, views and fallbacks clear it.
func _sync_media_selection() -> void:
	for b in _strip.get_children():
		b.set_pressed_no_signal(b.get_meta("type") == _shown_type)
	PreviewMedia.mark_map_links(_maps_links, preview_state)


func _set_frame(type: String) -> void:
	_shown_type = type
	preview_state = PreviewMedia.STATE_PROVIDER_FALLBACK
	_preview.texture = _textures.get(type)
	_update_zoom_policy()
	_sync_media_selection()


func _rebuild_strip() -> void:
	for c in _strip.get_children():
		_strip.remove_child(c)
		c.queue_free()
	var edscale := EditorInterface.get_editor_scale()
	var accent := get_theme_color("accent_color", "Editor") if has_theme_color("accent_color", "Editor") else Color(0.35, 0.6, 1.0)
	for type in ["thumb", "primary"]:
		if not _textures.has(type):
			continue
		var b := Button.new()
		b.set_meta("type", type)
		b.custom_minimum_size = Vector2.ONE * 64 * edscale
		b.expand_icon = true
		b.icon = _textures[type]
		b.toggle_mode = true
		PreviewMedia.apply_outline_selection(b, accent, get_theme_color("font_color", "Label"))
		b.button_pressed = type == _shown_type
		b.tooltip_text = "Render" if type == "primary" else "Thumbnail"
		b.pressed.connect(_set_frame.bind(type))
		_strip.add_child(b)
	for state in _media_entry_order:
		if not _media_entries.has(state):
			continue
		var entry: Dictionary = _media_entries[state]
		if bool(entry.get("hidden", false)):
			continue
		var b := Button.new()
		b.set_meta("type", state)
		b.custom_minimum_size = Vector2.ONE * 64 * edscale
		b.expand_icon = true
		b.toggle_mode = true
		b.text = str(entry.get("label", "?"))
		b.tooltip_text = b.text
		b.clip_text = true
		var icon: Texture2D = _media_thumb_textures.get(state, _media_textures.get(state, null))
		if icon != null:
			b.icon = icon
			b.text = ""
		PreviewMedia.apply_outline_selection(b, accent, get_theme_color("font_color", "Label"))
		b.button_pressed = state == _shown_type
		b.pressed.connect(_on_media_activated.bind(state))
		_strip.add_child(b)



## Populate the shared canonical gallery media. Extraction stays in the provider API
## layer; this popup only consumes the normalized media entries.
func _configure_media_entries() -> void:
	_media_entries.clear()
	_media_entry_order.clear()
	var map_entries: Array = AcgApi.texture_media_entries(asset)
	var view_entries: Array = AcgApi.surface_preview_view_entries(asset)
	var fallbacks := [str(asset.get("thumbnail_url", "")), str(asset.get("preview_url", ""))]
	for e in PreviewMedia.dedupe_entries(map_entries, fallbacks):
		var map_state := PreviewMedia.state_for_map(e.get("key", "other"))
		_media_entries[map_state] = e
		_media_entry_order.append(map_state)
	for e in PreviewMedia.dedupe_entries(view_entries, fallbacks):
		var view_state := PreviewMedia.state_for_view(e.get("id", ""))
		if bool(e.get("probe", false)):
			e["hidden"] = true
		_media_entries[view_state] = e
		_media_entry_order.append(view_state)
		if bool(e.get("probe", false)):
			_probe_media_entry(e, str(asset.get("slug", "")))


## Optional provider renders are candidates, not catalog promises. Probe the
## tiny CDN variant and discard missing entries; only real views stay visible.
func _probe_media_entry(entry: Dictionary, slug: String) -> void:
	var url := str(entry.get("thumb_url", entry.get("url", "")))
	if url == "":
		return
	var req := HTTPRequest.new()
	req.timeout = 10.0
	get_tree().root.add_child(req)
	var state := PreviewMedia.state_for_view(entry.get("id", ""))
	var rw := weakref(req)
	var wr := weakref(self)
	req.request_completed.connect(func(_r, code, _h, _body):
		var r = rw.get_ref()
		if r != null:
			r.queue_free()
		var o = wr.get_ref()
		if o == null:
			return
		if str(o.asset.get("slug", "")) != slug:
			return
		if code == 200 and o._media_entries.has(state):
			var stored: Dictionary = o._media_entries[state]
			stored.erase("hidden")
			o._media_entries[state] = stored
			o._rebuild_strip()
			o._prefetch_media_thumb(state)
		else:
			o._remove_media_state(state))
	if req.request(url, [AcgApi.UA_HEADER], HTTPClient.METHOD_HEAD) != OK:
		req.queue_free()


func _remove_media_state(state: String) -> void:
	_media_entries.erase(state)
	_media_entry_order.erase(state)
	_rebuild_strip()


func _update_zoom_policy() -> void:
	if _preview == null:
		return
	var px := 0
	if _preview.texture != null:
		px = int(_preview.texture.get_size().x)
	_preview.interaction_enabled = PreviewMedia.zoom_enabled_for_state(preview_state, px)


func _on_media_activated(state: String) -> void:
	if not _media_entries.has(state):
		return
	_media_token += 1
	var token := _media_token
	preview_state = state
	_shown_type = state
	_sync_media_selection()
	if _media_textures.has(state):
		_preview.texture = _media_textures[state]
		_update_zoom_policy()
		return
	var entry: Dictionary = _media_entries[state]
	var url := str(entry.get("url", entry.get("full_url", "")))
	_fetch_media(state, url, token)


## Gallery thumbs prefetch independently of activation, so the strip reads as
## an image gallery rather than a row of text buttons. Full-resolution media
## still uses the state-machine path below.
func _prefetch_media_thumbs() -> void:
	for state in _media_entry_order:
		_prefetch_media_thumb(state)


func _prefetch_media_thumb(state: String) -> void:
	if not _media_entries.has(state) or _media_thumb_textures.has(state) 			or _media_thumb_reqs.has(state) or _media_textures.has(state):
		return
	var entry: Dictionary = _media_entries[state]
	if bool(entry.get("hidden", false)):
		return
	var url := str(entry.get("thumb_url", ""))
	if url == "":
		return
	var slug := str(asset.get("slug", ""))
	var req := HTTPRequest.new()
	req.timeout = 20.0
	get_tree().root.add_child(req)
	_media_thumb_reqs[state] = req
	var rw := weakref(req)
	var wr := weakref(self)
	req.request_completed.connect(func(_r, code, _h, body):
		var r = rw.get_ref()
		if r != null:
			r.queue_free()
		var o = wr.get_ref()
		if o == null:
			return
		o._media_thumb_reqs.erase(state)
		if str(o.asset.get("slug", "")) != slug:
			return
		if code != 200 or not o._media_entries.has(state):
			return
		var img: Image = PreviewMedia.image_from_buffer(body)
		if img == null:
			return
		var side := maxi(img.get_width(), img.get_height())
		if side > 128:
			img.resize(maxi(1, img.get_width() * 128 / side),
				maxi(1, img.get_height() * 128 / side), Image.INTERPOLATE_LANCZOS)
		o._media_thumb_textures[state] = ImageTexture.create_from_image(img)
		o._rebuild_strip())
	if req.request(url, [AcgApi.UA_HEADER]) != OK:
		_media_thumb_reqs.erase(state)
		req.queue_free()


## Lazy full-image fetch for one gallery state. The token and current state are
## checked at completion: a slow map/view answer can never steal the frame
## after the user picked another variation, map or provider fallback.
func _fetch_media(state: String, url: String, token: int) -> void:
	if url == "":
		_remove_media_state(state)
		return
	if _media_req != null:
		_media_req.cancel_request()
		_media_req.queue_free()
	_media_req = HTTPRequest.new()
	_media_req.timeout = 30.0
	get_tree().root.add_child(_media_req)
	var req := _media_req
	var rw := weakref(req)
	var wr := weakref(self)
	req.request_completed.connect(func(_r, code, _h, body):
		var r = rw.get_ref()
		if r != null:
			r.queue_free()
		var o = wr.get_ref()
		if o == null:
			return
		o._media_req = null
		if token != o._media_token:
			return
		if code != 200:
			o._media_answer_failed(state, url, token)
			return
		var img: Image = PreviewMedia.image_from_buffer(body)
		if img == null:
			o._media_answer_failed(state, url, token)
			return
		var tex := ImageTexture.create_from_image(img)
		o._media_textures[state] = tex
		o._rebuild_strip()
		if o.preview_state == state:
			o._preview.texture = tex
			o._update_zoom_policy())
	if _media_req.request(url, [AcgApi.UA_HEADER]) != OK:
		_media_req.queue_free()
		_media_req = null
		_media_failed(state)


## CDN map previews are an optimization, not a hard dependency: when one is
## missing or undecodable, retry the original provider file once before the
## slot is discarded.
func _media_answer_failed(state: String, url: String, token: int) -> void:
	if token != _media_token or not _media_entries.has(state):
		return
	var entry: Dictionary = _media_entries[state]
	var fallback := str(entry.get("full_url", ""))
	if fallback != "" and fallback != url:
		entry["url"] = fallback
		_media_entries[state] = entry
		_fetch_media(state, fallback, token)
		return
	_media_failed(state)


func _media_failed(state: String) -> void:
	_remove_media_state(state)
	if preview_state == state:
		if _textures.has("primary"):
			_set_frame("primary")
		elif _textures.has("thumb"):
			_set_frame("thumb")

## Vertical wheel over the strip pans it horizontally — the row is
## one thumbnail high, so vertical scrolling means nothing there.
func _on_strip_scroll_input(event: InputEvent) -> void:
	if not event is InputEventMouseButton or not event.pressed:
		return
	if not _strip_scroll.get_h_scroll_bar().visible:
		return
	var step := int(48 * EditorInterface.get_editor_scale())
	if event.button_index == MOUSE_BUTTON_WHEEL_UP:
		_strip_scroll.scroll_horizontal -= step
		_strip_scroll.accept_event()
	elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
		_strip_scroll.scroll_horizontal += step
		_strip_scroll.accept_event()


## Parameter rows like the site's asset page — only what exists shows.
## Children are removed before freeing: a queued child still counts in
## the container's min size until it dies, ghosting the rows of the last
## asset into the dialog's opening size on reuse.
func _fill_params() -> void:
	for c in _params.get_children():
		_params.remove_child(c)
		c.queue_free()
	var dim := get_theme_color("font_disabled_color", "Editor")
	for row in _rows():
		var key := Label.new()
		key.text = row[0]
		key.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
		key.add_theme_color_override("font_color", dim)
		_params.add_child(key)
		if row[0] == "Colors":
			_params.add_child(_swatches(asset.get("colors", [])))
		elif row[0] == "Maps":
			var accent := get_theme_color("accent_color", "Editor")
			var normal := get_theme_color("font_color", "Label")
			_maps_links = PreviewMedia.map_links(_media_entries, _media_entry_order,
				accent, Callable(self, "_on_media_activated"), normal,
					get_theme_font("font", "Label"), get_theme_font_size("font_size", "Label"))
			_params.add_child(_maps_links)
		else:
			var value := Label.new()
			value.text = row[1]
			value.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			value.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			_params.add_child(value)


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


func _selected_tags_query() -> String:
	var tags: Array = asset.get("tags", [])
	var parts := PackedStringArray()
	for idx in _selected_tag_indices:
		if idx >= 0 and idx < tags.size():
			parts.append(str(tags[idx]))
	return " ".join(parts)


func _fill_tags(hovered := -1) -> void:
	var tags: Array = asset.get("tags", [])
	_tags_row.visible = not tags.is_empty()
	var hover := get_theme_color("accent_color", "Editor").to_html()
	var links := PackedStringArray()
	for i in tags.size():
		var tag := str(tags[i]).replace("[", "[lb]")
		var link := "[url=%d]%s[/url]" % [i, tag]
		if i in _selected_tag_indices:
			links.append("[color=#%s][u]%s[/u][/color]" % [hover, link])
		elif i == hovered:
			links.append("[color=#%s]%s[/color]" % [hover, link])
		else:
			links.append(link)
	_tags.text = ", ".join(links)


func _fill_files(res_hint: String) -> void:
	_file_option.clear()
	for i in _files.size():
		_file_option.add_item(str(_files[i].get("label", "?")), i)
		_file_option.set_item_metadata(i, _files[i])
	var pick := AcgApi.pick_default(_files, res_hint, _fmt_hint)
	if pick >= 0:
		_file_option.select(pick)
	_file_option.disabled = _file_option.item_count == 0


## Download / Downloading… / Show File — the tab answers via state_getter.
func refresh_state() -> void:
	_ensure_matinst_listener()
	var st: Dictionary = state_getter.call() if state_getter.is_valid() else {}
	_refresh_switcher(st)
	var dir := str(st.get("dir", ""))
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
	_action.disabled = false
	if st.get("downloading", false):
		_action.text = "Downloading…"
		_action.disabled = true
		return
	if not dir.is_empty():
		_action.text = "Show File"
		_action.tooltip_text = "Show the downloaded folder in the file manager."
		return
	_action.text = "Download"
	_action.tooltip_text = ""
	_action.disabled = _file_option.item_count == 0


func _on_action() -> void:
	var st: Dictionary = state_getter.call() if state_getter.is_valid() else {}
	var dir := str(st.get("dir", ""))
	if not dir.is_empty():
		FileReveal.reveal(dir, "ambientcg")
		hide()
		return
	var i := _file_option.selected
	if i >= 0 and i < _files.size():
		download_requested.emit(asset, _files[i])


func _make_link(label: Label, tooltip: String, on_click: Callable) -> void:
	PreviewMedia.apply_text_link(label, get_theme_color("accent_color", "Editor"),
		get_theme_color("font_color", "Label"), tooltip, on_click)


func _close_if_outside() -> void:
	if not is_inside_tree() or not visible or has_focus() \
			or _shown_frame == Engine.get_process_frames():
		return
	if not get_tree().root.has_focus():
		return
	for w in find_children("*", "Window", true, false):
		if w.visible:
			return
	hide()


## "05 Nov 2026" from the API's ISO date, or "".
static func _date(iso: String) -> String:
	var parts := iso.split("-")
	if parts.size() != 3 or not parts[0].is_valid_int():
		return ""
	return "%02d %s %s" % [int(parts[2]), MONTHS[clampi(int(parts[1]), 1, 12) - 1], parts[0]]


static func _thousands(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = " " + s.right(3) + out
		s = s.left(s.length() - 3)
	return ("-" if n < 0 else "") + s + out


## The details surface of the same family state the cards and the quick
## tile share: resolve the download dir's material family and hand it to
## the dots. Type gate matches the tile's; material_file_in is the real
## filter — folders without a material .tres never grow the row.
func _refresh_switcher(st: Dictionary) -> void:
	if _switcher == null:
		return
	var dir := str(st.get("dir", ""))
	if dir == "" or str(asset.get("type", "")).to_lower() not in ["material", "texture"]:
		_switcher_root = ""
		_switcher.setup("")
		if _add_instance_btn != null:
			_add_instance_btn.visible = false
		return
	_switcher_root = MatInst.material_file_in(dir)
	_switcher.setup(_switcher_root)
	if _add_instance_btn != null:
		_add_instance_btn.visible = _switcher_root != ""
	# Consistency with cards/quick tile: if a variation is already active when
	# the popup opens, the large preview starts there too — not on stale
	# provider catalog art. Provider imagery remains available through the
	# popup's normal frame controls.
	_render_active_variation()


## Create another member of the visible family without leaving the popup.
## The instance bus refreshes the dots; the scan registers the new resource
## for the FileSystem dock and subsequent drags. update_file() was probed
## here and does not add previously unknown files — it only refreshes
## files the editor filesystem already knows.
func _create_material_instance() -> void:
	if _switcher_root == "":
		return
	var new_path := MatInst.create_instance(_switcher_root)
	if new_path == "":
		return
	var efs := EditorInterface.get_resource_filesystem()
	if efs != null:
		efs.scan()


## MARK: variation preview
#
# Clicking a variation dot anywhere (this popup's row, a card, the quick
# tile) renders the active member's material sphere into the big preview
# as the strip's "variation" frame — the provider render stays one strip
# toggle away. Renders go through the popup's own a2g_thumbs rig: same
# engine-preview lighting, disk-cached per file content, so stepping
# back and forth costs nothing after the first pass.

func _exit_tree() -> void:
	if _matinst_listener.is_valid():
		MatInst.remove_listener(_matinst_listener)
	if _preview_listener.is_valid():
		var mat_hub := MatPrev.existing_hub()
		if mat_hub != null and mat_hub.material_preview_dirty.is_connected(_preview_listener):
			mat_hub.material_preview_dirty.disconnect(_preview_listener)


## Named rather than lambda-bound listener: hot-reloading a popup script
## must not turn registration into a different Callable identity. Re-adding
## is harmless because a2g_material_instances deduplicates listeners.
func _ensure_matinst_listener() -> void:
	_matinst_listener = _on_matinst_active_changed
	MatInst.add_listener(_matinst_listener)


func _on_matinst_active_changed(changed_root: String) -> void:
	if changed_root == _switcher_root and visible:
		_render_active_variation()


## The popup's own dot row is the most direct possible activation path.
## The global listener normally renders the same request first; then this
## merely coalesces/hits the same material request. If hot reload or a
## plugin update dropped the central registration while this popup stayed
## open, this local event still guarantees the click switches the preview
## and re-heals the cross-surface listener for subsequent external picks.
func _on_switcher_variation_activated(_root_path: String, _member_path: String) -> void:
	# The global listener normally already made this same request during
	# set_active(). Only render here when that registration was absent —
	# otherwise every warm click would do the content-signature/cache/UI
	# application work twice.
	var had_global_listener := MatInst.has_listener(_matinst_listener)
	_ensure_matinst_listener()
	if not had_global_listener:
		_render_active_variation()


func _render_active_variation(force_refresh := false) -> void:
	if _switcher_root == "" or _thumbs == null:
		return
	var active := MatInst.active_for(_switcher_root)
	if active == "" or not FileAccess.file_exists(active):
		return
	preview_state = PreviewMedia.STATE_VARIATION
	_shown_type = "variation"
	_sync_media_selection()
	_thumbs.request_material(active, active, force_refresh, DETAILS_VARIATION_RENDER_SIZE)


func _on_variation_rendered(payload: Variant, texture: Texture2D) -> void:
	# Stale answers drop: the pick may have moved on while the rig worked.
	if str(payload) != MatInst.active_for(_switcher_root):
		return
	if preview_state != PreviewMedia.STATE_VARIATION:
		return
	# Straight into the big preview — deliberately NOT a strip frame:
	# stacking provider render and variation spheres as peers made the
	# strip read as a gallery of equals, which it is not. The variation
	# dots above are the switching UI; opening the popup starts at the shared
	# active variation rather than stale provider art.
	_shown_type = "variation"
	preview_state = PreviewMedia.STATE_VARIATION
	_preview.texture = texture
	_sync_media_selection()
	_update_zoom_policy()
	_rebuild_strip()
