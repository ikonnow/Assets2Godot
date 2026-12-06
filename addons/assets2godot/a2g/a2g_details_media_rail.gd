@tool
extends VBoxContainer
## Shared clickable media rails for the provider details popups: canonical
## texture-map slots first, supplementary provider views second. The rails
## own presentation and selection state only — the dialog owns the explicit
## preview state machine and performs the lazy image fetches.

signal media_activated(state: String)

const PreviewMedia = preload("res://addons/assets2godot/a2g/a2g_preview_media.gd")

var entries := {}
var selected_state := PreviewMedia.STATE_PROVIDER_FALLBACK

var _map_row: HBoxContainer
var _view_row: HBoxContainer
var _map_scroll: ScrollContainer
var _view_scroll: ScrollContainer
var _buttons := {}


func _ready() -> void:
	add_theme_constant_override("separation", 2)
	_map_scroll = _make_scroll()
	_map_row = HBoxContainer.new()
	_map_row.add_theme_constant_override("separation", 4)
	_map_scroll.add_child(_map_row)
	add_child(_map_scroll)
	_view_scroll = _make_scroll()
	_view_row = HBoxContainer.new()
	_view_row.add_theme_constant_override("separation", 4)
	_view_scroll.add_child(_view_row)
	add_child(_view_scroll)


func _make_scroll() -> ScrollContainer:
	var s := ScrollContainer.new()
	s.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	s.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	s.custom_minimum_size.y = 68 * EditorInterface.get_editor_scale()
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return s


## Rebuild both rails. `fallback_urls` are catalog thumbnail/primary artwork;
## exact duplicates of those never become extra provider-content buttons.
func set_media(map_entries: Array, view_entries: Array, fallback_urls: Array = []) -> void:
	entries.clear()
	_buttons.clear()
	for row in [_map_row, _view_row]:
		for c in row.get_children():
			row.remove_child(c)
			c.queue_free()
	var maps := PreviewMedia.dedupe_entries(map_entries, fallback_urls)
	var views := PreviewMedia.dedupe_entries(view_entries, fallback_urls)
	for e in maps:
		_add_entry(e, _map_row, PreviewMedia.state_for_map(e.get("key", "other")))
	for e in views:
		_add_entry(e, _view_row, PreviewMedia.state_for_view(e.get("id", "")))
	_update_row_visibility()
	mark_selected(selected_state)


func _add_entry(entry: Dictionary, row: HBoxContainer, state: String) -> void:
	if state == "view:" or str(entry.get("url", "")) == "":
		return
	entries[state] = entry.duplicate(true)
	var b := Button.new()
	b.toggle_mode = true
	b.custom_minimum_size = Vector2.ONE * 64 * EditorInterface.get_editor_scale()
	b.text = str(entry.get("label", entry.get("key", entry.get("id", "?"))))
	b.tooltip_text = b.text
	b.clip_text = true
	b.expand_icon = true
	b.set_meta("state", state)
	var accent := get_theme_color("accent_color", "Editor") if has_theme_color("accent_color", "Editor") else Color(0.35, 0.6, 1.0)
	PreviewMedia.apply_outline_selection(b, accent)
	b.pressed.connect(func(): media_activated.emit(state))
	row.add_child(b)
	_buttons[state] = b


func mark_selected(state: String) -> void:
	selected_state = state
	for st in _buttons.keys():
		var b: Button = _buttons[st]
		b.set_pressed_no_signal(st == state)


## A successfully decoded texture becomes the slot's icon. Full media images
## are fetched only after activation — this assignment is therefore lazy too.
func set_slot_texture(state: String, texture: Texture2D) -> void:
	if not _buttons.has(state):
		return
	var b: Button = _buttons[state]
	b.icon = texture
	b.text = ""
	b.tooltip_text = str(entries.get(state, {}).get("label", ""))


func remove_state(state: String) -> void:
	if not _buttons.has(state):
		return
	var b: Button = _buttons[state]
	b.get_parent().remove_child(b)
	b.queue_free()
	_buttons.erase(state)
	entries.erase(state)
	_update_row_visibility()


func _row_has_visible(row: HBoxContainer) -> bool:
	for c in row.get_children():
		if c.visible:
			return true
	return false


func _update_row_visibility() -> void:
	_map_scroll.visible = _row_has_visible(_map_row)
	_view_scroll.visible = _row_has_visible(_view_row)
	visible = _map_scroll.visible or _view_scroll.visible


## Probe-gated provider views start hidden; only a successful probe reveals
## the slot. Texture-map slots never use this path.
func set_state_visible(state: String, visible_now: bool) -> void:
	if _buttons.has(state):
		_buttons[state].visible = visible_now
	_update_row_visibility()
