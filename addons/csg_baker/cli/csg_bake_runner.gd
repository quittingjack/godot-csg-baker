extends Node
## Headless / windowed CLI runner for CSG Baker.
##
## Usage:
##   godot --headless --path . res://addons/csg_baker/cli/csg_bake_runner.tscn --quit-after 600 -- \
##     --source=res://demo/csg_sources --output=res://demo/baked --mesh-format=res
##
## Pass `-- --help` for full option details.

const CSGBakerLib := preload("res://addons/csg_baker/core/csg_baker.gd")
const DEFAULT_DEMO_SOURCE := "res://demo/csg_sources"
const DEFAULT_DEMO_OUTPUT := "res://demo/baked"


func _ready() -> void:
	call_deferred("_run")


func _run() -> void:
	var parsed := _parse_args(OS.get_cmdline_user_args())
	if bool(parsed.get("help", false)):
		_print_help()
		get_tree().quit(0)
		return

	if not String(parsed.get("error", "")).is_empty():
		printerr("[CSG Baker] Error: %s" % String(parsed["error"]))
		_print_help()
		get_tree().quit(1)
		return

	var source := String(parsed.get("source", ""))
	var output := String(parsed.get("output", ""))
	var explicit_format := bool(parsed.get("explicit_format", false))

	if source.is_empty() and output.is_empty():
		if DirAccess.dir_exists_absolute(DEFAULT_DEMO_SOURCE):
			source = DEFAULT_DEMO_SOURCE
			output = DEFAULT_DEMO_OUTPUT
			if not explicit_format:
				parsed["mesh_format"] = CSGBakerLib.MESH_FORMAT_RES
			print("[CSG Baker] No --source/--output passed; using demo paths: %s -> %s" % [source, output])
		else:
			printerr("[CSG Baker] Missing required --source and --output arguments.")
			_print_help()
			get_tree().quit(1)
			return
	elif source.is_empty() or output.is_empty():
		printerr("[CSG Baker] Both --source and --output must be specified together.")
		_print_help()
		get_tree().quit(1)
		return

	var options := {
		"mode": String(parsed.get("mode", CSGBakerLib.MODE_SCENE)),
		"mesh_format": String(parsed.get("mesh_format", CSGBakerLib.MESH_FORMAT_EMBEDDED)),
		"external_mesh_subdir": String(parsed.get("mesh_subdir", "meshes")),
		"bake_collision": bool(parsed.get("collision", false)),
		"preserve_uid": bool(parsed.get("preserve_uid", true)),
		"recursive": bool(parsed.get("recursive", true)),
	}
	var verify_mode := bool(parsed.get("verify", false))
	var single_file := String(parsed.get("file", ""))

	var is_source_file := source.ends_with(".tscn")
	var failures := 0

	if verify_mode:
		print("[CSG Baker] Verifying sync: %s <-> %s" % [source, output])
		if is_source_file:
			var res := await CSGBakerLib.verify_scene_sync(self, source, output, options)
			print("[CSG Baker] %s: %s" % ["PASS" if bool(res["ok"]) else "FAIL", String(res["message"])])
			if not bool(res["ok"]):
				failures = 1
		else:
			var summary := await CSGBakerLib.verify_directory_sync(self, source, output, options)
			var results: Array = summary["results"]
			if results.is_empty():
				printerr("[CSG Baker] FAIL: No .tscn files found in %s" % source)
				failures = 1
			for item in results:
				var ok := bool(item["ok"])
				print("[CSG Baker] %s %s: %s" % [
					"PASS" if ok else "FAIL",
					String(item.get("relative_path", "")),
					String(item.get("message", "")),
				])
				if not ok:
					failures += 1
		print("[CSG Baker] VERIFY DONE failures=%d" % failures)
		get_tree().quit(1 if failures > 0 else 0)
		return

	if is_source_file:
		var out_path := output
		if not out_path.ends_with(".tscn") and not out_path.ends_with(".res") and not out_path.ends_with(".tres"):
			var stem := source.get_file().get_basename()
			if String(options["mode"]) == CSGBakerLib.MODE_MESH:
				var ext := "tres" if String(options["mesh_format"]) == CSGBakerLib.MESH_FORMAT_TRES else "res"
				out_path = out_path.path_join("%s.%s" % [stem, ext])
			else:
				out_path = out_path.path_join(source.get_file())
		var res := await CSGBakerLib.bake_file(self, source, out_path, options)
		print("[CSG Baker] %s %s: %s" % [
			"OK" if bool(res["ok"]) else "FAIL",
			source,
			String(res["message"]),
		])
		if not bool(res["ok"]):
			failures = 1
	else:
		var summary := await CSGBakerLib.bake_directory(self, source, output, options, single_file)
		var results: Array = summary["results"]
		if results.is_empty():
			printerr("[CSG Baker] No matching .tscn files found in %s" % source)
			failures = 1
		for item in results:
			var ok := bool(item["ok"])
			print("[CSG Baker] %s %s: %s" % [
				"OK" if ok else "FAIL",
				String(item.get("relative_path", "")),
				String(item.get("message", "")),
			])
			if not ok:
				failures += 1

	print("[CSG Baker] DONE failures=%d" % failures)
	get_tree().quit(1 if failures > 0 else 0)


func _parse_args(raw_args: PackedStringArray) -> Dictionary:
	var out := {
		"help": false,
		"error": "",
		"source": "",
		"output": "",
		"file": "",
		"mode": CSGBakerLib.MODE_SCENE,
		"mesh_format": CSGBakerLib.MESH_FORMAT_EMBEDDED,
		"explicit_format": false,
		"mesh_subdir": "meshes",
		"collision": false,
		"preserve_uid": true,
		"recursive": true,
		"verify": false,
	}
	var i := 0
	while i < raw_args.size():
		var arg := raw_args[i]
		if arg == "--help" or arg == "-h":
			out["help"] = true
			return out
		elif arg == "--collision":
			out["collision"] = true
		elif arg == "--no-preserve-uid":
			out["preserve_uid"] = false
		elif arg == "--no-recursive":
			out["recursive"] = false
		elif arg == "--verify":
			out["verify"] = true
		elif arg.begins_with("--"):
			var key := ""
			var value := ""
			if arg.contains("="):
				var parts := arg.trim_prefix("--").split("=", true, 1)
				key = parts[0]
				value = parts[1]
			elif i + 1 < raw_args.size():
				key = arg.trim_prefix("--")
				i += 1
				value = raw_args[i]
			else:
				out["error"] = "Flag '%s' requires a value." % arg
				return out

			match key:
				"source", "csg-source":
					out["source"] = value
				"output", "csg-output":
					out["output"] = value
				"file", "csg-file":
					out["file"] = value
				"mode":
					if value != CSGBakerLib.MODE_SCENE and value != CSGBakerLib.MODE_MESH:
						out["error"] = "Invalid --mode '%s' (expected 'scene' or 'mesh')." % value
						return out
					out["mode"] = value
				"mesh-format":
					if value != CSGBakerLib.MESH_FORMAT_EMBEDDED and value != CSGBakerLib.MESH_FORMAT_RES and value != CSGBakerLib.MESH_FORMAT_TRES:
						out["error"] = "Invalid --mesh-format '%s' (expected 'embedded', 'res', or 'tres')." % value
						return out
					out["mesh_format"] = value
					out["explicit_format"] = true
				"mesh-subdir":
					out["mesh_subdir"] = value
				_:
					out["error"] = "Unknown flag '--%s'." % key
					return out
		else:
			out["error"] = "Unexpected positional argument '%s'." % arg
			return out
		i += 1

	if String(out["mode"]) == CSGBakerLib.MODE_MESH and not bool(out["explicit_format"]):
		out["mesh_format"] = CSGBakerLib.MESH_FORMAT_RES
	return out


func _print_help() -> void:
	print("""CSG Baker CLI Runner
====================
Bakes CSGShape3D scenes into static MeshInstance3D scenes and/or standalone ArrayMesh resources.

Usage:
  godot --headless --path . res://addons/csg_baker/cli/csg_bake_runner.tscn --quit-after 600 -- [OPTIONS]

Options:
  --source=<path>          Source .tscn file or directory of CSG scenes (res://...)
  --output=<path>          Output .tscn/.res/.tres file or target directory (res://...)
  --file=<relative_path>   Bake only one relative .tscn file inside --source directory
  --mode=scene|mesh        'scene' (default): bake .tscn with MeshInstance3D nodes
                           'mesh': extract standalone ArrayMesh (.res or .tres) directly
  --mesh-format=<fmt>      'embedded' (default in scene mode), 'res' (binary ArrayMesh),
                           or 'tres' (text ArrayMesh)
  --mesh-subdir=<name>     Subfolder under output directory for external meshes (default: meshes)
  --collision              Bake StaticBody3D + CollisionShape3D for CSG roots with use_collision=true
  --no-preserve-uid        Do not preserve existing ResourceUID when overwriting target files
  --no-recursive           Only scan top-level .tscn files in --source directory
  --verify                 Check that baked scenes match fresh CSG bakes (exits 1 if out of sync)
  --help, -h               Show this help text and exit

Examples:
  # Bake an entire folder of CSG scenes with external .res ArrayMesh files:
  godot --headless --path . res://addons/csg_baker/cli/csg_bake_runner.tscn --quit-after 600 -- \\
    --source=res://demo/csg_sources --output=res://demo/baked --mesh-format=res

  # Bake a single CSG prop directly to a standalone .tres ArrayMesh:
  godot --headless --path . res://addons/csg_baker/cli/csg_bake_runner.tscn --quit-after 600 -- \\
    --source=res://demo/csg_sources/wooden_crate.tscn --output=res://demo/baked/wooden_crate.tres --mode=mesh --mesh-format=tres

  # Verify baked scenes are up to date in CI:
  godot --headless --path . res://addons/csg_baker/cli/csg_bake_runner.tscn --quit-after 600 -- \\
    --source=res://demo/csg_sources --output=res://demo/baked --verify
""")
