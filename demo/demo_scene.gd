extends Node3D
## Interactive showcase comparing live CSG source props against their baked MeshInstance3D counterparts.
##
## Controls:
## - Drag Left Mouse Button: Orbit camera
## - Mouse Wheel: Zoom camera
## - Click "Re-Bake Now": Live-bakes demo/csg_sources -> demo/baked and reloads the right platform
## - Optional CLI arg `-- --capture=res://docs/demo_comparison.png` saves a deterministic screenshot and quits.

const CSGBakerLib := preload("res://addons/csg_baker/core/csg_baker.gd")

const SOURCE_DIR := "res://demo/csg_sources"
const BAKED_DIR := "res://demo/baked"

@onready var _camera_pivot: Node3D = $CameraPivot
@onready var _camera: Camera3D = $CameraPivot/Camera3D
@onready var _source_props: Node3D = $Stage/SourcePlatform/Props
@onready var _baked_props: Node3D = $Stage/BakedPlatform/Props

@onready var _source_stats_label: Label = $HUD/BottomPanel/HBox/SourceCard/Margin/VBox/StatsLabel
@onready var _baked_stats_label: Label = $HUD/BottomPanel/HBox/BakedCard/Margin/VBox/StatsLabel
@onready var _action_status_label: Label = $HUD/BottomPanel/HBox/ControlsCard/Margin/VBox/ActionStatus
@onready var _rebake_button: Button = $HUD/BottomPanel/HBox/ControlsCard/Margin/VBox/ButtonsRow/RebakeButton
@onready var _turntable_button: Button = $HUD/BottomPanel/HBox/ControlsCard/Margin/VBox/ButtonsRow/TurntableButton

var _turntable_enabled: bool = false
var _dragging: bool = false
var _orbit_yaw: float = 0.0
var _orbit_pitch: float = -0.20
var _orbit_distance: float = 8.6
var _baking: bool = false


func _ready() -> void:
	_apply_camera_transform()
	_rebake_button.pressed.connect(_on_rebake_pressed)
	_turntable_button.toggled.connect(_on_turntable_toggled)
	$HUD/BottomPanel/HBox/ControlsCard/Margin/VBox/ButtonsRow/ResetCamButton.pressed.connect(_on_reset_camera_pressed)

	# Wait 3 frames so CSG nodes finish initial boolean mesh generation before reading stats.
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame
	_refresh_stats()

	var capture_path := _get_capture_arg()
	if not capture_path.is_empty():
		await _capture_screenshot_and_quit(capture_path)


func _process(delta: float) -> void:
	if _turntable_enabled:
		_source_props.rotate_y(delta * 0.45)
		_baked_props.rotate_y(delta * 0.45)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			_dragging = mb.pressed
		elif mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			_orbit_distance = clampf(_orbit_distance - 0.5, 4.2, 13.0)
			_apply_camera_transform()
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			_orbit_distance = clampf(_orbit_distance + 0.5, 4.2, 13.0)
			_apply_camera_transform()
	elif event is InputEventMouseMotion and _dragging:
		var mm := event as InputEventMouseMotion
		_orbit_yaw -= mm.relative.x * 0.006
		_orbit_pitch = clampf(_orbit_pitch - mm.relative.y * 0.006, -1.05, 0.15)
		_apply_camera_transform()


func _apply_camera_transform() -> void:
	_camera_pivot.position = Vector3(0.0, 1.25, 0.0)
	_camera_pivot.rotation = Vector3(_orbit_pitch, _orbit_yaw, 0.0)
	_camera.position = Vector3(0.0, 0.0, _orbit_distance)
	_camera.look_at(_camera_pivot.position, Vector3.UP)


func _on_reset_camera_pressed() -> void:
	_orbit_yaw = 0.0
	_orbit_pitch = -0.20
	_orbit_distance = 8.6
	_source_props.rotation = Vector3.ZERO
	_baked_props.rotation = Vector3.ZERO
	_apply_camera_transform()


func _on_turntable_toggled(pressed: bool) -> void:
	_turntable_enabled = pressed
	_turntable_button.text = "Stop Rotation" if pressed else "Rotate Props"


func _on_rebake_pressed() -> void:
	if _baking:
		return
	_baking = true
	_rebake_button.disabled = true
	_action_status_label.text = "Baking demo/csg_sources -> demo/baked..."

	var started_ms := Time.get_ticks_msec()
	var opts := {
		"mode": CSGBakerLib.MODE_SCENE,
		"mesh_format": CSGBakerLib.MESH_FORMAT_RES,
		"external_mesh_subdir": "meshes",
		"preserve_uid": true,
	}
	var summary := await CSGBakerLib.bake_directory(self, SOURCE_DIR, BAKED_DIR, opts)
	var elapsed_ms := Time.get_ticks_msec() - started_ms

	_reload_baked_props()
	await get_tree().process_frame
	_refresh_stats()

	if bool(summary["ok"]):
		_action_status_label.text = "Re-baked %d props (.tscn + .res) in %d ms — identical visuals, 0 CSG nodes!" % [
			int(summary["succeeded"]),
			elapsed_ms,
		]
	else:
		_action_status_label.text = "Re-bake finished with %d failure(s)." % int(summary["failed"])

	_rebake_button.disabled = false
	_baking = false


func _reload_baked_props() -> void:
	var placements := [
		["StoneArchway", BAKED_DIR.path_join("stone_archway.tscn"), Vector3(0.0, 0.0, -0.55), Vector3(0.0, 0.12, 0.0)],
		["WoodenCrate", BAKED_DIR.path_join("wooden_crate.tscn"), Vector3(-0.92, 0.0, 0.72), Vector3(0.0, 0.35, 0.0)],
		["StreetLantern", BAKED_DIR.path_join("street_lantern.tscn"), Vector3(0.95, 0.0, 0.62), Vector3(0.0, -0.42, 0.0)],
	]
	for child in _baked_props.get_children():
		_baked_props.remove_child(child)
		child.queue_free()

	for p in placements:
		var packed := ResourceLoader.load(String(p[1]), "PackedScene", ResourceLoader.CACHE_MODE_REPLACE) as PackedScene
		if packed == null:
			continue
		var inst := packed.instantiate() as Node3D
		inst.name = String(p[0])
		inst.position = p[2]
		inst.rotation = p[3]
		_baked_props.add_child(inst)


func _refresh_stats() -> void:
	var src_stats := CSGBakerLib.collect_stats(_source_props)
	var baked_stats := CSGBakerLib.collect_stats(_baked_props)

	_source_stats_label.text = (
		"CSG Roots: %d   |   CSG Primitives: %d\n"
		+ "Surfaces: %d   |   Materials: %d\n"
		+ "Vertices: %d   |   Triangles: %d\n"
		+ "Runtime cost: rebuilds CSG booleans per instance"
	) % [
		int(src_stats["csg_root_count"]),
		int(src_stats["csg_shape_count"]),
		int(src_stats["surface_count"]),
		int(src_stats["material_count"]),
		int(src_stats["vertex_count"]),
		int(src_stats["triangle_count"]),
	]

	_baked_stats_label.text = (
		"MeshInstances: %d   |   CSG Primitives: %d\n"
		+ "Surfaces: %d   |   Materials: %d\n"
		+ "Vertices: %d   |   Triangles: %d\n"
		+ "Runtime cost: shared ArrayMesh (.res), 0 CSG work"
	) % [
		int(baked_stats["mesh_instance_count"]),
		int(baked_stats["csg_shape_count"]),
		int(baked_stats["surface_count"]),
		int(baked_stats["material_count"]),
		int(baked_stats["vertex_count"]),
		int(baked_stats["triangle_count"]),
	]


func _get_capture_arg() -> String:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--capture="):
			return arg.trim_prefix("--capture=")
	return ""


func _capture_screenshot_and_quit(output_path: String) -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	var abs_path := ProjectSettings.globalize_path(output_path) if output_path.begins_with("res://") or output_path.begins_with("user://") else output_path
	DirAccess.make_dir_recursive_absolute(abs_path.get_base_dir())
	var err := image.save_png(abs_path)
	if err == OK:
		print("[CSG Baker Demo] Saved screenshot -> %s (%dx%d)" % [abs_path, image.get_width(), image.get_height()])
	else:
		printerr("[CSG Baker Demo] Failed to save screenshot: %s" % error_string(err))
	get_tree().quit(0 if err == OK else 1)
