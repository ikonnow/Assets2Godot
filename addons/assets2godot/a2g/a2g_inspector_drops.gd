@tool
extends Control
## Watches the editor inspector and parks a drop overlay inside the
## assign button of every material-typed EditorResourcePicker.
##
## Engine facts this relies on (verified against godot-4.7 source):
##   - the drop walk only ascends the ancestor chain, so a full-rect
##     child of the assign button is asked first; when it declines,
##     the walk reaches the button and the picker's own forwarding
##     runs - native behavior bit-identical.
##   - the assign button is not a Container, so a child control does
##     not fight any layout.
##   - pickers are rebuilt constantly by inspector refreshes; the
##     overlays die with their buttons, and this scanner re-installs
##     on whatever appears next.
##
## The control itself is invisible and empty - pure logic host parked
## under the editor base control by the plugin.

const A2GSceneDrop = preload("res://addons/assets2godot/a2g/a2g_scene_drop.gd")
const SCENE_DROP_PATH := "res://addons/assets2godot/a2g/a2g_scene_drop.gd"

## Frames between inspector rescans - cheap tree walk, but constant.
const RESCAN_FRAMES := 45

var _tick := 0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_process(true)


func _exit_tree() -> void:
	# The scanner and its overlays live in editor-owned controls, not in
	# the plugin's own subtree — plugin shutdown only stays clean when the
	# scanner takes its dynamic children with it.
	remove_all()


func _process(_dt: float) -> void:
	_tick += 1
	if _tick < RESCAN_FRAMES:
		return
	_tick = 0
	scan()


## Returns how many overlays were installed this pass.
static func scan() -> int:
	var insp: Control = EditorInterface.get_inspector()
	if insp == null:
		return 0
	var installed_count := 0
	for n in insp.find_children("*", "Control", true, false):
		if n.get_class() != "EditorResourcePicker":
			continue
		if not str(n.get("base_type")).contains("Material"):
			continue
		var btn := assign_button_of(n)
		if btn == null or has_overlay(btn):
			continue
		var ov: Control = A2GSceneDrop.new()
		ov.mode = A2GSceneDrop.Mode.INSPECTOR
		ov.pinned_host = btn
		ov.picker = n
		btn.add_child(ov)
		installed_count += 1
	return installed_count


## Removes every overlay this scanner can have installed. Called on
## scanner teardown; queue_free keeps editor teardown safe even when the
## inspector itself is already partially dismantled.
static func remove_all() -> int:
	var insp: Control = EditorInterface.get_inspector()
	if insp == null:
		return 0
	var removed := 0
	for n in insp.find_children("*", "Control", true, false):
		if _is_drop_overlay(n):
			if n.get_parent() != null:
				n.get_parent().remove_child(n)
			n.queue_free()
			removed += 1
	return removed


## Script-resource comparison by path, not object identity — an editor
## script reload can otherwise make a live overlay look foreign and cause
## duplicate installs.
static func _is_drop_overlay(n: Object) -> bool:
	if not n is Control:
		return false
	var s: Script = n.get_script()
	return s != null and s.resource_path == SCENE_DROP_PATH


## The assign button is the one Button child laid out to expand -
## the edit/menu companions stay fixed-width (verified live: flags 3
## vs 1 on a MeshInstance3D's material pickers).
static func assign_button_of(pckr: Control) -> Button:
	for c in pckr.get_children():
		if c is Button and (c.size_flags_horizontal & Control.SIZE_EXPAND) != 0:
			return c
	return null


static func has_overlay(btn: Button) -> bool:
	for c in btn.get_children():
		if _is_drop_overlay(c):
			return true
	return false
