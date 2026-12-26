@tool
extends "res://addons/a2g/a2g/a2g_provider_tab.gd"
## The Polyhaven tab: browse polyhaven.com's public CC0 catalog — no API
## key, no Client needed — and download into a local folder. The catalog
## architecture is whole-type client-side lists: every type's assets and
## categories fetch once, merging/filtering/sorting happens locally.
## All shared machinery (grid, thumbs, download queue, details wiring)
## lives in the provider-tab base; this adapter carries only the
## Polyhaven-specific API mapping and the model-dimensions extras.

const PhApi = preload("res://addons/a2g/a2g/polyhaven_api.gd")
const PhMenuButton = preload("res://addons/a2g/a2g/a2g_ph_menu_button.gd")
const PhDetails = preload("res://addons/a2g/a2g/a2g_ph_details.gd")

## This provider's key in the plugin's PROVIDERS registry — tab switch,
## Sources row and downloads surface all share it.
const PROVIDER_KEY := "polyhaven"
## Editor setting holding the absolute download target dir. "" = auto:
## a local_dir root named like *polyhaven*, else <download root>/polyhaven.
const SETTING_DIR := "a2g/polyhaven_dir"

## type slug → its categories dict, as fetched per type.
var _cats := {}
## Alpha flags stashed at flatten time — pick_default's texture-ext hint
## needs them after the raw tree is gone.
var _files_alpha := {}
var _dims_cache := {}
var _dims_pending := {}


# MARK: seam — identity

func _provider_key() -> String:
	return PROVIDER_KEY


func _provider_title() -> String:
	return "Polyhaven"


func _provider_site() -> String:
	return "polyhaven.com"


func _setting_dir_key() -> String:
	return SETTING_DIR


func _ua_header() -> String:
	return PhApi.UA_HEADER


# MARK: seam — rows + popups

func _sort_options() -> Array:
	return PhApi.SORT_OPTIONS


func _type_options() -> Array:
	return PhApi.TYPE_OPTIONS


func _res_options() -> Array:
	return [["1k", "1k"], ["2k", "2k"], ["4k", "4k"], ["8k", "8k"]]


func _res_default() -> String:
	return "2k"


func _sort_default() -> String:
	return "hot"


func _cat_row_tooltip() -> String:
	return "Filter by category — the real taxonomy from api.polyhaven.com."


func _make_menu_button() -> Button:
	return PhMenuButton.new()


func _make_details():
	return PhDetails.new()


# MARK: seam — catalog

func _reload() -> void:
	# Provider switched off in the A2G menu — no catalog fetch while its
	# tab stays hidden; re-enabling reloads on first show.
	if plugin != null and not plugin.provider_enabled(PROVIDER_KEY):
		return
	var slug := str(_type.get_selected_metadata()) if _type.selected >= 0 else ""
	var needed: Array = [slug] if slug != "" else ["models", "textures", "hdris"]
	var missing := needed.filter(func(t): return not _cache.has(t))
	if missing.is_empty():
		_merge_and_rebuild()
		return
	_status.text = "Loading Polyhaven %s…" % ", ".join(missing)
	var pending := [missing.size() * 2]
	for t in missing:
		var on_assets := func(text):
			_cache[t] = PhApi.parse_assets(JSON.parse_string(text))
			pending[0] -= 1
			if pending[0] == 0:
				_merge_and_rebuild()
		_fetch_url(PhApi.assets_url(t), on_assets, true)
		_fetch_url(PhApi.categories_url(t), func(text):
			var d = JSON.parse_string(text)
			_cats[t] = d if d is Dictionary else {}
			pending[0] -= 1
			if pending[0] == 0:
				_merge_and_rebuild())


func _merge_and_rebuild() -> void:
	var slug := str(_type.get_selected_metadata()) if _type.selected >= 0 else ""
	var needed: Array = [slug] if slug != "" else ["models", "textures", "hdris"]
	var seen := {}
	_assets = []
	for t in needed:
		for a in _cache.get(t, []):
			var key := str(a.get("slug", ""))
			if seen.has(key):
				continue
			seen[key] = true
			_assets.append(a)
	PhApi.sort_assets(_assets, str(_sort_btn.get_selected_metadata()) if _sort_btn.selected >= 0 else "hot")
	_refill_categories()
	_rebuild()


func _reset_taxonomy() -> void:
	_cats.clear()


func _refill_categories() -> void:
	var slug := str(_type.get_selected_metadata()) if _type.selected >= 0 else ""
	var needed: Array = [slug] if slug != "" else ["models", "textures", "hdris"]
	var dicts := []
	for t in needed:
		if _cats.has(t):
			dicts.append(_cats[t])
	var prev := str(_cat_btn.get_selected_metadata()) if _cat_btn.selected > 0 else ""
	_cat_btn.clear()
	_cat_btn.add_item("All")
	_cat_btn.set_item_metadata(0, "")
	var sel := 0
	for e in PhApi.merge_categories(dicts):
		var i := _cat_btn.item_count
		_cat_btn.add_item("%s (%d)" % [PhApi.category_label(e[0]), int(e[1])])
		_cat_btn.set_item_metadata(i, e[0])
		if e[0] == prev:
			sel = i
	_cat_btn.selected = sel


func _sort_assets(key: String) -> void:
	PhApi.sort_assets(_assets, key)


func _match_text(a: Dictionary) -> String:
	return PhApi.match_text(a)


## Polyhaven's category filter is client-side — the whole-type catalog
## carries categories/tags on every asset.
func _asset_in_category(a: Dictionary, cat: String) -> bool:
	return PhApi.in_category(a, cat)


# MARK: seam — cards

func _type_icon(type: String) -> String:
	return str(PhApi.TYPE_ICONS.get(type, "File"))


func _card_author(a: Dictionary) -> String:
	return PhApi.authors_text(a.get("authors", {}))


func _type_dirs() -> Dictionary:
	return PhApi.TYPE_DIRS


func _web_url(slug: String) -> String:
	return PhApi.web_url(slug)


## HDRI thumbs are 4:3 pano previews composed to fill — they keep the
## edge-to-edge COVERED look; models/textures get the letterboxed inset.
## (catalog type values are singular: "hdri"/"texture"/"model")
func _thumb_fill(asset: Dictionary) -> bool:
	return str(asset.get("type", "")) == "hdri"


## The catalog's real-world size for the ghost box — "dimensions" is the
## site's own [x, y, z] meters, absent on textures/HDRIs (no box there).
## Polyhaven reports model bounds in millimeters — the drop contract
## wants meters.
func _remote_dims(a: Dictionary) -> Variant:
	var d: Variant = a.get("dimensions")
	if d is Array and d.size() >= 3:
		# Polyhaven authors in Blender — the array is z-up
		# [x, depth, height]; Godot is y-up, so height sits at index 2.
		return Vector3(float(d[0]), float(d[2]), float(d[1])) * 0.001
	return null


## The card payload's ghost-box source: dims from the catalog asset if
## the listing carried them, else a lazy /info fetch — the overlay
## re-reads the callable every drag frame, so the box morphs to the
## real bounds the moment the answer lands.
func _remote_dims_for(slug: String) -> Variant:
	if _dims_cache.has(slug):
		return _remote_dims({"dimensions": _dims_cache[slug]})
	var a := _asset_by_slug(slug)
	var d: Variant = _remote_dims(a)
	if d != null:
		return d
	if not _dims_pending.has(slug):
		_dims_pending[slug] = true
		_fetch_url(PhApi.info_url(slug), func(text):
			_dims_pending.erase(slug)
			var info: Variant = JSON.parse_string(text)
			if not info is Dictionary:
				return
			var dims: Variant = info.get("dimensions")
			if dims is Array:
				_dims_cache[slug] = dims
				if not a.is_empty():
					a["dimensions"] = dims)
	return null


func _card_remote_extras(slug: String, _a: Dictionary) -> Dictionary:
	return {"remote_dimensions": func() -> Variant: return _remote_dims_for(slug)}


# MARK: seam — files API

func _files_url(slug: String) -> String:
	return PhApi.files_url(slug)


func _flatten_options(slug: String, raw_text: String) -> Array:
	var tree: Variant = JSON.parse_string(raw_text)
	_files_alpha[slug] = PhApi.tree_has_alpha(tree)
	return PhApi.flatten_files(tree)


func _default_option_key(slug: String, options: Array) -> Variant:
	return PhApi.pick_default(options, _res_hint,
		PhApi.fmt_hint_for(str(_asset_by_slug(slug).get("type", "")), options),
		PhApi.tex_ext_for(_tex_pref(), bool(_files_alpha.get(slug, false))))


func _present_details(asset: Dictionary, raw_text: String, thumb: Texture2D) -> void:
	var tree: Variant = JSON.parse_string(raw_text)
	var options := PhApi.flatten_files(tree)
	var ext_hint := PhApi.tex_ext_for(_tex_pref(), PhApi.tree_has_alpha(tree))
	_details.show_asset(asset, options, thumb, _res_hint, ext_hint, tree)
