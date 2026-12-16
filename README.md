# Godot CSG Baker

Bake Godot 4 CSG 3D scenes into static `MeshInstance3D` scenes and standalone `ArrayMesh` (`.res` / `.tres`) resources — via a friendly **Godot Editor panel** or a **headless CLI runner** for CI and AI-agent workflows.

![Source CSG vs Baked Static Mesh comparison](docs/demo_comparison.png)

---

## Why Bake CSG?

Authoring 3D props with Godot's CSG nodes (`CSGCombiner3D`, `CSGBox3D`, `CSGCylinder3D`, boolean unions/subtractions) is fast and convenient — you can block out crates, street lanterns, stone archways, and architectural trim right inside the Godot Editor.

Shipping live CSG nodes in your runtime game, however, has two hidden performance costs:

1. **Runtime spawn stutter:** Every time a CSG scene instantiates at runtime, Godot must recompute its boolean mesh asynchronously after the physics step, causing visible frame spikes when spawning props or loading areas.
2. **No mesh sharing across instances:** Each live CSG instance generates its own separate mesh data instead of sharing one `ArrayMesh` resource, hurting draw-call batching and memory usage.

**CSG Baker gives you the best of both worlds:**

- Keep editing your **source CSG scenes** normally (with full non-destructive boolean shapes).
- **Bake** them into static `MeshInstance3D` scenes (with external `.res`/`.tres` or embedded `ArrayMesh` data) or standalone `ArrayMesh` files in one click or one headless CLI command.
- Reference the **baked** scenes in your levels — identical triangles, identical materials, zero runtime CSG rebuild cost.

### What CSG Baker Preserves Automatically

- **Multi-material surfaces** (external `.tres` materials and inline `StandardMaterial3D` resources)
- **Exact node transforms** (position, rotation, scale) and `GeometryInstance3D` settings (`cast_shadow`, `layers`, `visible`, `material_override`, `material_overlay`, GI, visibility ranges)
- **Non-CSG descendants** (such as `Marker3D` anchors or `OmniLight3D` bulbs nested inside CSG nodes) reparented cleanly with their exact combined local transform
- **Groups, metadata, and nested instanced sub-scenes** (sub-scenes stay linked instead of being flattened)
- **Existing target `ResourceUID`s** on overwrite so references from levels and prefabs never break
- **Optional static collisions** (`StaticBody3D` + `CollisionShape3D` baked from CSG roots with `use_collision = true`)
- **Safe off-tree baking** — source scene scripts never execute `_ready()` while baking

---

## 60-Second Quick Start

### Option A: Using the Godot Editor UI

1. Open `project.godot` in **Godot 4.7+** (the **CSG Baker** plugin is enabled by default).
2. Click the **CSG Baker** tab in the bottom panel (or open **Project → Tools → CSG Baker: Open Panel**).
3. The demo paths (`res://demo/csg_sources` → `res://demo/baked`) are pre-filled. Click **Bake Folder** to bake all 3 sample props (`wooden_crate.tscn`, `street_lantern.tscn`, `stone_archway.tscn`).
4. Click **Inspect Output** (or double-click any row in the results table) to open a baked `.tscn` scene or inspect an `ArrayMesh` `.res` file right in the Inspector.
5. Press **F5** (or run `res://demo/demo_scene.tscn`) to see the live **Source CSG vs. Baked Static Mesh** comparison — drag to orbit, scroll to zoom, and click **Re-Bake Now** to re-bake the demo props live at runtime.

### Option B: One-Command Headless CLI (No Editor Needed)

From the project root (replace `godot` with the path to your Godot 4.7 executable, e.g. `D:\Godot_v4.7.2-stable_win64_console.exe`):

```bash
# 1. Bake all demo CSG props into demo/baked/ (.tscn + external .res ArrayMeshes)
godot --headless --path . res://addons/csg_baker/cli/csg_bake_runner.tscn --quit-after 600 -- \
  --source=res://demo/csg_sources --output=res://demo/baked --mesh-format=res

# 2. Verify every baked scene matches its CSG source (great for CI!)
godot --headless --path . res://addons/csg_baker/cli/csg_bake_runner.tscn --quit-after 600 -- \
  --source=res://demo/csg_sources --output=res://demo/baked --verify

# 3. Run the automated test suite (57 checks)
godot --headless --path . res://tests/test_csg_baker.tscn --quit-after 600
```

> **Windows PowerShell note:** Use a backtick `` ` `` for line continuation instead of `\`, or put the command on one line.

---

## Editor UI Walkthrough

Open the bottom panel tab **CSG Baker**, or use **Project → Tools**:

- **Project → Tools → CSG Baker: Open Panel** — opens and focuses the bottom panel.
- **Project → Tools → CSG Baker: Bake Open Scene** — opens the panel and immediately bakes the currently open `.tscn` scene into the configured Output folder.

### Panel Controls

| Control | What It Does |
| --- | --- |
| **Source Scene / Folder** | Path (`res://...`) to a single CSG `.tscn` scene or a folder of CSG scenes. |
| **Browse File...** | Opens a file picker for a single `.tscn` CSG scene. |
| **Browse Folder...** | Opens a folder picker for batch-baking a directory of CSG scenes. |
| **Use Open Scene** | Copies the path of the currently open editor scene into the Source field. |
| **Output Path / Folder** | Destination folder (or explicit `.tscn` / `.res` / `.tres` file path for single-file bakes). |
| **Browse...** | Opens a folder picker for the Output directory. |
| **Output Mode** | **Baked Scene (`.tscn`)** replaces CSG roots with `MeshInstance3D` nodes while preserving scene hierarchy; **Mesh Only (`.res`)** or **Mesh Only (`.tres`)** extracts a standalone `ArrayMesh` resource directly. |
| **Mesh Storage** *(Scene mode only)* | **External `.res` (Recommended)** saves binary `ArrayMesh` files under `meshes/` and references them as `ext_resource` in `.tscn`; **External `.tres`** saves human-readable text `ArrayMesh` files; **Embedded in `.tscn`** stores mesh arrays inline inside the `.tscn`. |
| **Bake Collisions** *(Scene mode only)* | When checked, any CSG root with `use_collision = true` gets a `BakedCollision` (`StaticBody3D` + `CollisionShape3D` with `ConcavePolygonShape3D`) child. |
| **Preserve UIDs** | Keeps existing Godot `ResourceUID`s when overwriting baked `.tscn`/`.res`/`.tres` files so scene references never break. |
| **Recursive** | When baking a folder, scans subdirectories and mirrors their subfolder structure in Output. |
| **Bake Open Scene** | Bakes whichever `.tscn` scene is currently open in the Godot Editor. |
| **Bake Selected File** | Bakes the single `.tscn` path entered in **Source Scene / Folder**. |
| **Bake Folder** | Batch-bakes every `.tscn` scene inside **Source Scene / Folder**. |
| **Verify Sync** | Fresh-bakes sources in memory and compares hierarchy, transforms, materials, and vertex hashes against existing baked outputs — flags stale files without writing anything. |
| **Inspect Output** | Opens the selected (or most recently baked) `.tscn` in the editor or loads a `.res`/`.tres` `ArrayMesh` directly into the Inspector. *(You can also double-click any row in the Results table.)* |
| **Copy CLI Command** | Copies the exact equivalent headless CLI command matching your current UI settings to the clipboard — ready to paste into CI scripts or AI-agent prompts. |

---

## CLI & AI-Agent Automation Reference

Entry scene: `res://addons/csg_baker/cli/csg_bake_runner.tscn`
*(Works in both `--headless` and windowed modes. Always pass `--quit-after 600` as a safety timeout in automated environments.)*

### Supported Flags (after `--`)

| Flag | Default | Description |
| --- | --- | --- |
| `--source=<path>` | *(demo folder if omitted)* | Source `.tscn` file or directory of CSG `.tscn` scenes (`res://...`). |
| `--output=<path>` | *(demo baked dir if omitted)* | Target `.tscn`/`.res`/`.tres` file or output directory (`res://...`). |
| `--file=<rel_path>` | *(all files)* | When `--source` is a folder, bake only this single relative `.tscn` path (e.g. `wooden_crate.tscn` or `props/crate.tscn`). |
| `--mode=scene\|mesh` | `scene` | `scene` outputs baked `.tscn` scenes; `mesh` extracts standalone `ArrayMesh` files directly. |
| `--mesh-format=embedded\|res\|tres` | `embedded` (`res` in mesh mode) | Where/how to store `ArrayMesh` resources (`embedded`, binary `.res`, or text `.tres`). |
| `--mesh-subdir=<name>` | `meshes` | Subfolder inside `--output` for external `.res`/`.tres` meshes in `scene` mode. Pass `--mesh-subdir=` (empty) to place mesh files beside `.tscn`. |
| `--collision` | off | Generates `StaticBody3D` + `CollisionShape3D` for CSG roots that have `use_collision = true`. |
| `--no-preserve-uid` | preserve on | Disables `ResourceUID` preservation when overwriting existing files. |
| `--no-recursive` | recursive on | Only scans top-level `.tscn` files in `--source`. |
| `--verify` | off | Verifies baked scenes in `--output` match fresh bakes of `--source` without modifying disk; exits with code `1` if anything is out of sync. |
| `--help`, `-h` | — | Prints CLI usage and exits `0`. |

### Common CLI Recipes

**Bake an entire folder with external binary `.res` meshes (recommended for production):**
```bash
godot --headless --path . res://addons/csg_baker/cli/csg_bake_runner.tscn --quit-after 600 -- \
  --source=res://demo/csg_sources --output=res://demo/baked --mesh-format=res
```

**Re-bake just one edited prop (avoids noisy `unique_id` diffs in untouched scenes):**
```bash
godot --headless --path . res://addons/csg_baker/cli/csg_bake_runner.tscn --quit-after 600 -- \
  --source=res://demo/csg_sources --output=res://demo/baked --mesh-format=res --file=wooden_crate.tscn
```

**Extract a standalone text `.tres` `ArrayMesh` from a single CSG scene:**
```bash
godot --headless --path . res://addons/csg_baker/cli/csg_bake_runner.tscn --quit-after 600 -- \
  --source=res://demo/csg_sources/stone_archway.tscn --output=user://stone_archway.tres --mode=mesh --mesh-format=tres
```

**Bake with static collision shapes enabled:**
```bash
godot --headless --path . res://addons/csg_baker/cli/csg_bake_runner.tscn --quit-after 600 -- \
  --source=res://demo/csg_sources --output=user://baked_with_col --mesh-format=res --collision
```

**CI / Pre-Commit Sync Gate (fails with exit code 1 if any CSG source was edited without re-baking):**
```bash
godot --headless --path . res://addons/csg_baker/cli/csg_bake_runner.tscn --quit-after 600 -- \
  --source=res://demo/csg_sources --output=res://demo/baked --verify
```

**Show built-in CLI help:**
```bash
godot --headless --path . res://addons/csg_baker/cli/csg_bake_runner.tscn --quit-after 600 -- --help
```

---

## GDScript API Quick Reference

You can also invoke `CSGBaker` directly from your own editor tools, runtime loaders, or tests (`res://addons/csg_baker/core/csg_baker.gd`):

```gdscript
# Bake a single CSG scene into a baked .tscn + external .res ArrayMesh
var result := await CSGBaker.bake_file(
    self,
    "res://demo/csg_sources/wooden_crate.tscn",
    "res://demo/baked/wooden_crate.tscn",
    {"mode": CSGBaker.MODE_SCENE, "mesh_format": CSGBaker.MESH_FORMAT_RES}
)
print(result["ok"], result["message"], result["stats"])

# Extract a standalone ArrayMesh (.res or .tres) directly
var mesh_result := await CSGBaker.bake_mesh_file(
    self,
    "res://demo/csg_sources/stone_archway.tscn",
    "user://stone_archway.res"
)

# Batch-bake a directory recursively
var batch := await CSGBaker.bake_directory(
    self,
    "res://demo/csg_sources",
    "res://demo/baked",
    {"mesh_format": CSGBaker.MESH_FORMAT_RES}
)

# Verify baked scenes are up to date (returns ok=false if stale)
var sync := await CSGBaker.verify_directory_sync(
    self,
    "res://demo/csg_sources",
    "res://demo/baked"
)
```

---

## Install Into Your Own Godot 4 Project

1. Copy the `addons/csg_baker/` directory into your project's `addons/csg_baker/` folder.
2. In Godot, open **Project → Project Settings → Plugins** and enable **CSG Baker**.
3. **Recommended folder convention:**
   - Keep editable CSG source scenes in a dedicated folder such as `res://props/csg/`.
   - Bake them into `res://props/` (with external `.res` meshes in `res://props/meshes/`).
   - Reference `res://props/<prop>.tscn` in your game scenes.
   - Optionally exclude `props/csg/*` in your Godot Export Preset (`Resources → Filters to exclude`) so raw CSG sources aren't shipped in release builds.

---

## Project Layout

```text
godot-csg-baker/
├── addons/
│   └── csg_baker/
│       ├── plugin.cfg                    # Asset-Library-ready plugin descriptor
│       ├── plugin.gd                     # EditorPlugin (bottom panel + Project -> Tools menu)
│       ├── core/
│       │   └── csg_baker.gd              # Decoupled CSGBaker API (scene bake, mesh bake, verify, stats)
│       ├── editor/
│       │   └── csg_baker_dock.gd         # Interactive English Editor UI panel
│       └── cli/
│           ├── csg_bake_runner.tscn      # Headless / windowed CLI entry scene
│           └── csg_bake_runner.gd        # CLI argument parser & batch runner
├── demo/
│   ├── materials/                        # Reusable StandardMaterial3D .tres materials
│   ├── csg_sources/                      # Editable CSG prop scenes (crate, lantern, archway)
│   ├── baked/                            # Baked MeshInstance3D scenes + meshes/*.res ArrayMeshes
│   ├── demo_scene.tscn                   # Playable Source vs. Baked side-by-side showcase
│   └── demo_scene.gd                     # Interactive orbit camera, live stats & Re-Bake button
├── docs/
│   └── demo_comparison.png               # Captured screenshot of demo_scene.tscn
├── tests/
│   ├── test_csg_baker.tscn               # Automated verification test suite scene
│   └── test_csg_baker.gd                 # 57 automated assertions covering all baking modes
├── icon.svg
├── LICENSE                               # MIT License
├── project.godot                         # Godot 4.7 (GL Compatibility), plugin pre-enabled
└── README.md
```

---

## Troubleshooting FAQ

**Q: Can CSG Baker run in `--headless` mode on CI servers without a GPU?**
Yes! Godot's CSG boolean evaluation and `bake_static_mesh()` work fully in `--headless` mode. All CLI examples and `tests/test_csg_baker.tscn` run headless with zero GPU required.

**Q: Why did a baked scene produce 0 surfaces / empty geometry?**
Check two things: (1) the source scene actually contains at least one `CSGShape3D` root owned by that scene, and (2) your `Subtraction` CSG shapes haven't completely carved away the entire solid volume. Remember that in Godot CSG, operations apply in child tree order — a `Subtraction` shape subtracts from all siblings above it.

**Q: Why did re-baking an entire folder modify untouched `.tscn` files in `git diff`?**
Godot regenerates node `unique_id` values whenever a `PackedScene` is repacked. To keep git diffs clean after editing one prop, use `--file=<relative_path>.tscn` on the CLI or **Bake Selected File** in the Editor panel.

**Q: My CSG scene instances another CSG `.tscn` as a child — why wasn't the child sub-scene baked inside the parent?**
By design, CSG Baker only replaces CSG roots *owned by the current scene* and preserves instanced sub-scenes as external references so they are never flattened. Bake the sub-scene in its own file (or batch-bake the folder) and the parent automatically picks up the baked version.

**Q: I enabled `Bake Collisions` / `--collision`, but no `StaticBody3D` was created.**
Collision baking only runs for CSG roots that have **`use_collision = true`** enabled on the `CSGShape3D` / `CSGCombiner3D` node in the source scene.

**Q: Why did `--verify` report a scene as `STALE` even though it looks fine?**
Either the CSG source scene was modified without re-baking, or the baked scene was generated with a different `--collision` setting than `--verify` was called with. Re-bake using the matching flags (or click **Bake Folder** in the Editor panel) and re-run `--verify`.

---

## License

MIT License — see [LICENSE](LICENSE).
