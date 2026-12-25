<div align="center">
  <h1 align="center"><picture>
    <source media="(prefers-color-scheme: dark)" srcset="img/a2g_logo.svg">
    <img src="img/a2g_logo_dark.svg" width="32" alt="">
  </picture>&nbsp;A2G</h1>
  <p>
    <strong>Assets to Godot</strong> — a community asset browser and
    workspace for the Godot editor: browse, organize and import free CC0
    3D models, PBR materials, textures and HDRIs from
    <strong>BlendKit</strong>, <strong>Polyhaven</strong>,
    <strong>ambientCG</strong> and your own drives, without leaving the editor.
  </p>
  <p>
    <a href="https://github.com/ikonnow/Assets2Godot/releases/latest">
      <img src="https://img.shields.io/github/v/release/ikonnow/Assets2Godot?color=green" alt="Release">
    </a>
    <a href="LICENSE">
      <img src="https://img.shields.io/github/license/ikonnow/Assets2Godot?color=orange" alt="GPLv2">
    </a>
    <a href="https://ikonnow.itch.io/assets2godot">
      <img src="https://img.shields.io/badge/itch.io-Assets2Godot-fa5c5c?logo=itchdotio&logoColor=white" alt="itch.io">
    </a>
  </p>
  <p>
    <img src="img/Assets2Godot_Polyhaven.jpg" width="844"
      alt="A2G on Godot 4.8 — the native A2G main-screen dock browsing the live Polyhaven catalog: provider tabs, search, filters and CC0 asset cards">
  </p>
  <p>
    <img src="img/Assets2Godot_details.webp" width="844"
      alt="Asset details popup — preview with material maps, author, license and metadata, download options with resolution and format picker">
  </p>
</div>

---

## What it is

**A2G** is a free, open-source (GPLv2) Godot 4 editor plugin and
asset manager that turns the editor into an asset browser and staging
ground for multiple sources at once — free CC0 game assets (3D models,
PBR materials, textures, HDRIs) plus your own library:

- **BlendKit tab** — the full upstream Blendkit for Godot experience:
  search, filters, plans/login, downloads into `a2g_assets/bk_assets/`
  (needs the bundled `bk_client` daemon).
- **Polyhaven + ambientCG tabs** — the public CC0 catalogs (models,
  materials, textures, HDRIs, brushes, decals, atlases) in pure
  GDScript — no account, no daemon.
- **Your own library** — a local index over external asset folders,
  project files and open-scene resources. Files stay where they are;
  staging into `res://imported_assets/<asset_name>/` is always explicit.
- **Drag & drop into the scene** — drop a provider card into the 3D
  viewport: models place at the hit point behind a live ghost preview,
  materials and textures assign to the mesh under the cursor, HDRIs
  apply to the WorldEnvironment and terrain/decal map-sets land as
  textured planes — every drop one undoable action. Cards that aren't
  downloaded yet fetch themselves on drop; the provider tabs' ⋮ menus
  (or Settings) can switch that auto-download off. Dropping onto the
  FileSystem dock downloads into the project instead.
- Right-click any provider card for a compact **quick-download** tile
  (format picker + one-click download).

All provider downloads land under `res://a2g_assets/<provider>/` — one
shared, gitignored parent next to your project files.

Status: **experimental (alpha)** — the core surfaces work; expect rough
edges. The **A2G** button overlays an organization surface (collections,
favorites, batch ops — see [Roadmap](#roadmap)).

## Requirements

- **Godot Engine 4.4–4.8** — Windows, Linux, macOS (x86_64, arm64);
  CI covers 4.4.1, 4.7.2 and 4.8.0 on Windows and Linux
- **Recommended:** [Blender](https://www.blender.org/download/) for
  `.blend` assets and HDR/material conversion
- `bk_client` ships inside the full release ZIP; the `*_nobin.zip`
  variant downloads the pinned client on first run (the Godot-store
  variant). Only the BlendKit tab needs it.

## Installation

Download the ZIP from
[Releases](https://github.com/ikonnow/Assets2Godot/releases) or
[itch.io](https://ikonnow.itch.io/assets2godot), extract into your
project root, then **Project → Project Settings → Plugins → enable
A2G**. On Godot 4.8 the workspace is a native editor dock named
**A2G** (the main-screen layout on a fresh install; move or close it like
any other editor dock). On Godot 4.4–4.7 it appears in the editor's top bar
next to **Asset Store**.

Upgrading: delete the add-on folder, then install the new version.

Coming from **Assets2Godot** (0.12 and older): delete `addons/assets2godot/`,
install, and enable **A2G** once. Your settings carry over, and a project
that already has `res://Assets2Godot/` keeps downloading there, so scene
references stay intact.

### Godot 4.8 texture streaming

Godot 4.8's experimental texture streaming is available for freshly
downloaded material maps, but stays off by default. It requires both
`rendering/textures/streaming/enabled` and
`a2g/import/streamed_textures` in the same project; the A2G
settings dialog exposes both switches when the editor supports them. Only
fresh downloads inside the project are rewritten — existing projects,
hand-edited imports and external libraries are never migrated. Streaming
only affects 3D rendering with the Forward+ or Mobile renderer — it has no
effect with the Compatibility renderer, and the settings dialog warns about
that. Streamed `.import` files require Godot 4.8 or newer, and changing
texture streaming needs an editor restart.

## Building & development

Requires **Python 3**; **Go** only for `--from-source`.

```sh
git clone https://github.com/ikonnow/Assets2Godot.git
cd Assets2Godot
python dev.py build     # client binaries + plugin → out/a2g_vX.Y.Z.zip
python dev.py           # all commands (test, e2e, launch-status, ...)
```

The repo is itself a Godot project — open it in the editor to hack on
the plugin. Architecture notes and the provider-integration spec live in
[`docs/specs/`](docs/specs/); test suites are dev tooling and never ship.

## Roadmap

- **Organization overlay** — collections, favorites, multi-select and
  batch import across providers
- **More providers** — the provider contract is documented in
  [`docs/specs/remote-providers.md`](docs/specs/remote-providers.md)
- **Client signing** — signed `bk_client` binaries (today's unsigned
  builds trigger expected Gatekeeper/SmartScreen warnings)

## Credits & License

A2G is Free and Open Source Software under **GPLv2**.

It is based on [Blendkit for Godot](https://github.com/BlenderKit/bk_godot)
by **Jakub Ruzicka** and **Andreas Gajdosik** (BlenderKit s.r.o.) — upstream
history, license and notices are preserved. The `bk_client` helper is a
fork of [BlenderKit/bk_client](https://github.com/BlenderKit/bk_client).
Provider logos: Poly Haven per their
[API terms](https://polyhaven.com/our-api), ambientCG per its brand
guide — see [`addons/a2g/logo/LICENSE`](addons/a2g/logo/LICENSE).

## Support

A2G is maintained in my spare time. If it saves you time, you can
support the work voluntarily via
[**ingmar.konnow.de/support**](https://ingmar.konnow.de/#/portal/support)
(Stripe, any amount — donations are appreciated, not required, and don't
entitle you to support or priority).

For bugs and feature requests, please use
[GitHub Issues](https://github.com/ikonnow/Assets2Godot/issues) — the
better the description, the easier the fix. For professional collaboration
(migrations, pipeline work, Unreal→Godot tooling), reach out via
[ingmar.konnow.de](https://ingmar.konnow.de) or `ingmar@konnow.de`.

Related project: **UE2Godot** — an Unreal Engine 5 → Godot 4 exporter
that keeps levels playable (lights, collision, volumes, audio arrive as
working Godot nodes, not a flat mesh dump).

## Contributing

Contributions are welcome — please open an
[issue](https://github.com/ikonnow/Assets2Godot/issues) first so we can
align on scope, then send a pull request against the `dev` branch.
