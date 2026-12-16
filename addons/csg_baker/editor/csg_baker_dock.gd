@tool
class_name CSGBakerDock
extends MarginContainer
## Bottom-panel Editor UI for CSG Baker.
##
## Lets developers pick a CSG scene or folder, configure output format/options,
## run one-click baking or sync verification, inspect baked scenes/ArrayMeshes,
## and copy the equivalent headless CLI command for CI or AI agents.

const CSGBakerLib := preload("res://addons/csg_baker/core/csg_baker.gd")
const DEMO_SOURCE_DIR := "res://demo/csg_sources"
const DEMO_OUTPUT_DIR := "res://demo/baked"

var _source_edit: LineEdit
var _output_edit: LineEdit
var _mode_option: OptionButton
var _mesh_format_option: OptionButton
var _mesh_format_label: Label
var _collision_check: CheckBox
var _preserve_uid_check: CheckBox
var _recursive_check: CheckBox

var _bake_open_btn: Button
var _bake_file_btn: Button
var _bake_folder_btn: Button
var _verify_btn: Button
var _inspect_btn: Button
var _copy_cli_btn: Button

var _results_tree: Tree
var _status_label: Label

var _file_dialog: EditorFileDialog
var _dialog_target: String = ""
var _last_output_path: String = ""
var _busy: bool = false

var _staging_viewport: SubViewport
var _bake_host: Node3D


func _init() -> void:
	name = "CSGBakerDock"
	custom_minimum_size = Vector2(0, 260)


func _ready() -> void:
	_build_ui()
	_setup_staging_host()
	_populate_defaults()
	_update_option_states()


func _exit_tree() -> void:
	if _file_dialog != null and is_instance_valid(_file_dialog):
		_file_dialog.queue_free()
		_file_dialog = null


## Public entrypoint triggered from Project -> Tools -> CSG Baker: Bake Open Scene.
func bake_open_scene_from_menu() -> void:
	_on_bake_open_scene_pressed()


func _build_ui() -> void:
	add_theme_constant_override("margin_left", 8)
	add_theme_constant_override("margin_right", 8)
	add_theme_constant_override("margin_top", 6)
	add_theme_constant_override("margin_bottom", 6)

	var root_vbox := VBoxContainer.new()
	root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vbox.add_theme_constant_override("separation", 6)
	add_child(root_vbox)

	# Header
	var header_row := HBoxContainer.new()
	header_row.add_theme_constant_override("separation", 10)
	root_vbox.add_child(header_row)

	var title := Label.new()
	title.text = "CSG Baker"
	title.add_theme_font_size_override("font_size", 15)
	header_row.add_child(title)

	var subtitle := Label.new()
	subtitle.text = "Convert CSG scenes into static MeshInstance3D scenes and ArrayMesh resources."
	subtitle.modulate = Color(0.75, 0.78, 0.84, 1.0)
	subtitle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header_row.add_child(subtitle)

	# Paths grid
	var paths_grid := GridContainer.new()
	paths_grid.columns = 2
	paths_grid.add_theme_constant_override("h_separation", 8)
	paths_grid.add_theme_constant_override("v_separation", 4)
	root_vbox.add_child(paths_grid)

	var src_label := Label.new()
	src_label.text = "Source Scene / Folder:"
	paths_grid.add_child(src_label)

	var src_row := HBoxContainer.new()
	src_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	src_row.add_theme_constant_override("separation", 4)
	paths_grid.add_child(src_row)

	_source_edit = LineEdit.new()
	_source_edit.placeholder_text = "res://path/to/csg_scene.tscn or res://path/to/csg_folder"
	_source_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_source_edit.tooltip_text = "Path to a single CSG .tscn scene or a folder of CSG scenes."
	src_row.add_child(_source_edit)

	var browse_file_btn := Button.new()
	browse_file_btn.text = "Browse File..."
	browse_file_btn.tooltip_text = "Pick a single CSG .tscn file."
	browse_file_btn.pressed.connect(_open_file_dialog.bind("source_file"))
	src_row.add_child(browse_file_btn)

	var browse_dir_btn := Button.new()
	browse_dir_btn.text = "Browse Folder..."
	browse_dir_btn.tooltip_text = "Pick a folder containing CSG .tscn scenes."
	browse_dir_btn.pressed.connect(_open_file_dialog.bind("source_dir"))
	src_row.add_child(browse_dir_btn)

	var use_open_btn := Button.new()
	use_open_btn.text = "Use Open Scene"
	use_open_btn.tooltip_text = "Fill the Source path with the currently open scene in the editor."
	use_open_btn.pressed.connect(_on_use_open_scene_pressed)
	src_row.add_child(use_open_btn)

	var out_label := Label.new()
	out_label.text = "Output Path / Folder:"
	paths_grid.add_child(out_label)

	var out_row := HBoxContainer.new()
	out_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	out_row.add_theme_constant_override("separation", 4)
	paths_grid.add_child(out_row)

	_output_edit = LineEdit.new()
	_output_edit.placeholder_text = "res://path/to/baked_output_folder (or target .tscn/.res/.tres)"
	_output_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_output_edit.tooltip_text = "Destination folder (or explicit output file path when baking a single scene)."
	out_row.add_child(_output_edit)

	var browse_out_btn := Button.new()
	browse_out_btn.text = "Browse..."
	browse_out_btn.tooltip_text = "Pick the output folder."
	browse_out_btn.pressed.connect(_open_file_dialog.bind("output_dir"))
	out_row.add_child(browse_out_btn)

	# Options row
	var opts_row := HBoxContainer.new()
	opts_row.add_theme_constant_override("separation", 12)
	root_vbox.add_child(opts_row)

	var mode_label := Label.new()
	mode_label.text = "Output Mode:"
	opts_row.add_child(mode_label)

	_mode_option = OptionButton.new()
	_mode_option.add_item("Baked Scene (.tscn)", 0)
	_mode_option.add_item("Mesh Only (.res)", 1)
	_mode_option.add_item("Mesh Only (.tres)", 2)
	_mode_option.tooltip_text = "Choose whether to output a baked .tscn scene (with MeshInstance3D nodes) or a standalone ArrayMesh resource."
	_mode_option.item_selected.connect(func(_idx: int) -> void: _update_option_states())
	opts_row.add_child(_mode_option)

	_mesh_format_label = Label.new()
	_mesh_format_label.text = "Mesh Storage:"
	opts_row.add_child(_mesh_format_label)

	_mesh_format_option = OptionButton.new()
	_mesh_format_option.add_item("External .res (Recommended)", 0)
	_mesh_format_option.add_item("External .tres", 1)
	_mesh_format_option.add_item("Embedded in .tscn", 2)
	_mesh_format_option.tooltip_text = "Where to store baked ArrayMesh data when outputting a .tscn scene."
	opts_row.add_child(_mesh_format_option)

	_collision_check = CheckBox.new()
	_collision_check.text = "Bake Collisions"
	_collision_check.tooltip_text = "Generate StaticBody3D + CollisionShape3D for CSG roots that have use_collision enabled."
	opts_row.add_child(_collision_check)

	_preserve_uid_check = CheckBox.new()
	_preserve_uid_check.text = "Preserve UIDs"
	_preserve_uid_check.button_pressed = true
	_preserve_uid_check.tooltip_text = "Preserve existing Godot ResourceUIDs when overwriting baked files so scene references stay intact."
	opts_row.add_child(_preserve_uid_check)

	_recursive_check = CheckBox.new()
	_recursive_check.text = "Recursive"
	_recursive_check.button_pressed = true
	_recursive_check.tooltip_text = "Scan subfolders recursively when baking a directory."
	opts_row.add_child(_recursive_check)

	# Action buttons row
	var actions_row := HBoxContainer.new()
	actions_row.add_theme_constant_override("separation", 6)
	root_vbox.add_child(actions_row)

	_bake_open_btn = Button.new()
	_bake_open_btn.text = "Bake Open Scene"
	_bake_open_btn.tooltip_text = "Bake the scene currently open in the editor into the Output folder."
	_bake_open_btn.pressed.connect(_on_bake_open_scene_pressed)
	actions_row.add_child(_bake_open_btn)

	_bake_file_btn = Button.new()
	_bake_file_btn.text = "Bake Selected File"
	_bake_file_btn.tooltip_text = "Bake the single .tscn file listed in Source."
	_bake_file_btn.pressed.connect(_on_bake_selected_file_pressed)
	actions_row.add_child(_bake_file_btn)

	_bake_folder_btn = Button.new()
	_bake_folder_btn.text = "Bake Folder"
	_bake_folder_btn.tooltip_text = "Batch-bake all CSG .tscn scenes inside the Source folder."
	_bake_folder_btn.pressed.connect(_on_bake_folder_pressed)
	actions_row.add_child(_bake_folder_btn)

	_verify_btn = Button.new()
	_verify_btn.text = "Verify Sync"
	_verify_btn.tooltip_text = "Check whether baked scenes in Output match fresh bakes of Source."
	_verify_btn.pressed.connect(_on_verify_sync_pressed)
	actions_row.add_child(_verify_btn)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	actions_row.add_child(spacer)

	_inspect_btn = Button.new()
	_inspect_btn.text = "Inspect Output"
	_inspect_btn.disabled = true
	_inspect_btn.tooltip_text = "Open or inspect the selected / most recently baked scene or ArrayMesh."
	_inspect_btn.pressed.connect(_on_inspect_output_pressed)
	actions_row.add_child(_inspect_btn)

	_copy_cli_btn = Button.new()
	_copy_cli_btn.text = "Copy CLI Command"
	_copy_cli_btn.tooltip_text = "Copy the equivalent headless CLI command to the clipboard for CI or AI agents."
	_copy_cli_btn.pressed.connect(_on_copy_cli_pressed)
	actions_row.add_child(_copy_cli_btn)

	# Results table
	_results_tree = Tree.new()
	_results_tree.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_results_tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_results_tree.columns = 6
	_results_tree.column_titles_visible = true
	_results_tree.hide_root = true
	_results_tree.set_column_title(0, "File")
	_results_tree.set_column_title(1, "Status")
	_results_tree.set_column_title(2, "CSG Roots")
	_results_tree.set_column_title(3, "Surfaces")
	_results_tree.set_column_title(4, "Triangles")
	_results_tree.set_column_title(5, "Output")
	_results_tree.set_column_expand(0, true)
	_results_tree.set_column_expand(1, false)
	_results_tree.set_column_custom_minimum_width(1, 90)
	_results_tree.set_column_expand(2, false)
	_results_tree.set_column_custom_minimum_width(2, 80)
	_results_tree.set_column_expand(3, false)
	_results_tree.set_column_custom_minimum_width(3, 80)
	_results_tree.set_column_expand(4, false)
	_results_tree.set_column_custom_minimum_width(4, 90)
	_results_tree.set_column_expand(5, true)
	_results_tree.item_activated.connect(_on_result_row_activated)
	_results_tree.item_selected.connect(_on_result_row_selected)
	root_vbox.add_child(_results_tree)

	# Status line
	_status_label = Label.new()
	_status_label.text = "Ready. Pick a CSG scene or folder and click Bake."
	_status_label.modulate = Color(0.82, 0.87, 0.94, 1.0)
	root_vbox.add_child(_status_label)


func _setup_staging_host() -> void:
	# Isolate temporary CSG evaluation in a private World3D so the 3D editor viewport never flickers.
	_staging_viewport = SubViewport.new()
	_staging_viewport.name = "_CSGBakerStagingViewport"
	_staging_viewport.own_world_3d = true
	_staging_viewport.size = Vector2i(2, 2)
	_staging_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_staging_viewport)

	_bake_host = Node3D.new()
	_bake_host.name = "_CSGBakerHost"
	_staging_viewport.add_child(_bake_host)


func _populate_defaults() -> void:
	if DirAccess.dir_exists_absolute(DEMO_SOURCE_DIR):
		_source_edit.text = DEMO_SOURCE_DIR
		_output_edit.text = DEMO_OUTPUT_DIR
	else:
		_source_edit.text = "res://"
		_output_edit.text = "res://baked"


func _update_option_states() -> void:
	var is_scene_mode := _mode_option.selected == 0
	_mesh_format_label.visible = is_scene_mode
	_mesh_format_option.visible = is_scene_mode
	_collision_check.visible = is_scene_mode


func _collect_options() -> Dictionary:
	var mode := CSGBakerLib.MODE_SCENE
	var mesh_format := CSGBakerLib.MESH_FORMAT_RES
	match _mode_option.selected:
		0:
			mode = CSGBakerLib.MODE_SCENE
			match _mesh_format_option.selected:
				0: mesh_format = CSGBakerLib.MESH_FORMAT_RES
				1: mesh_format = CSGBakerLib.MESH_FORMAT_TRES
				_: mesh_format = CSGBakerLib.MESH_FORMAT_EMBEDDED
		1:
			mode = CSGBakerLib.MODE_MESH
			mesh_format = CSGBakerLib.MESH_FORMAT_RES
		2:
			mode = CSGBakerLib.MODE_MESH
			mesh_format = CSGBakerLib.MESH_FORMAT_TRES
	return {
		"mode": mode,
		"mesh_format": mesh_format,
		"external_mesh_subdir": "meshes",
		"bake_collision": _collision_check.button_pressed,
		"preserve_uid": _preserve_uid_check.button_pressed,
		"recursive": _recursive_check.button_pressed,
	}


func _set_busy(busy: bool, message: String = "") -> void:
	_busy = busy
	_bake_open_btn.disabled = busy
	_bake_file_btn.disabled = busy
	_bake_folder_btn.disabled = busy
	_verify_btn.disabled = busy
	if not message.is_empty():
		_status_label.text = message


func _open_file_dialog(target: String) -> void:
	if not Engine.is_editor_hint():
		return
	if _file_dialog == null:
		_file_dialog = EditorFileDialog.new()
		_file_dialog.access = EditorFileDialog.ACCESS_RESOURCES
		_file_dialog.file_selected.connect(_on_dialog_path_selected)
		_file_dialog.dir_selected.connect(_on_dialog_path_selected)
		EditorInterface.get_base_control().add_child(_file_dialog)

	_dialog_target = target
	_file_dialog.clear_filters()
	if target == "source_file":
		_file_dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
		_file_dialog.add_filter("*.tscn ; Godot Scene")
		_file_dialog.title = "Select CSG Source Scene"
	elif target == "source_dir":
		_file_dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_DIR
		_file_dialog.title = "Select CSG Source Folder"
	else:
		_file_dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_DIR
		_file_dialog.title = "Select Baked Output Folder"
	_file_dialog.popup_centered_ratio(0.6)


func _on_dialog_path_selected(path: String) -> void:
	if _dialog_target == "source_file" or _dialog_target == "source_dir":
		_source_edit.text = path
	elif _dialog_target == "output_dir":
		_output_edit.text = path


func _on_use_open_scene_pressed() -> void:
	if not Engine.is_editor_hint():
		return
	var edited := EditorInterface.get_edited_scene_root()
	if edited == null or edited.scene_file_path.is_empty():
		_status_label.text = "No saved scene is currently open in the editor."
		return
	_source_edit.text = edited.scene_file_path
	_status_label.text = "Source set to open scene: %s" % edited.scene_file_path


func _on_bake_open_scene_pressed() -> void:
	if _busy or not Engine.is_editor_hint():
		return
	var edited := EditorInterface.get_edited_scene_root()
	if edited == null or edited.scene_file_path.is_empty():
		_status_label.text = "Open and save a CSG .tscn scene before baking."
		return
	var src_path := edited.scene_file_path
	var out_dir := _output_edit.text.strip_edges()
	if out_dir.is_empty():
		out_dir = src_path.get_base_dir().path_join("baked")
		_output_edit.text = out_dir
	await _bake_single_path(src_path, out_dir)


func _on_bake_selected_file_pressed() -> void:
	if _busy:
		return
	var src_path := _source_edit.text.strip_edges()
	if not src_path.ends_with(".tscn"):
		_status_label.text = "Source must point to a .tscn file for 'Bake Selected File' (or click 'Bake Folder')."
		return
	var out_target := _output_edit.text.strip_edges()
	if out_target.is_empty():
		_status_label.text = "Please specify an Output Path / Folder."
		return
	await _bake_single_path(src_path, out_target)


func _bake_single_path(src_path: String, out_target: String) -> void:
	var opts := _collect_options()
	var out_path := out_target
	if not out_path.ends_with(".tscn") and not out_path.ends_with(".res") and not out_path.ends_with(".tres"):
		if String(opts["mode"]) == CSGBakerLib.MODE_MESH:
			var ext := "tres" if String(opts["mesh_format"]) == CSGBakerLib.MESH_FORMAT_TRES else "res"
			out_path = out_path.path_join("%s.%s" % [src_path.get_file().get_basename(), ext])
		else:
			out_path = out_path.path_join(src_path.get_file())

	_set_busy(true, "Baking %s..." % src_path)
	var started_ms := Time.get_ticks_msec()
	var res := await CSGBakerLib.bake_file(_bake_host, src_path, out_path, opts)
	var elapsed_sec := float(Time.get_ticks_msec() - started_ms) / 1000.0

	_populate_results_table([res])
	_rescan_filesystem()
	if bool(res["ok"]):
		_last_output_path = String(res["output_path"])
		_inspect_btn.disabled = false
		_set_busy(false, "Baked %s in %.2fs -> %s" % [src_path.get_file(), elapsed_sec, _last_output_path])
	else:
		_set_busy(false, "Bake failed: %s" % String(res["message"]))


func _on_bake_folder_pressed() -> void:
	if _busy:
		return
	var src_dir := _source_edit.text.strip_edges()
	var out_dir := _output_edit.text.strip_edges()
	if src_dir.ends_with(".tscn"):
		src_dir = src_dir.get_base_dir()
	if src_dir.is_empty() or not DirAccess.dir_exists_absolute(src_dir):
		_status_label.text = "Source folder does not exist: %s" % src_dir
		return
	if out_dir.is_empty():
		_status_label.text = "Please specify an Output Folder."
		return

	var opts := _collect_options()
	_set_busy(true, "Baking folder %s..." % src_dir)
	var started_ms := Time.get_ticks_msec()
	var summary := await CSGBakerLib.bake_directory(_bake_host, src_dir, out_dir, opts)
	var elapsed_sec := float(Time.get_ticks_msec() - started_ms) / 1000.0
	var results: Array[Dictionary] = summary["results"]

	_populate_results_table(results)
	_rescan_filesystem()

	var total_tris := 0
	for item in results:
		if bool(item.get("ok", false)):
			_last_output_path = String(item.get("output_path", ""))
			total_tris += int((item.get("stats", {}) as Dictionary).get("triangle_count", 0))
	_inspect_btn.disabled = _last_output_path.is_empty()

	if int(summary["total"]) == 0:
		_set_busy(false, "No .tscn scenes found in %s." % src_dir)
	else:
		_set_busy(false, "Baked %d/%d scene(s) (%d triangles total) in %.2fs." % [
			int(summary["succeeded"]),
			int(summary["total"]),
			total_tris,
			elapsed_sec,
		])


func _on_verify_sync_pressed() -> void:
	if _busy:
		return
	var src := _source_edit.text.strip_edges()
	var out := _output_edit.text.strip_edges()
	if src.is_empty() or out.is_empty():
		_status_label.text = "Specify both Source and Output paths to verify sync."
		return

	var opts := _collect_options()
	_set_busy(true, "Verifying sync between %s and %s..." % [src, out])
	var rows: Array[Dictionary] = []
	var failures := 0
	if src.ends_with(".tscn"):
		var target := out if out.ends_with(".tscn") else out.path_join(src.get_file())
		var check := await CSGBakerLib.verify_scene_sync(_bake_host, src, target, opts)
		check["relative_path"] = src.get_file()
		check["output_path"] = target
		rows.append(check)
		if not bool(check["ok"]):
			failures = 1
	else:
		var summary := await CSGBakerLib.verify_directory_sync(_bake_host, src, out, opts)
		rows = summary["results"]
		failures = int(summary["failed"])

	_populate_verify_table(rows)
	if rows.is_empty():
		_set_busy(false, "No .tscn files found to verify in %s." % src)
	elif failures == 0:
		_set_busy(false, "Sync OK: all %d baked scene(s) match their CSG sources." % rows.size())
	else:
		_set_busy(false, "Sync FAILED: %d of %d scene(s) need re-baking." % [failures, rows.size()])


func _populate_results_table(results: Array[Dictionary]) -> void:
	_results_tree.clear()
	var root := _results_tree.create_item()
	for res in results:
		var item := _results_tree.create_item(root)
		var ok := bool(res.get("ok", false))
		var label := String(res.get("relative_path", String(res.get("source_path", "")).get_file()))
		var stats: Dictionary = res.get("stats", {})
		var out_path := String(res.get("output_path", ""))
		item.set_text(0, label)
		item.set_text(1, "OK" if ok else "ERROR")
		item.set_custom_color(1, Color(0.45, 0.9, 0.55) if ok else Color(1.0, 0.45, 0.45))
		item.set_text(2, str(int(res.get("csg_roots_baked", 0))))
		item.set_text(3, str(int(stats.get("surface_count", 0))))
		item.set_text(4, str(int(stats.get("triangle_count", 0))))
		item.set_text(5, out_path if ok else String(res.get("message", "")))
		if ok and not out_path.is_empty():
			item.set_metadata(0, out_path)


func _populate_verify_table(results: Array[Dictionary]) -> void:
	_results_tree.clear()
	var root := _results_tree.create_item()
	for res in results:
		var item := _results_tree.create_item(root)
		var ok := bool(res.get("ok", false))
		var label := String(res.get("relative_path", ""))
		var out_path := String(res.get("output_path", ""))
		item.set_text(0, label)
		item.set_text(1, "IN SYNC" if ok else "STALE")
		item.set_custom_color(1, Color(0.45, 0.9, 0.55) if ok else Color(1.0, 0.72, 0.35))
		item.set_text(2, "-")
		item.set_text(3, "-")
		item.set_text(4, "-")
		item.set_text(5, String(res.get("message", "")))
		if not out_path.is_empty() and ResourceLoader.exists(out_path):
			item.set_metadata(0, out_path)


func _on_result_row_selected() -> void:
	var sel := _results_tree.get_selected()
	if sel != null:
		var path := String(sel.get_metadata(0))
		if not path.is_empty():
			_last_output_path = path
			_inspect_btn.disabled = false


func _on_result_row_activated() -> void:
	_on_result_row_selected()
	_on_inspect_output_pressed()


func _on_inspect_output_pressed() -> void:
	if not Engine.is_editor_hint() or _last_output_path.is_empty():
		return
	if not ResourceLoader.exists(_last_output_path):
		_status_label.text = "Output resource no longer exists: %s" % _last_output_path
		return
	if _last_output_path.ends_with(".tscn"):
		EditorInterface.open_scene_from_path(_last_output_path)
		_status_label.text = "Opened baked scene: %s" % _last_output_path
	else:
		var res := ResourceLoader.load(_last_output_path, "", ResourceLoader.CACHE_MODE_REPLACE)
		if res != null:
			EditorInterface.edit_resource(res)
			_status_label.text = "Inspecting ArrayMesh resource: %s" % _last_output_path


func _on_copy_cli_pressed() -> void:
	var opts := _collect_options()
	var src := _source_edit.text.strip_edges()
	var out := _output_edit.text.strip_edges()
	var parts := PackedStringArray([
		"godot --headless --path . res://addons/csg_baker/cli/csg_bake_runner.tscn --quit-after 600 --",
		"--source=%s" % src,
		"--output=%s" % out,
		"--mode=%s" % String(opts["mode"]),
		"--mesh-format=%s" % String(opts["mesh_format"]),
	])
	if bool(opts["bake_collision"]):
		parts.append("--collision")
	if not bool(opts["preserve_uid"]):
		parts.append("--no-preserve-uid")
	if not bool(opts["recursive"]):
		parts.append("--no-recursive")
	var cmd := " ".join(parts)
	DisplayServer.clipboard_set(cmd)
	_status_label.text = "Copied CLI command to clipboard: %s" % cmd


func _rescan_filesystem() -> void:
	if Engine.is_editor_hint():
		var fs := EditorInterface.get_resource_filesystem()
		if fs != null:
			fs.scan()
