extends "res://tests/framework/test_case.gd"
## PackageArchive (mods/package_archive.gd): the archive safety rules of ADR 0015 section 1 —
## path traversal, symlinks, encryption, compression methods, zip bombs, file types, executables.

const Zip := preload("res://tests/framework/zip_fixture.gd")
const DIR := "user://archive-test"

var _n := 0


func before_each() -> void:
	PackageArchive.remove_tree(ProjectSettings.globalize_path(DIR))
	DirAccess.make_dir_recursive_absolute(DIR)


func after_each() -> void:
	PackageArchive.remove_tree(ProjectSettings.globalize_path(DIR))


func _zip(entries: Array) -> String:
	_n += 1
	var path := DIR.path_join("t%d.zip" % _n)
	Zip.write(path, entries)
	return path


func _manifest() -> Dictionary:
	return { "name": "package.toml", "data": "id = \"a.b\"\n" }


func _error(entries: Array) -> String:
	return PackageArchive.inspect(_zip(entries)).error


func test_valid_archive_unpacks() -> void:
	var path := _zip([_manifest(), { "name": "scripts/doors.lua", "data": "-- hi\n" },
			{ "name": "scripts/", "data": "", "attr": 0x41ed0000 }, { "name": "LICENSE", "data": "CC0" }])
	var info := PackageArchive.inspect(path)
	assert_eq(info.error, "")
	assert_eq(info.files.size(), 3)
	var target := DIR.path_join("out")
	assert_eq(PackageArchive.unpack(path, target), "")
	assert_eq(FileAccess.get_file_as_string(target.path_join("scripts/doors.lua")), "-- hi\n")
	assert_true(PackageArchive.unpack(path, target).contains("already exists"), "never unpacks over a directory")


func test_real_deflated_package_unpacks() -> void:
	var path := DIR.path_join("real.zip")
	Zip.pack(path, Zip.package_files("test.real", "1.0.0"))
	var target := DIR.path_join("real")
	assert_eq(PackageArchive.unpack(path, target), "")
	assert_eq(BusPackage.new().load(ProjectSettings.globalize_path(target)), OK)


func test_unsafe_names_are_refused() -> void:
	for name in ["../evil.toml", "a/../../evil.toml", "/etc/evil.toml", "a\\b.toml", "c:evil.toml",
			"a/./b.toml", "a//b.toml", "CON.txt", "lpt1.md", "x.toml ", "x.", "a|b.txt", "a?.txt",
			"bad\u0001.txt", "bidi" + char(0x202e) + "gnp.lua"]:
		assert_true(not _error([_manifest(), { "name": name, "data": "x" }]).is_empty(), "refused: %s" % name.c_escape())


func test_long_name_is_refused() -> void:
	assert_true(_error([_manifest(), { "name": "a".repeat(300) + ".txt", "data": "x" }]).contains("longer"))


func test_symlink_is_refused() -> void:
	var err := _error([_manifest(), { "name": "link.txt", "data": "/etc/passwd", "attr": 0xa1ff0000 }])
	assert_true(err.contains("regular files"), err)


func test_symlink_bits_count_for_every_host_system() -> void:
	var err := _error([_manifest(), { "name": "link.txt", "data": "/etc", "attr": 0xa1ff0000, "made_by": 0x0014 }])
	assert_true(err.contains("regular files"), err)


func test_encrypted_entry_is_refused() -> void:
	assert_true(_error([_manifest(), { "name": "a.txt", "data": "x", "flags": 0x801 }]).contains("encrypted"))


func test_other_compression_is_refused() -> void:
	assert_true(_error([_manifest(), { "name": "a.txt", "data": "x", "method": 12 }]).contains("stored or deflated"))


func test_forbidden_file_types() -> void:
	for name in ["evil.gd", "scene.tscn", "res.tres", "pack.pck", "lib.so", "run.exe", "nested.zip", "x.gltf", "LICENSES/sub/x", "LICENSES/x.tscn", "LICENSES/x.so", "LICENSES/x.gd"]:
		assert_true(_error([_manifest(), { "name": name, "data": "x" }]).contains("not allowed"), name)


func test_licence_and_readme_names_are_allowed() -> void:
	assert_eq(_error([_manifest(), { "name": "LICENSE-CC-BY-SA-4.0", "data": "x" }, { "name": "README", "data": "x" }]), "")


func test_declared_compression_ratio_is_refused() -> void:
	var err := _error([_manifest(), { "name": "big.png", "data": "x", "usize": 2 * 1024 * 1024, "csize": 100 }])
	assert_true(err.contains("compression ratio"), err)


func test_real_zip_bomb_is_refused() -> void:
	var zeros := PackedByteArray()
	zeros.resize(4 * 1024 * 1024)
	var path := DIR.path_join("bomb.zip")
	Zip.pack(path, { "package.toml": "x".to_utf8_buffer(), "bomb.png": zeros })
	var err: String = PackageArchive.inspect(path).error
	assert_true(err.contains("compression ratio"), err)
	assert_true(PackageArchive.unpack(path, DIR.path_join("bomb")).contains("compression ratio"))
	assert_false(DirAccess.dir_exists_absolute(DIR.path_join("bomb")), "nothing unpacked")


func test_oversized_file_is_refused() -> void:
	var err := _error([_manifest(), { "name": "big.png", "data": "x", "usize": PackageArchive.MAX_FILE + 1,
			"csize": PackageArchive.MAX_FILE }])
	assert_true(err.contains("limit"), err)


func test_case_collisions_are_refused() -> void:
	assert_true(_error([_manifest(), { "name": "a.txt", "data": "x" }, { "name": "A.TXT", "data": "y" }]).contains("case-insensitive"))
	assert_true(_error([_manifest(), { "name": "a.txt", "data": "x" }, { "name": "A.txt/b.txt", "data": "y" }]).contains("same name"))


func test_package_toml_is_required() -> void:
	assert_true(_error([{ "name": "x.txt", "data": "x" }]).contains("package.toml"))
	assert_true(_error([{ "name": "sub/package.toml", "data": "x" }]).contains("package.toml"))


func test_not_a_zip() -> void:
	var path := DIR.path_join("junk.zip")
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string("this is not an archive at all, just text")
	f.close()
	assert_true(PackageArchive.inspect(path).error.contains("not a zip"))


func test_name_must_be_utf8_with_flag() -> void:
	var latin := PackedByteArray([0x66, 0xfc, 0x2e, 0x74, 0x78, 0x74])  # "fü.txt" in Latin-1
	assert_true(_error([_manifest(), { "name": latin, "data": "x" }]).contains("UTF-8"))
	assert_true(_error([_manifest(), { "name": "f" + char(0xfc) + ".txt", "data": "x", "flags": 0 }]).contains("UTF-8"))
	assert_true(_error([_manifest(), { "name": "f" + char(0xfc) + ".txt", "data": "x" }]).contains("ASCII"),
			"valid UTF-8, but not a portable name")


func test_unicode_path_extra_is_refused() -> void:
	var extra := PackedByteArray([0x75, 0x70, 0x01, 0x00, 0x01])
	assert_true(_error([_manifest(), { "name": "a.txt", "data": "x", "extra": extra }]).contains("Unicode path"))


func test_executable_content_is_refused_and_nothing_stays() -> void:
	var elf := PackedByteArray([0x7f, 0x45, 0x4c, 0x46, 2, 1, 1, 0])
	var path := _zip([_manifest(), { "name": "model.glb", "data": elf }])
	assert_eq(PackageArchive.inspect(path).error, "", "the type check passes: only the content gives it away")
	var target := DIR.path_join("elf")
	assert_true(PackageArchive.unpack(path, target).contains("ELF"))
	assert_false(DirAccess.dir_exists_absolute(target), "the partly unpacked directory is removed")
	for magic in [[0x1b, 0x4c, 0x75, 0x61], [0x50, 0x4b, 0x03, 0x04], [0x23, 0x21], [0x47, 0x44, 0x50, 0x43]]:
		path = _zip([_manifest(), { "name": "x.lua", "data": PackedByteArray(magic + [0, 0]) }])
		assert_false(PackageArchive.unpack(path, DIR.path_join("m")).is_empty(), str(magic))


func test_remove_tree_does_not_follow_links() -> void:
	var outside := ProjectSettings.globalize_path(DIR.path_join("outside"))
	DirAccess.make_dir_recursive_absolute(outside)
	FileAccess.open(outside.path_join("keep.txt"), FileAccess.WRITE).store_string("keep")
	var tree_dir := ProjectSettings.globalize_path(DIR.path_join("tree"))
	DirAccess.make_dir_recursive_absolute(tree_dir)
	if DirAccess.open(tree_dir).create_link(outside, tree_dir.path_join("link")) != OK:
		return  # no symlinks on this platform
	assert_eq(PackageArchive.remove_tree(tree_dir), OK)
	assert_false(DirAccess.dir_exists_absolute(tree_dir))
	assert_true(FileAccess.file_exists(outside.path_join("keep.txt")), "the link target is untouched")


func test_licenses_directory() -> void:
	assert_eq(_error([_manifest(), { "name": "LICENSES/CC0-1.0", "data": "x" }, { "name": "LICENSES/MIT.txt", "data": "x" }]), "")


func test_archive_comment_and_zip64_records_are_refused() -> void:
	var path := _zip([_manifest()])
	var bytes := FileAccess.get_file_as_bytes(path)
	# A comment that hides a second end record: minizip would read that one.
	bytes.encode_u16(bytes.size() - 2, 22)
	var fake := bytes.slice(bytes.size() - 22)
	bytes.append_array(fake)
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(bytes)
	f.close()
	assert_true(PackageArchive.inspect(path).error.contains("comment"))
	var z64 := _zip([_manifest()])
	bytes = FileAccess.get_file_as_bytes(z64)
	var locator := PackedByteArray()
	locator.resize(20)
	locator.encode_u32(0, 0x07064b50)
	var eocd := bytes.slice(bytes.size() - 22)
	bytes = bytes.slice(0, bytes.size() - 22) + locator + eocd
	f = FileAccess.open(z64, FileAccess.WRITE)
	f.store_buffer(bytes)
	f.close()
	assert_true(PackageArchive.inspect(z64).error.contains("ZIP64"))


func test_names_that_collide_after_folding() -> void:
	# Non-ASCII names are refused outright: Unicode folding differs between file systems.
	assert_true(_error([_manifest(), { "name": "stra" + char(0xdf) + "e.txt", "data": "x" }, { "name": "STRASSE.txt", "data": "y" }]).contains("ASCII"))
	assert_true(_error([_manifest(), { "name": "a" + char(0x308) + ".txt", "data": "x" }]).contains("ASCII"))
	assert_true(_error([_manifest(), { "name": "scripts/door.lua", "data": "x" }, { "name": char(0x17f) + "cripts/door.lua", "data": "y" }]).contains("ASCII"))


func test_remove_tree_unlinks_a_linked_root() -> void:
	var outside := ProjectSettings.globalize_path(DIR.path_join("target"))
	DirAccess.make_dir_recursive_absolute(outside)
	FileAccess.open(outside.path_join("keep.txt"), FileAccess.WRITE).store_string("keep")
	var link := ProjectSettings.globalize_path(DIR.path_join("rootlink"))
	if DirAccess.open(ProjectSettings.globalize_path(DIR)).create_link(outside, link) != OK:
		return
	assert_eq(PackageArchive.remove_tree(link), OK)
	assert_false(DirAccess.dir_exists_absolute(link))
	assert_true(FileAccess.file_exists(outside.path_join("keep.txt")), "the link target is untouched")


func test_gap_before_the_end_record_is_refused() -> void:
	var path := _zip([_manifest()])
	var bytes := FileAccess.get_file_as_bytes(path)
	var eocd := bytes.slice(bytes.size() - 22)
	bytes = bytes.slice(0, bytes.size() - 22) + PackedByteArray([0, 0, 0, 0]) + eocd
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(bytes)
	f.close()
	assert_true(PackageArchive.inspect(path).error.contains("gap"))


func test_local_header_must_match_the_directory() -> void:
	var path := _zip([_manifest(), { "name": "a.txt", "data": "hello" }])
	var bytes := FileAccess.get_file_as_bytes(path)
	# Change the method in the first local header only (central directory says stored).
	bytes.encode_u16(8, 8)
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(bytes)
	f.close()
	assert_eq(PackageArchive.inspect(path).error, "")
	assert_true(PackageArchive.unpack(path, DIR.path_join("lh")).contains("local header"))


## The shared vectors (tests/fixtures/archives/vectors.json): tools/fetch_official_packages.py
## runs the same cases, so the two implementations cannot drift apart.
func test_shared_vectors() -> void:
	var path := ProjectSettings.globalize_path("res://").path_join("../tests/fixtures/archives/vectors.json").simplify_path()
	var doc: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	assert_true(doc.cases.size() > 40, "vectors loaded")
	for c in doc.cases:
		var entries := []
		for v in c.entries:
			var entry: Dictionary = v.duplicate()
			if v.has("name_hex"):
				entry.name = v.name_hex.hex_decode()
			entry.data = v.data_hex.hex_decode() if v.has("data_hex") else v.get("data", "").to_utf8_buffer()
			if v.has("extra_hex"):
				entry.extra = v.extra_hex.hex_decode()
			for key in ["flags", "method", "attr", "made_by", "usize", "csize"]:
				if v.has(key):
					entry[key] = int(v[key])
			entries.append(entry)
		_n += 1
		var zip := DIR.path_join("v%d.zip" % _n)
		Zip.write(zip, entries)
		if c.has("mutate"):
			_mutate(zip, c.mutate)
		var problem := PackageArchive.unpack(zip, DIR.path_join("v%d" % _n))
		if c.expect == "ok":
			assert_eq(problem, "", c.case)
		else:
			var re := RegEx.create_from_string("(?i)" + c.error)
			assert_true(re.search(problem) != null, "%s: %s does not match /%s/" % [c.case, problem, c.error])


static func _mutate(path: String, how: String) -> void:
	var bytes := FileAccess.get_file_as_bytes(path)
	var eocd := bytes.slice(bytes.size() - 22)
	var body := bytes.slice(0, bytes.size() - 22)
	match how:
		"comment":
			eocd.encode_u16(20, 4)
			bytes = body + eocd + "note".to_ascii_buffer()
		"count":
			var n := eocd.decode_u16(10) - 1
			eocd.encode_u16(8, n)
			eocd.encode_u16(10, n)
			bytes = body + eocd
		"disk":
			eocd.encode_u16(4, 1)
			bytes = body + eocd
		"gap":
			bytes = body + PackedByteArray([0, 0, 0, 0]) + eocd
		"local_method":
			bytes.encode_u16(8, 8)
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(bytes)
	f.close()
