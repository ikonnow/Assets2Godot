@tool
extends RefCounted
## Pure Polyhaven API helpers: endpoint URLs, response parsing, filter/
## sort, files-tree flattening. The view does the HTTP itself — every
## function here is static and network-free.

const API_BASE := "https://api.polyhaven.com"
## Polyhaven's API terms require a unique User-Agent on EVERY request
## (https://polyhaven.com/our-api) — passed as the request headers arg.
const UA_HEADER := "User-Agent: Assets2Godot/0.7.2 (Godot editor plugin)"
## OptionButton order: [label, type_slug]. "" fetches all three types.
const TYPE_OPTIONS := [["All", ""], ["Models", "models"], ["Textures", "textures"], ["HDRIs", "hdris"]]
## Polyhaven's numeric asset types.
const TYPE_IDS := {0: "hdri", 1: "texture", 2: "model"}
## Kind → EditorIcons name shown on cards until a thumbnail arrives.
const TYPE_ICONS := {"model": "MeshInstance3D", "texture": "ImageTexture", "hdri": "ImageTexture"}
## Folder names per type under the download root — the provider's own
## taxonomy names (its /categories endpoints), not the daemon's BlendKit
## dirs (models/materials/hdrs under res://bk_assets).
const TYPE_DIRS := {"model": "models", "texture": "textures", "hdri": "hdris"}
## Preferred formats for the download dialog — the top-ranked one offers
## the suggested option. gltf imports natively, hdr for skyboxes.
const PREFERRED_FORMATS := ["gltf", "hdr", "zip", "blend", "fbx", "usd", "exr"]
## Single-map file types the /files tree lists as their own formats —
## the site's pick-one-map rows. For texture assets they regroup into
## set options ("JPG 2K" = every map at that res+ext in one download),
## like ambientCG's whole-set zips: the plugin's download is always the
## whole asset.
const MAP_FORMATS := ["diffuse", "nor_gl", "nor_dx", "rough", "ao", "disp",
	"displacement", "arm", "metal", "opacity", "bump", "nor", "spec",
	"scol", "mask", "roughmetal", "ao_rough_metal"]
## Source-material files Godot can't use — the same call ambientCG's
## extractor makes for .mtlx inside its zips.
const SKIP_FORMATS := ["mtlx"]
## Ext order inside the synthesized set rows — jpg first like ambientCG.
const SET_EXT_ORDER := ["jpg", "jpeg", "png", "exr", "hdr", "webp", "tga"]
## Resolution keys low→high for option ordering and the default pick.
const RES_ORDER := ["512", "1k", "2k", "4k", "8k", "16k", "24k"]
## Sort options like the site's own list: [id, label]. "hot" is the
## site's popularity sort — download_count is its honest client proxy.
const SORT_OPTIONS := [["Top Downloads", "hot"], ["Latest", "latest"], ["Name", "name"], ["Random", "random"]]
const THUMB_PX := 256


static func assets_url(type_slug: String) -> String:
	return "%s/assets?t=%s" % [API_BASE, type_slug]


static func categories_url(type_slug: String) -> String:
	return "%s/categories/%s" % [API_BASE, type_slug]


## The big render the site shows on the asset page — asset_img/primary,
## vs the grid's asset_img/thumbs. height=780 is the site's own size; the
## CDN clamps to the source, so a bigger ask just returns the best it has.
static func preview_url(slug: String, height := 780) -> String:
	return "https://cdn.polyhaven.com/asset_img/primary/%s.png?height=%d" % [slug.uri_encode(), height]


## "Greg Zaal, Jarod Guest (Sky edits)" from the {author: role} map —
## the site shows the role only when it isn't the generic "All".
static func authors_text(authors: Dictionary) -> String:
	var names := PackedStringArray()
	for name in authors:
		var role := str(authors[name])
		names.append(str(name) if role == "All" else "%s (%s)" % [name, role])
	return ", ".join(names)


## Markdown link syntax in info texts → bbcode for the RichTextLabel.
static func md_to_bbcode(text: String) -> String:
	var out := text
	var re := RegEx.create_from_string("\\[([^\\]]+)\\]\\(([^)]+)\\)")
	for m in re.search_all(out):
		out = out.replace(m.get_string(), "[url=%s]%s[/url]" % [m.get_string(2), m.get_string(1)])
	return out


static func files_url(slug: String) -> String:
	return "%s/files/%s" % [API_BASE, slug.uri_encode()]


static func info_url(slug: String) -> String:
	return "%s/info/%s" % [API_BASE, slug.uri_encode()]


static func web_url(slug: String) -> String:
	return "https://polyhaven.com/a/%s" % slug


## Filename for a dl.polyhaven.org URL — query/fragment stripped: a
## "?token=…" suffix is not a legal filename character on Windows.
static func file_basename(url: String) -> String:
	return url.get_file().split("?")[0].split("#")[0]


## The /assets response {slug: {...}} → a normalized asset list.
static func parse_assets(raw: Variant) -> Array:
	var out := []
	if not raw is Dictionary:
		return out
	for slug in raw:
		var a: Variant = raw[slug]
		if not a is Dictionary:
			continue
		# `_s()` not `or ""` — GDScript's `or` returns a bool, not the
		# operand, so "https://x" or "" would yield "true". And `a.get("x","y")`
		# only defaults on MISSING keys, not explicit `"x": null` the API sends.
		out.append({
			"slug": str(slug),
			"name": _s(a.get("name"), str(slug)),
			"type": str(TYPE_IDS.get(int(a.get("type", -1)), "model")),
			"categories": a.get("categories", []) if a.get("categories") is Array else [],
			"tags": a.get("tags", []) if a.get("tags") is Array else [],
			"thumbnail_url": _s(a.get("thumbnail_url")),
			"img_version": _s(a.get("img_version")),
			"download_count": int(a.get("download_count", 0)),
			"date_published": int(a.get("date_published", 0)),
			# Detail popup fields — the /assets payload carries the site's
			# whole asset page: description, authors {name: role}, the
			# display category path, model stats and per-type attributes.
			"description": _s(a.get("description")),
			"authors": a.get("authors", {}) if a.get("authors") is Dictionary else {},
			"category": _s(a.get("category")),
			"polycount": int(a.get("polycount", 0)),
			"dimensions": a.get("dimensions", []) if a.get("dimensions") is Array else [],
			"texel_density": float(a.get("texel_density", 0.0)),
			"max_resolution": a.get("max_resolution", []) if a.get("max_resolution") is Array else [],
			"attributes": a.get("attributes", {}) if a.get("attributes") is Dictionary else {},
			# HDRI-only stats the site lists: dynamic range, white balance,
			# capture date and the shoot location on their world map.
			"evs_cap": int(a.get("evs_cap", 0)),
			"whitebalance": int(a.get("whitebalance", 0)),
			"coords": a.get("coords", []) if a.get("coords") is Array else [],
			"date_taken": int(a.get("date_taken", 0)),
			# Optional markdown note ("Edited version of [X](url)").
			"info": _s(a.get("info")),
		})
	return out


## The exact free-text corpus used by the catalog filter — one joined
## string keeps the historical cross-field substring behavior intact.
static func match_text(asset: Dictionary) -> String:
	var hay := PackedStringArray([str(asset.get("name", "")), str(asset.get("slug", ""))])
	for v in asset.get("categories", []):
		hay.append(str(v))
	for v in asset.get("tags", []):
		hay.append(str(v))
	for v in asset.get("authors", {}):
		hay.append(str(v))
	return " ".join(hay)


## Free-text match against name, slug, categories, tags and authors —
## the details popup's author link searches through this too.
static func matches(asset: Dictionary, text: String) -> bool:
	var t := text.strip_edges().to_lower()
	if t.is_empty():
		return true
	return match_text(asset).to_lower().contains(t)


## Site sorts: "hot" (downloads desc, name tiebreak), "latest"
## (date_published desc), "name" (A-Z), "random" (shuffled).
static func sort_assets(assets: Array, mode := "hot") -> void:
	match mode:
		"latest":
			assets.sort_custom(func(a, b):
				return int(a.get("date_published", 0)) > int(b.get("date_published", 0)))
		"name":
			assets.sort_custom(func(a, b):
				return str(a.get("name", "")) < str(b.get("name", "")))
		"random":
			assets.shuffle()
		_:
			assets.sort_custom(func(a, b):
				var ca := int(a.get("download_count", 0))
				var cb := int(b.get("download_count", 0))
				return str(a.get("name", "")) < str(b.get("name", "")) if ca == cb else ca > cb)


## Whether the asset belongs to [param cat] ("" = no filter).
static func in_category(asset: Dictionary, cat: String) -> bool:
	if cat.is_empty():
		return true
	for c in asset.get("categories", []):
		if str(c) == cat:
			return true
	return false


## Merge per-type /categories responses ({slug: count}) into one
## count-desc-sorted [[slug, count], ...] list for the dropdown.
static func merge_categories(dicts: Array) -> Array:
	var counts := {}
	for d in dicts:
		if d is Dictionary:
			for k in d:
				if str(k) == "all":
					continue
				counts[str(k)] = int(counts.get(k, 0)) + int(d[k])
	var out := []
	for k in counts:
		out.append([str(k), counts[k]])
	out.sort_custom(func(a, b): return a[0] < b[0] if a[1] == b[1] else a[1] > b[1])
	return out


## Display name for a category slug: the "collection: " prefix becomes a
## "(collection)" suffix — the site shows those in Vaults, not Categories.
static func category_label(slug: String) -> String:
	var s := slug
	var suffix := ""
	if s.begins_with("collection: "):
		s = s.substr(12)
		suffix = " (collection)"
	return s.capitalize() + suffix


static func _res_rank(res: String) -> int:
	var i := RES_ORDER.find(res.to_lower())
	return i if i >= 0 else 50


## The /files tree {format: {res: {ext: {url,size,include?}}}} → a flat
## option list [{key,label,url,size,total_size,includes:{relpath:url}}],
## sorted by preferred format then ascending resolution. `include` holds
## the companion files an entry needs (gltf's .bin + textures/, blend's
## textures/) — each maps its relative path to a dl.polyhaven.org URL.
static func flatten_files(tree: Variant) -> Array:
	var out := []
	if not tree is Dictionary:
		return out
	for fmt in tree:
		if not tree[fmt] is Dictionary:
			continue
		for res in tree[fmt]:
			if not tree[fmt][res] is Dictionary:
				continue
			for ext in tree[fmt][res]:
				var e: Variant = tree[fmt][res][ext]
				if not e is Dictionary or not e.has("url"):
					continue
				var includes := {}
				var total := int(e.get("size", 0))
				var inc: Variant = e.get("include", {})
				if inc is Dictionary:
					for rel in inc:
						var ie: Variant = inc[rel]
						if not ie is Dictionary or not ie.has("url"):
							continue
						# The relative path is remote data that becomes a
						# local path — refuse anything escaping the folder.
						var relpath := str(rel).replace("\\", "/")
						if relpath.begins_with("/") or ".." in relpath.split("/"):
							continue
						includes[relpath] = str(ie["url"])
						total += int(ie.get("size", 0))
				var fi := PREFERRED_FORMATS.find(str(fmt).to_lower())
				out.append({
					"key": "%s/%s/%s" % [fmt, res, ext],
					"label": "%s %s (%s)" % [str(fmt).to_upper(), res, short_size(total)],
					"url": str(e["url"]),
					"size": int(e.get("size", 0)),
					"total_size": total,
					"includes": includes,
					"_rank": [fi if fi >= 0 else 99, _res_rank(str(res))],
				})
	# Single maps regroup into whole-set options like ambientCG's zips:
	# "JPG 2K" downloads every map at that res+ext (primary + includes).
	var sets := {}
	for o in out:
		var parts := str(o.get("key", "")).split("/")
		if parts.size() < 3 or parts[0].to_lower() not in MAP_FORMATS:
			continue
		var k := "%s/%s" % [parts[1], parts[2].to_lower()]
		if not sets.has(k):
			sets[k] = []
		sets[k].append(o)
	out = out.filter(func(o):
		var fmt := str(o.get("key", "")).split("/")[0].to_lower()
		return fmt not in MAP_FORMATS and fmt not in SKIP_FORMATS)
	for k in sets:
		var group: Array = sets[k]
		var first: Dictionary = group[0]
		var inc := {}
		var total := int(first.get("size", 0))
		for o in group.slice(1):
			var rel := file_basename(str(o.get("url", "")))
			if rel.is_empty() or inc.has(rel):
				continue
			inc[rel] = str(o.get("url", ""))
			total += int(o.get("size", 0))
		var parts := str(k).split("/")
		out.append({
			"key": "set/%s" % k,
			"label": "%s %s (%s)" % [parts[1].to_upper(), parts[0].to_upper(),
				short_size(total)],
			"url": str(first.get("url", "")),
			"size": int(first.get("size", 0)),
			"total_size": total,
			"includes": inc,
			"_rank": [-1, _res_rank(parts[0]), SET_EXT_ORDER.find(parts[1])],
		})
	out.sort_custom(func(a, b): return a._rank < b._rank)
	for o in out:
		o.erase("_rank")
	return out


## Index of the suggested download option: the top-ranked format nearest
## [param res_hint], else the first option. -1 on an empty list.
## [param fmt_hint] pins the format block (a model wants its gltf, not
## the map-set entry that sorts first for every asset) — when the
## block doesn't exist the hint is ignored.
static func pick_default(options: Array, res_hint := "2k", fmt_hint := "", ext_hint := "") -> int:
	if options.is_empty():
		return -1
	var fmt := fmt_hint
	if fmt == "" or options.all(func(o):
			return str(o.get("key", "")).split("/")[0] != fmt):
		fmt = str(options[0].get("key", "")).split("/")[0]
	var best := _pick_res(options, fmt, res_hint.to_lower(), ext_hint)
	if best < 0 and ext_hint != "":
		# The wanted ext isn't in this set — keep the format block.
		best = _pick_res(options, fmt, res_hint.to_lower(), "")
	return best if best >= 0 else 0


static func _pick_res(options: Array, fmt: String, res_hint: String, ext_hint: String) -> int:
	var hint_rank := RES_ORDER.find(res_hint)
	var best := -1
	var best_d := 1 << 30
	for i in options.size():
		var parts := str(options[i].get("key", "")).split("/")
		if parts.size() < 2 or parts[0] != fmt:
			continue # other format block — hinted blocks sort later
		if ext_hint != "" and fmt == "set" and parts.size() >= 3:
			# jpg hints accept jpeg entries; png/webp/exr match exactly.
			var ext := parts[2].to_lower()
			var ok := ext in ["jpg", "jpeg"] if ext_hint == "jpg" else ext == ext_hint
			if not ok:
				continue
		var d := 50
		if RES_ORDER.has(parts[1]) and hint_rank >= 0:
			d = absi(RES_ORDER.find(parts[1]) - hint_rank)
		if d < best_d:
			best_d = d
			best = i
	return best


## Whether the /files tree carries an opacity/alpha map — Polyhaven
## texture sets never ship one (verified against the catalog), but the
## check stays so auto can react if the API grows them.
static func tree_has_alpha(tree: Variant) -> bool:
	if not tree is Dictionary:
		return false
	for key in tree:
		if str(key).to_lower() in ["opacity", "mask", "alpha"]:
			return true
	return false


## The set extension the user's texture-format pref resolves to for an
## asset: jpg/png verbatim, auto → png when the asset has alpha else ""
## (keeps the jpg-first ordering). Only meaningful for texture assets.
static func tex_ext_for(pref: String, has_alpha: bool) -> String:
	match pref:
		"jpg", "jpeg":
			return "jpg"
		"png":
			return "png"
	return "png" if has_alpha else ""


## The format block a default pick should land on for [param type]:
## textures want the map-set, anything else the first real format —
## set entries sort first for every asset, so without the hint a
## model's default download is "JPG 2K" (no geometry at all).
static func fmt_hint_for(type: String, options: Array) -> String:
	if type == "texture":
		return "set"
	for o in options:
		var f := str(o.get("key", "")).split("/")[0]
		if f != "set":
			return f
	return ""


## String guard for API fields that arrive as explicit null — str(v)
## for present values, [param fallback] otherwise.
static func _s(v: Variant, fallback := "") -> String:
	return fallback if v == null else str(v)


static func short_size(bytes: int) -> String:
	for unit in [[1073741824, "GB"], [1048576, "MB"], [1024, "kB"]]:
		if bytes >= unit[0]:
			return "%.*f %s" % [1, bytes / float(unit[0]), unit[1]]
	return "%d B" % bytes


## — Details media extraction (network-free) —

const PreviewMedia = preload("res://addons/assets2godot/a2g/a2g_preview_media.gd")
const CONTAINER_FORMATS := ["blend", "gltf", "fbx", "usd", "hdri", "tonemapped", "backplates", "colorchart"]


## img_version is a first-class catalog field on current assets; older rows
## only carry it as the thumbnail's `v` cache-buster. Both are equivalent for
## building asset_img URLs.
static func img_version(asset: Dictionary) -> String:
	var direct := str(asset.get("img_version", ""))
	if direct != "":
		return direct
	for key in ["thumbnail_url", "preview_url"]:
		var url := str(asset.get(key, ""))
		var pos := url.find("v=")
		if pos >= 0:
			return url.substr(pos + 2).split("&")[0].split("#")[0]
	return ""


static func _versioned(url: String, version: String) -> String:
	if version == "":
		return url
	return url + ("&" if url.contains("?") else "?") + "v=" + version


## The CDN mirror used by polyhaven.com's own texture-map strip. It is keyed
## by asset slug + filename rather than the dl.polyhaven.org folder path.
static func map_preview_cdn_url(original_url: String, slug: String, version := "") -> String:
	if original_url == "" or not original_url.contains("dl.polyhaven.org"):
		return original_url
	var u := "https://cdn.polyhaven.com/asset_img/map_previews/%s/%s" % [
		slug.uri_encode(), file_basename(original_url).uri_encode()]
	return _versioned(u, version)


## Small rail thumbnails use the same CDN resizing interface as the website;
## the full CDN map preview remains the activation URL.
static func map_preview_thumb_url(original_url: String, slug: String, version := "") -> String:
	var u := map_preview_cdn_url(original_url, slug, version)
	if not u.contains("cdn.polyhaven.com/asset_img/map_previews/"):
		return u
	return u + ("&" if "?" in u else "?") + "height=128&width=128"


## Pick a leaf {url,size,md5} out of a /files map node. low=true prefers the
## smallest usable raster preview; low=false prefers 2k and then upward for
## the zoomable details frame. jpg/jpeg beat png, exr/hdr stay fallbacks.
static func pick_map_file(node: Variant, low := true) -> Dictionary:
	if not node is Dictionary:
		return {}
	var res_order := RES_ORDER.duplicate()
	if not low:
		res_order = ["2k", "1k", "4k", "8k", "16k", "24k", "512"]
	var ext_order := ["jpg", "jpeg", "png", "webp", "exr", "hdr", "tga"]
	for res in res_order:
		var at_res: Variant = node.get(res, null)
		if not at_res is Dictionary:
			continue
		for ext in ext_order:
			var leaf: Variant = at_res.get(ext, null)
			if leaf is Dictionary and str(leaf.get("url", "")) != "":
				return {"url": str(leaf["url"]), "res": res, "ext": ext,
					"size": int(leaf.get("size", 0))}
	# Unknown resolution naming still yields a deterministic fallback.
	for res in node.keys():
		var at_res: Variant = node[res]
		if not at_res is Dictionary:
			continue
		for ext in ext_order:
			var leaf: Variant = at_res.get(ext, null)
			if leaf is Dictionary and str(leaf.get("url", "")) != "":
				return {"url": str(leaf["url"]), "res": str(res), "ext": ext,
					"size": int(leaf.get("size", 0))}
	return {}


## Canonical clickable texture-map entries for the details rail. Containers
## and source formats are excluded; packed ARM/rough_ao maps fill only the
## canonical slots that have no dedicated map.
static func texture_media_entries(files: Variant, version := "") -> Array:
	if not files is Dictionary:
		return []
	var slug_hint := ""
	var direct := {}
	var packed := {}
	for raw_key in files.keys():
		var raw := str(raw_key)
		var lower := raw.to_lower()
		if lower in CONTAINER_FORMATS or lower in SKIP_FORMATS:
			continue
		if lower in ["arm", "rough_ao", "roughmetal", "ao_rough_metal"]:
			packed[lower] = files[raw_key]
			continue
		var key := PreviewMedia.canonical_map_key(raw)
		if key == "other" and not lower in MAP_FORMATS:
			continue
		if not direct.has(key):
			direct[key] = files[raw_key]
	# GL normal is the canonical normal preview when both orientations exist.
	if files.has("nor_gl"):
		direct["normal"] = files["nor_gl"]
	if direct.is_empty() and packed.is_empty():
		return []
	# Infer the slug from the first URL — file names are <slug>_<map>_<res>.
	for node in direct.values():
		var probe := pick_map_file(node, true)
		var base := file_basename(str(probe.get("url", ""))).get_basename()
		if base != "":
			slug_hint = base.split("_")[0]
			break
	# URLs expose the real slug in their folder; filenames with extra underscores
	# (ArmChair_01) make filename inference unreliable, so prefer the path part.
	for node in direct.values():
		var probe := pick_map_file(node, true)
		var parts := str(probe.get("url", "")).split("/")
		if parts.size() >= 2:
			slug_hint = parts[parts.size() - 2]
			break
	var out: Array = []
	for key in direct.keys():
		var small := pick_map_file(direct[key], true)
		var large := pick_map_file(direct[key], false)
		var url := str(small.get("url", ""))
		if url == "":
			continue
		out.append({"id": "map_" + key, "key": key,
			"label": PreviewMedia.map_label(key),
			"url": map_preview_cdn_url(url, slug_hint, version),
			"thumb_url": map_preview_thumb_url(url, slug_hint, version),
			"full_url": str(large.get("url", url)), "kind": "map"})
	var packed_targets := {
		"arm": ["ao", "roughness", "metal"],
		"rough_ao": ["roughness", "ao"],
		"roughmetal": ["roughness", "metal"],
		"ao_rough_metal": ["ao", "roughness", "metal"],
	}
	for pkey in packed.keys():
		var small := pick_map_file(packed[pkey], true)
		var large := pick_map_file(packed[pkey], false)
		var url := str(small.get("url", ""))
		if url == "":
			continue
		for key in packed_targets.get(pkey, []):
			if direct.has(key):
				continue
			out.append({"id": "map_" + key, "key": key,
				"label": PreviewMedia.map_label(key) + " (packed)",
				"url": map_preview_cdn_url(url, slug_hint, version),
				"thumb_url": map_preview_thumb_url(url, slug_hint, version),
				"full_url": str(large.get("url", url)), "kind": "map", "channel": key})
			direct[key] = packed[pkey]
	return PreviewMedia.sort_map_entries(out)


## Supplementary provider views. Orthographic/clay entries are candidates —
## the details UI probes them and drops failures, as the catalog does not
## tell which optional renders exist. HDRI backplates are read only when the
## /files tree really carries them.
static func supplemental_view_entries(asset: Dictionary, files: Variant) -> Array:
	var out: Array = []
	var slug := str(asset.get("slug", ""))
	var version := img_version(asset)
	var type := str(asset.get("type", ""))
	if type in ["model", "texture"] and slug != "":
		var clay_url := _versioned("https://cdn.polyhaven.com/asset_img/renders/%s/clay.png" % slug.uri_encode(), version)
		var clay_thumb := clay_url + ("&" if "?" in clay_url else "?") + "height=110&quality=95"
		out.append({"id": "view_clay", "label": "Clay", "kind": "view", "probe": true,
			"url": clay_url, "thumb_url": clay_thumb})
		if type == "model":
			for orth in ["front", "side", "top"]:
				var orth_url := _versioned("https://cdn.polyhaven.com/asset_img/renders/%s/orth_%s.png" % [slug.uri_encode(), orth], version)
				var orth_thumb := orth_url + ("&" if "?" in orth_url else "?") + "height=110&quality=95"
				out.append({"id": "view_orth_" + orth, "label": "Ortho " + orth.capitalize(),
					"kind": "view", "probe": true,
					"url": orth_url, "thumb_url": orth_thumb})
	if files is Dictionary:
		var tone: Variant = files.get("tonemapped", null)
		if tone is Dictionary and str(tone.get("url", "")) != "":
			out.append({"id": "view_tonemapped", "label": "Tonemapped", "kind": "view",
				"url": str(tone["url"])})
		var backs: Variant = files.get("backplates", null)
		if backs is Dictionary:
			for image_key in backs.keys():
				var leaf := pick_map_file(backs[image_key], false)
				if str(leaf.get("url", "")) == "" and backs[image_key] is Dictionary:
					# Some trees are already format leaves rather than res→format.
					for fmt in backs[image_key].keys():
						var f: Variant = backs[image_key][fmt]
						if f is Dictionary and str(f.get("url", "")) != "":
							leaf = {"url": str(f["url"])}
							break
				if str(leaf.get("url", "")) != "":
					out.append({"id": "view_backplate_" + str(image_key),
						"label": "Backplate " + str(image_key), "kind": "view",
						"url": str(leaf["url"])})
	return out
