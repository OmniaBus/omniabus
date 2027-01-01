extends SceneTree
## Writes the licence of Godot and of everything built into it (run with the pinned editor, which
## has the same parts as the export templates):
##   godot --headless --path game --script <this file> -- <output file>


func _initialize() -> void:
	var out := FileAccess.open(OS.get_cmdline_user_args()[0], FileAccess.WRITE)
	out.store_string("Godot Engine %s\n\n%s\n\n" % [Engine.get_version_info().string, Engine.get_license_text()])
	out.store_string("=== Third-party parts of the engine ===\n\n")
	for part in Engine.get_copyright_info():
		for p in part.parts:
			out.store_string("%s\n  Files: %s\n  Copyright: %s\n  Licence: %s\n\n" % [part.name, ", ".join(p.files),
					"\n             ".join(p.copyright), p.license])
	var texts := Engine.get_license_info()
	for id in texts:
		out.store_string("=== Licence %s ===\n\n%s\n\n" % [id, texts[id]])
	out.close()
	print("engine licences: OK")
	quit()
