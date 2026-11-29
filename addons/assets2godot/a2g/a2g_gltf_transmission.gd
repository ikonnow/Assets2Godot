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
## already-converted Godot materials, index-aligned — the alignment is
## undocumented in the class reference but source-verified:
## gltf_document.cpp's _parse_materials iterates the json array in
## strict index order with no dedup or reordering. _import_post would
## only fire in
## the generate_scene path (verified in godot-4.7 gltf_document.cpp);
## post_parse runs in both the editor import and bare runtime parses.
## Anything without a transmissionFactor is untouched, so non-glass
## assets import bit-identically to stock behavior.
##
## Spec compliance — the "Transparent Metals" section of
## KHR_materials_transmission: "for a material with metallicFactor=1.0,
## the value of transmissionFactor doesn't matter" — metals absorb
## refracted light, so transmission is attenuated by (1 - metallic).
## This is load-bearing, not academic: glTF defaults metallicFactor to
## 1.0 when absent, and real assets (polyhaven Lantern_01) declare
## transmission on brushed metals whose frame would otherwise import
## as see-through.
##
## The conversion follows realtime-glass practice (transmission drives
## albedo alpha, roughness maps 1:1): very low alpha — 15% grey diffuse
## over the background is literally milk, glass presence has to come
## from specular response, not diffuse — plus refraction for the
## distortion that sells lenses. No true IOR (godot#98663). Two-sided
## stays as authored: recommended for glass, the backface reflections
## are part of the look. Alpha-blended materials cast no shadows and
## skip screen-space reflections — negligible for the thin glass this
## targets.

const SETTING := "assets2godot/gltf_transmission_fix"
## Floor for the resulting alpha: realtime glass practice lands at
## 0.04–0.12 — high enough that specular highlights keep a surface to
## read from, low enough that the diffuse term stops milking the view.
const ALPHA_FLOOR := 0.05
## Refraction distortion scale for strong transmission. The class
## default 0.05 is calibrated for bottle-sized props: the offset is
## proportional to the normal, so on small strongly-curved glass it
## kaleidoscopes. 0.01 keeps a perceptible ripple without shredding.
const REFRACT_SCALE := 0.01
## Transmission at or beyond this gets refraction — weaker transmitters
## are closer to tinted plastic anyway.
const REFRACT_MIN_FACTOR := 0.5


## Declaring support matters beyond cosmetics: a glTF listing the
## extension in extensionsRequired — not just extensionsUsed — fails
## the engine's validation outright unless a registered extension
## claims it (documented on _get_supported_extensions). Conversion
## means we genuinely support it.
func _get_supported_extensions() -> PackedStringArray:
	return PackedStringArray(["KHR_materials_transmission"])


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
		# glTF core: metallicFactor defaults to 1.0 when absent —
		# NOT 0.0. Missing means fully metallic means no transmission.
		var pbr: Dictionary = materials_json[i].get("pbrMetallicRoughness", {})
		var metallic := float(pbr.get("metallicFactor", 1.0))
		factor *= 1.0 - metallic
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
	if factor >= REFRACT_MIN_FACTOR:
		sm.refraction_enabled = true
		sm.refraction_scale = REFRACT_SCALE


static func _enabled() -> bool:
	var es := EditorInterface.get_editor_settings()
	if es and es.has_setting(SETTING):
		return bool(es.get_setting(SETTING))
	return true
