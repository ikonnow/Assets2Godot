@tool
extends PopupPanel
## The compact right-click tile for remote-provider cards: the asset
## title, the file/format picker and a Download action, plus a row of
## secondary actions (details link, provider page, reveal the
## downloaded folder) — the details popup's footer as a small tile
## floating under the cursor.
##
## Everything it shows comes from the card's remote_* payload keys
## (spec §3d), so remote providers and the BlendKit gallery (via
## install_bk_quick_download) share this surface without per-provider
## menus. remote_options answers through a callback, so providers whose
## file list needs a fetch may answer late — the picker waits on
## "Loading…" until then.

const MatInst = preload("res://addons/a2g/a2g/a2g_material_instances.gd")
const FileReveal = preload("res://addons/a2g/ui/file_reveal.gd")
const MatPrev = preload("res://addons/a2g/a2g/a2g_material_previews.gd")

var _title: Label
var _options: OptionButton
var _dl_btn: Button
var _note: Label
var _actions: HBoxContainer
var _car_thumb: TextureRect
var _car_left: Button
var _car_right: Button
var _car_root := ""
var _car_listener := Callable()
var _preview_listener := Callable()
var _entry := {}
var _card: Control


class DragThumb:
	extends TextureRect
	const DRAG_PREVIEW_SIZE := 40.0
	var member_path := ""

	func _get_drag_data(_pos: Vector2) -> Variant:
		if member_path == "" or not FileAccess.file_exists(member_path):
			return null
		if texture != null and get_viewport() != null and get_viewport().gui_is_dragging():
			var preview := Control.new()
			var tr := TextureRect.new()
			tr.texture = texture
			tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			var edscale := EditorInterface.get_editor_scale()
			tr.custom_minimum_size = Vector2.ONE * DRAG_PREVIEW_SIZE * edscale
			preview.add_child(tr)
			tr.position = -Vector2.ONE * DRAG_PREVIEW_SIZE * 0.5 * edscale
			set_drag_preview(preview)
		return {"type": "files", "files": [member_path]}


func _ready() -> void:
	var edscale := EditorInterface.get_editor_scale()
	# Compact but consistent with the details dialogs: a real padding frame
	# and square content corners. Native window corners are the OS compositor's
	# job; painting rounded content corners inside a popup requires per-pixel
	# transparency, which projects neither enable by default nor support
	# reliably on every Windows/Vulkan/driver combination.
	var panel := StyleBoxFlat.new()
	panel.bg_color = get_theme_color("base_color", "Editor").darkened(0.18)
	panel.set_corner_radius_all(0)
	panel.set_border_width_all(maxi(1, int(1 * edscale)))
	panel.border_color = get_theme_color("contrast_color", "Editor")
	var pad := int(10 * edscale)
	panel.content_margin_left = pad
	panel.content_margin_right = pad
	panel.content_margin_top = pad
	panel.content_margin_bottom = pad
	add_theme_stylebox_override("panel", panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", int(8 * edscale))
	add_child(box)
	var title_row := HBoxContainer.new()
	title_row.add_theme_constant_override("separation", int(2 * edscale))
	box.add_child(title_row)
	_car_left = _arrow_btn("ArrowLeft", "Previous variation", -1)
	_car_left.visible = false
	title_row.add_child(_car_left)
	_car_thumb = DragThumb.new()
	_car_thumb.gui_input.connect(func(event: InputEvent):
		if event is InputEventMouseButton:
			if event.button_index == MOUSE_BUTTON_LEFT and event.pressed and event.double_click:
				MatInst.open_in_editor(_car_thumb.member_path)
				_car_thumb.accept_event())
	_car_thumb.custom_minimum_size = Vector2.ONE * 34 * edscale
	_car_thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_car_thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_car_thumb.visible = false
	title_row.add_child(_car_thumb)
	_title = Label.new()
	_title.clip_text = true
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title.add_theme_font_size_override("font_size",
		get_theme_font_size("font_size", "Label") + 1)
	title_row.add_child(_title)
	_car_right = _arrow_btn("ArrowRight", "Next variation", 1)
	_car_right.visible = false
	title_row.add_child(_car_right)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", int(6 * edscale))
	box.add_child(row)
	_options = OptionButton.new()
	_options.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_options.clip_text = true
	_options.fit_to_longest_item = false
	_options.custom_minimum_size.x = int(150 * edscale)
	_options.item_selected.connect(func(_i): _refresh_state())
	row.add_child(_options)
	_dl_btn = Button.new()
	_dl_btn.text = "Download"
	_dl_btn.pressed.connect(_on_download)
	row.add_child(_dl_btn)
	_note = Label.new()
	_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_note.add_theme_color_override("font_color",
		get_theme_color("font_disabled_color", "Editor"))
	_note.visible = false
	box.add_child(_note)
	_actions = HBoxContainer.new()
	_actions.alignment = BoxContainer.ALIGNMENT_END
	_actions.add_theme_constant_override("separation", int(2 * edscale))
	box.add_child(_actions)
	# Same family state as the card dots: an arrow press here re-marks
	# every card of this family through the shared listener.
	_car_listener = func(changed_root: String):
		if changed_root == _car_root:
			_rebuild_carousel()
	MatInst.add_listener(_car_listener)
	_preview_listener = func(path: String, material: Material):
		if _car_root != "" and path == MatInst.active_for(_car_root):
			_queue_carousel_preview(path, material)
	var mat_hub := MatPrev.hub()
	if mat_hub != null and not mat_hub.material_preview_dirty.is_connected(_preview_listener):
		mat_hub.material_preview_dirty.connect(_preview_listener)


## Opens the tile under the cursor for the card's remote_* [param entry].
## reset_size first so the window clamps to its real minimum, positioned
## like the context menu and kept on screen like polygon_filter does.
func open_for(card: Control, entry: Dictionary) -> void:
	_entry = entry
	_card = card
	var edscale := EditorInterface.get_editor_scale()
	_title.text = str(entry.get("remote_title", entry.get("remote_slug", "")))
	_title.tooltip_text = _title.text
	_title.custom_minimum_size.x = 170 * edscale
	_rebuild_actions()
	_rebuild_carousel()
	_options.clear()
	_options.add_item("Loading files…")
	_options.set_item_metadata(0, null)
	_options.disabled = true
	_set_note("")
	_refresh_state()
	reset_size()
	# Don't trust reset_size() alone: contents_min is frozen at popup
	# time, so a transiently long state note (a download's error message
	# can carry full paths/curl output) would stretch the tile across
	# the whole pane and never shrink back — cap it to tile proportions.
	size = get_contents_minimum_size()
	var window := card.get_window()
	size.x = mini(size.x, window.size.x)
	size.y = mini(size.y, mini(window.size.y, int(240 * edscale)))
	var pos: Vector2 = card.get_screen_position() + card.get_local_mouse_position() \
		+ Vector2.ONE * 4 * edscale
	# Clamp against the window hosting the card — get_window() on a
	# Window-derived node returns the node itself (position 0,0), which
	# would pin the tile to the monitor's top-left corner.
	pos.x = clampf(pos.x, window.position.x, window.position.x + window.size.x - size.x)
	pos.y = clampf(pos.y, window.position.y, window.position.y + window.size.y - size.y)
	popup(Rect2i(Vector2i(pos), size))
	var fetcher: Variant = entry.get("remote_options")
	if fetcher is Callable:
		fetcher.call(func(options, default_idx): _fill_options(options, default_idx))
	else:
		_fill_options([], -1)


func _fill_options(options: Array, default_idx: int) -> void:
	_options.clear()
	for i in options.size():
		_options.add_item(str(options[i].get("label", "?")), i)
		_options.set_item_metadata(i, options[i])
	_options.disabled = options.is_empty()
	if options.is_empty():
		_set_note("No downloadable files.")
	elif default_idx >= 0 and default_idx < options.size():
		_options.select(default_idx)
	elif _options.selected < 0:
		_options.select(0)
	_refresh_state()


func _selected_option() -> Variant:
	if _options.selected < 0:
		return null
	return _options.get_item_metadata(_options.selected)


## The button's label/state/note from the provider's remote_state answer
## ({label, enabled, note}); defaults to a plain enabled Download.
func _refresh_state() -> void:
	var st := {"label": "Download", "enabled": true, "note": ""}
	var state_cb: Variant = _entry.get("remote_state")
	if state_cb is Callable:
		var opt: Variant = _selected_option()
		var r: Variant = state_cb.call(opt.get("data") if opt is Dictionary else null)
		if r is Dictionary:
			st.merge(r, true)
	_dl_btn.text = str(st.get("label", "Download"))
	_dl_btn.disabled = not bool(st.get("enabled", true)) \
		or _options.item_count == 0 or _options.disabled
	_set_note(str(st.get("note", "")))


func _set_note(text: String) -> void:
	# A state note may carry a download's raw error (paths, curl output)
	# — the tile stays a compact tile: a few wrapped lines here, the
	# whole message on hover, like the editor's own truncated labels.
	const NOTE_MAX := 160
	_note.text = text.left(NOTE_MAX - 1) + "…" if text.length() > NOTE_MAX else text
	_note.tooltip_text = text
	_note.visible = not text.is_empty()


## Hands the chosen option's data to the provider's remote_download —
## whatever it does next (queue, daemon task) is its own. The tile closes
## like the context menu would after a pick.
func _on_download() -> void:
	var opt: Variant = _selected_option()
	var download: Variant = _entry.get("remote_download")
	if download is Callable:
		download.call(opt.get("data") if opt is Dictionary else null)
	hide()


## The secondary row, rebuilt per entry: details link, provider page,
## and the downloaded-folder actions only while the folder exists.
func _rebuild_actions() -> void:
	for c in _actions.get_children():
		_actions.remove_child(c)
		c.queue_free()
	var details: Variant = _entry.get("remote_details")
	if details is Callable:
		var b := LinkButton.new()
		b.text = "Details…"
		b.pressed.connect(func(): hide(); details.call())
		_actions.add_child(b)
	var url := str(_entry.get("remote_url", ""))
	if not url.is_empty():
		_actions.add_child(_icon_btn("ExternalLink",
			"Open on %s" % str(_entry.get("remote_site", "the provider site")),
			func(): OS.shell_open(url)))
	var dir_cb: Variant = _entry.get("remote_dir")
	var dir := str(dir_cb.call()) if dir_cb is Callable else ""
	if not dir.is_empty():
		_actions.add_child(_icon_btn("Folder", "Show in File Manager",
			func(): OS.shell_show_in_file_manager(dir)))
		# Material instancing rides the same gate as the drag contract
		# (a2g_ui._material_file_for): kind material/texture plus a
		# material file on disk. Sits before Remove — destructive stays
		# the rightmost action.
		if str(_entry.get("remote_kind", "")).to_lower() in ["material", "texture"] \
				and MatInst.material_file_in(dir) != "":
			_actions.add_child(_icon_btn("Add",
				"New material instance",
				func(): _create_instance(dir), "Inst."))
		# Provider-specific material generation (substance bitmap exports)
		# — the provider answers applicability through the state callable,
		# the tile only renders what it is told: nothing when the answer
		# is empty, open when a material exists, generate when it can be.
		var gen_state_cb: Variant = _entry.get("remote_gen_material_state")
		var gen_cb: Variant = _entry.get("remote_gen_material")
		if gen_state_cb is Callable and gen_cb is Callable:
			var gst: Variant = gen_state_cb.call()
			if gst is Dictionary and not gst.is_empty():
				if gst.has("existing"):
					_actions.add_child(_icon_btn("StandardMaterial3D",
						"Select the generated material in the FileSystem dock",
						func(): hide(); FileReveal.reveal(str(gst.get("existing")),
							str(gst.get("provider", ""))), "Mat."))
				elif bool(gst.get("generate", false)):
					_actions.add_child(_icon_btn("StandardMaterial3D",
						"Generate material — wires the exported substance bitmaps into a .tres next to them",
						func(): _generate_and_reveal(gen_cb, str(gst.get("provider", ""))), "Gen."))
		var delete_cb: Variant = _entry.get("remote_delete")
		if delete_cb is Callable:
			_actions.add_child(_icon_btn("Remove",
				"Delete downloaded files (moves to system trash)",
				func(): _confirm_delete(dir, delete_cb)))


## One click = one instance: written next to the root material, then the
## tile closes and the FileSystem dock reveals the new file — the
## import dialog's scan+navigate pair. Editing is the inspector's job.
func _create_instance(dir: String) -> void:
	var mat_file := MatInst.material_file_in(dir)
	if mat_file == "":
		return
	var new_path := MatInst.create_instance(mat_file)
	if new_path == "":
		_set_note("Couldn't create a material instance — see the output log.")
		return
	hide()
	# scan() is async — a bare navigate would race it on big projects,
	# so navigation runs once immediately (fast scans) and once more
	# when the scan settles. The scan itself still refreshes the
	# downloads panes listening to filesystem_changed.
	var efs := EditorInterface.get_resource_filesystem()
	var fsd := EditorInterface.get_file_system_dock()
	# Only the scan-settled navigate: a freshly written instance is always
	# a filesystem change, so the signal always fires — and the immediate
	# one would error noisily for a path the scan hasn't registered yet
	# (gdignore'd test fixtures never register at all — the get_file_type
	# guard keeps both cases silent).
	if fsd != null and efs != null:
		var reveal := func():
			if efs.get_file_type(new_path) != "":
				fsd.navigate_to_path(new_path)
		efs.filesystem_changed.connect(reveal, CONNECT_ONE_SHOT)
	if efs != null:
		efs.scan()


## Runs the provider's generation callable, then reveals the written
## material like a freshly created instance. An empty answer means the
## export is not there (yet) — the note says so instead of failing silent.
func _generate_and_reveal(gen_cb: Callable, provider := "") -> void:
	var path := str(gen_cb.call())
	if path == "":
		_set_note("No material written — export the bitmaps in Substance Player first.")
		return
	hide()
	FileReveal.reveal(path, provider)


## MARK: variation carousel
#
## Families with 2+ members turn the tile's title row into the stepping
## control: arrows left/right around the active variation's sphere
## preview, and the title itself IS the variation's name — a separate
## row would duplicate what the title already says. The arrows never
## wrap — first position shows only "next", last only "previous", so
## the row itself says where the ends are. The pick is shared session
## state (MatInst): the card dots follow live, the next drag carries it.

func _exit_tree() -> void:
	if _car_listener.is_valid():
		MatInst.remove_listener(_car_listener)
	if _preview_listener.is_valid():
		var mat_hub := MatPrev.existing_hub()
		if mat_hub != null and mat_hub.material_preview_dirty.is_connected(_preview_listener):
			mat_hub.material_preview_dirty.disconnect(_preview_listener)


func _arrow_btn(icon_name: String, tip: String, dir: int) -> Button:
	var b := _icon_btn(icon_name, tip, func(): _step_variation(dir))
	b.flat = true
	return b


func _step_variation(dir: int) -> void:
	if _car_root == "":
		return
	var family := MatInst.family_of(_car_root)
	if family.size() < 2:
		return
	var idx := family.find(MatInst.active_for(_car_root))
	var next := clampi(idx + dir, 0, family.size() - 1)
	if next != idx:
		MatInst.set_active(_car_root, family[next])


## Rebuilds the row from file state — the same self-healing rule as the
## card dots: membership is re-read every time, so a deleted variation
## or a freshly created one never leaves the row stale.
func _rebuild_carousel() -> void:
	_car_root = ""
	_car_left.visible = false
	_car_right.visible = false
	_car_thumb.visible = false
	var dir_cb: Variant = _entry.get("remote_dir")
	if not dir_cb is Callable:
		return
	var dir := str(dir_cb.call())
	if dir == "" or str(_entry.get("remote_kind", "")).to_lower() not in ["material", "texture"]:
		return
	var root := MatInst.material_file_in(dir)
	if root == "":
		return
	var family := MatInst.family_of(root)
	if family.size() < 2:
		return
	_car_root = root
	var active := MatInst.active_for(root)
	var idx := maxi(family.find(active), 0)
	# The variation owns the title row: its name replaces the asset
	# title (the asset's stem is its prefix anyway), the arrows step it
	# without wrapping — the missing arrow IS the end-of-list cue.
	var display := active.get_file().get_basename()
	_title.text = display
	_title.tooltip_text = display
	_car_left.visible = idx > 0
	_car_right.visible = idx < family.size() - 1
	_car_thumb.tooltip_text = display
	_car_thumb.member_path = active
	# No editor type-icon placeholder here: it flashes as a multicolored
	# wire cube before the real material sphere arrives. Stay transparent
	# until the queued render answers, like the card/details dots.
	_car_thumb.texture = null
	_queue_carousel_preview(active, null)
	_car_thumb.visible = true


func _queue_carousel_preview(path: String, material: Material = null) -> void:
	if not path.begins_with("res://"):
		return
	var previewer := EditorInterface.get_resource_previewer()
	if previewer == null:
		return
	if material == null:
		material = ResourceLoader.load(path) as Material
	if material != null:
		previewer.queue_edited_resource_preview(material, self, "_on_carousel_preview", path)
	else:
		previewer.queue_resource_preview(path, self, "_on_carousel_preview", path)


func _on_carousel_preview(path: String, preview: Texture2D, thumbnail: Texture2D, userdata: Variant) -> void:
	if str(userdata) != MatInst.active_for(_car_root):
		return  # a step happened while the queue worked — stale answer
	var tex := thumbnail if thumbnail != null else preview
	if tex != null:
		_car_thumb.texture = tex


## The destructive action never runs silently: a confirm dialog in the
## card's own window (parenting it to this transient tile would hide the
## dialog with the tile) — same convention as the FileSystem dock.
func _confirm_delete(dir: String, delete_cb: Callable) -> void:
	hide()
	var confirm := ConfirmationDialog.new()
	confirm.title = "Delete downloaded files"
	var text := "Delete the downloaded files for \"%s\"?\n%s" % [_title.text, dir]
	# Instances are user-authored files inside provider-managed territory
	# — the only ones the trash would take that the provider can't
	# re-deliver, so they earn an explicit count in the warning.
	var inst := MatInst.instances_in(dir)
	if not inst.is_empty():
		text += "\n\nThe folder contains %d material instance%s — your own variations — which will be deleted too." \
			% [inst.size(), "" if inst.size() == 1 else "s"]
	text += "\n\nThe folder is moved to the system trash."
	confirm.dialog_text = text
	confirm.ok_button_text = "Delete"
	confirm.confirmed.connect(func():
		delete_cb.call()
		confirm.queue_free())
	confirm.canceled.connect(confirm.queue_free)
	(_card if is_instance_valid(_card) else get_tree().root).add_child(confirm)
	confirm.popup_centered()


func _icon_btn(icon_name: StringName, tooltip: String, on_press: Callable, fallback_text := "") -> Button:
	var b := Button.new()
	b.theme_type_variation = "FlatButton"
	var theme := EditorInterface.get_editor_theme()
	if theme and theme.has_icon(icon_name, &"EditorIcons"):
		b.icon = theme.get_icon(icon_name, &"EditorIcons")
	elif fallback_text != "":
		# A missing editor icon must not leave a blank button — the
		# fallback keeps the action readable on any theme/version.
		b.text = fallback_text
	b.tooltip_text = tooltip
	b.pressed.connect(on_press)
	return b
