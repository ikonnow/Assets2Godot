@tool
extends "res://addons/a2g/a2g/a2g_provider_tab.gd"
## The ambientCG tab: browse ambientcg.com's public CC0 catalog — no
## login needed — and download into a local folder. The catalog
## architecture is paged server-side facets: type+category filter on the
## server, pages merge in parallel until totalResults is exhausted.
## Downloads are zip archives behind a redirecting /get endpoint (with a
## Cloudflare/TLS workaround), extraction lives in the provider-tab base
## like all shared machinery; this adapter carries the ambientCG-specific
## API mapping, the Substance material generation and the redirect
## resolution.

const AcgApi = preload("res://addons/a2g/a2g/ambientcg_api.gd")
const AcgMenuButton = preload("res://addons/a2g/a2g/a2g_acg_menu_button.gd")
const AcgDetails = preload("res://addons/a2g/a2g/a2g_acg_details.gd")
const MatInst = preload("res://addons/a2g/a2g/a2g_material_instances.gd")

## This provider's key in the plugin's PROVIDERS registry — tab switch,
## Sources row and downloads surface all share it.
const PROVIDER_KEY := "ambientcg"
## Editor setting holding the absolute download target dir. "" = auto:
## a local_dir root named like *ambientcg*, else <download root>/ambientcg.
const SETTING_DIR := "a2g/ambientcg_dir"

## The category taxonomy — one endpoint for all types, fetched once.
var _cats: Array = []
var _cats_fetched := false
## facet key → paging state while a catalog facet is still merging:
## {assets, seen, left, type, cat, total}.
var _pages := {}


# MARK: seam — identity

func _provider_key() -> String:
	return PROVIDER_KEY


func _provider_title() -> String:
	return "ambientCG"


func _provider_site() -> String:
	return "ambientcg.com"


func _setting_dir_key() -> String:
	return SETTING_DIR


func _ua_header() -> String:
	return AcgApi.UA_HEADER


# MARK: seam — rows + popups

func _sort_options() -> Array:
	return AcgApi.SORT_OPTIONS


func _type_options() -> Array:
	return AcgApi.TYPE_OPTIONS


func _res_options() -> Array:
	return [["1K", "1K"], ["2K", "2K"], ["4K", "4K"], ["8K", "8K"]]


func _res_default() -> String:
	return "2K"


func _sort_default() -> String:
	return "popular"


func _cat_row_tooltip() -> String:
	return "Filter by category — the real taxonomy from ambientcg.com; the API filters it server-side."


func _make_menu_button() -> Button:
	return AcgMenuButton.new()


func _make_details():
	return AcgDetails.new()


# MARK: seam — catalog

## The server's two facets — the selected type and category slugs.
func _facet_type() -> String:
	return str(_type.get_selected_metadata()) if _type.selected >= 0 else ""


func _facet_cat() -> String:
	return str(_cat_btn.get_selected_metadata()) if _cat_btn.selected > 0 else ""


func _facet_key() -> String:
	return "%s|%s" % [_facet_type(), _facet_cat()]


## The category taxonomy — one endpoint for all types, fetched once.
func _fetch_categories() -> void:
	if _cats_fetched:
		return
	_cats_fetched = true
	_fetch_url(AcgApi.categories_url(), func(text):
		_cats = AcgApi.parse_categories(JSON.parse_string(text))
		_refill_categories())


func _prefetch_taxonomy() -> void:
	_fetch_categories()


func _reset_taxonomy() -> void:
	_cats = []
	_cats_fetched = false
	_fetch_categories()


func _reload() -> void:
	if plugin != null and not plugin.provider_enabled(PROVIDER_KEY):
		return
	_refill_categories()
	var key := _facet_key()
	if _cache.has(key):
		_assets = _cache[key]
		_sort_and_rebuild()
		return
	if _pages.has(key):
		return # this facet is already being fetched
	_status.text = "Loading ambientCG catalog…"
	_pages[key] = {"assets": [], "seen": {}, "left": 1,
		"type": _facet_type(), "cat": _facet_cat()}
	_fetch_url(AcgApi.assets_url(_facet_type(), _facet_cat(), 0),
		func(text): _on_catalog_page(key, 0, text), true)


## A catalog page arrived: page 0 reveals totalResults, so it also fires
## the remaining offsets in parallel — every page merges deduped assets
## into the facet bucket until the count is exhausted. The grid paints
## once on first content (cards + thumbs go live while pages still
## merge); intermediate pages only refresh the status line, the last
## page does the authoritative rebuild — a per-page rebuild frees and
## recreates up to 500 GalleryItems and resets the thumb queue each
## time.
func _on_catalog_page(key: String, offset: int, text: String) -> void:
	var st: Dictionary = _pages.get(key, {})
	if st.is_empty():
		return # superseded or done already
	var raw = JSON.parse_string(text)
	if not raw is Dictionary or not raw.has("assets"):
		# A failed page fails the facet fetch loudly — no silent partial
		# catalog claiming completeness.
		_pages.erase(key)
		if _facet_key() == key:
			_set_catalog_state(2)
			_rebuild()
		return
	var st_type := str(st.get("type", ""))
	var st_cat := str(st.get("cat", ""))
	var seen: Dictionary = st.get("seen", {})
	for a in AcgApi.parse_assets(raw):
		var slug := str(a.get("slug", ""))
		if slug.is_empty() or seen.has(slug):
			continue
		seen[slug] = true
		st["assets"].append(a)
	if key == _facet_key() and not st["assets"].is_empty():
		if _assets.is_empty():
			# First content: paint once. A per-page rebuild was the thumb
			# stall — 500 freed+recreated GalleryItems and a cleared thumb
			# queue on every one of the ~7 pages.
			_assets = st["assets"]
			_sort_and_rebuild()
		elif int(st["left"]) > 1:
			_status.text = "Loading… %d / %d" % [st["assets"].size(),
				int(st.get("total", _assets.size()))]
	if offset == 0:
		st["total"] = AcgApi.parse_total(raw)
		for off in range(AcgApi.PAGE_SIZE, int(st["total"]), AcgApi.PAGE_SIZE):
			st["left"] += 1
			_fetch_url(AcgApi.assets_url(st_type, st_cat, off),
				func(t): _on_catalog_page(key, off, t), true)
	st["left"] -= 1
	if int(st["left"]) <= 0:
		_pages.erase(key)
		_cache[key] = st["assets"]
		if _facet_key() == key:
			_assets = _cache[key]
			_sort_and_rebuild()


## The category dropdown: "All" + the taxonomy entries matching the
## selected type, count-desc like the site's own category sidebar.
func _refill_categories() -> void:
	var type_slug := _facet_type()
	var prev := _facet_cat()
	var cats: Array = _cats.filter(func(c):
		return type_slug.is_empty() or str(c.get("type", "")) == type_slug)
	cats = cats.duplicate()
	cats.sort_custom(func(a, b):
		return str(a.get("title", "")) < str(b.get("title", "")) \
			if int(a.get("count", 0)) == int(b.get("count", 0)) \
			else int(a.get("count", 0)) > int(b.get("count", 0)))
	_cat_btn.clear()
	_cat_btn.add_item("All")
	_cat_btn.set_item_metadata(0, "")
	var sel := 0
	for c in cats:
		var i := _cat_btn.item_count
		_cat_btn.add_item("%s (%d)" % [str(c.get("title", c.get("id", ""))), int(c.get("count", 0))])
		_cat_btn.set_item_metadata(i, str(c.get("id", "")))
		if str(c.get("id", "")) == prev:
			sel = i
	_cat_btn.selected = sel


func _sort_assets(key: String) -> void:
	AcgApi.sort_assets(_assets, key)


func _match_text(a: Dictionary) -> String:
	return AcgApi.match_text(a)


## A category pick refetches — ambientCG's category facet is server-side.
func _category_picked() -> void:
	_reload()


## The category facet is already server-side: only the search text reads
## as an active filter in the status line.
func _counts_as_filtered(text: String, _cat: String) -> bool:
	return text.strip_edges() != ""


func _loading_more() -> bool:
	return not _pages.is_empty()


# MARK: seam — cards

func _type_icon(type: String) -> String:
	return str(AcgApi.TYPE_ICONS.get(type, "ImageTexture"))


func _card_author(_a: Dictionary) -> String:
	return AcgApi.AUTHOR


func _type_dirs() -> Dictionary:
	return AcgApi.TYPE_DIRS


func _web_url(slug: String) -> String:
	return AcgApi.web_url(slug)


## Substance material generation rides the card payload: state answers
## {} / {"existing": path} / {"generate": true} per slug, the action
## generates from the exported bitmaps. Physical dimensions ride along
## when the catalog ships them nonzero (centimeters → meters) — decals
## size their projection volume from them; most decal rows report
## zero, in which case the drop falls back to texture aspect.
func _card_remote_extras(slug: String, a: Dictionary) -> Dictionary:
	var out := {
		"remote_gen_material_state": Callable(self, "_gen_material_state").bind(slug, str(a.get("type", ""))),
		"remote_gen_material": Callable(self, "_gen_material").bind(slug)}
	var w := float(a.get("dim_w", 0.0))
	if w > 0.0:
		var dims := Vector3(w, float(a.get("dim_h", 0.0)),
			float(a.get("dim_d", 0.0))) / 100.0
		out["remote_dimensions"] = func() -> Variant: return dims
	return out


# MARK: seam — files API

func _files_url(slug: String) -> String:
	return AcgApi.files_url(slug)


## The resolved jpg/png hint for [param asset] — "" keeps the jpg-first
## ordering (auto + opaque).
func _fmt_hint_for(asset: Dictionary) -> String:
	return AcgApi.tex_fmt_for(_tex_pref(), AcgApi.asset_has_alpha(asset))


func _flatten_options(slug: String, raw_text: String) -> Array:
	var asset := _asset_by_slug(slug)
	var fmt := _fmt_hint_for(asset)
	return AcgApi.flatten_files(JSON.parse_string(raw_text),
		str(asset.get("type", "")), fmt if fmt else "jpg")


func _default_option_key(slug: String, options: Array) -> Variant:
	return AcgApi.pick_default(options, _res_hint,
		_fmt_hint_for(_asset_by_slug(slug)))


func _present_details(asset: Dictionary, raw_text: String, thumb: Texture2D) -> void:
	var fmt := _fmt_hint_for(asset)
	var options := AcgApi.flatten_files(JSON.parse_string(raw_text),
		str(asset.get("type", "")), fmt if fmt else "jpg")
	_details.show_asset(asset, options, thumb, _res_hint, fmt)


# MARK: download transport — redirect resolution

## ambientcg.com/get sits behind a stricter Cloudflare rule that
## rejects Godot's mbedTLS ClientHello (400 invalid_request — curl
## and Schannel pass, OpenSSL gets 403). The CDN behind the
## redirect accepts us, so resolve that one hop via the system
## curl and let HTTPRequest stream the real file.
func _rewrite_url(url: String) -> String:
	if "ambientcg.com/get" in url:
		return _resolve_get(url)
	return url


## Resolve a /get URL's redirect target with the system curl (Windows
## ships curl.exe since 1809). Blocks ~300ms once per file — nothing
## next to a multi-MB download. Falls back to the input when curl is
## absent or the answer wasn't a redirect.
func _resolve_get(url: String) -> String:
	var out := []
	OS.execute("curl", ["-s", "-I", "-o",
		"NUL" if OS.has_feature("windows") else "/dev/null",
		"-w", "%{redirect_url}", url], out, true)
	var loc := str(out[0]).strip_edges() if out.size() > 0 else ""
	return loc if loc.begins_with("http") else url


## Raw redirect paths carry spaces/^ — encode before requesting.
func _encode_url(url: String) -> String:
	return AcgApi.encode_url(url)


# MARK: substance material generation

## Substance material generation for the quick tile's actions row:
## {} when the card is no downloaded substance, {"existing": path} once
## the material is there, {"generate": true} when the exported bitmaps
## wait for it. The tile renders exactly what this answers.
func _gen_material_state(slug: String, type := "") -> Dictionary:
	if type != "substance":
		return {}
	var dir := _downloaded_dir(slug)
	if dir == "":
		return {}
	var existing := MatInst.material_file_in(dir)
	if existing != "":
		return {"existing": existing, "provider": "ambientcg"}
	if AcgApi.find_exported_maps(dir).is_empty():
		return {}
	return {"generate": true, "provider": "ambientcg"}


func _gen_material(slug: String) -> String:
	return AcgApi.generate_substance_material(_downloaded_dir(slug))
