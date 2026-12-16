@tool
extends EditorPlugin
## Godot EditorPlugin entry point for CSG Baker.
##
## Adds a "CSG Baker" bottom panel for interactive baking & inspection, plus
## Project -> Tools menu shortcuts.

const CSGBakerDockScript := preload("res://addons/csg_baker/editor/csg_baker_dock.gd")
const MENU_OPEN_PANEL := "CSG Baker: Open Panel"
const MENU_BAKE_OPEN_SCENE := "CSG Baker: Bake Open Scene"

var _dock: Control
var _panel_button: Button


func _enter_tree() -> void:
	_dock = CSGBakerDockScript.new()
	_panel_button = add_control_to_bottom_panel(_dock, "CSG Baker")
	add_tool_menu_item(MENU_OPEN_PANEL, _on_open_panel_menu)
	add_tool_menu_item(MENU_BAKE_OPEN_SCENE, _on_bake_open_scene_menu)


func _exit_tree() -> void:
	remove_tool_menu_item(MENU_OPEN_PANEL)
	remove_tool_menu_item(MENU_BAKE_OPEN_SCENE)
	if _dock != null and is_instance_valid(_dock):
		remove_control_from_bottom_panel(_dock)
		_dock.queue_free()
		_dock = null
	_panel_button = null


func _on_open_panel_menu() -> void:
	if _dock != null and is_instance_valid(_dock):
		make_bottom_panel_item_visible(_dock)


func _on_bake_open_scene_menu() -> void:
	if _dock != null and is_instance_valid(_dock):
		make_bottom_panel_item_visible(_dock)
		_dock.bake_open_scene_from_menu()
