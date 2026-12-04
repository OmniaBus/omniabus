extends RefCounted
## Test archives for the mod installer: a minimal zip writer that can produce what normal tools
## refuse to (path traversal, symlinks, encryption flags, wrong sizes, …) and real packages
## built from the default bus package.

const DEFAULT_PACKAGE := "res://vehicles/default"

static var _crc_table := PackedInt64Array()


## Writes a zip with stored entries. Each entry: {name, data (PackedByteArray or String),
## optional method, flags, attr (external attributes), made_by, usize / csize (declared sizes),
## extra (PackedByteArray)}.
static func write(path: String, entries: Array) -> void:
	var out := PackedByteArray()
	var central := PackedByteArray()
	for e in entries:
		var data: PackedByteArray = e.data.to_utf8_buffer() if e.data is String else e.data
		var name: PackedByteArray = e.name.to_utf8_buffer() if e.name is String else e.name
		var extra: PackedByteArray = e.get("extra", PackedByteArray())
		var crc := crc32(data)
		var csize: int = e.get("csize", data.size())
		var usize: int = e.get("usize", data.size())
		var offset := out.size()
		out.append_array(_u32(0x04034b50))
		out.append_array(_u16(20))
		out.append_array(_u16(e.get("flags", 0x800)))
		out.append_array(_u16(e.get("method", 0)))
		out.append_array(_u16(0) + _u16(0x21))
		out.append_array(_u32(crc) + _u32(csize) + _u32(usize))
		out.append_array(_u16(name.size()) + _u16(extra.size()))
		out.append_array(name + extra + data)
		central.append_array(_u32(0x02014b50))
		central.append_array(_u16(e.get("made_by", 0x031e)) + _u16(20))
		central.append_array(_u16(e.get("flags", 0x800)) + _u16(e.get("method", 0)))
		central.append_array(_u16(0) + _u16(0x21))
		central.append_array(_u32(crc) + _u32(csize) + _u32(usize))
		central.append_array(_u16(name.size()) + _u16(extra.size()) + _u16(0) + _u16(0) + _u16(0))
		central.append_array(_u32(e.get("attr", 0x81a40000)) + _u32(offset))
		central.append_array(name + extra)
	var cd_offset := out.size()
	out.append_array(central)
	out.append_array(_u32(0x06054b50) + _u16(0) + _u16(0) + _u16(entries.size()) + _u16(entries.size()))
	out.append_array(_u32(central.size()) + _u32(cd_offset) + _u16(0))
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(out)
	f.close()


## Files of the default package with a changed manifest: {relative path: bytes}.
static func package_files(id: String, version: String, deps := {}, game_version := ">=0.1") -> Dictionary:
	var files := {}
	for rel in ["LICENSE", "vehicle.toml", "scripts/doors.lua"]:
		files[rel] = FileAccess.get_file_as_bytes(DEFAULT_PACKAGE.path_join(rel))
	files["package.toml"] = manifest(id, version, deps, game_version).to_utf8_buffer()
	return files


static func manifest(id: String, version: String, deps := {}, game_version := ">=0.1") -> String:
	var lines := [
		'format_version = "0.1"', 'id = "%s"' % id, 'name = "Test bus %s"' % id, 'version = "%s"' % version,
		'type = "vehicle"', 'kind = "bus"', 'license = "CC0-1.0"', 'authors = ["Test"]',
		'description = "Fixture package."', 'definition = "vehicle.toml"', 'game_version = "%s"' % game_version,
		"", "[dependencies]",
	]
	for d in deps:
		lines.append('"%s" = "%s"' % [d, deps[d]])
	return "\n".join(lines) + "\n"


## Writes `files` ({path: bytes}) as a normal (deflated) zip with Godot's ZIPPacker; returns
## {sha256, size, manifest_sha256}.
static func pack(path: String, files: Dictionary) -> Dictionary:
	var zip := ZIPPacker.new()
	zip.open(path)
	var names := files.keys()
	names.sort()
	for n in names:
		zip.start_file(n)
		zip.write_file(files[n])
		zip.close_file()
	zip.close()
	return describe(path, files.get("package.toml", PackedByteArray()))


static func describe(path: String, manifest_bytes: PackedByteArray) -> Dictionary:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(manifest_bytes)
	return { "sha256": ModInstaller.file_sha256(path), "size": FileAccess.get_file_as_bytes(path).size(),
			"manifest_sha256": ctx.finish().hex_encode() }


static func crc32(data: PackedByteArray) -> int:
	if _crc_table.is_empty():
		_crc_table.resize(256)
		for i in 256:
			var c := i
			for k in 8:
				c = (0xedb88320 ^ (c >> 1)) if c & 1 else (c >> 1)
			_crc_table[i] = c
	var crc := 0xffffffff
	for b in data:
		crc = _crc_table[(crc ^ b) & 0xff] ^ (crc >> 8)
	return crc ^ 0xffffffff


static func _u16(v: int) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(2)
	b.encode_u16(0, v)
	return b


static func _u32(v: int) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(4)
	b.encode_u32(0, v)
	return b
