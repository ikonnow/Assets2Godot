@tool
extends PanelContainer
## Base class of the in-plugin remote-provider tabs (Polyhaven, ambientCG,
## …): browse a public CC0 catalog — no Client needed — and download into
## a local folder. Downloads into a local_dir root land in the A2G index
## on the next scan; the card menu stages files into res:// like any other
## external asset.
##
## This module owns everything the providers share: the search/filter/sort
## UI, the card grid with exact/fuzzy ranking, the thumbnail pump, the
## details-popup wiring, the quick-download tile callbacks (the card's
## remote_* payload), the single-flight download queue with redirect
## following + zip extraction, the post-download Godot adaptation and the
## target-dir/local-root machinery.
##
## THE SEAM — a provider adapter subclasses this and implements:
##
##   identity:    _provider_key / _provider_title / _provider_site /
##                _setting_dir_key / _ua_header
##   rows:        _sort_options / _type_options / _res_options /
##                _cat_row_tooltip / _make_menu_button / _make_details
##   catalog:     _reload / _refill_categories / _reset_taxonomy /
##                _sort_assets / _match_text
##   cards:       _type_icon / _card_author / _type_dirs
##   files API:   _files_url / _flatten_options / _default_option_key /
##                _present_details
##
## …and MAY override the hooks that carry sane defaults:
##   _thumb_fill (HDR cover thumbs), _card_remote_extras (payload extras
##   like dimensions or material generation), _asset_in_category
##   (client-side category filter), _category_picked (rebuild vs refetch),
##   _counts_as_filtered / _loading_more (status line), _rewrite_url /
##   _encode_url (download transport), _prefetch_taxonomy.
##
## GDScript constants are not polymorphic, so identity travels through
## methods, not consts — adapters keep their own PROVIDER_KEY/SETTING_DIR
## consts for compile-time users (plugin.gd's settings registration) and
## answer the same values here.

const A2GUI = preload("res://addons/a2g/a2g/a2g_ui.gd")
const A2GFuzzy = preload("res://addons/a2g/a2g/a2g_fuzzy.gd")
const Conversions = preload("res://addons/a2g/conversions.gd")
const StreamedImports = preload("res://addons/a2g/a2g/a2g_streamed_imports.gd")
const A2GPaths = preload("res://addons/a2g/a2g/a2g_paths.gd")

## Rendered-cards cap: catalogs return whole type lists (~1k each);
## sorted by popularity the cap keeps the relevant end.
const PAGE_MAX := 500
const THUMB_PARALLEL := 4
## Bounded redirect chain for the download transport — HTTPRequest does
## not follow redirects itself.
const MAX_REDIRECTS := 4
## Source formats Godot can't import never leave an extracted zip — a
## .blend under res:// makes the GUI editor pop the Blender-locate dialog
## during scan → native crash.
const EXTRACT_SKIP_EXTS := ["blend", "usd", "usda", "usdc", "usdz", "mtlx"]

var plugin: EditorPlugin

## 0 connecting / 1 online / 2 unreachable — set from the catalog fetch
## results; drives the menu's "Catalog:" row, its status dot and the
## offline empty-state.
var catalog_state := 0
signal catalog_state_changed(state: int)

var _search: LineEdit
var _type: OptionButton
var _sort_btn: OptionButton
var _cat_btn: OptionButton
var _dl_toggle: Button
var _dl_badge: Label
var _dl_only := false
var _menu_btn: Button
var _status: Label
var _scroll: ScrollContainer
var _border: PanelContainer
var _grid: GridContainer
var _empty: Label
var _retry: Button
var _file_dlg: EditorFileDialog
var _details

var _assets: Array = []
var _cache := {}
var _cards := {}
var _thumb_cache := {}
var _thumb_queue: Array = []
var _thumb_active := 0
var _res_hint := ""
var _res_btn: OptionButton
var _local_roots := []
var _roots_fetched := false
var _dl_asset: Dictionary = {}
var _dl_queue: Array = []
var _dl_dest := ""
var _dl_req: HTTPRequest
var _dl_done := {}
## Zips collected by the transport this download — extracted before the
## conversion pass in _dl_finish.
var _dl_zips: Array = []
## Byte accounting for the drop ghost's progress box: the queued
## option's total_size and the bytes of already-completed queue jobs —
## the live job adds _dl_req.get_downloaded_bytes() on top.
var _dl_total := 0
var _dl_done_bytes := 0
## Cards outside _cards that still want their slug's thumbnail — the A2G
## downloads surface's tiles, kept weak-ish by pruning in _push_thumb.
var _thumb_watchers := {}
## Synthesized asset dicts for downloaded slugs the catalog doesn't list —
## keeps details/state working for disk-only downloads.
var _dl_extra_assets := {}
var _converting := false
var _updating_theme := false
## /files responses flattened per slug — the quick tile's options rows.
var _files_cache := {}
var _disk_slugs := {}
var _disk_slugs_at := 0.0
const DISK_SLUG_TTL := 0.5


# MARK: the seam — identity (must implement)

## This provider's key in the plugin's PROVIDERS registry — tab switch,
## Sources row and downloads surface all share it. Also the provider's
## subdir name under the download root.
func _provider_key() -> String:
	push_error("A2GProviderTab: _provider_key not implemented")
	return ""


## Display name for UI texts — "Polyhaven", "ambientCG".
func _provider_title() -> String:
	push_error("A2GProviderTab: _provider_title not implemented")
	return "Provider"


## The site's bare domain — "polyhaven.com" — for web links and texts.
func _provider_site() -> String:
	push_error("A2GProviderTab: _provider_site not implemented")
	return ""


## Editor setting holding the absolute download target dir. "" = auto:
## a local_dir root named like the provider, else <download root>/<key>.
func _setting_dir_key() -> String:
	push_error("A2GProviderTab: _setting_dir_key not implemented")
	return ""


## The User-Agent header for this provider's HTTP requests.
func _ua_header() -> String:
	push_error("A2GProviderTab: _ua_header not implemented")
	return ""


# MARK: the seam — rows + popups (must implement)

## [["Label", "key"], …] for the sort dropdown.
func _sort_options() -> Array:
	push_error("A2GProviderTab: _sort_options not implemented")
	return []


## [["Label", "type-slug"], …] for the type dropdown.
func _type_options() -> Array:
	push_error("A2GProviderTab: _type_options not implemented")
	return []


## [["1k", "1k"], …] for the resolution dropdown — the provider's own
## casing, preselected in the download dialog.
func _res_options() -> Array:
	push_error("A2GProviderTab: _res_options not implemented")
	return []


## The fallback resolution hint while nothing is persisted.
func _res_default() -> String:
	return "2k"


## The category row's tooltip — where the taxonomy comes from and whether
## it filters client- or server-side.
func _cat_row_tooltip() -> String:
	push_error("A2GProviderTab: _cat_row_tooltip not implemented")
	return ""


## The provider's ⋮ menu button — constructed but not yet setup(); the
## base adds it to the tree first, then calls setup(plugin, self).
func _make_menu_button() -> Button:
	push_error("A2GProviderTab: _make_menu_button not implemented")
	return Button.new()


## The provider's details popup — must emit download_requested(asset,
## option) and tag_selected(tag); author_selected(author) is wired too
## when the popup carries it. Untyped return: the popups are
## AcceptDialogs (Window-derived, not Control).
func _make_details():
	push_error("A2GProviderTab: _make_details not implemented")
	return Control.new()


# MARK: the seam — catalog (must implement)

## Fetch (or answer from cache) the catalog facet the rows currently
## select, ending in _sort_and_rebuild(). Implementations differ
## fundamentally per provider — whole-type client-side lists vs paged
## server-side facets — so the strategy itself is the seam; the base
## provides _cache, _fetch_url and the finish glue.
func _reload() -> void:
	push_error("A2GProviderTab: _reload not implemented")


## Refill the category dropdown from the provider's taxonomy (owned by
## the adapter — its shape differs per provider), preserving the
## selection. The base owns the control, never the data.
func _refill_categories() -> void:
	push_error("A2GProviderTab: _refill_categories not implemented")


## Reset the taxonomy cache for reload_catalog — clear whatever the
## adapter caches, refetch when the taxonomy is a separate endpoint.
func _reset_taxonomy() -> void:
	pass


## Sort _assets in place by the dropdown key — delegates to the
## provider's API.
func _sort_assets(_key: String) -> void:
	push_error("A2GProviderTab: _sort_assets not implemented")


## The provider's sort fallback while the dropdown has no selection.
func _sort_default() -> String:
	return ""



## The exact/fuzzy haystack for one asset — name plus whatever the
## provider indexes (tags, authors, technique, maps).
func _match_text(_a: Dictionary) -> String:
	push_error("A2GProviderTab: _match_text not implemented")
	return ""


# MARK: the seam — cards (must implement)

## Editor-icons name for an asset type ("File", "ImageTexture", …),
## including the fallback for unknown types.
func _type_icon(_type: String) -> String:
	push_error("A2GProviderTab: _type_icon not implemented")
	return "File"


## The card's "by …" line — author list or the provider's single CC0
## attribution.
func _card_author(_a: Dictionary) -> String:
	return ""


## type slug → download dir name under the target (<target>/<dir>/<slug>).
func _type_dirs() -> Dictionary:
	push_error("A2GProviderTab: _type_dirs not implemented")
	return {}


# MARK: the seam — files API (must implement)

## The URL listing one asset's downloadable files.
func _files_url(_slug: String) -> String:
	push_error("A2GProviderTab: _files_url not implemented")
	return ""


## Parse a /files response into the picker's option entries
## ({key,label,url,includes,total_size,…}). Anything else the adapter
## needs later (alpha flags, the raw tree) it stashes itself keyed by
## slug — the base caches only the returned options.
func _flatten_options(_slug: String, _raw_text: String) -> Array:
	push_error("A2GProviderTab: _flatten_options not implemented")
	return []


## The preselected option key for the picker — the provider's
## resolution/format-preferred default among [param options].
func _default_option_key(_slug: String, _options: Array) -> Variant:
	return null


## Show the details popup for [param asset]: parse the /files response,
## build the picker rows and call the popup's show_asset with whatever
## media the provider's popup renders. The base has already wired
## state_getter and resolved the card's cached thumbnail.
func _present_details(_asset: Dictionary, _raw_text: String, _thumb: Texture2D) -> void:
	push_error("A2GProviderTab: _present_details not implemented")


# MARK: the seam — overridable hooks (sane defaults)

## HDRI-style thumbs compose to fill (edge-to-edge COVERED); everything
## else letterboxes. Default: no fill.
func _thumb_fill(_asset: Dictionary) -> bool:
	return false


## Provider-specific remote_* payload extras — dimensions for the ghost
## box, material-generation callbacks. Merged into the card's payload.
func _card_remote_extras(_slug: String, _a: Dictionary) -> Dictionary:
	return {}


## Client-side category filter — providers whose category facet is
## server-side leave the default (everything passes).
func _asset_in_category(_a: Dictionary, _cat: String) -> bool:
	return true


## A category pick either refilters client-side (default) or refetches
## the server-side facet.
func _category_picked() -> void:
	_rebuild()


## Whether the status line reads as an active filter view ("X matches of
## Y") — providers with server-side category facets count only the text.
func _counts_as_filtered(text: String, cat: String) -> bool:
	return text.strip_edges() != "" or cat != ""


## "loading more…" in the status line while a paged catalog still merges.
func _loading_more() -> bool:
	return false


## Taxonomy pre-fetch at startup, for providers whose categories are a
## separate endpoint — called once in _ready before the first _reload().
func _prefetch_taxonomy() -> void:
	pass


## Download transport rewrite before the request starts — redirect
## resolution workarounds and the like. Default: the URL as queued.
func _rewrite_url(url: String) -> String:
	return url


## Percent-encoding for raw redirect targets that carry spaces/carets.
## Default: as-is.
func _encode_url(url: String) -> String:
	return url


func _ready() -> void:
	var edscale := EditorInterface.get_editor_scale()
	var vbox := VBoxContainer.new()
	# Same row separation as BlendKit's Main VBox (10 * edscale there).
	vbox.add_theme_constant_override("separation", int(10 * edscale))
	add_child(vbox)

	var tbar := HBoxContainer.new()
	vbox.add_child(tbar)
	_search = LineEdit.new()
	_search.placeholder_text = "Search %s (ENTER to search)" % _provider_title()
	_search.clear_button_enabled = true
	_search.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_search.text_submitted.connect(func(_q): _rebuild())
	tbar.add_child(_search)
	# SearchRow verbatim from BlendKit: SearchEdit | DownloadToggle |
	# VSeparator | MenuButton — one flat icon toggle in the ProjectToggle
	# slot (the AssetStore/AssetLib "download arrow"), then the menu.
	_dl_toggle = Button.new()
	_dl_toggle.theme_type_variation = "FlatButton"
	_dl_toggle.toggle_mode = true
	_dl_toggle.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_dl_toggle.toggled.connect(func(pressed): _dl_only = pressed; _rebuild())
	tbar.add_child(_dl_toggle)
	# The download badge on the toggle's top-right corner — same
	# construction as gallery.gd's _download_badge on ProjectToggle.
	_dl_badge = Label.new()
	_dl_badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_dl_badge.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_dl_badge.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_dl_badge.custom_minimum_size = Vector2.ONE * roundf(16 * edscale)
	_dl_toggle.add_child(_dl_badge)
	_dl_badge.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	_dl_badge.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	# Hang over the corner, clear of the icon.
	_dl_badge.offset_left = 5 * edscale
	_dl_badge.offset_right = 5 * edscale
	_dl_badge.offset_top = -4 * edscale
	_dl_badge.offset_bottom = -4 * edscale
	_update_dl_badge()
	tbar.add_child(VSeparator.new())
	_menu_btn = _make_menu_button()
	# In-tree before setup: its refresh() resolves theme icons, which only
	# works once the button is inside the tree (BlendKit's button is a
	# scene node, so it has this for free).
	tbar.add_child(_menu_btn)
	_menu_btn.setup(plugin, self)

	# FilterRow mirroring BlendKit: an HFlowContainer of Label+Option HBox
	# groups (Sort/Type/Category — plus Resolution, the honest equivalent
	# of BK's "Format", preselecting the download dialog's res).
	var fbar := HFlowContainer.new()
	vbox.add_child(fbar)
	_sort_btn = _foption(fbar, "Sort:",
		"Catalog order — the site's own sort options, applied client-side.",
		_sort_options(), func(_i):
		_sort_assets(str(_sort_btn.get_selected_metadata()))
		_rebuild())
	# Default = Random — fresh assets on every open instead of the same
	# popular front row; the dropdown still offers the real sorts.
	for i in _sort_btn.item_count:
		if str(_sort_btn.get_item_metadata(i)) == "random":
			_sort_btn.select(i)
			break
	_type = _foption(fbar, "Type:", "Filter by asset type — fetches the type's catalog.",
		_type_options(), func(_i): _reload())
	_cat_btn = _foption(fbar, "Category:", _cat_row_tooltip(),
		[["All", ""]], func(_i): _category_picked())
	# Same width discipline as BK's CategoryOption: never fit the longest
	# item's width — category names run long ("Natural Light (822)").
	_cat_btn.clip_text = true
	_cat_btn.fit_to_longest_item = false
	_res_hint = plugin.provider_resolution(_provider_key(), _res_default()) if plugin else _res_default()
	_res_btn = _foption(fbar, "Resolution:",
		"Preferred resolution, preselected in the download dialog.",
		_res_options(), Callable())
	_res_btn.item_selected.connect(func(i):
		_res_hint = str(_res_btn.get_item_metadata(i))
		if plugin:
			plugin.set_provider_resolution(_provider_key(), _res_hint))
	_select_res(_res_hint)
	# Settings-dialog changes (provider resolution rows) sync the hint
	# and the dropdown back while the tab stays open.
	var editor_settings := EditorInterface.get_editor_settings()
	if editor_settings and not editor_settings.settings_changed.is_connected(_sync_res):
		editor_settings.settings_changed.connect(_sync_res)
	# Status lives at the filter row's end — BlendKit keeps the SearchRow
	# text-free, its own messages sit inside the scroll body.
	_status = Label.new()
	_status.clip_text = true
	# Right-aligned + clip alone cuts the text's LEFT edge — ellipsis
	# marks the overflow instead of silently losing "Showing 5".
	_status.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	fbar.add_child(_status)

	var margin := A2GUI.make_library_margin()
	vbox.add_child(margin)
	_scroll = A2GUI.make_scroll()
	margin.add_child(_scroll)
	_border = A2GUI.make_scroll_border()
	_scroll.add_child(_border)
	_grid = A2GUI.make_grid()
	_border.add_child(_grid)
	_scroll.resized.connect(func(): A2GUI.update_columns(_scroll, _grid, _border))

	_empty = Label.new()
	_empty.text = "No %s assets yet — check the type filter or the connection." % _provider_title()
	_empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty.visible = false
	vbox.add_child(_empty)
	# BlendKit's MessageBox + Retry pattern for the offline state.
	_retry = Button.new()
	_retry.text = "Retry"
	_retry.theme_type_variation = "PanelBackgroundButton"
	_retry.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_retry.visible = false
	_retry.pressed.connect(reload_catalog)
	vbox.add_child(_retry)

	# The asset popup — a card click opens it like BlendKit's
	# asset_details; right-click keeps the quick-download tile.
	_details = _make_details()
	add_child(_details)
	_details.download_requested.connect(_start_download)
	_details.tag_selected.connect(func(t):
		_search.text = t
		_rebuild())
	if _details.has_signal("author_selected"):
		_details.author_selected.connect(func(a):
			_search.text = a
			_rebuild())

	_file_dlg = EditorFileDialog.new()
	_file_dlg.file_mode = EditorFileDialog.FILE_MODE_OPEN_DIR
	_file_dlg.access = EditorFileDialog.ACCESS_FILESYSTEM
	_file_dlg.dir_selected.connect(func(dir):
		var es := EditorInterface.get_editor_settings()
		if es:
			es.set_setting(_setting_dir_key(), dir)
		_status.text = "Download target: %s" % A2GUI.short_path(dir))
	add_child(_file_dlg)

	_update_theme()
	if plugin.connection:
		plugin.connection.connected.connect(_fetch_roots)
	_prefetch_taxonomy()
	_reload()


## The dropdown row matching [param res], else the second row (the
## provider's mid-tier default — res rows start at the low end).
func _select_res(res: String) -> void:
	for i in _res_btn.item_count:
		if str(_res_btn.get_item_metadata(i)).to_lower() == res.to_lower():
			_res_btn.select(i)
			return
	_res_btn.select(1)


## Re-reads the persisted hint — settings_changed fires on every
## EditorSettings write, so only touch the dropdown on a real change.
func _sync_res() -> void:
	var res: String = plugin.provider_resolution(_provider_key(), _res_default()) if plugin else _res_default()
	if res == _res_hint or _res_btn == null:
		return
	_res_hint = res
	_select_res(res)


## The provider's texture-format pref (auto/jpg/png) — "auto" while no
## plugin answers (tests, early init).
func _tex_pref() -> String:
	return plugin.texture_format_for(_provider_key()) if plugin else "auto"


func _notification(what: int) -> void:
	match what:
		NOTIFICATION_VISIBILITY_CHANGED:
			# VISIBILITY_CHANGED can arrive between ENTER_TREE and _ready —
			# _search does not exist yet then. It also fires mid-reparent
			# (dock move) while the pane is visible but _search has
			# already left the tree.
			if not plugin or not is_visible_in_tree() or _search == null \
					or not _search.is_inside_tree():
				return
			# Like the Asset Store / BlendKit tab, typing goes straight to
			# the search when the tab shows.
			_search.grab_focus()
			# …and the catalog refetches when it never arrived — the tab
			# recovers on its own once the connection is back.
			if _assets.is_empty():
				_reload()
		NOTIFICATION_THEME_CHANGED:
			# Overriding own styles emits THEME_CHANGED again, hence the guard.
			if is_node_ready() and plugin and not _updating_theme:
				_updating_theme = true
				_update_theme()
				_updating_theme = false


## Theme-derived bits, refreshed on NOTIFICATION_THEME_CHANGED — the panel
## wears the AssetLib "bg" stylebox like BlendKit's gallery (its content
## margin gives the search row the inset) and the field carries the same
## Search right_icon.
func _update_theme() -> void:
	add_theme_stylebox_override("panel", get_theme_stylebox("bg", "AssetLib"))
	if _search:
		_search.right_icon = get_theme_icon("Search", "EditorIcons")
	if _dl_toggle:
		# AssetStore is the Godot 4.7+ name of AssetLib — gallery.gd:164.
		_dl_toggle.icon = get_theme_icon("AssetStore" if has_theme_icon("AssetStore", "EditorIcons") else "AssetLib", "EditorIcons")
		# Flat look, but the padding of a regular button like the menu button.
		_dl_toggle.custom_minimum_size.x = _dl_toggle.icon.get_width() + get_theme_stylebox("normal", "Button").get_minimum_size().x
		var edscale := EditorInterface.get_editor_scale()
		var badge_style := StyleBoxFlat.new()
		badge_style.bg_color = get_theme_color("accent_color", "Editor")
		badge_style.set_corner_radius_all(int(8 * edscale))
		# A ring in the background color keeps it apart from the pressed button.
		badge_style.set_border_width_all(maxi(1, int(2 * edscale)))
		badge_style.border_color = get_theme_color("base_color", "Editor")
		badge_style.content_margin_left = 3 * edscale
		badge_style.content_margin_right = 3 * edscale
		_dl_badge.add_theme_stylebox_override("normal", badge_style)
		_dl_badge.add_theme_color_override("font_color", get_theme_color("base_color", "Editor"))
		_dl_badge.add_theme_font_override("font", get_theme_font("bold", "EditorFonts"))
		_dl_badge.add_theme_font_size_override("font_size", int(10 * edscale))


# MARK: catalog

## Refetch the whole catalog — the menu's "Reload catalog" and the
## offline-state Retry both run through here.
func reload_catalog() -> void:
	# Provider switched off in the A2G menu — no catalog fetch while its
	# tab stays hidden; re-enabling reloads on first show.
	if plugin != null and not plugin.provider_enabled(_provider_key()):
		return
	_cache.clear()
	_reset_taxonomy()
	_reload()


func _set_catalog_state(s: int) -> void:
	if s == catalog_state:
		return
	catalog_state = s
	catalog_state_changed.emit(s)
	if _menu_btn:
		_menu_btn.refresh()


## Shared fetch for catalog + files. track_state marks the request as a
## catalog probe — only those feed the menu's status dot; a /files 404
## must never flip the whole catalog red.
func _fetch_url(url: String, cb: Callable, track_state := false) -> void:
	var req := HTTPRequest.new()
	req.timeout = 30.0
	(plugin if plugin != null else self).add_child(req)
	# Requests outlive this pane (they hang on the plugin so reparents
	# don't kill them) — and teardown frees the request itself while the
	# signal is still queued. Capture both weakly, bail on either death.
	var rw := weakref(req)
	var wr := weakref(self)
	req.request_completed.connect(func(_result, code, _h, body):
		var r = rw.get_ref()
		if r == null:
			return
		r.queue_free()
		var o = wr.get_ref()
		if o == null:
			return
		if track_state:
			o._set_catalog_state(1 if code == 200 else 2)
		if cb.is_valid():
			cb.call(body.get_string_from_utf8() if code == 200 else ""))
	if req.request(url, [_ua_header()]) != OK:
		req.queue_free()
		if track_state:
			_set_catalog_state(2)
		plugin.log_warning("%s request failed to start: %s" % [_provider_title(), url])


## Every catalog fetch finishes here: the provider's sort, then the grid.
func _sort_and_rebuild() -> void:
	_sort_assets(str(_sort_btn.get_selected_metadata()) if _sort_btn.selected >= 0 else _sort_default())
	_rebuild()


func _rebuild() -> void:
	for c in _grid.get_children():
		_grid.remove_child(c)
		c.queue_free()
	_cards.clear()
	_thumb_queue.clear()
	var text := _search.text
	var cat := str(_cat_btn.get_selected_metadata()) if _cat_btn.selected > 0 else ""
	var downloaded := _downloaded_slugs()
	# Structural filters come first; the exact/fuzzy helper ranks only the
	# rows that are really eligible in this view.
	var candidate_assets := []
	var candidate_texts := []
	for a in _assets:
		var slug := str(a.get("slug", ""))
		if not _asset_in_category(a, cat):
			continue
		if _dl_only and not downloaded.has(slug):
			continue
		candidate_assets.append(a)
		candidate_texts.append(_match_text(a))
	var filter := A2GFuzzy.filter_indices(candidate_texts, text)
	var ordered := []
	for index in filter.get("indices", []):
		ordered.append(candidate_assets[int(index)])
	var fuzzy_count := int(filter.get("fuzzy_count", 0))
	var shown := 0
	var matched := ordered.size()
	for a in ordered:
		var slug := str(a.get("slug", ""))
		if shown >= PAGE_MAX:
			continue
		shown += 1
		var card := _make_card(a, downloaded.has(slug))
		_grid.add_child(card)
		# Register BEFORE queueing the thumb: a cached hit inside
		# _queue_thumb pushes synchronously through _cards — it must find
		# this card or the texture is dropped (thumbs fetched during the
		# catalog load hit exactly this on the finish rebuild).
		_cards[slug] = card
		_queue_thumb(a)
	_empty.visible = matched == 0
	if matched == 0:
		if _dl_only:
			_empty.text = "Nothing downloaded yet — cards get a Download option."
		elif _assets.is_empty():
			_empty.text = "%s unreachable — offline or %s is down." % [_provider_title(), _provider_site()]
		else:
			_empty.text = "No %s assets match — check the search and filters." % _provider_title()
	# The Retry only matters while the catalog itself is missing.
	_retry.visible = _assets.is_empty()
	var total := _assets.size()
	var fuzzy_suffix := " + %d fuzzy" % fuzzy_count if fuzzy_count > 0 else ""
	if total == 0:
		_status.text = "%s unreachable — offline or fetch failed." % _provider_title() if catalog_state == 2 \
			else "Nothing loaded yet."
	elif shown < matched:
		_status.text = "Showing %d of %d matches (%d catalog)%s" % [shown, matched, total, fuzzy_suffix]
	elif _counts_as_filtered(text, cat):
		_status.text = "%d matches of %d%s" % [matched, total, fuzzy_suffix]
	else:
		_status.text = "%d assets" % total
	if _loading_more():
		_status.text += " — loading more…"
	A2GUI.update_columns(_scroll, _grid, _border)
	_fetch_roots()


## One catalog/downloaded asset → the shared card: remote_* payload and
## downloaded badge — the exact tile _rebuild lists and the A2G downloads
## surface borrows via make_download_card(). The caller queues the thumb
## AFTER registering the card (_cards resp. _thumb_watchers).
func _make_card(a: Dictionary, is_downloaded := false) -> Control:
	var slug := str(a.get("slug", ""))
	# No chip: a uniform-CC0 catalog makes the license pill pure noise,
	# and it would cover marks baked into the thumbs (e.g. the Substance
	# icon on fabric cards). CC0 stays on tooltip + details popup.
	var payload := {"remote_slug": slug, "remote_title": str(a.get("name", slug)),
		"remote_url": _web_url(slug),
		"remote_site": _provider_site(),
		# Contract arg comes FIRST, the bound slug last — .bind(slug)
		# would land the slug in the wrong slot and type-error the
		# call (options/download/state all take one contract arg).
		"remote_options": func(cb: Callable): _remote_options_for(slug, cb),
		"remote_download": func(d): _remote_download(slug, d),
		"remote_state": func(d): _remote_state(slug, d),
		"remote_dir": Callable(self, "_downloaded_dir").bind(slug),
		"remote_delete": Callable(self, "_remote_delete").bind(slug),
		"remote_details": Callable(self, "_show_details").bind(slug),
		"remote_progress": Callable(self, "_remote_progress").bind(slug),
		"remote_kind": str(a.get("type", ""))}
	payload.merge(_card_remote_extras(slug, a))
	var card: Control = A2GUI.asset_card(str(a.get("name", "?")), "CC0",
		_provider_key(), "", null, _type_icon(str(a.get("type", ""))),
		payload, "", _card_author(a))
	card.connect("selected", func(_asset): _show_details(slug))
	card.call("set_downloaded", is_downloaded)
	return card


## The asset's page on the provider site — default the standard
## "<site>/a/<slug>"; adapters with different URL shapes override.
func _web_url(slug: String) -> String:
	return "https://%s/a/%s" % [_provider_site(), slug]


## The downloads surface's data: every downloaded slug → its asset dict.
## Slugs on disk the catalog doesn't list still get a synthesized entry
## (name + type from the folder) so reveal/state/quick-tile work.
func downloaded_assets() -> Array:
	var out := []
	var slugs := _downloaded_slugs()
	for slug in slugs:
		var a := _asset_by_slug(slug)
		out.append(a if not a.is_empty() else _synth_asset(slug, str(slugs[slug])))
	return out


## The exact card this tab's grid would show for [param a], for the A2G
## downloads surface — same tile by construction, thumb delivered
## through _thumb_watchers since the card never joins _cards.
func make_download_card(a: Dictionary) -> Control:
	var card := _make_card(a, true)
	var slug := str(a.get("slug", ""))
	if str(a.get("thumbnail_url", "")).is_empty():
		return card
	# Watch BEFORE queueing: a cached hit inside _queue_thumb pushes
	# synchronously — it must find this card among the watchers.
	_thumb_watchers.get_or_add(slug, []).append(card)
	_queue_thumb(a)
	return card


## Slugs of downloaded assets → their type dir: this session's finished
## downloads plus any asset folder under the download target
## (<target>/<type>/<slug>) — the toggle's "downloaded" view, mirroring
## BlendKit's project view. The type dir rides along so disk-only slugs
## synthesize a correct asset type and _dl_state_for finds the real path.
## The disk scan is shared by remote_dir/remote_progress/state — the
## drop overlay polls those every frame, and an uncached scan would
## re-list the whole download root each poll. TTL it briefly; a fresh
## download or delete bumps _disk_slugs_at to force the next call.
func _downloaded_slugs() -> Dictionary:
	var slugs := {}
	for slug in _dl_done:
		slugs[slug] = str(_dl_done[slug]).get_base_dir().get_file()
	var now := Time.get_ticks_msec() / 1000.0
	if now - _disk_slugs_at > DISK_SLUG_TTL:
		_disk_slugs_at = now
		_disk_slugs.clear()
		var base := _target_dir()
		if DirAccess.dir_exists_absolute(base):
			for type_dir in DirAccess.get_directories_at(base):
				for d in DirAccess.get_directories_at(base.path_join(type_dir)):
					_disk_slugs[d] = type_dir
	slugs.merge(_disk_slugs)  # disk state outranks stale _dl_done guesses
	return slugs


## A disk-only slug → a minimal catalog-shaped dict: type inferred from
## its parent folder (type dirs reversed), name from the slug. Cached in
## _dl_extra_assets so _asset_by_slug answers it too.
func _synth_asset(slug: String, type_dir: String) -> Dictionary:
	if _dl_extra_assets.has(slug):
		return _dl_extra_assets[slug]
	var rev := {}
	for t in _type_dirs():
		rev[_type_dirs()[t]] = t
	var a := {"slug": slug, "name": slug.replace("-", " ").replace("_", " ").capitalize(),
		"type": str(rev.get(type_dir, ""))}
	_dl_extra_assets[slug] = a
	return a


func _update_dl_badge() -> void:
	var count := _dl_queue.size()
	_dl_badge.text = str(count)
	_dl_badge.visible = count > 0
	_dl_toggle.tooltip_text = "Show downloaded %s assets" % _provider_title()
	if count > 0:
		_dl_toggle.tooltip_text += "\n%d %s in progress" % [count, "download" if count == 1 else "downloads"]


## Catalog lookup with the disk-only fallback: a slug the catalog doesn't
## list but that exists under the target still answers its synthesized
## dict, so details/state/reveal work for every downloaded asset.
func _asset_by_slug(slug: String) -> Dictionary:
	for a in _assets:
		if str(a.get("slug", "")) == slug:
			return a
	return _dl_extra_assets.get(slug, {})


# MARK: thumbnails

func _queue_thumb(asset: Dictionary) -> void:
	var url := str(asset.get("thumbnail_url", ""))
	if url.is_empty():
		return
	var slug := str(asset.get("slug", ""))
	if _thumb_cache.has(url):
		_push_thumb(slug, _thumb_cache[url], _thumb_fill(asset))
		return
	_thumb_queue.append(asset)
	_pump_thumbs()


## Delivers a finished thumbnail to the grid card AND every watcher card
## (the A2G downloads surface's tiles) — pruning freed watchers so the
## map never holds dead refs.
func _push_thumb(slug: String, tex: Texture2D, fill: bool) -> void:
	var card: Control = _cards.get(slug)
	if is_instance_valid(card) and not bool(card.get_meta("a2g_material_thumb", false)):
		card.call("set_thumb_texture", tex, fill)
	if not _thumb_watchers.has(slug):
		return
	var alive := []
	# Untyped loop var: a stale freed ref would fail the typed assignment
	# before is_instance_valid ever gets to prune it.
	for c in _thumb_watchers[slug]:
		if is_instance_valid(c):
			if not bool(c.get_meta("a2g_material_thumb", false)):
				c.call("set_thumb_texture", tex, fill)
			alive.append(c)
	if alive.is_empty():
		_thumb_watchers.erase(slug)
	else:
		_thumb_watchers[slug] = alive


func _pump_thumbs() -> void:
	while _thumb_active < THUMB_PARALLEL and not _thumb_queue.is_empty():
		var a: Dictionary = _thumb_queue.pop_front()
		var url := str(a.get("thumbnail_url", ""))
		# Dropped since it was queued — a rebuild refills the queue while
		# fetches are in flight; without this every sort/filter refetches.
		if url.is_empty() or _thumb_cache.has(url):
			continue
		var slug := str(a.get("slug", ""))
		_thumb_active += 1
		var req := HTTPRequest.new()
		req.timeout = 15.0
		# Transfers off the main thread — without it the pump competes
		# with the 500-card rebuild for frame time.
		req.use_threads = true
		(plugin if plugin != null else self).add_child(req)
		# The request hangs on the plugin and can outlive this pane —
		# and teardown frees the request while the signal is still
		# queued. Capture both weakly, bail on either death.
		var rw := weakref(req)
		var wr := weakref(self)
		req.request_completed.connect(func(_r, code, _h, body):
			var r = rw.get_ref()
			if r == null:
				return
			r.queue_free()
			var o = wr.get_ref()
			if o == null:
				return
			o._thumb_active -= 1
			if code == 200:
				var img := Image.new()
				var err := img.load_webp_from_buffer(body)
				if err != OK:
					err = img.load_png_from_buffer(body)
				if err != OK:
					err = img.load_jpg_from_buffer(body)
				if err == OK:
					var tex := ImageTexture.create_from_image(img)
					o._thumb_cache[url] = tex
					o._push_thumb(slug, tex, o._thumb_fill(a))
			o._pump_thumbs())
		if req.request(url, [_ua_header()]) != OK:
			req.queue_free()
			_thumb_active -= 1
			_pump_thumbs()


# MARK: details popup

## Card click — the details popup like BlendKit's asset_details. Fetches
## the asset's files first so the picker's options are real, then shows.
func _show_details(slug: String) -> void:
	var asset := _asset_by_slug(slug)
	if asset.is_empty():
		return
	_status.text = "Fetching files for %s…" % str(asset.get("name", slug))
	_fetch_url(_files_url(slug), func(text):
		var thumb: Texture2D = _thumb_cache.get(str(asset.get("thumbnail_url", "")))
		_details.state_getter = _dl_state_for.bind(slug)
		_present_details(asset, text, thumb)
		_status.text = "")


## The state the popup's action button needs: downloaded folder when the
## asset's dir exists under the target, downloading while its queue runs.
## The real type dir comes from the disk scan — a slug the catalog
## doesn't list resolves just as correctly as a fresh download does.
func _dl_state_for(slug: String) -> Dictionary:
	var dir := str(_dl_done.get(slug, ""))
	if dir.is_empty():
		var slugs := _downloaded_slugs()
		# Disk folders carry the validate_filename()d slug — try both.
		for s in [slug, slug.validate_filename()]:
			if slugs.has(s):
				dir = _target_dir().path_join(str(slugs[s])).path_join(s)
				break
	return {"dir": dir,
		"downloading": (_dl_req != null or _converting) \
			and str(_dl_asset.get("slug", "")) == slug}


# MARK: quick-download tile callbacks (the card's remote_* payload)

## Options for the quick tile: the files listing fetched once per asset,
## flattened to the picker's rows, answered with the res-preferred
## default. The tile contract is {key,label,data} — remote_download hands
## .data back, so the flatten entry nests inside it.
func _remote_options_for(slug: String, cb: Callable) -> void:
	var answer := func(options: Array):
		var wrapped := []
		for e in options:
			wrapped.append({"key": str(e.get("key", "")),
				"label": str(e.get("label", "?")), "data": e})
		cb.call(wrapped, _default_option_key(slug, options))
	if _files_cache.has(slug):
		answer.call(_files_cache[slug])
		return
	_fetch_url(_files_url(slug), func(text):
		var options := _flatten_options(slug, text)
		_files_cache[slug] = options
		answer.call(options))


## The tile's Download action — the chosen option is a flattened files
## entry, queued through the same pipeline as the details popup's.
func _remote_download(slug: String, data: Variant) -> void:
	var asset := _asset_by_slug(slug)
	if asset.is_empty() or not data is Dictionary:
		return
	_start_download(asset, data)


## Tile button state: our queue is single-flight, so a running download
## disables it — "Downloading…" on this asset, a note on the others.
func _remote_state(slug: String, _data: Variant) -> Dictionary:
	if _dl_req == null and not _converting:
		return {}
	var this := str(_dl_asset.get("slug", "")) == slug
	return {"enabled": false,
		"label": ("Converting…" if _converting else "Downloading…") if this else "Download",
		"note": "" if this else "A download is running — wait for it to finish."}


## The tile's Delete action: trash the asset's own folder under the
## download target — trash_downloaded_dir refuses anything not strictly
## inside _target_dir(), and an in-flight job on this slug can't have
## its files pulled out from under it. Card badge, details popup and
## the downloads pane all re-read disk state via the rescan.
func _remote_delete(slug: String) -> bool:
	if str(_dl_asset.get("slug", "")) == slug and (_dl_req != null or _converting):
		_status.text = "A download is running — wait for it to finish."
		return false
	if not A2GUI.trash_downloaded_dir(_downloaded_dir(slug), _target_dir()):
		return false
	_dl_done.erase(slug)
	_disk_slugs_at = 0.0  # the next disk read must not see it anymore
	var card: Control = _cards.get(slug)
	if is_instance_valid(card):
		card.call("set_downloaded", false)
	if _details.visible and str(_details.asset.get("slug", "")) == slug:
		_details.refresh_state()
	_status.text = "Deleted %s (moved to trash)" % slug
	# filesystem_changed refreshes the downloads pane even for external
	# targets — its refresh() re-reads the disk listing.
	EditorInterface.get_resource_filesystem().scan()
	return true


## The drop overlay's progress source: real byte fraction of the
## queued download when this slug is the active job (0..1), 1.0 for a
## finished one, -1.0 when the queue is busy elsewhere or the total is
## unknown — the box stays empty/idle rather than lying about progress.
func _remote_progress(slug: String) -> float:
	# A running job for this slug outranks _dl_done — a repair or
	# re-download must show its own fraction (<1.0 until _dl_done;
	# got == total already while post-download conversion still moves
	# files), or the drop poll would see "finished" mid-download and
	# abort as "produced no usable files".
	if str(_dl_asset.get("slug", "")) == slug \
			and (_dl_req != null or _converting):
		var got := _dl_done_bytes
		if _dl_req != null:
			got += _dl_req.get_downloaded_bytes()
		if _dl_total <= 0:
			return -1.0
		return clampf(float(got) / float(_dl_total), 0.0, 0.999)
	if _dl_done.has(slug):
		return 1.0
	# Not the running job — disk state answers (same truth remote_dir
	# reports): a folder from an earlier session is a finished
	# download, otherwise nothing has landed yet.
	return 1.0 if _downloaded_dir(slug) != "" else -1.0


# MARK: download

## Shared start for the quick tile's remote_download and the popup's
## download_requested — the same queue either way.
func _start_download(asset: Dictionary, option: Dictionary) -> void:
	if _dl_req != null or _converting:
		_status.text = "A download is running — wait for it to finish."
		return
	var dir := _target_dir()
	if dir.is_empty():
		_status.text = "No download target — pick a folder via the toolbar button."
		return
	_dl_asset = asset
	_dl_zips.clear()
	_dl_dest = dir.path_join(str(_type_dirs().get(asset.get("type", ""), "misc"))) \
		.path_join(str(asset.get("slug", "")).validate_filename())
	_dl_queue = [{"url": str(option.get("url", "")), "rel": _file_basename(str(option.get("url", "")))}]
	for rel in option.get("includes", {}):
		_dl_queue.append({"url": str(option["includes"][rel]), "rel": str(rel)})
	_dl_total = int(option.get("total_size", 0))
	_dl_done_bytes = 0
	_dl_next()
	if _details.visible and str(_details.asset.get("slug", "")) == str(asset.get("slug", "")):
		_details.refresh_state()


## The download filename for a URL: a present file= query parameter
## names it (redirect-style download endpoints), else the url path's
## file part, query and fragment stripped.
static func _file_basename(url: String) -> String:
	var clean := url.split("#")[0]
	var query := clean.get_slice("?", 1)
	for p in query.split("&"):
		if p.get_slice("=", 0) == "file":
			return p.get_slice("=", 1).uri_decode().get_file()
	return clean.split("?")[0].get_file()


func _dl_next() -> void:
	_update_dl_badge()
	if _dl_queue.is_empty():
		_dl_finish()
		return
	var job: Dictionary = _dl_queue[0]
	var dest := _dl_dest.path_join(str(job.get("rel", "")))
	if FileAccess.file_exists(dest):
		_dl_queue.pop_front()
		_dl_next()
		return
	DirAccess.make_dir_recursive_absolute(dest.get_base_dir())
	_dl_send(_rewrite_url(str(job.get("url", ""))), dest, 0)


## One staged download to [param dest].part, following redirects —
## HTTPRequest doesn't follow them itself, so Location hops re-enter
## here, bounded at MAX_REDIRECTS. A request that fails to start fails
## the job loudly. Finished zips collect into _dl_zips for the
## extraction step in _dl_finish.
func _dl_send(url: String, dest: String, redirs: int) -> void:
	_dl_req = HTTPRequest.new()
	_dl_req.timeout = 300.0
	_dl_req.use_threads = true
	_dl_req.download_file = dest + ".part"
	(plugin if plugin != null else self).add_child(_dl_req)
	var req := _dl_req
	# The request hangs on the plugin and can outlive this pane —
	# and teardown frees the request while the signal is still
	# queued. Capture both weakly, bail on either death.
	var rw := weakref(req)
	var wr := weakref(self)
	req.request_completed.connect(func(result, code, headers, _b):
		var r = rw.get_ref()
		if r == null:
			return
		var got = r.get_downloaded_bytes()
		r.queue_free()
		var o = wr.get_ref()
		if o == null:
			return
		o._dl_req = null
		if code in [301, 302, 303, 307, 308] and redirs < MAX_REDIRECTS:
			var loc := _header(headers, "location")
			if not loc.is_empty():
				o._dl_send(loc, dest, redirs + 1)
				return
		var err := ""
		if result != HTTPRequest.RESULT_SUCCESS:
			err = "connection failed (%d)" % result
		elif code != 200:
			err = "HTTP %d" % code
		if err.is_empty() and DirAccess.rename_absolute(dest + ".part", dest) != OK:
			err = "rename failed"
		if not err.is_empty():
			o._dl_fail(dest, err)
			return
		if dest.get_extension().to_lower() == "zip":
			o._dl_zips.append(dest)
		o._dl_done_bytes += got
		o._dl_queue.pop_front()
		o._dl_next())
	if _dl_req.request(_encode_url(url), [_ua_header()]) != OK:
		_dl_req.queue_free()
		_dl_req = null
		_dl_fail(dest, "request did not start")
		return
	set_process(true)


static func _header(headers: PackedStringArray, wanted: String) -> String:
	for h in headers:
		if h.get_slice(":", 0).to_lower() == wanted:
			return h.substr(h.find(":") + 1).strip_edges()
	return ""


## A failed job aborts the download loudly — clear the queue, drop the
## orphaned .part, say so. Silently popping it would end in _dl_finish
## reporting a success that never happened.
func _dl_fail(dest: String, err: String) -> void:
	DirAccess.remove_absolute(dest + ".part")
	_dl_queue.clear()
	set_process(false)
	_update_dl_badge()
	_status.text = "Download failed (%s): %s" % [dest.get_file(), err]


func _process(_delta: float) -> void:
	if _dl_req == null:
		set_process(false)
		return
	var total := _dl_req.get_body_size()
	var got := _dl_req.get_downloaded_bytes()
	var pct := "%d%%" % int(100.0 * got / total) if total > 0 else "…"
	_status.text = "Downloading %d file(s) left — %s (%s)" % [_dl_queue.size(), _short_size(got), pct]


func _dl_finish() -> void:
	set_process(false)
	_update_dl_badge()
	var slug := str(_dl_asset.get("slug", ""))
	# zip deliverables are flat archives — extract their contents (the
	# maps + .tres/.blend/.usdc files Godot can actually use), then drop
	# the container. The spec's archive rule: explicit extract step with
	# path-traversal guards.
	var failed := 0
	for zip_path in _dl_zips:
		if _extract_zip(zip_path):
			DirAccess.remove_absolute(zip_path)
		else:
			failed += 1
	_dl_zips.clear()
	# The post-download Godot adaptation runs AFTER extraction — it must
	# see the zip's contents, not the archive: files Godot can't use
	# (unreadable EXR, material .blend) convert where they landed — the
	# provider writes straight into the final dir, so there's no staged
	# move like BlendKit's.
	var note := await _convert_downloads()
	# Flat <stem>.tres + <stem>_* maps get BlendKit's folder layout
	# (.tres up top, maps in textures_<tag>/); bare map sets (a "JPG 2K"
	# download) materialize into <slug>_<RES>.tres + textures_<RES>/;
	# surviving .blends get keep-marked for the import bridge.
	Conversions.organize_materials(_dl_dest)
	Conversions.materialize_maps(_dl_dest)
	# Separate opacity maps bake into the albedo's alpha; the material
	# gets scissor (cutouts) or blend (glass) transparency — flagged as
	# converting so the state surface keeps reading "Converting…".
	_converting = true
	await Conversions.apply_alpha(_dl_dest)
	# Decals additionally get their ao/roughness/metallic packed into
	# the ORM texture a Decal node samples — irrelevant for every other
	# kind, so the byte loop only runs for them.
	if str(_dl_asset.get("type", "")) == "decal":
		var dest := _dl_dest
		var task := WorkerThreadPool.add_task(
			func(): Conversions.prepare_decal_textures(dest))
		var deadline := Time.get_ticks_msec() + Conversions.CONVERSION_TIMEOUT_MS
		var tree := Engine.get_main_loop() as SceneTree
		while not WorkerThreadPool.is_task_completed(task) \
				and Time.get_ticks_msec() < deadline:
			await tree.process_frame
	_converting = false
	Conversions.keep_unimported(_dl_dest)
	StreamedImports.rewrite_download_tree(_dl_dest)
	_dl_done[slug] = _dl_dest
	_disk_slugs_at = 0.0
	_status.text = "Downloaded %s → %s%s" % [str(_dl_asset.get("name", slug)), A2GUI.short_path(_dl_dest), note]
	var card: Control = _cards.get(slug)
	if is_instance_valid(card):
		card.call("set_downloaded", true)
	if failed > 0:
		_status.text += " (%d archive(s) left unextracted)" % failed
	if _details.visible and str(_details.asset.get("slug", "")) == slug:
		_details.refresh_state()
	# _dl_dest is absolute (absolute_download_path is globalized), so an
	# in-project target compares against the globalized res:// root.
	if _dl_dest.begins_with(ProjectSettings.globalize_path("res://")):
		EditorInterface.get_resource_filesystem().scan()
	elif _in_local_root(_dl_dest) and plugin.connection \
			and plugin.connection.is_client_connected():
		_post_client("providers/local_dir/scan", {})


## Extract a downloaded zip flat into its folder — provider archives are
## root-level (maps + .tres/.blend/.usdc + preview). Entry names are
## remote strings that become local paths: refuse anything escaping.
func _extract_zip(path: String) -> bool:
	var z := ZIPReader.new()
	if z.open(path) != OK:
		return false
	var base := path.get_base_dir()
	var ok := true
	for name in z.get_files():
		var rel := name.replace("\\", "/").trim_prefix("/")
		if rel.is_empty() or rel.ends_with("/") or ":" in rel \
				or ".." in rel.split("/"):
			continue
		# .blend/.usd* are source formats Godot can't import — and a
		# .blend under res:// makes the GUI editor pop the Blender-locate
		# dialog during scan → native crash. Keep importable content only.
		if rel.get_extension().to_lower() in EXTRACT_SKIP_EXTS:
			continue
		# <slug>.<img>/preview.<img> at the root is the archive's site
		# thumbnail — maps always carry a <stem>_* suffix. BlendKit
		# doesn't store previews either; the index uses remote thumbs.
		if not "/" in rel and rel.get_extension().to_lower() in \
				["png", "jpg", "jpeg", "webp"] \
				and rel.get_basename().to_lower() in \
				[base.get_file().to_lower(), "preview", "thumbnail"]:
			continue
		var target := base.path_join(rel)
		DirAccess.make_dir_recursive_absolute(target.get_base_dir())
		var f := FileAccess.open(target, FileAccess.WRITE)
		if f == null:
			ok = false
			continue
		f.store_buffer(z.read_file(name))
		f.close()
	z.close()
	return ok


## Run the post-download conversion pass over the asset folder —
## Conversions decides what needs it (DWAA-compressed EXRs are unreadable
## to Godot, material .blends become .tres). Returns a status suffix, ""
## when nothing needed converting or all of it worked.
func _convert_downloads() -> String:
	if Conversions.collect(_dl_dest).is_empty():
		return ""
	_converting = true
	_status.text = Conversions.MESSAGE + "…"
	var result: Dictionary = await Conversions.convert_dir(_dl_dest)
	_converting = false
	var failed: Array = result.get("failed", [])
	if str(result.get("reason", "")) == "no blender":
		plugin.log_warning("The %s download needs Blender to adapt it for Godot — the files were kept as they are." % _provider_title())
		return " (kept raw — Blender not found)"
	if failed.is_empty():
		return ""
	plugin.log_warning("%d %s file(s) could not be converted for Godot: %s" \
		% [failed.size(), _provider_title(), str(failed[0].get("error", ""))])
	return " (%d file(s) couldn't be converted)" % failed.size()


# MARK: target dir + client

func _pick_target() -> void:
	_file_dlg.current_dir = _target_dir()
	_file_dlg.popup_centered_ratio(0.6)


## The download target: the editor setting, else the provider's own
## project root — like BlendKit's bk_assets, downloads land in the
## project, never on some external path picked by name.
func _target_dir() -> String:
	var es := EditorInterface.get_editor_settings()
	if es and es.has_setting(_setting_dir_key()):
		var dir := str(es.get_setting(_setting_dir_key()))
		if not dir.is_empty():
			return dir
	# own root under the shared download folder beside bk_assets —
	# globalized so _dl_dest stays absolute
	return ProjectSettings.globalize_path(A2GPaths.download_root().path_join(_provider_key()))


## The downloaded folder for the tile's reveal action — _dl_state_for's
## disk check, so it survives an editor restart like the popup's does.
func _downloaded_dir(slug: String) -> String:
	return str(_dl_state_for(slug).get("dir", ""))


func _in_local_root(path: String) -> bool:
	var norm := path.replace("\\", "/")
	for root in _local_roots:
		var r := str(root).replace("\\", "/").rstrip("/")
		if norm == r or norm.begins_with(r + "/"):
			return true
	return false


func _fetch_roots() -> void:
	if _roots_fetched or not (plugin.connection and plugin.connection.is_client_connected()):
		return
	_roots_fetched = true
	_fetch_client("providers/local_dir/status", func(st):
		if st is Dictionary:
			for r in st.get("roots", []):
				if r.get("exists", false):
					_local_roots.append(str(r.get("path", ""))))


func _fetch_client(endpoint: String, cb: Callable) -> void:
	var req := HTTPRequest.new()
	(plugin if plugin != null else self).add_child(req)
	# Teardown frees the request while the signal is still queued —
	# a dead req capture would log "lambda capture freed".
	var rw := weakref(req)
	req.request_completed.connect(func(_r, code, _h, body):
		var r = rw.get_ref()
		if r == null:
			return
		r.queue_free()
		# cb's target may be gone by now — the request outlives panes.
		if cb.is_valid():
			cb.call(JSON.parse_string(body.get_string_from_utf8()) if code == 200 else null))
	if req.request(plugin.connection.client_url(endpoint)) != OK:
		req.queue_free()


func _post_client(endpoint: String, body: Dictionary) -> void:
	var req := HTTPRequest.new()
	(plugin if plugin != null else self).add_child(req)
	req.request_completed.connect(func(_a, _b, _c, _d): req.queue_free())
	if req.request(plugin.connection.client_url(endpoint),
			["Content-Type: application/json"], HTTPClient.METHOD_POST,
			JSON.stringify(body)) != OK:
		req.queue_free()


## BlendKit's FilterRow unit: an HBox holding a caption Label next to an
## OptionButton, parented into the HFlow row. Returns the button.
func _foption(parent: Control, caption: String, tip: String,
		items: Array, on_selected: Callable) -> OptionButton:
	var h := HBoxContainer.new()
	var l := Label.new()
	l.text = caption
	h.add_child(l)
	var btn := OptionButton.new()
	btn.tooltip_text = tip
	for e in items:
		var i := btn.item_count
		btn.add_item(str(e[0]))
		btn.set_item_metadata(i, e[1])
	if on_selected.is_valid():
		btn.item_selected.connect(on_selected)
	h.add_child(btn)
	parent.add_child(h)
	return btn


static func _short_size(bytes: int) -> String:
	for unit in [[1073741824, "GB"], [1048576, "MB"], [1024, "kB"]]:
		if bytes >= unit[0]:
			return "%.*f %s" % [1, bytes / float(unit[0]), unit[1]]
	return "%d B" % bytes
