@tool
extends RefCounted
## Exact-first text filtering with Godot 4.8's native fuzzy matcher as an
## opt-in extra. The helper owns only index ordering: callers pass the
## already type/category/download-filtered candidate texts and map the
## returned indices back to their own sorted asset rows.
##
## Exact means the same case-insensitive substring match the providers used
## before. Exact hits always keep input order and are never part of the
## native result cap. Fuzzy hits are appended in the native matcher's
## relevance order; on older engines, or if the experimental API surface
## changes, the conservative result is exact-only.

const A2GCompat = preload("res://addons/assets2godot/a2g/a2g_compat.gd")

## Explicit native extras cap. Godot's default is 100; 200 keeps large
## catalogs useful without turning one keystroke into an unbounded scan.
const MAX_FUZZY_RESULTS := 200


## candidates: strings in the caller's display order. Returns:
##   indices      original candidate indices, exact first, then fuzzy extras
##   exact_count  number of leading exact indices
##   fuzzy_count  number of appended fuzzy indices actually included
static func filter_indices(candidates: Array, query: String) -> Dictionary:
	var indices := []
	var exact_count := 0
	var fuzzy_count := 0
	var q := query.strip_edges()
	if q.is_empty():
		for i in candidates.size():
			indices.append(i)
		return {"indices": indices, "exact_count": exact_count, "fuzzy_count": fuzzy_count}

	var q_lower := q.to_lower()
	var fuzzy_texts := PackedStringArray()
	var fuzzy_original := []
	for i in candidates.size():
		var text := str(candidates[i])
		if text.to_lower().contains(q_lower):
			indices.append(i)
		else:
			fuzzy_texts.append(text)
			fuzzy_original.append(i)
	exact_count = indices.size()
	if fuzzy_texts.is_empty() or not A2GCompat.fuzzy_search_supported():
		return {"indices": indices, "exact_count": exact_count, "fuzzy_count": fuzzy_count}

	var searcher = ClassDB.instantiate("FuzzySearch")
	if searcher == null:
		return {"indices": indices, "exact_count": exact_count, "fuzzy_count": fuzzy_count}
	searcher.set("case_sensitive", false)
	searcher.set("max_results", MAX_FUZZY_RESULTS)
	var results: Variant = searcher.call("search_all", q, fuzzy_texts)
	if not results is Array:
		return {"indices": indices, "exact_count": exact_count, "fuzzy_count": fuzzy_count}

	var seen := {}
	for hit in results:
		if not hit is Object:
			continue
		var local_index: Variant = hit.get("original_index")
		if typeof(local_index) != TYPE_INT:
			continue
		var local := int(local_index)
		if local < 0 or local >= fuzzy_original.size() or seen.has(local):
			continue
		seen[local] = true
		indices.append(int(fuzzy_original[local]))
		fuzzy_count += 1
	return {"indices": indices, "exact_count": exact_count, "fuzzy_count": fuzzy_count}
