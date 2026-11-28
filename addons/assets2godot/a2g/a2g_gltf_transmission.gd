@tool
extends GLTFDocumentExtension
## Converts KHR_materials_transmission into Godot's closest built-in
## approximation at import time — the engine's glTF importer silently
## ignores the extension (verified live against 4.7.2's
## get_supported_gltf_extensions()), so every glass surface — camera
## lenses, bottles, windows — would import as flat opaque grey.
##
## The hook is _import_post_parse: state.json carries the raw glTF
## materials including their extensions, state.get_materials() the
## already-converted Godot materials, index-aligned — material i in
## the json is material i in Godot. _import_post would only fire in
## the generate_scene path (verified in godot-4.7 gltf_document.cpp);
## post_parse runs in both the editor import and bare runtime parses.
## Anything without a transmissionFactor is untouched, so non-glass
## assets import bit-identically to stock behavior.
##
## The conversion follows the established converter practice
## ("transmission drives albedo alpha, roughness maps 1:1"): no true
## refraction (Godot exposes no IOR — godot#98663), but a visibly
## transparent surface whose character comes from specular response.
## Alpha-blended materials cast no shadows and skip screen-space
## reflections — negligible for the thin glass this targets.

const SETTING := "assets2godot/gltf_transmission_fix"
## Floor for the resulting alpha: 1 − factor at full transmission
## would be invisible even to the specular highlights that carry the
## glass read. 0.15 keeps thin lenses present but clearly see-through.
const ALPHA_FLOOR := 0.15


func _import_post_parse(state: GLTFState) -> Error:
	if not _enabled():
		return OK
	var materials_json: Array = state.json.get("materials", [])
	var materials: Array = state.get_materials()
	for i in materials_json.size():
		if i >= materials.size():
			break
		var ext: Dictionary = materials_json[i].get("extensions", {})
		var tr: Dictionary = ext.get("KHR_materials_transmission", {})
		var factor := float(tr.get("transmissionFactor", 0.0))
		if factor <= 0.0:
			continue
		_convert(materials[i], factor)
	return OK


static func _convert(mat: Material, factor: float) -> void:
	if not mat is StandardMaterial3D:
		return
	var sm: StandardMaterial3D = mat
	sm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	var c := sm.albedo_color
	c.a = clampf(1.0 - factor, ALPHA_FLOOR, 1.0)
	sm.albedo_color = c


static func _enabled() -> bool:
	var es := EditorInterface.get_editor_settings()
	if es and es.has_setting(SETTING):
		return bool(es.get_setting(SETTING))
	return true
