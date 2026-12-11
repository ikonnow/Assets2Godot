@tool
extends RefCounted
## Conservative pre-scan rewrites of material texture .import files for
## Godot 4.8's streamed texture importer.
##
## The rewrite is deliberately narrow: only fresh in-project downloads may
## opt in, only maps directly inside a textures/textures_<resolution> folder
## qualify, and only sidecars shaped like the ones A2G's converter writes
## before the first editor scan are rewritten. Anything already imported,
## hand-edited beyond the streamed importer's parameters, malformed or meant
## for another importer stays byte-for-byte untouched.

const A2GCompat = preload("res://addons/assets2godot/a2g/a2g_compat.gd")

const SETTING_STREAMED_TEXTURES := "assets2godot/import/streamed_textures"
const REGULAR_IMPORTER := "texture"
const REGULAR_TYPE := "CompressedTexture2D"
const STREAMED_IMPORTER := "streamed_texture_2d"
const STREAMED_TYPE := "StreamedTexture2D"

## Extensions ResourceImporterStreamedTexture can import in 4.8. DDS/KTX are
## deliberately absent; TIFF is not accepted by the streamed importer either.
const TEXTURE_EXTS := [
	"bmp", "exr", "hdr", "jpg", "jpeg", "png", "svg", "tga", "webp",
]

## Regular Texture2D auto-detection keys the streamed importer does not have.
## Dropping exactly these is safe because the streamed importer always builds
## mipmaps into its .stex data and has no lossless/Basis/auto-detect modes.
const REGULAR_ONLY_PARAMS := [
	"compress/mode", "mipmaps/generate", "detect_3d/compress_to",
]

## Every parameter ResourceImporterStreamedTexture owns in 4.8. Values are
## copied through typed, so converter-written normal/roughness metadata keeps
## its exact meaning. Any other key makes the sidecar unsafe to rewrite.
const STREAMED_PARAMS := [
	"compress/high_quality",
	"compress/hdr_compression",
	"compress/normal_map",
	"compress/channel_pack",
	"roughness/mode",
	"roughness/src_normal",
	"streaming/min_lod_override",
	"streaming/max_lod_override",
]


## The production seam for freshly finished downloads. The feature is doubly
## opt-in — the project's renderer streaming switch plus A2G's import switch —
## and never reaches outside res://. Returns how many textures changed.
static func rewrite_download_tree(root: String) -> int:
	if not A2GCompat.streamed_texture_import_supported():
		return 0
	if not bool(ProjectSettings.get_setting(A2GCompat.SETTING_TEXTURE_STREAMING, false)):
		return 0
	if not bool(ProjectSettings.get_setting(SETTING_STREAMED_TEXTURES, false)):
		return 0
	if not _inside_project(root):
		return 0
	return rewrite_tree(root)


## Whether [param path] names the project tree after normalization. External
## download roots may sit next to the project or use the same path casing —
## neither is enough; ProjectSettings must localize the path into res://.
static func _inside_project(path: String) -> bool:
	var simplified := path.replace("\\", "/").simplify_path()
	if simplified.split("/").has(".."):
		return false
	var localized := ProjectSettings.localize_path(simplified).simplify_path()
	return localized == "res://" or localized.begins_with("res://")


## The mechanical filesystem seam, kept independent of feature gates so the
## conservative rewrite rules run identically on every supported Godot
## version. Product code calls rewrite_download_tree(), never this directly.
static func rewrite_tree(root: String) -> int:
	var dir := root.replace("\\", "/").simplify_path()
	if not DirAccess.dir_exists_absolute(dir):
		return 0
	return _rewrite_dir(dir)


static func _rewrite_dir(dir: String) -> int:
	var count := 0
	for sub in DirAccess.get_directories_at(dir):
		if not sub.begins_with("."):
			count += _rewrite_dir(dir.path_join(sub))
	if not _streamed_texture_folder(dir):
		return count
	for file in DirAccess.get_files_at(dir):
		if file.get_extension().to_lower() in TEXTURE_EXTS \
				and _rewrite_texture(dir.path_join(file)):
			count += 1
	return count


## The exact material-map folder rule: textures, or textures_ plus a
## resolution-like suffix. The first suffix character must be a digit, which
## deliberately excludes textures_backup and texturesfoo while accepting
## textures_1K, textures_2K, textures_0_5K and textures_1K-PNG.
static func _streamed_texture_folder(dir: String) -> bool:
	var name := dir.get_file()
	if name == "textures":
		return true
	if not name.begins_with("textures_"):
		return false
	var suffix := name.trim_prefix("textures_")
	return not suffix.is_empty() and suffix.substr(0, 1) in [
		"0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
	]


## Rewrite one eligible texture's sidecar. Returns whether the texture became
## streamed through this call; already-streamed and refused files both return
## false, which is what makes a second pass count zero.
static func _rewrite_texture(path: String) -> bool:
	var sidecar := path + ".import"
	if not FileAccess.file_exists(sidecar):
		return _write_streamed_import(sidecar, {})
	var config := ConfigFile.new()
	if config.load(sidecar) != OK:
		return false
	if not _plain_pre_scan_sidecar(config):
		return false
	var importer := str(config.get_value("remap", "importer", ""))
	var type := str(config.get_value("remap", "type", ""))
	if importer == STREAMED_IMPORTER and type == STREAMED_TYPE:
		return false
	if importer != REGULAR_IMPORTER or type != REGULAR_TYPE:
		return false
	var params := {}
	if config.has_section("params"):
		for key_variant in config.get_section_keys("params"):
			var key := str(key_variant)
			if key in REGULAR_ONLY_PARAMS:
				continue
			if not key in STREAMED_PARAMS:
				return false
			params[key] = config.get_value("params", key)
	return _write_streamed_import(sidecar, params)


## Only [remap] and [params] belong in a converter-shaped pre-scan sidecar.
## uid/valid/path*/metadata prove an engine import already happened, [deps]
## does the same, and any other extra section or remap key is user/engine
## state this rewrite must not silently discard.
static func _plain_pre_scan_sidecar(config: ConfigFile) -> bool:
	var sections := config.get_sections()
	if not sections.has("remap") or sections.size() > 2:
		return false
	for section_variant in sections:
		if not str(section_variant) in ["remap", "params"]:
			return false
	for key_variant in config.get_section_keys("remap"):
		if not str(key_variant) in ["importer", "type"]:
			return false
	return true


## The pre-scan file the engine completes with uid/path/deps itself. With no
## parameters this intentionally stays minimal; the importer fills defaults.
static func _write_streamed_import(sidecar: String, params: Dictionary) -> bool:
	var out := ConfigFile.new()
	out.set_value("remap", "importer", STREAMED_IMPORTER)
	out.set_value("remap", "type", STREAMED_TYPE)
	for key in STREAMED_PARAMS:
		if params.has(key):
			out.set_value("params", key, params[key])
	return out.save(sidecar) == OK
