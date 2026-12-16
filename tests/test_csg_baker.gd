extends Node
## Automated test suite for Godot CSG Baker.
##
## Run headless or windowed:
##   godot --headless --path . res://tests/test_csg_baker.tscn --quit-after 600
##
## Writes temporary artifacts only under `user://csg_baker_test_tmp/` and cleans them up on exit.

const CSGBakerLib := preload("res://addons/csg_baker/core/csg_baker.gd")
const TMP_ROOT := "user://csg_baker_test_tmp"

var _passed: int = 0
var _failed: int = 0


func _ready() -> void:
	call_deferred("_run_all")


func _run_all() -> void:
	_clean_tmp()
	print("[TestCSGBaker] Starting CSG Baker test suite...")

	await _test_demo_sync_and_external_res()
	await _test_embedded_bake_materials_and_descendants()
	await _test_external_res_and_tres_scene_bake()
	await _test_multi_root_transforms_and_mesh_only_bake()
	await _test_collision_baking()
	await _test_recursive_batch_and_stale_detection()
	await _test_error_handling_and_subviewport_host()

	_clean_tmp()
	print("[TestCSGBaker] SUMMARY: passed=%d failed=%d" % [_passed, _failed])
	if _failed == 0:
		print("[TestCSGBaker] ALL TESTS PASSED")
		get_tree().quit(0)
	else:
		printerr("[TestCSGBaker] TESTS FAILED (%d failure(s))" % _failed)
		get_tree().quit(1)


func _check(condition: bool, label: String) -> void:
	if condition:
		_passed += 1
		print("  [PASS] %s" % label)
	else:
		_failed += 1
		printerr("  [FAIL] %s" % label)


func _test_demo_sync_and_external_res() -> void:
	print("[Test 1] Demo baked sync & external .res verification")
	var summary := await CSGBakerLib.verify_directory_sync(
		self,
		"res://demo/csg_sources",
		"res://demo/baked"
	)
	_check(bool(summary["ok"]), "All demo baked scenes are in sync with demo/csg_sources")
	_check(int(summary["total"]) == 3, "Found 3 demo CSG source scenes")

	for stem in ["wooden_crate", "street_lantern", "stone_archway"]:
		var mesh_path := "res://demo/baked/meshes/%s.res" % stem
		_check(ResourceLoader.exists(mesh_path), "External ArrayMesh exists: %s" % mesh_path)
		var mesh := ResourceLoader.load(mesh_path, "ArrayMesh", ResourceLoader.CACHE_MODE_IGNORE) as ArrayMesh
		_check(mesh != null and mesh.get_surface_count() > 0, "External ArrayMesh loads with surfaces: %s" % stem)
		var stats := CSGBakerLib.collect_mesh_stats(mesh)
		_check(int(stats["triangle_count"]) > 0, "External ArrayMesh has triangles (%d): %s" % [int(stats["triangle_count"]), stem])


func _test_embedded_bake_materials_and_descendants() -> void:
	print("[Test 2] Embedded scene bake: materials & nested non-CSG descendant transform")
	var out_path := TMP_ROOT.path_join("embedded/street_lantern.tscn")
	var res := await CSGBakerLib.bake_file(
		self,
		"res://demo/csg_sources/street_lantern.tscn",
		out_path,
		{"mode": CSGBakerLib.MODE_SCENE, "mesh_format": CSGBakerLib.MESH_FORMAT_EMBEDDED}
	)
	_check(bool(res["ok"]), "Embedded bake succeeded for street_lantern.tscn")
	_check(int(res["csg_roots_baked"]) == 1, "Baked 1 CSG root")

	var packed := ResourceLoader.load(out_path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	_check(packed != null, "Reloaded baked scene from disk")
	var inst := packed.instantiate()
	_check(inst.find_children("*", "CSGShape3D", true, false).is_empty(), "Zero CSGShape3D nodes remain")

	var body := inst.get_node_or_null("LanternBody") as MeshInstance3D
	_check(body != null and body.mesh is ArrayMesh, "LanternBody replaced with MeshInstance3D + ArrayMesh")
	if body != null and body.mesh != null:
		var mat_paths := PackedStringArray()
		for s in body.mesh.get_surface_count():
			var mat := body.mesh.surface_get_material(s)
			if mat != null:
				mat_paths.append(mat.resource_path)
		_check(body.mesh.get_surface_count() == 4, "All 4 material surfaces preserved (got %d)" % body.mesh.get_surface_count())
		_check(mat_paths.has("res://demo/materials/warm_stone.tres"), "Preserved warm_stone.tres material")
		_check(mat_paths.has("res://demo/materials/dark_iron.tres"), "Preserved dark_iron.tres material")
		_check(mat_paths.has("res://demo/materials/aged_brass.tres"), "Preserved aged_brass.tres material")
		_check(mat_paths.has("res://demo/materials/lantern_glass.tres"), "Preserved lantern_glass.tres material")

	var light := inst.get_node_or_null("LanternBody/LanternLight") as OmniLight3D
	_check(light != null, "Nested non-CSG OmniLight3D survived baking")
	if light != null:
		_check(
			light.position.is_equal_approx(Vector3(0.44, 1.96, 0.0)),
			"LanternLight preserved exact combined transform (got %s)" % str(light.position)
		)
	inst.free()


func _test_external_res_and_tres_scene_bake() -> void:
	print("[Test 3] External .res & .tres ArrayMesh extraction in scene mode")
	for fmt in [CSGBakerLib.MESH_FORMAT_RES, CSGBakerLib.MESH_FORMAT_TRES]:
		var out_scene := TMP_ROOT.path_join("ext_%s/wooden_crate.tscn" % fmt)
		var res := await CSGBakerLib.bake_file(
			self,
			"res://demo/csg_sources/wooden_crate.tscn",
			out_scene,
			{
				"mode": CSGBakerLib.MODE_SCENE,
				"mesh_format": fmt,
				"external_mesh_subdir": "meshes",
			}
		)
		_check(bool(res["ok"]), "Scene bake with mesh_format=%s succeeded" % fmt)
		var mesh_paths: PackedStringArray = res["mesh_paths"]
		_check(mesh_paths.size() == 1 and mesh_paths[0].ends_with("." + fmt), "Created external .%s mesh file" % fmt)
		if mesh_paths.size() == 1:
			var ext_mesh := ResourceLoader.load(mesh_paths[0], "ArrayMesh", ResourceLoader.CACHE_MODE_IGNORE) as ArrayMesh
			_check(ext_mesh != null and ext_mesh.get_surface_count() == 2, "Loaded external .%s ArrayMesh with 2 surfaces" % fmt)

		var packed := ResourceLoader.load(out_scene, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
		var inst := packed.instantiate()
		var anchor := inst.get_node_or_null("CrateMesh/LiftAnchor") as Marker3D
		_check(anchor != null and anchor.position.is_equal_approx(Vector3(0.0, 1.02, 0.0)),
			"LiftAnchor preserved at (0, 1.02, 0) for mesh_format=%s" % fmt)
		inst.free()


func _test_multi_root_transforms_and_mesh_only_bake() -> void:
	print("[Test 4] Multi-root CSG scene: transforms, properties, groups, metadata & mesh-only .res/.tres")
	var src_root := Node3D.new()
	src_root.name = "MultiRootProp"

	var part_a := CSGBox3D.new()
	part_a.name = "PartA"
	part_a.size = Vector3(1.0, 1.0, 1.0)
	part_a.position = Vector3(2.0, 0.5, -1.0)
	part_a.rotation_degrees = Vector3(0.0, 45.0, 0.0)
	part_a.scale = Vector3(1.5, 1.0, 0.8)
	part_a.material = load("res://demo/materials/wood_plank.tres") as Material
	part_a.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED
	part_a.layers = 3
	part_a.add_to_group("baked_props", true)
	part_a.set_meta("prop_tier", 2)
	src_root.add_child(part_a)
	part_a.owner = src_root

	var part_b := CSGCylinder3D.new()
	part_b.name = "PartB"
	part_b.radius = 0.4
	part_b.height = 1.2
	part_b.position = Vector3(-1.5, 1.0, 0.0)
	var inline_mat := StandardMaterial3D.new()
	inline_mat.albedo_color = Color(0.2, 0.8, 0.4, 1.0)
	part_b.material = inline_mat
	src_root.add_child(part_b)
	part_b.owner = src_root

	var src_packed := PackedScene.new()
	src_packed.pack(src_root)
	var expected_a_transform := part_a.transform
	var expected_b_transform := part_b.transform
	src_root.free()

	var src_path := TMP_ROOT.path_join("multi/multi_root_src.tscn")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(src_path.get_base_dir()))
	ResourceSaver.save(src_packed, src_path)

	# 4a: Scene mode
	var out_scene := TMP_ROOT.path_join("multi/multi_root_baked.tscn")
	var scene_res := await CSGBakerLib.bake_file(
		self,
		src_path,
		out_scene,
		{"mode": CSGBakerLib.MODE_SCENE, "mesh_format": CSGBakerLib.MESH_FORMAT_RES}
	)
	_check(bool(scene_res["ok"]) and int(scene_res["csg_roots_baked"]) == 2, "Multi-root scene baked 2 CSG roots")
	_check((scene_res["mesh_paths"] as PackedStringArray).size() == 2, "Multi-root external mode emitted 2 distinct .res files")

	var baked_inst := (ResourceLoader.load(out_scene, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene).instantiate()
	var mi_a := baked_inst.get_node_or_null("PartA") as MeshInstance3D
	var mi_b := baked_inst.get_node_or_null("PartB") as MeshInstance3D
	_check(mi_a != null and mi_b != null, "Both PartA and PartB became MeshInstance3D nodes")
	if mi_a != null:
		_check(mi_a.transform.is_equal_approx(expected_a_transform), "PartA preserved exact position/rotation/scale transform")
		_check(mi_a.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED, "PartA preserved cast_shadow")
		_check(mi_a.layers == 3, "PartA preserved visual layers")
		_check(mi_a.is_in_group("baked_props"), "PartA preserved node group")
		_check(int(mi_a.get_meta("prop_tier", 0)) == 2, "PartA preserved node metadata")
	if mi_b != null:
		_check(mi_b.transform.is_equal_approx(expected_b_transform), "PartB preserved exact transform")
		var mat_b := mi_b.mesh.surface_get_material(0) as StandardMaterial3D
		_check(mat_b != null and mat_b.albedo_color.is_equal_approx(Color(0.2, 0.8, 0.4, 1.0)), "PartB preserved inline StandardMaterial3D color")
	baked_inst.free()

	# 4b: Mesh-only mode (.res and .tres)
	for ext in ["res", "tres"]:
		var out_mesh := TMP_ROOT.path_join("multi/combined.%s" % ext)
		var mesh_res := await CSGBakerLib.bake_mesh_file(self, src_path, out_mesh, {"mesh_format": ext})
		_check(bool(mesh_res["ok"]), "Direct mesh-only bake succeeded for .%s" % ext)
		var loaded_mesh := ResourceLoader.load(out_mesh, "ArrayMesh", ResourceLoader.CACHE_MODE_IGNORE) as ArrayMesh
		_check(loaded_mesh != null and loaded_mesh.get_surface_count() == 2, "Combined .%s ArrayMesh has 2 surfaces" % ext)
		if loaded_mesh != null:
			var aabb := loaded_mesh.get_aabb()
			_check(aabb.position.x < -1.5 and aabb.end.x > 2.0,
				"Combined .%s ArrayMesh AABB spans both transformed CSG roots (%s)" % [ext, str(aabb)])


func _test_collision_baking() -> void:
	print("[Test 5] Optional static collision baking")
	var out_path := TMP_ROOT.path_join("collision/wooden_crate.tscn")
	var res := await CSGBakerLib.bake_file(
		self,
		"res://demo/csg_sources/wooden_crate.tscn",
		out_path,
		{"mode": CSGBakerLib.MODE_SCENE, "mesh_format": CSGBakerLib.MESH_FORMAT_EMBEDDED, "bake_collision": true}
	)
	_check(bool(res["ok"]), "Bake with bake_collision=true succeeded")
	var inst := (ResourceLoader.load(out_path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene).instantiate()
	var body := inst.get_node_or_null("CrateMesh/BakedCollision") as StaticBody3D
	var col := inst.get_node_or_null("CrateMesh/BakedCollision/CollisionShape3D") as CollisionShape3D
	_check(body != null and col != null, "Created BakedCollision StaticBody3D + CollisionShape3D")
	var concave := col.shape as ConcavePolygonShape3D if col != null else null
	_check(concave != null and concave.get_faces().size() > 0,
		"Baked ConcavePolygonShape3D has collision faces (%d)" % (concave.get_faces().size() if concave != null else 0))
	inst.free()


func _test_recursive_batch_and_stale_detection() -> void:
	print("[Test 6] Recursive folder batch bake & out-of-sync stale detection")
	var src_dir := TMP_ROOT.path_join("batch_src")
	var sub_dir := src_dir.path_join("props_sub")
	var out_dir := TMP_ROOT.path_join("batch_out")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(sub_dir))

	var box_scene := _make_single_box_scene(Vector3(1.0, 1.0, 1.0))
	ResourceSaver.save(box_scene, sub_dir.path_join("pillar.tscn"))

	var batch := await CSGBakerLib.bake_directory(
		self,
		src_dir,
		out_dir,
		{"mode": CSGBakerLib.MODE_SCENE, "mesh_format": CSGBakerLib.MESH_FORMAT_RES, "recursive": true}
	)
	_check(bool(batch["ok"]) and int(batch["succeeded"]) == 1, "Recursive batch bake processed nested subfolder scene")
	_check(ResourceLoader.exists(out_dir.path_join("props_sub/pillar.tscn")), "Preserved subfolder structure in output")

	var ok_sync := await CSGBakerLib.verify_directory_sync(self, src_dir, out_dir)
	_check(bool(ok_sync["ok"]), "verify_directory_sync passes immediately after baking")

	# Modify CSG source without re-baking to verify stale detection triggers!
	var modified_scene := _make_single_box_scene(Vector3(2.5, 1.0, 1.0))
	ResourceSaver.save(modified_scene, sub_dir.path_join("pillar.tscn"))

	var stale_sync := await CSGBakerLib.verify_directory_sync(self, src_dir, out_dir)
	_check(not bool(stale_sync["ok"]) and int(stale_sync["failed"]) == 1,
		"verify_directory_sync detects modified CSG source as stale")


func _test_error_handling_and_subviewport_host() -> void:
	print("[Test 7] Error handling & isolated SubViewport editor host")
	var missing := await CSGBakerLib.bake_file(self, "res://does_not_exist.tscn", TMP_ROOT.path_join("nope.tscn"))
	_check(not bool(missing["ok"]), "Missing source path returns ok=false cleanly")

	# Mirror the exact staging host used inside CSGBakerDock (isolated World3D SubViewport).
	var vp := SubViewport.new()
	vp.own_world_3d = true
	vp.size = Vector2i(2, 2)
	vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(vp)
	var host := Node3D.new()
	vp.add_child(host)

	var out_path := TMP_ROOT.path_join("subvp/archway.res")
	var res := await CSGBakerLib.bake_mesh_file(host, "res://demo/csg_sources/stone_archway.tscn", out_path)
	_check(bool(res["ok"]), "Baking via isolated SubViewport host succeeded")
	var mesh := ResourceLoader.load(out_path, "ArrayMesh", ResourceLoader.CACHE_MODE_IGNORE) as ArrayMesh
	_check(mesh != null and mesh.get_surface_count() == 3,
		"SubViewport-baked ArrayMesh has all 3 surfaces (got %d)" % (mesh.get_surface_count() if mesh != null else 0))

	remove_child(vp)
	vp.free()


func _make_single_box_scene(box_size: Vector3) -> PackedScene:
	var root := Node3D.new()
	root.name = "Pillar"
	var box := CSGBox3D.new()
	box.name = "Shaft"
	box.size = box_size
	box.material = load("res://demo/materials/warm_stone.tres") as Material
	root.add_child(box)
	box.owner = root
	var packed := PackedScene.new()
	packed.pack(root)
	root.free()
	return packed


func _clean_tmp() -> void:
	var abs_root := ProjectSettings.globalize_path(TMP_ROOT)
	if DirAccess.dir_exists_absolute(abs_root):
		_rm_dir_recursive(abs_root)


func _rm_dir_recursive(abs_path: String) -> void:
	var dir := DirAccess.open(abs_path)
	if dir == null:
		return
	dir.list_dir_begin()
	var item := dir.get_next()
	while not item.is_empty():
		if item != "." and item != "..":
			var child := abs_path.path_join(item)
			if dir.current_is_dir():
				_rm_dir_recursive(child)
			else:
				DirAccess.remove_absolute(child)
		item = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(abs_path)
