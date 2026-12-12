@tool
extends AcceptDialog
## Settings opened from the Blendkit or A2G menu. Changes apply right away.
## Project rows save to project.godot under blendkit/*; Editor and
## Assets2Godot rows save to editor settings under blendkit/* and
## assets2godot/* — all visible in Project/Editor Settings too.

const BlenderImport = preload("res://addons/assets2godot/blender_import.gd")
const A2GUI = preload("res://addons/assets2godot/a2g/a2g_ui.gd")
const AcgApi = preload("res://addons/assets2godot/a2g/ambientcg_api.gd")
const AcgTerrain = preload("res://addons/assets2godot/a2g/a2g_terrain.gd")
const BlenderImportDialog = preload("res://addons/assets2godot/ui/blender_import_dialog.gd")
const ClientConnection = preload("res://addons/assets2godot/client_connection.gd")
const GalleryApi = preload("res://addons/assets2godot/ui/gallery/gallery_api.gd")

var plugin: EditorPlugin

var _grid: GridContainer
# The active row target (left first) — _use_column() retargets _grid.
var _columns: HBoxContainer
var _grid_left: GridContainer
var _grid_right: GridContainer
## Vertical whitespace ahead of a section's caps header — one value for
## every section in the dialog, deliberately under the row pitch so the
## grouping reads without wasting the small-screen budget.
const SECTION_GAP := 7.0
## Caps row height — a touch taller than the letterspaced line needs,
## so a few px of breathing room open under the header. In-row height
## is the fine-grained knob; a spacer row costs a full separation extra.
const UNDER_CAPS_ROW := 29.0

var _stream_box: VBoxContainer
var _contact_box: VBoxContainer
var _stream_help: Button
var _contact_help: Button
var _download_dir: LineEdit
var _download_dir_dialog: EditorFileDialog
var _model_format: OptionButton
var _blend_import: Button
# Opened from the Blender Import row, back to Settings after Apply or Cancel.
var _blender_import_dialog: BlenderImportDialog
var _resolution: OptionButton
var _uuid_names: OptionButton
var _port: OptionButton
var _log_level: OptionButton
var _a2g_view: OptionButton
var _a2g_thumb: OptionButton
var _a2g_cap: OptionButton
var _a2g_files: CheckBox
var _dl_on_drop: CheckBox
var _texture_streaming: CheckBox
var _streamed_imports: CheckBox
var _stream_warning: Label
var _contact_shadows: CheckBox
var _contact_warning: Label
var _a2g_panel: OptionButton
var _a2g_tablogos: CheckBox
# Provider tab switches — provider key → its CheckBox, same rows the
# A2G menu offers above its fine-tuning shortcuts.
var _prov_checks := {}
var _player_path: LineEdit
var _player_dialog: EditorFileDialog
var _terrain_extent: SpinBox
var _terrain_relief: SpinBox
var _terrain_res: OptionButton
var _tex_format: OptionButton
var _fmt_rows := {}
var _res_rows := {}
# Texture-bearing providers with a jpg/png choice — values in the
# provider's own casing (Polyhaven lists lowercase resolutions).
const PROVIDER_DEFAULTS := [
	{"key": "ambientcg", "title": "ambientCG", "res": ["1K", "2K", "4K", "8K"]},
	{"key": "polyhaven", "title": "Polyhaven", "res": ["1k", "2k", "4k", "8k"]},
]


## Called by the menu once the plugin is known.
func setup(new_plugin: EditorPlugin) -> void:
	plugin = new_plugin
	title = "Assets to Godot Settings"
	# No footer button — the window's own close control does it; hiding
	# the OK button collapses the empty footer row with it.
	get_ok_button().hide()
	var edscale := EditorInterface.get_editor_scale()
	# Two side-by-side label|control grids like the details popup's
	# left/right panes — the single 30-row strip overflowed smaller
	# screens — plus a full-width bottom strip for the experimental
	# Godot 4.8 sections. _section/_row always add to whatever _grid
	# points at; _use_column() retargets it, so the rows below read
	# unchanged. The HBox fills the content width, so the outer column
	# edges land flush with the dialog's symmetric content margins.
	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", int(14 * edscale))
	add_child(vbox)
	_columns = HBoxContainer.new()
	_columns.add_theme_constant_override("separation", int(28 * edscale))
	_columns.alignment = BoxContainer.ALIGNMENT_BEGIN
	_columns.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vbox.add_child(_columns)
	_grid_left = _make_column_grid(edscale)
	_grid_right = _make_column_grid(edscale)
	_columns.add_child(_grid_left)
	_columns.add_child(_grid_right)
	# The experimental Godot 4.8 sections sit side by side in a
	# separated full-width bottom band. Their checkboxes are
	# self-explaining, so the band drops the label|control grid —
	# the warning prose autowraps across the full half width instead
	# of starving in a narrow control column.
	# On pre-4.8 editors both sections gate away — without the gate the
	# separator and the empty band would linger as a stray line.
	var show_bottom: bool = plugin.streamed_texture_import_supported() 		or plugin.contact_shadows_supported()
	if show_bottom:
		vbox.add_child(HSeparator.new())
	var bottom := HBoxContainer.new()
	bottom.add_theme_constant_override("separation", int(28 * edscale))
	bottom.alignment = BoxContainer.ALIGNMENT_BEGIN
	bottom.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if show_bottom:
		vbox.add_child(bottom)
		# Same rhythm as the column grids — the default box separation ran
		# tighter, so the gap under the band's caps visibly differed from
		# the sections above.
		_stream_box = VBoxContainer.new()
		_stream_box.add_theme_constant_override("separation", int(6 * edscale))
		_stream_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_contact_box = VBoxContainer.new()
		_contact_box.add_theme_constant_override("separation", int(6 * edscale))
		_contact_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		bottom.add_child(_stream_box)
		bottom.add_child(_contact_box)
	_grid = _grid_left

	_section("Providers", "Which provider tabs the panel shows.\nSaved in your editor settings — the A2G menu's check rows toggle the same settings.")
	for p in plugin.PROVIDERS:
		var key := str(p.get("key", ""))
		var title_p := str(p.get("title", key))
		var check := CheckBox.new()
		check.text = "Show the %s tab" % title_p
		# .bind() freezes the key — a lambda's capture of the loop var
		# would alias every row to the last provider.
		check.toggled.connect(_on_provider_enabled.bind(key))
		_row(title_p, check, "Show the %s tab.%s" % [title_p,
			" The Client keeps running — the A2G index needs it." if bool(p.get("daemon", false)) \
				else " Its catalog never fetches while off."])
		_prov_checks[key] = check

	_use_column(_grid_right)
	_section("Panel", "The A2G panel itself — where it lives and how its tabs look.\nSaved in your editor settings. Also in Editor Settings → assets2godot.")
	if plugin.native_main_dock():
		var native_hint := Label.new()
		native_hint.name = "A2GPanelNativeHint"
		native_hint.text = "Native editor dock"
		native_hint.mouse_filter = Control.MOUSE_FILTER_PASS
		_row("Assets to Godot panel", native_hint, "Godot 4.8 manages A2G as a native editor dock.\nUse the dock's ⋮ menu for position, floating and close; there is no Embedded/Docked compatibility mode on this version.")
	else:
		_a2g_panel = _options(["Embedded (main screen)", "Docked"])
		_a2g_panel.item_selected.connect(func(i): plugin.set_panel_mode(i))
		_row("Assets to Godot panel", _a2g_panel, "Where the A2G panel opens.\nEmbedded keeps it inside its own main screen; Docked moves it into a native editor dock — the dock's ⋮ menu then offers dock position, floating and close, and the header button toggles the same setting.")
	_a2g_tablogos = CheckBox.new()
	_a2g_tablogos.text = "Show provider logos in the main tabs"
	_a2g_tablogos.toggled.connect(plugin.set_tab_logos)
	_row("Provider logos", _a2g_tablogos, "Marks BlendKit, Polyhaven and ambientCG tabs with their provider logo.\nOff keeps the tabs text-only like the editor's own — the A2G menu's 'Provider logos in tabs' toggles the same setting.")

	_section("Download defaults", "Which option drag & drop, the quick-download tile and the details popup preselect for texture-bearing providers.\nProvider rows override the global default; 'Provider default' inherits it.\nAlso in Editor Settings → assets2godot.")
	_tex_format = _options(["Auto", "JPEG", "PNG"])
	_tex_format.item_selected.connect(func(i): _set_es("assets2godot/texture_format", ["auto", "jpg", "png"][i]))
	_row("Texture format", _tex_format, "Default map format for new texture downloads.\nAuto picks PNG when the asset ships an opacity map (alpha needs lossless edges) and JPEG otherwise — JPEG is ~3× smaller.\nPNG keeps mask edges lossless; JPEG still renders transparent through the alpha bake, just with softer/noisier cutout edges.")
	for p in PROVIDER_DEFAULTS:
		var fmt := _options(["Provider default", "Auto", "JPEG", "PNG"])
		# .bind() freezes the provider key — a lambda's capture of the
		# loop var would alias every row to the last provider.
		fmt.item_selected.connect(_on_provider_fmt.bind(str(p["key"])))
		_row("%s texture format" % p["title"], fmt,
			"Overrides the global Texture format for %s. Provider default inherits it." % p["title"])
		_fmt_rows[p["key"]] = fmt
		var res_items: Array = ["Provider default"] + p["res"]
		var res := _options(res_items)
		res.item_selected.connect(_on_provider_res.bind(str(p["key"]), Array(p["res"])))
		_row("%s resolution" % p["title"], res,
			"Resolution preselected for %s downloads — the provider tab's Resolution dropdown writes the same setting." % p["title"])
		_res_rows[p["key"]] = res

	_dl_on_drop = CheckBox.new()
	_dl_on_drop.text = "Download a dropped asset automatically"
	_dl_on_drop.toggled.connect(A2GUI.set_download_on_drop)
	_row("Auto-download on drop", _dl_on_drop, "Dragging a not-yet-downloaded asset onto a scene surface or inspector material slot downloads it on the spot, then places or assigns it.
Off makes the drop refuse instead — download the asset from its card first. Dragging onto the FileSystem dock always downloads: that gesture IS the download.
The provider tabs' ⋮ menus toggle the same setting. Also in Editor Settings → assets2godot.")

	if plugin.streamed_texture_import_supported():
		_stream_warning = Label.new()
		_stream_warning.name = "TextureStreamingWarning"
		_stream_warning.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_stream_warning.mouse_filter = Control.MOUSE_FILTER_PASS
		_stream_warning.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		# Width floor for the first measure pass: autowrap at a
		# not-yet-distributed width otherwise explodes the window's
		# initial minimum height into a multi-screen popup.
		_stream_warning.custom_minimum_size.x = 300 * edscale
		_stream_warning.add_theme_color_override("font_color", get_theme_color("warning_color", "Editor"))
		_stream_warning.text = _texture_streaming_warning()
		_stream_header("Texture streaming (Godot 4.8)", "Experimental texture streaming for newly downloaded\nmaterial maps. These are project settings, shared through\nproject.godot. Both switches must be on before A2G\nrewrites imports.", edscale)
		_texture_streaming = CheckBox.new()
		_texture_streaming.name = "TextureStreamingEnabled"
		_texture_streaming.text = "Enable Godot texture streaming"
		_texture_streaming.toggled.connect(plugin.set_texture_streaming_enabled)
		_texture_streaming.tooltip_text = "Godot 4.8's experimental streamed-texture pipeline.\nRequires a renderer with streaming support and an editor\nrestart; Compatibility renders it ineffective."
		_stream_box.add_child(_texture_streaming)
		_streamed_imports = CheckBox.new()
		_streamed_imports.name = "StreamedTextureImports"
		_streamed_imports.text = "Import downloaded material maps as streamed textures"
		_streamed_imports.toggled.connect(plugin.set_streamed_texture_imports)
		_streamed_imports.tooltip_text = "When both switches are on, fresh in-project downloads in\nmaterial texture folders are rewritten before their first scan.\nThe resulting .import files require Godot 4.8 or newer.\nExisting and hand-edited imports are left untouched."
		_stream_box.add_child(_streamed_imports)
		_stream_box.add_child(_stream_warning)

	if plugin.contact_shadows_supported():
		_contact_warning = Label.new()
		_contact_warning.name = "ContactShadowsWarning"
		_contact_warning.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_contact_warning.mouse_filter = Control.MOUSE_FILTER_PASS
		_contact_warning.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_contact_warning.custom_minimum_size.x = 300 * edscale
		_contact_warning.add_theme_color_override("font_color", get_theme_color("warning_color", "Editor"))
		_contact_warning.text = _contact_shadow_warning()
		_contact_header("Contact shadows (Godot 4.8)", "Forward+ contact-shadow rendering.\nThis is a project setting, shared through project.godot; enabling it never edits the open scene or its lights.", edscale)
		_contact_shadows = CheckBox.new()
		_contact_shadows.name = "ContactShadowsEnabled"
		_contact_shadows.text = "Enable contact shadows"
		_contact_shadows.toggled.connect(plugin.set_contact_shadows_enabled)
		_contact_shadows.tooltip_text = "Sharper contact detail for DirectionalLight3D shadows in\nForward+. Costs the normal/roughness prepass on the GPU;\nother lights and renderers are unaffected."
		_contact_box.add_child(_contact_shadows)
		_contact_box.add_child(_contact_warning)

	_player_path = LineEdit.new()
	_player_path.text_submitted.connect(func(_t): _apply_player_path())
	_player_path.focus_exited.connect(_apply_player_path)
	_player_path.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var player_browse := Button.new()
	player_browse.icon = get_theme_icon("FolderBrowse", "EditorIcons")
	player_browse.theme_type_variation = "EditorInspectorButton"
	player_browse.tooltip_text = "Locate the Substance 3D Player executable."
	player_browse.pressed.connect(func():
		_player_dialog.current_path = _player_path.text.strip_edges()
		_player_dialog.popup_file_dialog())
	var player_row := HBoxContainer.new()
	player_row.add_child(_player_path)
	player_row.add_child(player_browse)
	_player_dialog = EditorFileDialog.new()
	_player_dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
	_player_dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
	_player_dialog.add_filter("*.exe;Executable")
	_player_dialog.file_selected.connect(func(p):
		_player_path.text = p
		_apply_player_path())
	add_child(_player_dialog)

	_use_column(_grid_left)
	_section("Tools", "External helpers optional features integrate with.\nSaved in your editor settings.")
	_row("Substance Player", player_row, "Substance 3D Player location for ambientCG .sbsar assets.\nEmpty = auto-detect Creative Cloud / legacy installs (shown as placeholder).\nThe details popup's 'Open in Substance Player' works through the file association either way.")
	_player_path.tooltip_text = player_row.tooltip_text

	_section("Terrain defaults", "Values baked into ambientCG terrains at placement —\nexisting meshes keep what they were placed with.")
	_terrain_extent = _spin(10, 50000, 10, "m")
	_terrain_extent.value_changed.connect(func(v): _set_es(AcgTerrain.SETTING_EXTENT, v))
	_row("Terrain extent", _terrain_extent, "XZ footprint baked into placed ambientCG terrains when no sibling OBJ gives real meters.\nAffects the next placement, not existing meshes.")
	_terrain_relief = _spin(1, 10000, 1, "m")
	_terrain_relief.value_changed.connect(func(v): _set_es(AcgTerrain.SETTING_RELIEF, v))
	_row("Terrain relief", _terrain_relief, "Peak-to-valley height baked into placed terrains (the heightmap is normalized 0–1).")
	_terrain_res = _options(["129", "257", "513", "1025"])
	_terrain_res.item_selected.connect(func(i): _set_es(AcgTerrain.SETTING_RES, int(_terrain_res.get_item_text(i))))
	_row("Terrain grid", _terrain_res, "Vertex grid the heightmap decimates to for placed terrains — 257 keeps ~66k verts, higher costs memory for detail the heightmap may not have.")

	_use_column(_grid_right)
	_section("Files", "The local file browser — how files list, how big thumbs render,\nhow much of the open scene it collects. Saved in your editor settings.\nAlso in Editor Settings → assets2godot.")
	_a2g_view = _options(["Grid", "List"])
	# The browser's own persistence key — a2g_browser reads/writes
	# browser_display_mode; anything else would be a dead setting.
	_a2g_view.item_selected.connect(func(i): _set_es("assets2godot/browser_display_mode", i))
	_row("Browser view", _a2g_view, "How the A2G file browser shows assets: gallery tiles or a compact list.\nThe browser toolbar's list/tile button changes the same setting.")
	_a2g_thumb = _options(["128", "256", "512"])
	_a2g_thumb.item_selected.connect(func(i): _set_es("assets2godot/thumb_size", [128, 256, 512][i]))
	_row("Thumb size", _a2g_thumb, "Render size for thumbnails of files outside res://.\nApplies to thumbnails rendered after the change.")
	_a2g_cap = _options(["50", "150", "300", "600", "1000"])
	_a2g_cap.item_selected.connect(func(i): _set_es("assets2godot/scene_resource_cap", [50, 150, 300, 600, 1000][i]))
	_row("Scene resources cap", _a2g_cap, "Maximum resources collected from the open scene for the Assets tab.\nHigher values cover bigger scenes at a slower collect.")
	_a2g_files = CheckBox.new()
	_a2g_files.text = "Show non-visual files by default"
	_a2g_files.toggled.connect(func(on): _set_es("assets2godot/show_all_files", on))
	_row("Show all files", _a2g_files, "Initial state of the Assets tab's 'Show all files' checkbox —\ntext files, configs and scripts that have no visual preview.")


	_use_column(_grid_left)
	_section("BlendKit project", "The BlendKit gallery's own settings — saved in project.godot and\nshared with everyone working on this project. Also in Project Settings → Blendkit.")
	_download_dir = LineEdit.new()
	_download_dir.text_submitted.connect(func(_t): _apply_download_dir())
	_download_dir.focus_exited.connect(_apply_download_dir)
	_download_dir.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# Like EditorPropertyPath in Project Settings: path and a browse button.
	var browse := Button.new()
	browse.icon = get_theme_icon("FolderBrowse", "EditorIcons")
	# Godot 4.6+, older versions fall back to the plain Button style.
	browse.theme_type_variation = "EditorInspectorButton"
	browse.tooltip_text = "Choose the download folder."
	browse.pressed.connect(_browse_download_dir)
	var download_row := HBoxContainer.new()
	download_row.add_child(_download_dir)
	download_row.add_child(browse)
	_download_dir_dialog = EditorFileDialog.new()
	_download_dir_dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_DIR
	_download_dir_dialog.access = EditorFileDialog.ACCESS_RESOURCES
	_download_dir_dialog.dir_selected.connect(_on_download_dir_selected)
	add_child(_download_dir_dialog)
	_row("BlendKit download dir", download_row, "Directory BlendKit downloads land in (project setting, shared with the team).\nPolyhaven and ambientCG pick their own roots in their tab's folder button.")
	_download_dir.tooltip_text = download_row.tooltip_text
	_blend_import = _dialog_button()
	_blend_import.pressed.connect(func():
		hide()
		_blender_import_dialog.popup_centered())
	_row("Blender Import", _blend_import, "Whether Godot imports .blend files, and the Blender it imports them with.\nClick to change them.")
	_model_format = _options(plugin.MODEL_FORMATS.map(func(f): return f[1]))
	_model_format.item_selected.connect(func(i): plugin.set_model_format(plugin.MODEL_FORMATS[i][0]))
	_row("Model Format", _model_format, "Blender (.blend) downloads .blend files at the selected Resolution, which Godot imports only through Blender.\nglTF (.glb) downloads .glb files exported by Blendkit, which Godot imports directly. Only some models have one, so the Blendkit tab shows only those, and other models fall back to .blend at the selected Resolution.\nExperimental — the bundled Client can crash on these downloads.")
	_resolution = _options(plugin.RESOLUTIONS.map(func(r): return r[1]))
	_resolution.item_selected.connect(func(i): plugin.set_resolution(plugin.RESOLUTIONS[i][0]))
	_row("Resolution", _resolution, "Texture resolution for .blend files, also used when glTF is unavailable. Auto downloads 2K.")
	_uuid_names = _options(plugin.UUID_NAMES.map(func(n): return n[1]))
	_uuid_names.item_selected.connect(func(i): plugin.set_uuid_names(plugin.UUID_NAMES[i][0]))
	_row("UUIDs in Names", _uuid_names, "How downloaded folders and files are named, for new downloads.\nFull: with the whole asset and file UUIDs, like chair_1a2b3c4d-…/chair_gltf_godot_5e6f7a8b-….glb.\nShort: with their first 8 characters, like chair_1a2b3c4d/chair_gltf_godot_5e6f7a8b.glb.\nStrip: without them, like chair/chair_gltf_godot.glb. Assets with the same name get a short UUID. A newer version of an asset replaces the older one in its folder.")

	_section("BlendKit client", "The vendored Client daemon the BlendKit gallery talks to.\nSaved in your editor settings for all projects. Also in Editor Settings → Blendkit.")
	_port = _options(ClientConnection.CLIENT_PORTS)
	_port.item_selected.connect(func(i): plugin.set_preferred_port(ClientConnection.CLIENT_PORTS[i]))
	_row("Port", _port, "Port on which the plugin starts the Client when none is running.")
	_log_level = _options(plugin.LogLevel.keys())
	_log_level.item_selected.connect(plugin.set_log_level)
	_row("Log Level", _log_level, "Log level for the plugin's output.")

	# A sibling, as a child window would hide with Settings.
	_blender_import_dialog = BlenderImportDialog.new()
	get_parent().add_child(_blender_import_dialog)
	_blender_import_dialog.setup(plugin)
	# Deferred, as Cancel hides the dialog deferred too.
	_blender_import_dialog.confirmed.connect(popup_centered, CONNECT_DEFERRED)
	_blender_import_dialog.canceled.connect(popup_centered, CONNECT_DEFERRED)

	about_to_popup.connect(_load)
	about_to_popup.connect(_clamp_first_popup_size)
	confirmed.connect(_apply_download_dir)


func _load() -> void:
	_download_dir.text = plugin.download_dir
	_load_blend_import()
	_model_format.select(GalleryApi.option_index(plugin.MODEL_FORMATS, plugin.model_format))
	_resolution.select(GalleryApi.option_index(plugin.RESOLUTIONS, plugin.resolution))
	_uuid_names.select(GalleryApi.option_index(plugin.UUID_NAMES, plugin.uuid_names))
	_port.select(maxi(0, ClientConnection.CLIENT_PORTS.find(plugin.preferred_port)))
	_log_level.select(plugin.log_level)
	_a2g_view.select(clampi(_es("assets2godot/browser_display_mode", 0), 0, 1))
	_a2g_thumb.select(maxi(0, [128, 256, 512].find(_es("assets2godot/thumb_size", 256))))
	_a2g_cap.select(maxi(0, [50, 150, 300, 600, 1000].find(_es("assets2godot/scene_resource_cap", 300))))
	_a2g_files.button_pressed = bool(_es("assets2godot/show_all_files", false))
	_dl_on_drop.set_pressed_no_signal(A2GUI.download_on_drop_enabled())
	if _a2g_panel != null:
		_a2g_panel.select(clampi(plugin.panel_mode(), 0, 1))
	_a2g_tablogos.button_pressed = plugin.tab_logos_enabled()
	for key in _prov_checks:
		_prov_checks[key].set_pressed_no_signal(plugin.provider_enabled(key))
	_load_player_path()
	_terrain_extent.set_value_no_signal(float(_es(AcgTerrain.SETTING_EXTENT, AcgTerrain.DEFAULT_EXTENT_M)))
	_terrain_relief.set_value_no_signal(float(_es(AcgTerrain.SETTING_RELIEF, AcgTerrain.DEFAULT_RELIEF_M)))
	_terrain_res.select(maxi(0, [129, 257, 513, 1025].find(int(_es(AcgTerrain.SETTING_RES, AcgTerrain.GRID_RES)))))
	_tex_format.select(maxi(0, ["auto", "jpg", "png"].find(str(_es("assets2godot/texture_format", "auto")))))
	if _texture_streaming != null:
		_texture_streaming.set_pressed_no_signal(plugin.texture_streaming_enabled())
		_streamed_imports.set_pressed_no_signal(plugin.streamed_texture_imports_enabled())
		_stream_warning.text = _texture_streaming_warning()
		_stream_help.tooltip_text = _stream_warning.text
	if _contact_shadows != null:
		_contact_shadows.set_pressed_no_signal(plugin.contact_shadows_enabled())
		_contact_warning.text = _contact_shadow_warning()
		_contact_help.tooltip_text = _contact_warning.text
	for p in PROVIDER_DEFAULTS:
		var key := str(p["key"])
		_fmt_rows[key].select(maxi(0, ["default", "auto", "jpg", "png"].find(
			str(_es("assets2godot/providers/%s_texture_format" % key, "default")))))
		_res_rows[key].select(maxi(0, ([""] + Array(p["res"])).find(
			str(_es("assets2godot/providers/%s_resolution" % key, "")))))


## Provider tab switches route through the plugin — the same entry the
## A2G menu's check rows use, so tab visibility applies immediately.
func _on_provider_enabled(on: bool, key: String) -> void:
	plugin.set_provider_enabled(key, on)


## Renderer caveat plus the compatibility/restart warning every streamed
## import user must see. Mobile and Compatibility are warnings, not blocks:
## the user may be editing for another target or evaluating the feature.
func _texture_streaming_warning() -> String:
	var renderer := str(ProjectSettings.get_setting("rendering/renderer/rendering_method", "forward_plus"))
	if renderer.is_empty():
		renderer = "forward_plus"
	var caveat := ""
	match renderer:
		"gl_compatibility":
			caveat = "This project uses the Compatibility renderer, where texture streaming has no useful effect. "
		"mobile":
			caveat = "This project uses the Mobile renderer; texture streaming support and memory behavior are platform-dependent. "
	return caveat + "Experimental — applies after an editor restart. Both switches must be on before A2G rewrites downloads; streamed .import files need Godot 4.8+."


## Contact shadows are a project-wide renderer switch, not a per-light
## assist — the warning names both the Forward+ reach and the prepass cost.
func _contact_shadow_warning() -> String:
	var renderer := str(ProjectSettings.get_setting("rendering/renderer/rendering_method", "forward_plus"))
	var caveat := ""
	if renderer != "" and renderer != "forward_plus":
		caveat = "This project does not use the Forward+ renderer, so this switch is inactive here. "
	return caveat + "Project-wide Forward+ setting — sharpens DirectionalLight3D shadow contact ends at the GPU cost of the normal/roughness prepass. Writes only the project setting, never the scene."


## Reads/writes the assets2godot/* editor settings — these rows have no
## plugin-level side effects, so they talk to EditorSettings directly.
func _on_provider_fmt(i: int, key: String) -> void:
	_set_es("assets2godot/providers/%s_texture_format" % key,
		["default", "auto", "jpg", "png"][i])


func _on_provider_res(i: int, key: String, res_items: Array) -> void:
	_set_es("assets2godot/providers/%s_resolution" % key,
		"" if i == 0 else str(res_items[i - 1]))


func _es(key: String, fallback: Variant) -> Variant:
	var es := EditorInterface.get_editor_settings()
	if es and es.has_setting(key):
		return es.get_setting(key)
	return fallback


func _set_es(key: String, value: Variant) -> void:
	var es := EditorInterface.get_editor_settings()
	if es:
		es.set_setting(key, value)


## Like the Blender Import choices, warning while .blend import is on without
## Blender. Only checks that the file is there, as running Blender is slow.
func _load_blend_import() -> void:
	var path := BlenderImport.blender_path()
	var native := BlenderImport.blend_import_enabled()
	var missing := native and (path.is_empty() or not FileAccess.file_exists(path))
	if not native:
		_blend_import.text = BlenderImportDialog.CHOICES[BlenderImportDialog.Choice.DONT_IMPORT][0]
	elif missing:
		_blend_import.text = "Blender isn't set up"
	else:
		_blend_import.text = BlenderImportDialog.CHOICES[BlenderImportDialog.Choice.NATIVE][0]
	if plugin.blend_import_needs_restart(native, path):
		_blend_import.text += " (after restart)"
	for color in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
		if missing:
			_blend_import.add_theme_color_override(color, get_theme_color("warning_color", "Editor"))
		else:
			_blend_import.remove_theme_color_override(color)


func _browse_download_dir() -> void:
	_download_dir_dialog.current_dir = _download_dir.text.strip_edges()
	_download_dir_dialog.popup_file_dialog()


func _on_download_dir_selected(dir: String) -> void:
	_download_dir.text = dir
	_apply_download_dir()


func _apply_download_dir() -> void:
	plugin.set_download_dir(_download_dir.text.strip_edges())


## Substance Player row: placeholder shows what auto-detect found; a set
## path that doesn't exist earns the warning color like Blender Import.
func _load_player_path() -> void:
	_player_path.text = str(_es("assets2godot/substance_player_path", ""))
	var detected := AcgApi.substance_player_path()
	_player_path.placeholder_text = detected if detected != "" else "Not found — browse or get it from Adobe"
	_mark_player_path()


func _apply_player_path() -> void:
	_set_es("assets2godot/substance_player_path", _player_path.text.strip_edges())
	_mark_player_path()


func _mark_player_path() -> void:
	var custom := _player_path.text.strip_edges()
	var bad := not custom.is_empty() and not FileAccess.file_exists(custom)
	var warn := get_theme_color("warning_color", "Editor")
	if bad:
		_player_path.add_theme_color_override("font_color", warn)
	else:
		_player_path.remove_theme_color_override("font_color")


func _spin(min_v: float, max_v: float, step: float, suffix: String) -> SpinBox:
	var spin := SpinBox.new()
	spin.min_value = min_v
	spin.max_value = max_v
	spin.step = step
	spin.suffix = suffix
	return spin


func _make_column_grid(edscale: float) -> GridContainer:
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", int(12 * edscale))
	grid.add_theme_constant_override("v_separation", int(6 * edscale))
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	return grid


func _use_column(grid: GridContainer) -> void:
	_grid = grid


var _size_clamped := false
## Autowrap/theme metrics only settle once the window has actually
## rendered — the very first popup_centered() sizes against unstable
## metrics and oversizes vertically (dead space under the columns),
## and a window never re-shrinks on its own. Re-clamp after a few
## rendered frames; later popups already compute against settled
## metrics, so the correction is a no-op then.
func _clamp_first_popup_size() -> void:
	if _size_clamped:
		return
	_size_clamped = true
	_settle_and_clamp()


func _settle_and_clamp() -> void:
	for i in 4:
		await get_tree().process_frame
	if is_inside_tree():
		reset_size()


## Section headline: caps + emboldened + letter-spaced — the same
## FontVariation recipe the preview panel's headlines use (A2G
## branding), wrapped around the theme's own default font.
## Section header for the bottom band: caps + a small "?" toggle that
## shows or hides the section's explainer. Collapsed — the default — the
## prose still hovers on the button itself as a tooltip; expanded it
## renders smaller under the rows. The band wastes no vertical budget
## on text nobody reads twice.
func _band_header(box: VBoxContainer, caps: String, caps_tooltip: String,
		warning: Label, edscale: float) -> Button:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", int(6 * edscale))
	row.add_child(_caps_label(caps, caps_tooltip))
	var spring := Control.new()
	spring.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(spring)
	var help := Button.new()
	help.text = "?"
	help.flat = true
	help.focus_mode = Control.FOCUS_NONE
	help.mouse_default_cursor_shape = Control.CURSOR_HELP
	help.tooltip_text = warning.text
	help.pressed.connect(func():
		warning.visible = not warning.visible
		help.text = "×" if warning.visible else "?")
	row.add_child(help)
	box.add_child(row)
	box.move_child(row, 0)
	warning.visible = false
	warning.add_theme_font_size_override("font_size",
		warning.get_theme_default_font_size() - 2)
	return help


func _stream_header(caps: String, caps_tooltip: String, edscale: float) -> void:
	_stream_help = _band_header(_stream_box, caps, caps_tooltip, _stream_warning, edscale)


func _contact_header(caps: String, caps_tooltip: String, edscale: float) -> void:
	_contact_help = _band_header(_contact_box, caps, caps_tooltip, _contact_warning, edscale)


func _caps_label(text: String, tooltip: String) -> Label:
	# The provider ⋮ menus' separator recipe: bold + letterspaced caps
	# two steps under the theme's body size, so the headings follow the
	# editor scale — a hardcoded pixel size shrank relative to everything
	# else on scaled displays.
	var label := Label.new()
	label.text = text.to_upper()
	label.tooltip_text = tooltip
	label.mouse_filter = Control.MOUSE_FILTER_PASS
	var fv := FontVariation.new()
	fv.base_font = label.get_theme_default_font()
	fv.variation_embolden = 0.7
	fv.spacing_glyph = 4
	label.add_theme_font_override("font", fv)
	label.add_theme_font_size_override("font_size",
		label.get_theme_default_font_size() - 3)
	return label


func _section(text: String, tooltip: String) -> void:
	var edscale := EditorInterface.get_editor_scale()
	# Explicit spacer row ahead of every non-first section — the old
	# min-height-on-the-caps trick depended on text metrics and drifted
	# against the row pitch, so the gaps above caps ended up uneven.
	if _grid.get_child_count() > 0:
		for i in 2:
			# Control, not Label — an empty label still measures a line
			# of text high and inflates the gap way past the constant.
			var spacer := Control.new()
			spacer.custom_minimum_size.y = SECTION_GAP * edscale
			_grid.add_child(spacer)
	for i in 2:
		if i == 1:
			# Control, not Label — an empty label still measures a line
			# of text high and would floor the row height, making the
			# under-caps knob below meaningless.
			var filler := Control.new()
			filler.custom_minimum_size.y = UNDER_CAPS_ROW * edscale
			_grid.add_child(filler)
			continue
		var label: Label = _caps_label(text, tooltip)
		# The under-caps breathing room lives inside the caps row: a
		# spacer row below it would cost a full row separation on top of
		# its height — far coarser than the few px wanted here.
		label.vertical_alignment = VERTICAL_ALIGNMENT_TOP
		label.custom_minimum_size.y = UNDER_CAPS_ROW * edscale
		_grid.add_child(label)


func _row(text: String, control: Control, tooltip: String) -> void:
	var label := Label.new()
	label.text = text
	label.tooltip_text = tooltip
	label.mouse_filter = Control.MOUSE_FILTER_PASS
	control.tooltip_text = tooltip
	control.custom_minimum_size.x = 220 * EditorInterface.get_editor_scale()
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_grid.add_child(label)
	_grid.add_child(control)


## Looks like an OptionButton, with vertical dots for its arrow: shows a value
## and opens a dialog to change it.
func _dialog_button() -> Button:
	var button := Button.new()
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	button.clip_text = true
	button.icon = get_theme_icon("GuiTabMenuHl", "EditorIcons")
	button.icon_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	return button


func _options(items: Array) -> OptionButton:
	var option := OptionButton.new()
	# Without clipping the button's minimum width follows its longest
	# item text — one verbose option ("Auto (PNG when the asset has an
	# opacity map)") otherwise inflates the whole dialog's width.
	option.clip_text = true
	for item in items:
		option.add_item(str(item))
	return option
