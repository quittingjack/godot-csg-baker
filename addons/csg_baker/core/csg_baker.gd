@tool
class_name CSGBaker
extends RefCounted
## Core CSG baking API for Godot 4.
##
## Converts CSGShape3D hierarchies inside `.tscn` scenes into static `MeshInstance3D`
## scenes (with embedded or external `.res`/`.tres` `ArrayMesh` resources) or directly
## extracts standalone `ArrayMesh` `.res`/`.tres` files.
##
## Features:
## - Safe off-tree scene editing: source scene scripts never execute `_ready()` during baking.
## - Preserves transforms, materials, geometry properties, groups, metadata, non-CSG descendants,
##   instanced sub-scenes, and existing target ResourceUIDs.
## - Optional static collision baking (`StaticBody3D` + `CollisionShape3D`) for CSG roots
##   with `use_collision = true`.
## - Built-in mesh stats inspection and sync verification for CI/tests.

const MODE_SCENE := "scene"
const MODE_MESH := "mesh"

const MESH_FORMAT_EMBEDDED := "embedded"
const MESH_FORMAT_RES := "res"
const MESH_FORMAT_TRES := "tres"

## Properties shared between CSGShape3D and MeshInstance3D (Node3D / GeometryInstance3D).
const COPIED_PROPERTIES := [
	"transform",
	"visible",
	"layers",
	"sorting_offset",
	"sorting_use_aabb_center",
	"material_override",
	"material_overlay",
	"transparency",
	"cast_shadow",
	"extra_cull_margin",
	"lod_bias",
	"ignore_occlusion_culling",
	"gi_mode",
	"gi_lightmap_scale",
	"visibility_range_begin",
	"visibility_range_begin_margin",
	"visibility_range_end",
	"visibility_range_end_margin",
	"visibility_range_fade_mode",
]


## Returns a fresh dictionary of default baking options.
static func default_options() -> Dictionary:
	return {
		"mode": MODE_SCENE,
		"mesh_format": MESH_FORMAT_EMBEDDED,
		"external_mesh_subdir": "meshes",
		"bake_collision": false,
		"preserve_uid": true,
		"recursive": true,
	}


## Lists `.tscn` files inside `source_dir`, returning paths relative to `source_dir`.
static func list_source_scenes(source_dir: String, recursive: bool = true) -> PackedStringArray:
	var files := PackedStringArray()
	if source_dir.is_empty() or not DirAccess.dir_exists_absolute(source_dir):
		return files
	if recursive:
		for directory in DirAccess.get_directories_at(source_dir):
			if directory.begins_with("."):
				continue
			for child_file in list_source_scenes(source_dir.path_join(directory), true):
				files.append(directory.path_join(child_file))
	for file in DirAccess.get_files_at(source_dir):
		if file.ends_with(".tscn"):
			files.append(file)
	files.sort()
	return files


## Bakes a single CSG `.tscn` scene into a baked `.tscn` scene or standalone `.res`/`.tres` ArrayMesh,
## depending on `options["mode"]`.
##
## `host` must be a Node currently inside the SceneTree (used briefly as a staging parent so Godot's
## CSG engine evaluates boolean meshes).
##
## Returns a result Dictionary:
## {
##   "ok": bool,
##   "message": String,
##   "source_path": String,
##   "output_path": String,
##   "mesh_paths": PackedStringArray,
##   "csg_roots_baked": int,
##   "stats": Dictionary,
## }
static func bake_file(
	host: Node,
	source_path: String,
	output_path: String,
	options: Dictionary = {}
) -> Dictionary:
	var opts := _merge_options(options)
	var mode := String(opts.get("mode", MODE_SCENE))
	if mode == MODE_MESH:
		return await bake_mesh_file(host, source_path, output_path, opts)

	var result := {
		"ok": false,
		"message": "",
		"source_path": source_path,
		"output_path": output_path,
		"mesh_paths": PackedStringArray(),
		"csg_roots_baked": 0,
		"stats": {},
	}
	if host == null or not host.is_inside_tree():
		result["message"] = "Bake host node must be inside the SceneTree."
		return result
	if source_path.is_empty() or not ResourceLoader.exists(source_path):
		result["message"] = "Source scene does not exist: %s" % source_path
		return result
	if output_path.is_empty():
		result["message"] = "Output path cannot be empty."
		return result

	var packed_source := ResourceLoader.load(
		source_path,
		"PackedScene",
		ResourceLoader.CACHE_MODE_IGNORE
	) as PackedScene
	if packed_source == null or not packed_source.can_instantiate():
		result["message"] = "Failed to load PackedScene: %s" % source_path
		return result

	var mesh_format := String(opts.get("mesh_format", MESH_FORMAT_EMBEDDED))
	var external_dir := ""
	if mesh_format == MESH_FORMAT_RES or mesh_format == MESH_FORMAT_TRES:
		var out_dir := output_path.get_base_dir()
		var subdir := String(opts.get("external_mesh_subdir", "meshes")).strip_edges()
		external_dir = out_dir.path_join(subdir) if not subdir.is_empty() else out_dir

	var bake_info := await _bake_packed_scene_internal(
		host,
		packed_source,
		opts,
		output_path.get_file().get_basename(),
		external_dir
	)
	if not bool(bake_info.get("ok", false)):
		result["message"] = String(bake_info.get("message", "Baking failed."))
		return result

	var baked_root := bake_info["root"] as Node
	var stats := collect_stats(baked_root)
	var packed_out := PackedScene.new()
	var pack_err := packed_out.pack(baked_root)
	baked_root.free()
	if pack_err != OK:
		result["message"] = "Failed to pack baked scene: %s" % error_string(pack_err)
		return result

	var save_err := _save_resource_preserving_uid(
		packed_out,
		output_path,
		bool(opts.get("preserve_uid", true))
	)
	if save_err != OK:
		result["message"] = "Failed to save baked scene to %s: %s" % [
			output_path,
			error_string(save_err),
		]
		return result

	result["ok"] = true
	result["mesh_paths"] = bake_info["mesh_paths"]
	result["csg_roots_baked"] = int(bake_info["csg_roots_baked"])
	result["stats"] = stats
	result["message"] = "Baked %d CSG root(s) (%d surfaces, %d tris) -> %s" % [
		int(bake_info["csg_roots_baked"]),
		int(stats.get("surface_count", 0)),
		int(stats.get("triangle_count", 0)),
		output_path,
	]
	return result


## Bakes a CSG `.tscn` scene directly into a standalone `ArrayMesh` saved as `.res` or `.tres`.
## All owned CSG roots in the scene are baked and combined into one `ArrayMesh` with each
## CSG root's transform and surface materials preserved.
static func bake_mesh_file(
	host: Node,
	source_path: String,
	output_mesh_path: String,
	options: Dictionary = {}
) -> Dictionary:
	var opts := _merge_options(options)
	var result := {
		"ok": false,
		"message": "",
		"source_path": source_path,
		"output_path": output_mesh_path,
		"mesh_paths": PackedStringArray(),
		"csg_roots_baked": 0,
		"stats": {},
	}
	if host == null or not host.is_inside_tree():
		result["message"] = "Bake host node must be inside the SceneTree."
		return result
	if source_path.is_empty() or not ResourceLoader.exists(source_path):
		result["message"] = "Source scene does not exist: %s" % source_path
		return result

	var normalized_out := output_mesh_path
	if not normalized_out.ends_with(".res") and not normalized_out.ends_with(".tres"):
		var ext := "tres" if String(opts.get("mesh_format", MESH_FORMAT_RES)) == MESH_FORMAT_TRES else "res"
		normalized_out = normalized_out.get_basename() + "." + ext
	result["output_path"] = normalized_out

	var packed_source := ResourceLoader.load(
		source_path,
		"PackedScene",
		ResourceLoader.CACHE_MODE_IGNORE
	) as PackedScene
	if packed_source == null or not packed_source.can_instantiate():
		result["message"] = "Failed to load PackedScene: %s" % source_path
		return result

	var mesh_info := await bake_scene_to_array_mesh_detailed(host, packed_source)
	if not bool(mesh_info.get("ok", false)):
		result["message"] = String(mesh_info.get("message", "Failed to extract ArrayMesh."))
		return result

	var array_mesh := mesh_info["mesh"] as ArrayMesh
	var save_err := _save_resource_preserving_uid(
		array_mesh,
		normalized_out,
		bool(opts.get("preserve_uid", true))
	)
	if save_err != OK:
		result["message"] = "Failed to save ArrayMesh to %s: %s" % [
			normalized_out,
			error_string(save_err),
		]
		return result

	var stats := collect_mesh_stats(array_mesh)
	stats["csg_root_count"] = 0
	stats["mesh_instance_count"] = 1
	result["ok"] = true
	result["mesh_paths"] = PackedStringArray([normalized_out])
	result["csg_roots_baked"] = int(mesh_info["csg_roots_baked"])
	result["stats"] = stats
	result["message"] = "Baked %d CSG root(s) (%d surfaces, %d tris) -> %s" % [
		int(mesh_info["csg_roots_baked"]),
		int(stats.get("surface_count", 0)),
		int(stats.get("triangle_count", 0)),
		normalized_out,
	]
	return result


## Instantiates a PackedScene off-tree, evaluates all owned CSG roots via `host`, replaces them
## with MeshInstance3D nodes, and returns the new scene root (caller must `free()` it).
static func bake_scene(
	host: Node,
	scene: PackedScene,
	options: Dictionary = {}
) -> Node:
	if host == null or not host.is_inside_tree() or scene == null or not scene.can_instantiate():
		return null
	var opts := _merge_options(options)
	opts["mesh_format"] = MESH_FORMAT_EMBEDDED
	var bake_info := await _bake_packed_scene_internal(host, scene, opts, "", "")
	if not bool(bake_info.get("ok", false)):
		return null
	return bake_info["root"] as Node


## Evaluates all owned CSG roots in `scene` and returns a single combined `ArrayMesh`
## preserving root transforms and per-surface materials (returns `null` if no CSG geometry exists).
static func bake_scene_to_array_mesh(host: Node, scene: PackedScene) -> ArrayMesh:
	var info := await bake_scene_to_array_mesh_detailed(host, scene)
	if not bool(info.get("ok", false)):
		return null
	return info["mesh"] as ArrayMesh


## Detailed variant of `bake_scene_to_array_mesh` returning `{ok, message, mesh, csg_roots_baked}`.
static func bake_scene_to_array_mesh_detailed(host: Node, scene: PackedScene) -> Dictionary:
	if host == null or not host.is_inside_tree():
		return {"ok": false, "message": "Bake host node must be inside the SceneTree.", "mesh": null, "csg_roots_baked": 0}
	if scene == null or not scene.can_instantiate():
		return {"ok": false, "message": "Invalid or null PackedScene.", "mesh": null, "csg_roots_baked": 0}

	var root := scene.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)
	if root == null:
		return {"ok": false, "message": "Failed to instantiate PackedScene.", "mesh": null, "csg_roots_baked": 0}

	var targets: Array[CSGShape3D] = []
	_collect_owned_csg_roots(root, root, targets)
	if targets.is_empty():
		root.free()
		return {"ok": false, "message": "Scene contains no CSGShape3D root nodes.", "mesh": null, "csg_roots_baked": 0}

	var baked_entries := await _evaluate_csg_targets(host, targets, false)
	var combined := ArrayMesh.new()
	var can_return_direct := targets.size() == 1 and targets[0] == root and targets[0].material_override == null
	var direct_mesh: ArrayMesh = null

	for i in targets.size():
		var csg := targets[i]
		var entry: Dictionary = baked_entries[i]
		var mesh := entry.get("mesh") as ArrayMesh
		if mesh == null or mesh.get_surface_count() == 0:
			continue
		var rel_xform := _relative_transform_to_scene_root(csg, root)
		if can_return_direct and rel_xform.is_equal_approx(Transform3D.IDENTITY):
			direct_mesh = mesh
			break
		_append_mesh_transformed(combined, mesh, rel_xform, csg.material_override)

	root.free()

	var final_mesh := direct_mesh if direct_mesh != null else combined
	if final_mesh == null or final_mesh.get_surface_count() == 0:
		return {
			"ok": false,
			"message": "CSG evaluation produced empty geometry (0 surfaces).",
			"mesh": null,
			"csg_roots_baked": targets.size(),
		}
	return {
		"ok": true,
		"message": "OK",
		"mesh": final_mesh,
		"csg_roots_baked": targets.size(),
	}


## Batch-bakes all `.tscn` files in `source_dir` into `output_dir`, preserving subfolder layout.
## If `single_relative_file` is non-empty, only that relative path is baked.
static func bake_directory(
	host: Node,
	source_dir: String,
	output_dir: String,
	options: Dictionary = {},
	single_relative_file: String = ""
) -> Dictionary:
	var opts := _merge_options(options)
	var recursive := bool(opts.get("recursive", true))
	var files := list_source_scenes(source_dir, recursive)
	var results: Array[Dictionary] = []
	var failures := 0
	var mode := String(opts.get("mode", MODE_SCENE))
	var mesh_format := String(opts.get("mesh_format", MESH_FORMAT_RES))

	if not single_relative_file.is_empty():
		var normalized := single_relative_file.replace("\\", "/")
		var filtered := PackedStringArray()
		for file in files:
			if file.replace("\\", "/") == normalized:
				filtered.append(file)
		files = filtered

	for rel_file in files:
		var src_path := source_dir.path_join(rel_file)
		var out_path := output_dir.path_join(rel_file)
		if mode == MODE_MESH:
			var ext := "tres" if mesh_format == MESH_FORMAT_TRES else "res"
			out_path = out_path.get_basename() + "." + ext
		var file_result := await bake_file(host, src_path, out_path, opts)
		file_result["relative_path"] = rel_file
		results.append(file_result)
		if not bool(file_result.get("ok", false)):
			failures += 1

	return {
		"ok": failures == 0 and (not files.is_empty() or single_relative_file.is_empty()),
		"source_dir": source_dir,
		"output_dir": output_dir,
		"total": files.size(),
		"succeeded": files.size() - failures,
		"failed": failures,
		"results": results,
	}


## Verifies that a baked `.tscn` at `baked_path` matches a fresh bake of `source_path`
## (node hierarchy, transforms, materials, surface vertex/index counts, AABB, vertex geometry hash,
## and zero remaining CSGShape3D nodes).
static func verify_scene_sync(
	host: Node,
	source_path: String,
	baked_path: String,
	options: Dictionary = {}
) -> Dictionary:
	if not ResourceLoader.exists(source_path):
		return {"ok": false, "message": "Missing source scene: %s" % source_path}
	if not ResourceLoader.exists(baked_path):
		return {"ok": false, "message": "Missing baked scene: %s" % baked_path}

	var src_scene := ResourceLoader.load(source_path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	var baked_scene := ResourceLoader.load(baked_path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	if src_scene == null or baked_scene == null:
		return {"ok": false, "message": "Failed to load source or baked PackedScene."}

	var fresh := await bake_scene(host, src_scene, options)
	if fresh == null:
		return {"ok": false, "message": "Fresh bake failed for %s" % source_path}
	var saved := baked_scene.instantiate()
	if saved == null:
		fresh.free()
		return {"ok": false, "message": "Failed to instantiate baked scene %s" % baked_path}

	var has_csg := (saved is CSGShape3D) or not saved.find_children("*", "CSGShape3D", true, false).is_empty()
	var expected := fingerprint_node(fresh)
	var actual := fingerprint_node(saved)
	fresh.free()
	saved.free()

	if has_csg:
		return {"ok": false, "message": "Baked scene still contains CSGShape3D nodes: %s" % baked_path}
	if expected != actual:
		return {
			"ok": false,
			"message": "Out of sync with %s (re-bake required)." % source_path,
			"expected": expected,
			"actual": actual,
		}
	return {"ok": true, "message": "In sync: %s" % baked_path}


## Verifies every `.tscn` in `source_dir` against matching baked `.tscn` files in `output_dir`.
static func verify_directory_sync(
	host: Node,
	source_dir: String,
	output_dir: String,
	options: Dictionary = {}
) -> Dictionary:
	var opts := _merge_options(options)
	var files := list_source_scenes(source_dir, bool(opts.get("recursive", true)))
	var results: Array[Dictionary] = []
	var failures := 0
	for rel_file in files:
		var src_path := source_dir.path_join(rel_file)
		var baked_path := output_dir.path_join(rel_file)
		var check := await verify_scene_sync(host, src_path, baked_path, opts)
		check["relative_path"] = rel_file
		check["source_path"] = src_path
		check["output_path"] = baked_path
		results.append(check)
		if not bool(check.get("ok", false)):
			failures += 1
	return {
		"ok": failures == 0 and not files.is_empty(),
		"total": files.size(),
		"succeeded": files.size() - failures,
		"failed": failures,
		"results": results,
	}


## Collects node/mesh statistics for a Node subtree (works on both CSG source scenes and baked scenes).
static func collect_stats(root: Node) -> Dictionary:
	var stats := {
		"csg_root_count": 0,
		"csg_shape_count": 0,
		"mesh_instance_count": 0,
		"surface_count": 0,
		"vertex_count": 0,
		"triangle_count": 0,
		"material_count": 0,
		"collision_shape_count": 0,
	}
	var unique_materials := {}
	_accumulate_node_stats(root, stats, unique_materials)
	stats["material_count"] = unique_materials.size()
	return stats


## Collects surface, vertex, triangle, and material statistics for a single Mesh resource.
static func collect_mesh_stats(mesh: Mesh) -> Dictionary:
	var stats := {
		"surface_count": 0,
		"vertex_count": 0,
		"triangle_count": 0,
		"material_count": 0,
		"aabb": AABB(),
	}
	if mesh == null:
		return stats
	var unique_materials := {}
	stats["aabb"] = mesh.get_aabb()
	var sc := mesh.get_surface_count()
	stats["surface_count"] = sc
	for s in sc:
		var arrays := mesh.surface_get_arrays(s)
		if arrays.is_empty():
			continue
		var verts := arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array
		var vcount := verts.size() if verts != null else 0
		stats["vertex_count"] = int(stats["vertex_count"]) + vcount
		var indices = arrays[Mesh.ARRAY_INDEX]
		if indices != null and indices is PackedInt32Array and (indices as PackedInt32Array).size() > 0:
			stats["triangle_count"] = int(stats["triangle_count"]) + int((indices as PackedInt32Array).size() / 3)
		else:
			stats["triangle_count"] = int(stats["triangle_count"]) + int(vcount / 3)
		var mat := mesh.surface_get_material(s)
		if mat != null:
			unique_materials[_material_key(mat)] = true
	stats["material_count"] = unique_materials.size()
	return stats


## Builds a deterministic structural + geometry fingerprint for sync verification.
static func fingerprint_node(node: Node, path: String = "") -> Array:
	var here := path.path_join(String(node.name)) if not path.is_empty() else String(node.name)
	var entry: Array = [here, node.get_class()]
	if node is Node3D:
		entry.append(_rounded_transform((node as Node3D).transform))
	if node is GeometryInstance3D:
		var geom := node as GeometryInstance3D
		entry.append([
			geom.visible,
			geom.cast_shadow,
			geom.layers,
			_material_key(geom.material_override),
		])
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		var mesh := (node as MeshInstance3D).mesh
		var array_mesh := mesh as ArrayMesh
		for surface in mesh.get_surface_count():
			entry.append([
				array_mesh.surface_get_array_len(surface) if array_mesh != null else -1,
				array_mesh.surface_get_array_index_len(surface) if array_mesh != null else -1,
				_rounded_aabb(mesh.get_aabb()),
				_material_key(mesh.surface_get_material(surface)),
				_geometry_hash(mesh, surface),
			])
	var result: Array = [entry]
	for child in node.get_children():
		result.append_array(fingerprint_node(child, here))
	return result


# ---------------------------------------------------------------------------
# Internal implementation
# ---------------------------------------------------------------------------

static func _merge_options(options: Dictionary) -> Dictionary:
	var merged := default_options()
	for key in options.keys():
		merged[key] = options[key]
	return merged


static func _bake_packed_scene_internal(
	host: Node,
	scene: PackedScene,
	opts: Dictionary,
	scene_stem: String,
	external_mesh_dir: String
) -> Dictionary:
	var root := scene.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)
	if root == null:
		return {"ok": false, "message": "Failed to instantiate source scene."}

	var original_owner_id := root.get_instance_id()
	var targets: Array[CSGShape3D] = []
	_collect_owned_csg_roots(root, root, targets)

	var bake_collision := bool(opts.get("bake_collision", false))
	var mesh_format := String(opts.get("mesh_format", MESH_FORMAT_EMBEDDED))
	var preserve_uid := bool(opts.get("preserve_uid", true))
	var saved_mesh_paths := PackedStringArray()

	if targets.is_empty():
		return {
			"ok": true,
			"root": root,
			"mesh_paths": saved_mesh_paths,
			"csg_roots_baked": 0,
		}

	var baked_entries := await _evaluate_csg_targets(host, targets, bake_collision)

	# Process bottom-up (deepest nodes first) so nested CSG-under-non-CSG-under-CSG
	# hierarchies are replaced cleanly before their ancestor CSG reparents them.
	var ordered_indices: Array[int] = []
	for i in targets.size():
		ordered_indices.append(i)
	ordered_indices.sort_custom(func(a: int, b: int) -> bool:
		return _node_depth(targets[a], root) > _node_depth(targets[b], root)
	)

	var new_root: Node = root
	var use_single_name := targets.size() == 1

	for idx in ordered_indices:
		var csg := targets[idx]
		var entry: Dictionary = baked_entries[idx]
		var baked_mesh := entry.get("mesh") as ArrayMesh
		var collision_shape := entry.get("collision") as Shape3D

		var original_name := String(csg.name)
		var mesh_instance := MeshInstance3D.new()
		for property in COPIED_PROPERTIES:
			mesh_instance.set(property, csg.get(property))

		if baked_mesh != null and (mesh_format == MESH_FORMAT_RES or mesh_format == MESH_FORMAT_TRES) and not external_mesh_dir.is_empty():
			var ext := "tres" if mesh_format == MESH_FORMAT_TRES else "res"
			var mesh_file_base := scene_stem if use_single_name else "%s_%s" % [scene_stem, _sanitize_filename(original_name)]
			var mesh_path := external_mesh_dir.path_join("%s.%s" % [mesh_file_base, ext])
			var mesh_save_err := _save_resource_preserving_uid(baked_mesh, mesh_path, preserve_uid)
			if mesh_save_err != OK:
				root.free()
				return {
					"ok": false,
					"message": "Failed to save external mesh %s: %s" % [mesh_path, error_string(mesh_save_err)],
				}
			saved_mesh_paths.append(mesh_path)
			var reloaded := ResourceLoader.load(mesh_path, "ArrayMesh", ResourceLoader.CACHE_MODE_REPLACE) as ArrayMesh
			if reloaded != null:
				mesh_instance.mesh = reloaded
			else:
				baked_mesh.take_over_path(mesh_path)
				mesh_instance.mesh = baked_mesh
		else:
			mesh_instance.mesh = baked_mesh

		for group in csg.get_groups():
			if not String(group).begins_with("_"):
				mesh_instance.add_to_group(group, true)
		for meta in csg.get_meta_list():
			mesh_instance.set_meta(meta, csg.get_meta(meta))

		var keep: Array[Node] = []
		_collect_non_csg_descendants(csg, keep)
		var rel_transforms: Array[Transform3D] = []
		var owner_snapshots: Array[Dictionary] = []
		for node in keep:
			if node is Node3D:
				rel_transforms.append(_relative_transform(node as Node3D, csg))
			else:
				rel_transforms.append(Transform3D.IDENTITY)
			var snap := {}
			_snapshot_owners(node, snap)
			owner_snapshots.append(snap)

		var parent := csg.get_parent()
		var original_index := csg.get_index() if parent != null else 0
		if parent != null:
			parent.add_child(mesh_instance)
			parent.move_child(mesh_instance, original_index)
			mesh_instance.owner = new_root

		for k in keep.size():
			var kept_node := keep[k]
			kept_node.owner = null
			kept_node.get_parent().remove_child(kept_node)
			mesh_instance.add_child(kept_node)
			if kept_node is Node3D:
				(kept_node as Node3D).transform = rel_transforms[k]
			_restore_owners(kept_node, owner_snapshots[k])

		if collision_shape != null:
			var body := StaticBody3D.new()
			body.name = "BakedCollision"
			body.collision_layer = csg.collision_layer
			body.collision_mask = csg.collision_mask
			var col := CollisionShape3D.new()
			col.name = "CollisionShape3D"
			col.shape = collision_shape
			body.add_child(col)
			mesh_instance.add_child(body)

		if csg == new_root:
			new_root = mesh_instance
		if parent != null:
			parent.remove_child(csg)
		# Rename only after the old CSG node leaves its parent to avoid @MeshInstance3D@N suffixes.
		mesh_instance.name = original_name
		csg.free()

	adopt_scene_nodes(new_root, new_root, original_owner_id)
	return {
		"ok": true,
		"root": new_root,
		"mesh_paths": saved_mesh_paths,
		"csg_roots_baked": targets.size(),
	}


static func _evaluate_csg_targets(
	host: Node,
	targets: Array[CSGShape3D],
	bake_collision: bool
) -> Array[Dictionary]:
	var staging := Node3D.new()
	staging.name = "_CSGBakerStaging"
	var temps: Array[CSGShape3D] = []

	for csg in targets:
		# Flags = 0 skips scripts/signals/groups so source scripts never run during baking.
		var clone := csg.duplicate(0) as CSGShape3D
		_strip_non_csg_children(clone)
		clone.transform = Transform3D.IDENTITY
		clone.visible = true
		staging.add_child(clone)
		temps.append(clone)

	host.add_child(staging)
	# Godot updates CSG boolean meshes asynchronously across process frames.
	await host.get_tree().process_frame
	await host.get_tree().process_frame

	var out: Array[Dictionary] = []
	for i in temps.size():
		var temp_csg := temps[i]
		var orig_csg := targets[i]
		var mesh := temp_csg.bake_static_mesh()
		var col: Shape3D = null
		if bake_collision and orig_csg.use_collision:
			col = temp_csg.bake_collision_shape()
		out.append({
			"mesh": mesh,
			"collision": col,
		})

	host.remove_child(staging)
	staging.free()
	return out


static func _strip_non_csg_children(node: Node) -> void:
	for child in node.get_children():
		if child is CSGShape3D:
			_strip_non_csg_children(child)
		else:
			node.remove_child(child)
			child.free()


static func _collect_owned_csg_roots(
	node: Node,
	scene_root: Node,
	out: Array[CSGShape3D]
) -> void:
	# Do not reach into nested instanced sub-scenes; those should be baked in their own files.
	if node != scene_root and not node.scene_file_path.is_empty():
		return
	var is_owned := (node == scene_root) or (node.owner == scene_root)
	if is_owned and node is CSGShape3D and not (node.get_parent() is CSGShape3D):
		out.append(node as CSGShape3D)
	for child in node.get_children():
		_collect_owned_csg_roots(child, scene_root, out)


static func _collect_non_csg_descendants(node: Node, out: Array[Node]) -> void:
	for child in node.get_children():
		if child is CSGShape3D:
			_collect_non_csg_descendants(child, out)
		else:
			out.append(child)


static func _relative_transform(node: Node3D, ancestor: Node3D) -> Transform3D:
	var rel := Transform3D.IDENTITY
	var cur: Node = node
	while cur != null and cur != ancestor:
		if cur is Node3D:
			rel = (cur as Node3D).transform * rel
		cur = cur.get_parent()
	return rel


static func _relative_transform_to_scene_root(node: Node3D, scene_root: Node) -> Transform3D:
	var rel := Transform3D.IDENTITY
	var cur: Node = node
	while cur != null and cur != scene_root:
		if cur is Node3D:
			rel = (cur as Node3D).transform * rel
		cur = cur.get_parent()
	if cur == scene_root and scene_root is Node3D:
		rel = (scene_root as Node3D).transform * rel
	return rel


static func _node_depth(node: Node, scene_root: Node) -> int:
	var depth := 0
	var cur := node
	while cur != null and cur != scene_root:
		depth += 1
		cur = cur.get_parent()
	return depth


static func _snapshot_owners(node: Node, out: Dictionary) -> void:
	out[node.get_instance_id()] = node.owner
	for child in node.get_children():
		_snapshot_owners(child, out)


static func _restore_owners(node: Node, snapshot: Dictionary) -> void:
	var id := node.get_instance_id()
	if snapshot.has(id):
		var prev_owner: Variant = snapshot[id]
		if prev_owner != null and is_instance_valid(prev_owner):
			node.owner = prev_owner as Node
	for child in node.get_children():
		_restore_owners(child, snapshot)


## Assigns ownership to `new_owner` for all local nodes that belonged to the original scene root
## (or had no owner, such as newly created BakedCollision nodes), while preserving nested sub-scene owners.
static func adopt_scene_nodes(node: Node, new_owner: Node, original_owner_id: int) -> void:
	for child in node.get_children():
		if child.owner == null or child.owner.get_instance_id() == original_owner_id:
			child.owner = new_owner
		if child.scene_file_path.is_empty():
			adopt_scene_nodes(child, new_owner, original_owner_id)


static func _append_mesh_transformed(
	target: ArrayMesh,
	source: ArrayMesh,
	xform: Transform3D,
	material_override: Material
) -> void:
	var is_identity := xform.is_equal_approx(Transform3D.IDENTITY)
	var normal_basis := xform.basis.inverse().transposed()
	var mirrored := xform.basis.determinant() < 0.0

	for s in source.get_surface_count():
		var arrays := source.surface_get_arrays(s)
		if arrays.is_empty():
			continue
		var prim := source.surface_get_primitive_type(s)
		var mat := material_override if material_override != null else source.surface_get_material(s)

		if not is_identity:
			var verts := (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).duplicate()
			for vi in verts.size():
				verts[vi] = xform * verts[vi]
			arrays[Mesh.ARRAY_VERTEX] = verts

			if arrays[Mesh.ARRAY_NORMAL] != null and arrays[Mesh.ARRAY_NORMAL] is PackedVector3Array:
				var norms := (arrays[Mesh.ARRAY_NORMAL] as PackedVector3Array).duplicate()
				for ni in norms.size():
					norms[ni] = (normal_basis * norms[ni]).normalized()
				arrays[Mesh.ARRAY_NORMAL] = norms

			if arrays[Mesh.ARRAY_TANGENT] != null and arrays[Mesh.ARRAY_TANGENT] is PackedFloat32Array:
				var tangents := (arrays[Mesh.ARRAY_TANGENT] as PackedFloat32Array).duplicate()
				var ti := 0
				while ti + 3 < tangents.size():
					var tvec := (xform.basis * Vector3(tangents[ti], tangents[ti + 1], tangents[ti + 2])).normalized()
					tangents[ti] = tvec.x
					tangents[ti + 1] = tvec.y
					tangents[ti + 2] = tvec.z
					if mirrored:
						tangents[ti + 3] = -tangents[ti + 3]
					ti += 4
				arrays[Mesh.ARRAY_TANGENT] = tangents

			if mirrored and prim == Mesh.PRIMITIVE_TRIANGLES:
				if arrays[Mesh.ARRAY_INDEX] != null and arrays[Mesh.ARRAY_INDEX] is PackedInt32Array:
					var idx := (arrays[Mesh.ARRAY_INDEX] as PackedInt32Array).duplicate()
					var ii := 0
					while ii + 2 < idx.size():
						var tmp := idx[ii + 1]
						idx[ii + 1] = idx[ii + 2]
						idx[ii + 2] = tmp
						ii += 3
					arrays[Mesh.ARRAY_INDEX] = idx

		var new_surface_idx := target.get_surface_count()
		target.add_surface_from_arrays(prim, arrays)
		if mat != null:
			target.surface_set_material(new_surface_idx, mat)


static func _save_resource_preserving_uid(
	resource: Resource,
	output_path: String,
	preserve_uid: bool
) -> Error:
	var uid := ResourceUID.INVALID_ID
	if preserve_uid and output_path.begins_with("res://") and ResourceLoader.exists(output_path):
		uid = ResourceLoader.get_resource_uid(output_path)

	var base_dir := output_path.get_base_dir()
	var abs_dir := ProjectSettings.globalize_path(base_dir)
	var dir_err := DirAccess.make_dir_recursive_absolute(abs_dir)
	if dir_err != OK:
		return dir_err

	var save_err := ResourceSaver.save(resource, output_path)
	if save_err != OK:
		return save_err

	if uid != ResourceUID.INVALID_ID:
		ResourceSaver.set_uid(output_path, uid)
	return OK


static func _sanitize_filename(raw: String) -> String:
	var out := ""
	for i in raw.length():
		var ch := raw[i]
		if (ch >= "a" and ch <= "z") or (ch >= "A" and ch <= "Z") or (ch >= "0" and ch <= "9") or ch == "_" or ch == "-":
			out += ch.to_lower()
		else:
			out += "_"
	return out.strip_edges() if not out.is_empty() else "mesh"


static func _accumulate_node_stats(node: Node, stats: Dictionary, unique_materials: Dictionary) -> void:
	if node is CSGShape3D:
		stats["csg_shape_count"] = int(stats["csg_shape_count"]) + 1
		if not (node.get_parent() is CSGShape3D):
			stats["csg_root_count"] = int(stats["csg_root_count"]) + 1
			var csg := node as CSGShape3D
			var meshes := csg.get_meshes()
			if meshes.size() >= 2 and meshes[1] is Mesh:
				var mstats := collect_mesh_stats(meshes[1] as Mesh)
				stats["surface_count"] = int(stats["surface_count"]) + int(mstats["surface_count"])
				stats["vertex_count"] = int(stats["vertex_count"]) + int(mstats["vertex_count"])
				stats["triangle_count"] = int(stats["triangle_count"]) + int(mstats["triangle_count"])
				var csg_mesh := meshes[1] as Mesh
				for s in csg_mesh.get_surface_count():
					var mat := csg_mesh.surface_get_material(s)
					if mat != null:
						unique_materials[_material_key(mat)] = true
	elif node is MeshInstance3D:
		stats["mesh_instance_count"] = int(stats["mesh_instance_count"]) + 1
		var mi := node as MeshInstance3D
		if mi.mesh != null:
			var mstats := collect_mesh_stats(mi.mesh)
			stats["surface_count"] = int(stats["surface_count"]) + int(mstats["surface_count"])
			stats["vertex_count"] = int(stats["vertex_count"]) + int(mstats["vertex_count"])
			stats["triangle_count"] = int(stats["triangle_count"]) + int(mstats["triangle_count"])
			for s in mi.mesh.get_surface_count():
				var mat := mi.material_override if mi.material_override != null else mi.mesh.surface_get_material(s)
				if mat != null:
					unique_materials[_material_key(mat)] = true
	elif node is CollisionShape3D:
		stats["collision_shape_count"] = int(stats["collision_shape_count"]) + 1

	for child in node.get_children():
		_accumulate_node_stats(child, stats, unique_materials)


static func _geometry_hash(mesh: Mesh, surface: int) -> int:
	var arrays := mesh.surface_get_arrays(surface)
	if arrays.is_empty():
		return 0
	var parts := PackedStringArray()
	var verts := arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array
	if verts != null:
		for vertex in verts:
			parts.append("%.4f,%.4f,%.4f" % [vertex.x, vertex.y, vertex.z])
	if arrays[Mesh.ARRAY_INDEX] != null:
		parts.append(str(arrays[Mesh.ARRAY_INDEX]))
	return ";".join(parts).hash()


static func _material_key(material: Material) -> String:
	if material == null:
		return ""
	if not material.resource_path.is_empty() and not material.resource_path.contains("::"):
		return material.resource_path
	if material is StandardMaterial3D:
		return "built-in StandardMaterial3D %s" % (material as StandardMaterial3D).albedo_color.to_html()
	return "built-in " + material.get_class()


static func _rounded_transform(xform: Transform3D) -> String:
	var values := PackedStringArray()
	for axis in [xform.basis.x, xform.basis.y, xform.basis.z, xform.origin]:
		values.append("%.4f,%.4f,%.4f" % [axis.x, axis.y, axis.z])
	return " ".join(values)


static func _rounded_aabb(aabb: AABB) -> String:
	return "%.4f,%.4f,%.4f %.4f,%.4f,%.4f" % [
		aabb.position.x, aabb.position.y, aabb.position.z,
		aabb.size.x, aabb.size.y, aabb.size.z,
	]
