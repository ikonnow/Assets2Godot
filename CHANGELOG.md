# Changelog

## A2G

This fork continues the Blendkit for Godot lineage under the A2G name
(Assets2Godot up to 0.12.0). Entries below `0.8.0` are upstream history, kept for reference.

## Unreleased

## 0.13.0 - 2026-12-31

### Added

- **Decals drop as real `Decal` nodes**: dragging a decal into the scene
  creates an oriented projection decal instead of a flat plane — the node
  projects along the surface normal of whatever it lands on (floors,
  walls, ramps) with the texture vertical along world-up, so leaking
  strips run their heavy end down. Download-time preparation bakes the
  provider's opacity map into the albedo alpha and packs ao/roughness/
  metallic into one ORM texture; already-downloaded decal sets are
  repaired at drop time. Pre-4.8 Compatibility renderers fall back to an
  oriented alpha-scissor quad.

### Changed

- **Assets2Godot is now A2G.** The add-on lives in `addons/a2g/` and new
  projects download into `res://a2g_assets/`. To upgrade, delete
  `addons/assets2godot/`, install, and enable **A2G** once. Settings carry
  over; projects with an existing `res://Assets2Godot/` folder keep using it.

### Fixed

- **Preview overlay layout**: the auto-expose checkbox clipped off the
  panel's edge and the placement buttons sat cramped — the switch now
  rides next to *Activate sky*, the panel fits its content with slack
  instead of rounding into trailing controls, and the overlay's helper
  texts wrap over short lines instead of running off-screen.
- **UI follows the editor scale**: custom pixel geometry — drag-preview
  thumbnails, downloaded-state badges, dialog separations, gallery
  spacing, media-link underlines, letterspaced section caps — ignored
  the editor scale, so hiDPI setups got cramped and misaligned UI. The
  preview overlay is now its own layout owner and clamps into small
  hosts behind a ScrollContainer instead of shrinking text.
- **Slow first-time drops no longer abort**: dropping a larger texture
  set died with "the editor did not import the material's maps" while
  the import was still running — the wait measured scan idleness, but
  the actual reimport runs outside the scan flag. The wait now ends on
  the files being loadable, with a 120 s ceiling, a status line counting
  the maps in flight, and an abort message naming the missing file.
- **Scene-drop picking precision**: one large mesh whose bounding box
  the ray clipped could consume the entire picking budget at box-entry
  distance, degrading every later candidate — the budget is now shared
  fairly across candidates with underspend rolling forward.
- **One A2G settings section**: editor settings consolidate into a
  single `a2g/*` section — legacy `assets2godot/*` and
  `blendkit/client/*` keys migrate forward and are erased, no values
  lost — and the section label renders as "A2G" instead of "A 2g". The
  settings dialog retitles to "A2G Settings".

## 0.12.0 - 2026-12-13

### Added

- **Godot 4.8 support, with native docks**: the Assets2Godot surface becomes
  a real editor dock on Godot 4.8 — movable, closable, floating, in every
  dock layout — instead of the legacy main-screen overlay, which stays in
  place on Godot 4.4-4.7. The supported line is now 4.4 through 4.8.
- **Streamed texture imports** (opt-in, Godot 4.8+): downloads can import
  their texture maps as `StreamedTexture2D`, so large scenes stream texture
  data instead of holding every map in memory. Two switches in Settings —
  project texture streaming plus the import rewrite — with the honest
  caveats one hover away.
- **Contact shadows switch** (Godot 4.8): one Settings row writes the
  project-wide Forward+ contact-shadow setting — sharper DirectionalLight3D
  shadow ends at the cost of the normal/roughness prepass, never touching
  scenes or lights.
- **Exact-first fuzzy search**: provider catalogs rank exact substring hits
  ahead of fuzzy matches, on Godot 4.8 through the native engine matcher.
- **Auto-download on drop opt-out**: dropping a not-yet-downloaded asset
  has always fetched it on the spot — every provider ⋮ menu and the
  Settings dialog now carry the global switch. Off makes the drop refuse
  with a status hint; downloaded assets and FileSystem-dock drops are
  unaffected.

### Changed

- **Settings dialog reworked**: compact two-column layout with a separated
  bottom band for the Godot 4.8 rendering controls, section typography
  unified with the menu caps, roughly a quarter smaller than before.
- **Menu typography and rhythm**: provider and panel ⋮ menus share one
  caps-separator recipe — bold, letterspaced, slightly dimmed — with
  breathing room around section headings and consistent version rows
  (`A2G VERSION …` / `BLENDKIT VERSION …`) at the bottom.

### Fixed

- Blender version checks no longer stick for an entire editor session:
  results cache per dialog opening, so a transient failure (fresh install,
  first-run scan) recovers by reopening the dialog, and a dead path reports
  immediately instead of spinning on Checking….
- ⋮ menu bottom padding no longer grows every time the menu opens.
- The file pointer stays visible inside Godot 4.8 docks.

## 0.11.0 - 2026-12-07

### Added

- **Material variations as real instance files**: downloaded materials can
  grow small sibling `.tres` variations from the quick tile or the Assets
  context menu. Families stay flat, the active pick is shared by cards,
  quick tile and details popups, drags carry the active variation, and
  deleting a download warns when it would take your own instances along.
- **Live material previews**: variation dots, card thumbnails and the large
  details preview use the same content-aware material renderer. Inspector
  edits refresh open previews after a short debounce, unsaved states stay
  out of the persistent thumbnail cache, and saved files reuse the disk
  cache by content signature.
- **Rich provider details media**: ambientCG and Polyhaven popups expose
  canonical texture maps and real supplementary renders in the media strip
  and as metadata links. Optional Polyhaven clay/orthographic views are
  probed before they appear, large media load lazily, and every detailed
  frame supports wheel zoom, drag panning and double-click fit.
- **Substance export workflow**: substance details detect Substance 3D
  Player, open `.sbsar` files in the Player rather than whichever Adobe
  app owns the association, and turn exported bitmap sets into a text
  `StandardMaterial3D` next to them. Existing materials are only shown in
  the FileSystem dock, never regenerated over your edits.

### Changed

- **Catalog browsing stays listener-free**: material-variation UI activates
  only when a material is really downloaded, so browsing large remote
  catalogs carries no per-card family or filesystem listeners. Small
  variation dots reuse native editor previews, high-resolution card renders
  share one renderer and resolve material signatures outside input frames,
  and costs scale with downloaded material families rather than catalog size.
- **Details popups behave like editor windows**: they open centered inside
  the Godot editor window instead of the monitor, refit after the first
  layout pass instead of keeping a transient ballooned height, keep long
  metadata wrapped inside the right pane, and scroll overflow media
  horizontally instead of stretching the dialog.
- **Metadata links stay in context**: map, tag and author entries use
  compact wrapping text links. Multi-selecting tags with Shift/Ctrl builds
  the same search query the provider tabs expect, and BlendKit searches no
  longer close the details popup.
- **Consistent provider actions**: ambientCG and Polyhaven footers share
  compact support/view/material actions, and the FileSystem reveal pointer
  uses the originating provider's logo instead of always showing BlendKit.
- **Preview-stage material tiling is safer**: ground tiling now duplicates
  and edits the active material slot, including `material_override`, without
  mutating file-backed resources; scene-drop surface reconstruction rejects
  meshes that cannot expose surface arrays.

### Fixed

- **Zoom panning reaches every corner**: zoomed detail images clamp
  symmetrically around the centered texture, resize refits unzoomed or
  shallowly zoomed images, and double-click returns to an exact fit.
- **Popup focus and first-open layout**: details windows no longer close
  from same-frame focus churn, and the first-open minimum-height spike is
  corrected after layout settles.
- **Quiet image decoding**: provider media decode by payload magic bytes,
  so ordinary JPEG/WebP/PNG answers no longer print decoder errors while
  the details gallery fills.
- **Legacy Polyhaven media URLs**: optional clay/orthographic thumbnails
  build a valid query string even for catalog rows without `img_version`.

## 0.10.0 - 2026-11-29

### Added

- **External library models drag straight into the scene**: indexed
  assets outside the project now travel as native file drags, stage
  into `res://imported_assets/` with their glTF companions (`.bin` and
  referenced textures, relative layout preserved), and instantiate
  through the import-safe path once Godot has imported them.
- **Inspector material slots accept drops**: material cards can be
  dropped directly into material-typed `EditorResourcePicker` slots.
  The overlay stays inside the picker's assign button, shows hover and
  progress feedback, writes through `edited_resource` as one undoable
  assignment, and leaves native picker behavior untouched for
  everything else.
- **Preview-stage sky controls**: `SkyAuto` mirrors the auto-exposure
  setting, diffuse skies without a dominant sun disc fall back to the
  stage sun, and ground tiling pairs the slider with a typeable value
  field whose range grows instead of trapping typed values.
- **glTF transmission glass**: scalar `KHR_materials_transmission`
  factors convert at import time into alpha-blended glass materials
  with subtle screen-space refraction, including files that declare
  the extension as required. Fully metallic surfaces stay opaque as
  the glTF spec requires, so brushed-metal frames don't turn
  transparent while lenses and panes keep their glass. Materials
  without transmission are untouched, texture-driven transmission is
  outside this first approximation, and an editor setting opts out.

### Changed

- **Material assignment is surface-aware**: triangle picking carries
  the mesh surface index, so a material drop paints exactly the surface
  under the cursor. Shift-drop paints all surfaces — even when a remote
  download finishes seconds after the drop began.
- **Download ghosts read as the asset shape**: flat slabs fill
  horizontally along the camera direction, upright models fill
  bottom-to-top, and HDRI loads rise as a sky hemisphere from the
  horizon to the zenith.
- **Menus follow context and editor scale**: file-browser fine-tuning
  rows only appear on the A2G organization surface, the texture-format
  row only appears on provider tabs, and section headings use
  theme-scaled type instead of hardcoded pixels.

### Fixed

- **Daemon startup survives Windows port ranges**: candidate ports are
  probed with a real bind test, occupied and unbindable ports are
  skipped, a silent daemon falls through to the next candidate instead
  of hanging for half a minute, and the working port persists for the
  next session.
- **Card drags no longer trigger the details popup**: popups open on
  release without a drag, and starting a drag clears the press state.
- **Inspector drop integration cleans up with the plugin**: disabling
  Assets2Godot removes the dynamic material-slot overlays and retires
  their scanner instead of leaving active editor UI instrumentation
  behind; re-enabling self-heals stale scanner generations.
- **Repeated drops keep readable node names**: placing the same asset
  again uses the editor-style numbered name instead of Godot's internal
  `@...@` collision names.
- **Material-drop hover highlights the hit surface only**: multi-material
  meshes show the extracted surface geometry and its boundary instead of
  a ghost box around the whole object; Shift-hover keeps the whole-object
  preview, matching the all-surfaces assignment modifier. The preview stays
  aligned in nested scenes, under transformed scene roots, and on heavily
  scaled meshes; exact surfaces are depth-tested so occluded
  backfaces/interior triangles do not read as a shifted x-ray shell.

## 0.9.1 - 2026-11-18

### Fixed

- **Scene drop picking**: drop surfaces are real meshes only — lights,
  probes and other `VisualInstance3D` volumes (e.g. a scene-wide
  `OmniLight3D` range box) no longer swallow every pick and redirect
  the assignment onto an unrelated mesh. Candidates are AABB-filtered
  and entry-sorted, then verified by real triangle intersection, so
  the material lands on the surface actually under the cursor even
  inside overlapping geometry.
- **Assign target fallback**: a hit that resolves no mesh stays a
  miss instead of falling back to "first mesh in the parent subtree"
  — collider-nested meshes still resolve through their body.
- **Drop ghost hygiene**: the ghost is flagged `a2g_no_drop` and
  queued-for-deletion nodes are excluded from picking, so a fading
  ghost can no longer steal the pick and swallow the assigned
  material.
- **Downloaded materials drag as files**: a downloaded material card
  emits its local `.tres` as the engine's native `files` payload —
  Inspector material slots accept it directly, and the scene overlay
  still assigns it via `local_assign`.
- **Preview stage robustness**: `_place_scene` no longer type-errors
  when a scanned `.tscn` instantiates to a `Control` root instead of
  `Node3D`.

## 0.9.0 - 2026-11-18

### Added

- **A2G preview stage**: an opt-in stage lives inside the 3D viewport —
  a drop pad, sun and sky you can place real assets on. The stage panel
  floats over the viewport or docks into the editor; a corner logo
  re-opens it when collapsed. Placed models land on the pad as editable
  scene instances, selected and expanded in the Scene dock.
- **Solo view + zones**: checkbox-framed stage zones fly the camera to
  the pad, the sun gizmo (clickable at 5 m) or the full set.
- **Preview lighting** toggle on injected stages: they start on the
  host's own lighting — the stage's environment and sun only attach
  when asked, keeping your scene's look untouched by default.
- **Detail popups**: zoom preview on hover, alpha-bake for transparent
  textures, Substance Player routing for `.sbsar` archives, and
  per-provider download preferences.
- **Settings dialog**: scope-named sections (Providers, A2G panel,
  download defaults, Tools, Terrain, Assets2Godot Files, BlendKit) with
  provider enable toggles and honest per-scope labels; the ⋮ menus
  share one branded separator style and group items to match. Checking
  for updates keeps the menu open and reports inline.

### Fixed

- **HDR panoramas decode raw** — the sky skips the lossy BC6H import
  path; AgX + `CameraAttributes` exposure gives faithful lookdev under
  Forward+.
- **Compatibility renderer skies**: `gl_compatibility` can't carry HDR,
  so skies tonemap to LDR at load there — the panorama finally looks
  like the provider's own preview instead of a dark, clipped mess.
- **Scene drop**: `a2g_no_drop` keeps the logo mark out of drop
  picking, HDRIs ghost a proper sky dome, and a stall watchdog catches
  wedged downloads.
- Docked panel defaults to the bottom-center slot, activates on add
  and jumps to the 3D screen so the preview is immediately in view.

## 0.8.2 - 2026-11-11

### Added

- **Scene drop**: drag remote assets straight into the 3D viewport — a
  ghost preview shows the real footprint while the download streams
  (progress fill), then the asset lands under the cursor as a single
  undo action. Materials assign to the mesh under the cursor, HDRIs
  apply to the WorldEnvironment; dropping a card on the FileSystem
  dock starts the download in place.
- **Heightmap terrains** (ambientCG): terrain downloads carrying the
  EXR heightmap place real displaced geometry — ArrayMesh from the
  height grid + HeightMapShape3D collision — at metric extent/relief
  (new `assets2godot/terrain_*` editor settings; a sibling OBJ's grid
  spacing wins when present). Map sets without heightmaps keep the
  textured-plane fallback.
- **Delete action** on the quick-download tile: trash a downloaded
  asset folder straight from the card (guarded to paths inside the
  provider root, refuses while a download is in flight).
- Custom `EditorResourcePreviewGenerator` renders model previews
  inside the editor on Godot 4.6+ (staged thumbnail path stays the
  fallback below).

### Changed

- The editor icon is `a2g_icon.svg` now.

## 0.8.1 - 2026-11-10

### Changed

- **No bundled Client executables** (Godot Asset Store rule): the archive
  ships `client/v<ver>/` metadata only. On first run the plugin downloads
  the pinned `bk_client` release ZIP from GitHub, extracts this platform's
  binary into the shared data dir, verifies it against the bundled
  manifest's sha256 and launches it — new `DOWNLOADING` connection state
  with progress in the Client status line. Subsequent runs reuse the
  shared copy.
- `dev.py build --no-client-binaries` produces the store-compliant
  `assets2godot_vX.Y.Z_nobin.zip` archive variant.

## 0.8.0 - 2026-11-09

First Assets2Godot release: the plugin becomes a multi-source asset
workspace — local index browser, BlendKit tab plus new Polyhaven and
ambientCG providers — on top of a forked `bk_client` daemon with
provider/index endpoints.

### Added

- **Assets2Godot tab**: local index over external asset roots, project
  files and open-scene resources; grid/list + FileSystem-style split
  views, search/filter/sort, cached thumbnails; explicit staging import
  into `res://imported_assets/<asset_name>/`.
- **Polyhaven tab**: public CC0 catalog via in-plugin HTTP — provider
  filters/sorts, details popup with preview renders, one-click downloads
  with `.part` staging and atomic rename; whole-set texture options
  ("JPG 2K" = every map at that res+ext).
- **ambientCG tab**: Ambient CG's public CC0 library (materials, models,
  HDRIs, brushes, atlases) as extracted ZIP sets, same pure-GDScript
  provider pattern.
- **Provider registry**: every remote provider gets a TabBar tab, a
  Sources-tree row with a "Downloaded to project" child and an on/off
  switch in the A2G menu (`assets2godot/providers/<key>_enabled`);
  optional provider logos in tabs (`assets2godot/tab_logos`).
- **Shared downloads surface**: `a2g_provider_downloads` renders each
  provider's on-disk downloads as cards; downloaded state is disk state
  and survives restarts.
- **Post-download Godot adaptation** (`Conversions`): unreadable-EXR
  resave via local Blender, `materials/` .blend → `.tres` +
  `textures_*/`, `organize_materials`/`materialize_maps` for BlendKit's
  layout, `.blend` keep-import guards.
- **A2G settings menu**: provider switches, thumbnail size, scene cap,
  settings dialog, links and a GitHub release check.
- **Quick-download tile**: compact format-picker download surface on
  provider and BlendKit cards via the shared `remote_*` payload contract.
- **A2G button**: organization surface entry point (overlay in progress).
- Context-menu integrations: FileSystem dock ("Scan folder as root") and
  Scene tree ("Show scene resources").
- Specs: `docs/specs/architecture.md`, `docs/specs/remote-providers.md`;
  org-overlay plan in `docs/plans/`.

### Changed

- Plugin identity: name Assets2Godot, author ikonnow (Ingmar Konnow) (based on
  Blendkit for Godot by Jakub Ruzicka & Andreas Gajdosik), version 0.8.0.
- `dev.py` builds against the `ikonnow/bk_client` fork; release archives
  are named `assets2godot_vX.Y.Z.zip`.
- `bk_client` fork release pipeline supports unsigned builds
  (`SIGNING_ENABLED` repo variable gates signing jobs); the Windows 7
  legacy target is dropped (Go 1.21+ deps can't build it anymore).
- Download roots consolidated: every provider lands under
  `res://Assets2Godot/<name>/`, including BlendKit at
  `res://Assets2Godot/bk_assets/` (upstream: `res://bk_assets/`).

## Upstream history (Blendkit for Godot)

## 0.7.2 - 2026-10-14

Hotfix for assets not loading under specific circumstances.

### Fixed

- In a tall gallery, e.g. fullscreen, new results fill the view again after
  you scroll down and switch the asset type or search again.

## 0.7.1 - 2026-10-14

Most HDRs and materials now work in Godot out of the box, and the gallery
feels more like blendkit.com, with improved UX, robustness and performance.

### Added

- Materials download as ready-to-use Godot materials that fit any mesh, and
  HDRs as EXRs Godot can read. Both need Blender, which is found
  automatically.
- Clean download names without UUIDs, e.g. `models/chair/chair_gltf_godot.glb`.
  Newer versions replace older ones, so scenes keep working.
- **Hide procedural**, **Animated** and **Rigged** filters.
- Click an author in asset details to see all their assets.
- Asset details show the formats already downloaded, and **Show File**
  reveals them.

### Changed

- Search results load more as you scroll, replacing the page buttons.
- Asset details and **Sort** options match blendkit.com.
- Plans show in the Blendkit colors, with Free and Full Plan badges on the
  previews.
- The gallery is faster: thumbnails decode as needed, and downloads share
  editor rescans.

### Fixed

- Projects can hold several formats of one asset, e.g. glTF and .blend.
- Downloads no longer fail with a 404 when the asset has been updated on
  Blendkit since the search.

## 0.7.0 - 2026-10-12

The plugin moves into a new **Blendkit** main screen tab in the Godot editor,
with a built-in asset browser, project assets, integrated settings, login,
Blender import setup and more.

A web browser is no longer required; it's only needed for the optional login.
Relying on the Send to Godot button in modern browsers was the biggest pain
point, and the built-in asset browser now makes it unnecessary 😎

This release is packed with new features and polish, including UI that follows
Godot conventions: a huge leap forward in usability 🥳

### Added

- **Blendkit** tab in the editor's top bar, next to **Asset Store**: search
  Blendkit assets with filters, page through thumbnails, open asset details,
  and download assets straight into `bk_assets/`.
- **Polygons** filter for models and printables: a range slider from 0 to ∞
  with Min and Max boxes for exact counts and **Any** to clear it. The active
  filter reads **Any**, **> 1k**, **< 10k** or **10 - 10k**.
- Project assets: the download toggle next to the search bar switches the
  **Blendkit** tab to assets downloaded to the project, with a local search
  and **Show in FileSystem**.
  Asset folders found in `bk_assets/` are looked up on blendkit.com and cached
  in `.godot/blendkit/`, so nothing is added to the project. Switching back
  with the toggle or **Browse Blendkit** below the assets restores the
  previous search instantly.
- Blendkit menu at the end of the search bar, opened by the Blendkit logo with
  a Client status dot and **⋮**: Client status and switch, account (avatar,
  name, email and plan, or **Log In…** and **Sign Up…**), **Settings**, and
  links to blendkit.com, **User Guide**, **README & Sources** and the issue
  tracker.
- Optional login: **Log In…** in the Blendkit menu logs in through the
  browser like the Blender add-on, turning the Client on if needed. With a
  Full Plan account, Full Plan assets download straight into the project.
- **Blender Import** line in **Settings** shows how Godot imports .blend
  files and warns when Blender isn't set up. Clicking it opens a dialog to
  choose between **Don't import .blend** and **Native .blend import**. Native
  import needs Blender: **Detect** finds it, or set it with a file picker;
  Apply stays disabled until Blender works. **Apply & Restart** restarts the
  editor, since Godot sets up .blend import on startup.
- Downloads are staged in `bk_assets/.downloads/` and moved into place once
  complete, so Godot no longer tries to import partial files.
- Plugin and Client versions at the bottom of the Blendkit menu.

### Changed

- Use official signed Blendkit Client binaries v1.13.6 from standalone
  [bk_client](https://github.com/BlenderKit/bk_client) releases.
- **Model Format** options are renamed to **Blender (.blend)** and **glTF
  (.glb)**, both in the settings and in the **Blendkit** tab's Format filter.
- **Model Format** now defaults to **Blender (.blend)** instead of glTF.
  Projects that never changed it switch to .blend downloads; set it back to
  **glTF (.glb)** in **Settings** if you prefer glTF.
- **Auto** resolution now downloads 2K textures instead of the original
  full-resolution .blend.
- Settings are saved to Godot's **Project Settings** and **Editor Settings**
  under **Blendkit**, where they can be edited too. Download directory, Model
  Format and Resolution are per project in `project.godot`, shared with the
  team. Client Port, Log Level and the Client switch stay in your editor
  settings. Model Format and Resolution set in older versions are migrated.

### Removed

- The **Blendkit** dock next to **Inspector**. Its status and Client switch
  moved to the Blendkit menu, its settings to **Settings** in that menu, and
  download progress to the asset thumbnails and details.

## 0.6.1 - 2026-07-01

Tiny bugfix release to remove harmless Warning on startup for good.

### Changed

- No more `invalid UID` warning when the plugin loads: the resource `.uid`
  files were missing from the release archive, so Godot couldn't resolve
  UIDs and fell back to text paths. They are now shipped with the plugin.

## 0.6.0 - 2026-07-01

Major bugfix release ensuring compatibility with the new `blendkit.com` domain
and improving Client handling.

**Please upgrade** by removing the old `addons/assets2godot/` directory and
unpacking the latest version.

You can now use the **Godot Asset Store** tab in Godot 4.7+ to install the plugin.

### Changed

- Use official signed Client binaries (v1.9.2) which include
  upstream fixes needed to work with new `blendkit.com` domain.
- Skip outdated Clients left running by other integrations and start the
  bundled Client instead, picking another known port if needed.

### Added

- The plugin is now available from the new **Godot Asset Store** included in
  Godot 4.7 and newer.
- Always use the highest-version Client binary, and warn if multiple versions
  are present — usually a sign the plugin was unpacked over an old copy instead
  of a clean reinstall.
- CI now tests the **Send to Godot** button on Linux and Windows to ensure
  better long-term stability.

## 0.5.2 - 2026-06-24

Utility release which adds `addons/assets2godot/LICENSE` to comply with
Godot Asset Store requirements.

No functional changes.

### Added

- Include `LICENSE` in the `addons/assets2godot/` directory so it ships with the
  addon. The root `LICENSE` remains the source of truth and is synced into the
  addon directory on build.

## 0.5.1 - 2026-06-22

Bugfix release for the `blenderkit.com` -> `blendkit.com` migration.

Older Clients (<= 1.9.0) will get CORS errors in the browser from `blendkit.com`
leading to the **Send to Godot** button not showing.

**Please upgrade** by removing old `addons/assets2godot` directory and
unpacking the latest version.

### Changed

- Patched Client to send correct CORS for `blendkit.com`.

### Added

- New End-to-End (E2E) CI using Playwright which ensures the elusive **Send to Godot**
  button shows in a browser and triggers asset download in Godot. This is quite
  a comprehensive test of the entire stack which should hopefully bring
  more stability to the addon and detect breakages in production automatically.

## 0.5.0 - 2026-06-11

Renamed to **Blendkit** and improved Client connection stability.

### Changed

- New plugin name: **Blendkit**
  - New plugin directory: `addons/assets2godot/`
  - On upgrade just delete old dir: `addons/blenderkit/`
- Improved Client discovery, connection stability, and state flow.
- Properly display reported Client's version.
- Suppress occasional harmless warning when Godot window got suspended.

## 0.4.2 - 2026-03-04

Tiny bugfix release to remove harmless Warning on startup.

### Changed

- Remove script uid reference which was causing a harmless warning. Just Godot things.

## 0.4.1 - 2026-03-03

Small bugfix/polish release improving Wayland integration.

### Added

- Add "Auto" and "Original" resolution options
- Unsubscribe from Client when disabled or in error state

### Changed

- Improve Client integration with high latency clients
  - This fixes disconnects on Wayland when Godot editor isn't visible
- Change default Log Level to INFO and clean up Output
- Fix alignment of the version label with docs links
