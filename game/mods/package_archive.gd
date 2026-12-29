class_name PackageArchive
## Safety checks and unpacking of package archives (ADR 0015, section 1). The game repeats the
## checks of tools/package_archive.py and of the mod index (tools/mod-index-template/
## tools/omnia_index.py, policy/limits.toml): it does not trust that CI ran. Keep them in step.
##
## Godot's ZIPReader exposes neither flags, compression methods, file attributes nor compressed
## sizes, so the central directory is parsed here; ZIPReader only inflates entries that passed,
## and never more than the size the central directory declares.

const MAX_ARCHIVE := 256 * 1024 * 1024
const MAX_UNPACKED := 512 * 1024 * 1024
const MAX_FILE := 256 * 1024 * 1024
const MAX_FILES := 2000  # = tools/package_archive.py and the index policy (contract/mod-index v1.2)
const MAX_RATIO := 200  # uncompressed / compressed per file above 1 MiB (zip bombs)
const MAX_MANIFEST := 64 * 1024
const MAX_NAME_BYTES := 256
## File types the game loads (tools/package_archive.py; the index policy follows it).
const ALLOWED_SUFFIXES: Array[String] = [".toml", ".lua", ".glb", ".png", ".jpg", ".jpeg", ".webp",
		".wav", ".md", ".txt"]
## Sound formats people may try: refused with a hint. Only WAV is read, by our own reader (ADR 0013).
const FOREIGN_SOUNDS: Array[String] = ["ogg", "oga", "opus", "mp3", "flac", "aif", "aiff", "m4a", "aac", "wma"]
const ONLY_WAV := "file type not allowed: sounds must be WAV, export as WAV"
## Text files without extension (licence, readme, …), as tools/package_archive.py.
const TEXT_NAME := "^(?i)(LICENSE|LICENCE|COPYING|CREDITS|README|NOTICE|AUTHORS)([.-][A-Za-z0-9.-]+)?$"
## Licence texts in a top-level LICENSES/ directory (ADR 0015: LICENSES/CC0-1.0, LICENSES/MIT.txt).
const LICENSES_DIR_NAME := "^LICENSES/[A-Za-z0-9+-]+(\\.[A-Za-z0-9+-]+)*$"
## Allowed suffixes of LICENSES/ texts besides none: .txt, .md or an SPDX version (".0").
const LICENSES_SUFFIX := "^(txt|md|[0-9]+)$"
## Executables, nested archives and Lua bytecode (omnia_index.py FORBIDDEN_MAGIC).
const FORBIDDEN_MAGIC := [
	[[0x7f, 0x45, 0x4c, 0x46], "ELF executable"],
	[[0x4d, 0x5a], "Windows executable"],
	[[0xfe, 0xed, 0xfa, 0xce], "Mach-O executable"],
	[[0xfe, 0xed, 0xfa, 0xcf], "Mach-O executable"],
	[[0xce, 0xfa, 0xed, 0xfe], "Mach-O executable"],
	[[0xcf, 0xfa, 0xed, 0xfe], "Mach-O executable"],
	[[0xca, 0xfe, 0xba, 0xbe], "Mach-O universal binary"],
	[[0x23, 0x21], "script with an interpreter line"],
	[[0x1b, 0x4c, 0x75, 0x61], "Lua bytecode"],
	[[0x47, 0x44, 0x50, 0x43], "Godot pack"],
	[[0x50, 0x4b, 0x03, 0x04], "nested zip archive"],
	[[0x1f, 0x8b], "gzip archive"],
	[[0x37, 0x7a, 0xbc, 0xaf], "7-Zip archive"],
	[[0x52, 0x61, 0x72, 0x21], "RAR archive"],
]

const _EOCD_SIG := 0x06054b50
const _CDIR_SIG := 0x02014b50
const _EOCD_SIZE := 22
const _ZIP64_LOCATOR_SIG := 0x07064b50
const _S_IFMT := 0xf000
const _S_IFREG := 0x8000
const _S_IFDIR := 0x4000
const _WINDOWS_RESERVED := "^(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9]|CONIN\\$|CONOUT\\$)$"
## Allowed characters of one path segment (tools/package_archive.py PORTABLE_SEGMENT).
const PORTABLE_SEGMENT := "^[A-Za-z0-9._+-][A-Za-z0-9._+ -]*$"

static var _text_re: RegEx
static var _reserved_re: RegEx
static var _licenses_re: RegEx
static var _portable_re: RegEx


## Checks every entry of the archive at `path` without unpacking anything.
## Returns {"files": [{name, size}], "error": ""}; on a problem "error" names the entry.
static func inspect(path: String) -> Dictionary:
	var out := { "files": [], "error": "" }
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		out.error = "cannot open the archive (%s)" % error_string(FileAccess.get_open_error())
		return out
	var length := f.get_length()
	if length > MAX_ARCHIVE:
		out.error = "the archive is larger than %d bytes" % MAX_ARCHIVE
		return out
	var dir := _central_directory(f, length)
	if dir.has("error"):
		out.error = dir.error
		return out
	var data: PackedByteArray = dir.data
	var pos := 0
	var seen := {}  # case-folded name -> name
	var dir_keys := {}  # case-folded parent directories of files
	var total := 0
	for i in dir.count:
		if pos + 46 > data.size() or data.decode_u32(pos) != _CDIR_SIG:
			out.error = "damaged central directory"
			return out
		var made_by := data.decode_u16(pos + 4)
		var flags := data.decode_u16(pos + 8)
		var method := data.decode_u16(pos + 10)
		var csize := data.decode_u32(pos + 20)
		var usize := data.decode_u32(pos + 24)
		var nlen := data.decode_u16(pos + 28)
		var xlen := data.decode_u16(pos + 30)
		var clen := data.decode_u16(pos + 32)
		var attr := data.decode_u32(pos + 38)
		var local_offset := data.decode_u32(pos + 42)
		var end := pos + 46 + nlen + xlen + clen
		if end > data.size():
			out.error = "damaged central directory"
			return out
		var raw := data.slice(pos + 46, pos + 46 + nlen)
		var extra := data.slice(pos + 46 + nlen, pos + 46 + nlen + xlen)
		pos = end
		var name := raw.get_string_from_utf8()
		if name.to_utf8_buffer() != raw or (flags & 0x800 == 0 and not _ascii(raw)):
			out.error = "entry %d: the name must be UTF-8 (general purpose flag 11)" % i
			return out
		if _unicode_path_extra(extra):
			out.error = "%s: the name differs from its Unicode path record" % name
			return out
		var is_dir := name.ends_with("/")
		var problem := path_problem(name.trim_suffix("/") if is_dir else name)
		if not problem.is_empty():
			out.error = "%s: %s" % [ModText.plain(name), problem]
			return out
		var mode := (attr >> 16) & 0xffff if made_by >> 8 == 3 else 0
		if is_dir:
			if mode & _S_IFMT not in [0, _S_IFDIR]:
				out.error = "%s: not a directory" % name
				return out
			continue
		if _has_combining_mark(name):
			out.error = "%s: decomposed characters (combining marks) are not allowed in names" % name
			return out
		# Case-insensitive file systems (NTFS, APFS) also fold ß to ss.
		var key := name.to_lower().replace("ß", "ss")
		if seen.has(key):
			out.error = "%s: collides with %s on case-insensitive file systems" % [name, seen[key]]
			return out
		var parents := []
		var parts := key.split("/")
		for n in range(1, parts.size()):
			parents.append("/".join(parts.slice(0, n)))
		if dir_keys.has(key) or parents.any(func(p): return seen.has(p)):
			out.error = "%s: a file and a directory have the same name" % name
			return out
		seen[key] = name
		for p in parents:
			dir_keys[p] = true
		# Unix mode bits are honoured by unzip tools whatever the host system claims.
		var unix_mode := (attr >> 16) & 0xffff
		if unix_mode & _S_IFMT not in [0, _S_IFREG]:
			out.error = "%s: only regular files are allowed (no symlinks, devices, …)" % name
			return out
		if flags & 0x1:
			out.error = "%s: encrypted entries are not allowed" % name
			return out
		if method != 0 and method != 8:
			out.error = "%s: only stored or deflated entries are allowed" % name
			return out
		if csize == 0xffffffff or usize == 0xffffffff:
			out.error = "%s: ZIP64 entries are not allowed" % name
			return out
		if usize > MAX_FILE:
			out.error = "%s: %d bytes, limit %d" % [name, usize, MAX_FILE]
			return out
		if usize > 1024 * 1024 and usize > MAX_RATIO * maxi(csize, 1):
			out.error = "%s: compression ratio above %d (zip bomb?)" % [name, MAX_RATIO]
			return out
		if not allowed_file(name):
			out.error = "%s: %s" % [name, ONLY_WAV if is_foreign_sound(name) else "file type not allowed in packages"]
			return out
		total += usize
		out.files.append({ "name": name, "size": usize, "csize": csize, "method": method,
				"offset": local_offset })
	if pos != data.size():
		out.error = "damaged central directory (entry count does not match its size)"
		return out
	if total > MAX_UNPACKED:
		out.error = "unpacks to more than %d bytes" % MAX_UNPACKED
		return out
	if not out.files.any(func(e): return e.name == "package.toml"):
		out.error = "no package.toml at the archive root"
		return out
	for e in out.files:
		if e.name == "package.toml" and e.size > MAX_MANIFEST:
			out.error = "package.toml: larger than %d bytes" % MAX_MANIFEST
	return out


## Checks the archive and unpacks it into `target` (created; must not exist yet). On an error
## the partly written `target` is removed. Returns "" or the error.
static func unpack(path: String, target: String) -> String:
	var checked := inspect(path)
	if not checked.error.is_empty():
		return checked.error
	if DirAccess.dir_exists_absolute(target) or FileAccess.file_exists(target):
		return "%s: already exists" % target
	var err := DirAccess.make_dir_recursive_absolute(target)
	if err != OK:
		return "cannot create %s (%s)" % [target, error_string(err)]
	var problem := _extract(path, checked.files, target)
	if not problem.is_empty():
		remove_tree(target)
	return problem


static func _extract(path: String, files: Array, target: String) -> String:
	var problem := _check_local_headers(path, files)
	if not problem.is_empty():
		return problem
	var zip := ZIPReader.new()
	if zip.open(path) != OK:
		return "cannot open the archive"
	for e in files:
		var bytes := zip.read_file(e.name)
		if bytes.size() != e.size:
			zip.close()
			return "%s: damaged entry (size differs from the directory)" % e.name
		for m in FORBIDDEN_MAGIC:
			if _starts_with(bytes, m[0]):
				zip.close()
				return "%s: %s not allowed in packages" % [e.name, m[1]]
		var out_path: String = target.path_join(e.name)
		var err := DirAccess.make_dir_recursive_absolute(out_path.get_base_dir())
		if err != OK:
			zip.close()
			return "cannot create %s (%s)" % [out_path.get_base_dir(), error_string(err)]
		var f := FileAccess.open(out_path, FileAccess.WRITE)
		if f == null:
			zip.close()
			return "cannot write %s (%s)" % [out_path, error_string(FileAccess.get_open_error())]
		f.store_buffer(bytes)
		f.close()
	zip.close()
	return ""


## Problem with a package-relative path, or "" (omnia_index.py _path_ok).
static func path_problem(name: String) -> String:
	if name.is_empty() or name.to_utf8_buffer().size() > MAX_NAME_BYTES:
		return "empty or longer than %d bytes" % MAX_NAME_BYTES
	if name.begins_with("/") or "\\" in name or ":" in name or char(0) in name:
		return "must be relative with '/' separators, no '\\', ':' or NUL"
	var parts := name.split("/")
	for part in parts:
		if part in ["", ".", ".."]:
			return "no empty, '.' or '..' segments"
	if ModText.has_control(name):
		return "no control or format characters"
	# Portable names only: Unicode case folding and normalisation differ between file systems
	# (APFS, NTFS), so two names that differ here could be one file there.
	if _portable_re == null:
		_portable_re = RegEx.create_from_string(PORTABLE_SEGMENT)
	for part in parts:
		if _portable_re.search(part) == null:
			return "only ASCII letters, digits, space and . _ - + in names"
	for part in parts:
		if part.ends_with(" ") or part.ends_with("."):
			return "no segment may end in a space or '.' (Windows)"
	for part in parts:
		if RegEx.create_from_string("~[0-9]").search(part) != null:
			return "no Windows short-name aliases (~1)"
	for ch in "<>\"|?*":
		if ch in name:
			return "no characters Windows refuses (< > \" | ? *)"
	if _reserved_re == null:
		_reserved_re = RegEx.create_from_string(_WINDOWS_RESERVED)
	for part in parts:
		# Windows ignores trailing spaces of the stem: "PRN .txt" is the printer too.
		if _reserved_re.search(part.get_slice(".", 0).strip_edges(false, true).to_upper()) != null:
			return "reserved Windows file name"
	return ""


static func is_foreign_sound(name: String) -> bool:
	return name.get_extension().to_lower() in FOREIGN_SOUNDS


static func allowed_file(name: String) -> bool:
	if _licenses_re == null:
		_licenses_re = RegEx.create_from_string(LICENSES_DIR_NAME)
	if _licenses_re.search(name) != null:
		var ext := name.get_file().get_extension().to_lower()
		if ext.is_empty() or RegEx.create_from_string(LICENSES_SUFFIX).search(ext) != null:
			return true
	var base := name.get_file()
	var ext := base.get_extension().to_lower()
	if not ext.is_empty() and ("." + ext) in ALLOWED_SUFFIXES:
		return true
	if _text_re == null:
		_text_re = RegEx.create_from_string(TEXT_NAME)
	return _text_re.search(base) != null


## Deletes a directory tree. Symbolic links are removed, never followed (also at the root).
static func remove_tree(path: String) -> Error:
	path = path.trim_suffix("/")
	var parent := DirAccess.open(path.get_base_dir())
	if parent != null and parent.is_link(path.get_file()):
		return parent.remove(path.get_file())
	var d := DirAccess.open(path)
	if d == null:
		return OK if not DirAccess.dir_exists_absolute(path) else ERR_CANT_OPEN
	d.include_hidden = true
	for sub in d.get_directories():
		var err := d.remove(sub) if d.is_link(sub) else remove_tree(path.path_join(sub))
		if err != OK:
			return err
	for file in d.get_files():
		var err := d.remove(file)
		if err != OK:
			return err
	return DirAccess.remove_absolute(path)


static func _central_directory(f: FileAccess, length: int) -> Dictionary:
	if length < _EOCD_SIZE:
		return { "error": "not a zip archive" }
	# The end record must close the file with an empty comment: minizip (ZIPReader) takes the last
	# end signature it finds and prefers ZIP64 records, so a comment or ZIP64 data could make it
	# read another central directory than the one checked here.
	var tail_len := mini(length, _EOCD_SIZE + 20)
	f.seek(length - tail_len)
	var tail := f.get_buffer(tail_len)
	var at := tail_len - _EOCD_SIZE
	if tail.decode_u32(at) != _EOCD_SIG:
		return { "error": "not a zip archive (or an archive comment, which packages must not have)" }
	if tail.decode_u16(at + 20) != 0:
		return { "error": "archive comments are not allowed" }
	if at >= 20 and tail.decode_u32(at - 20) == _ZIP64_LOCATOR_SIG:
		return { "error": "ZIP64 archives are not supported" }
	var disk := tail.decode_u16(at + 4)
	var cd_disk := tail.decode_u16(at + 6)
	var count_here := tail.decode_u16(at + 8)
	var count := tail.decode_u16(at + 10)
	var cd_size := tail.decode_u32(at + 12)
	var cd_offset := tail.decode_u32(at + 16)
	if disk != 0 or cd_disk != 0 or count_here != count:
		return { "error": "multi-part archives are not supported" }
	if count == 0xffff or cd_size == 0xffffffff or cd_offset == 0xffffffff:
		return { "error": "ZIP64 archives are not supported" }
	if count > MAX_FILES:
		return { "error": "%d entries, limit %d" % [count, MAX_FILES] }
	var eocd_pos := length - _EOCD_SIZE
	if cd_offset + cd_size != eocd_pos:
		return { "error": "damaged central directory (gap before the end record)" }
	# minizip looks for ZIP64 records in the last 64 KiB; none may exist anywhere there.
	var scan := mini(length, 0x10000)
	f.seek(length - scan)
	var window := f.get_buffer(scan)
	for i in range(0, scan - 3):
		if window[i] == 0x50 and window[i + 1] == 0x4b and window[i + 2] == 0x06 and window[i + 3] in [0x06, 0x07]:
			return { "error": "ZIP64 records are not supported" }
	f.seek(cd_offset)
	return { "data": f.get_buffer(cd_size), "count": count }


static func _unicode_path_extra(extra: PackedByteArray) -> bool:
	var i := 0
	while i + 4 <= extra.size():
		var tag := extra.decode_u16(i)
		if tag == 0x7075 or tag == 0x6375:
			return true
		i += 4 + extra.decode_u16(i + 2)
	return false


## Every local header must agree with the checked central directory entry (name, method,
## sizes unless a data descriptor follows), so the reader cannot be pointed at other data.
static func _check_local_headers(path: String, files: Array) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return "cannot open the archive"
	for e in files:
		f.seek(e.offset)
		var h := f.get_buffer(30)
		if h.size() < 30 or h.decode_u32(0) != 0x04034b50:
			return "%s: damaged local header" % e.name
		var name := f.get_buffer(h.decode_u16(26))
		if name != e.name.to_utf8_buffer() or h.decode_u16(8) != e.method:
			return "%s: local header differs from the central directory" % e.name
		if h.decode_u16(6) & 0x8 == 0 and (h.decode_u32(18) != e.csize or h.decode_u32(22) != e.size):
			return "%s: local header sizes differ from the central directory" % e.name
	return ""


static func _has_combining_mark(name: String) -> bool:
	for i in name.length():
		var c := name.unicode_at(i)
		if (c >= 0x300 and c <= 0x36f) or (c >= 0x1ab0 and c <= 0x1aff) or (c >= 0x1dc0 and c <= 0x1dff) \
				or (c >= 0x20d0 and c <= 0x20ff) or (c >= 0xfe20 and c <= 0xfe2f):
			return true
	return false


static func _ascii(raw: PackedByteArray) -> bool:
	for b in raw:
		if b >= 0x80:
			return false
	return true


static func _starts_with(bytes: PackedByteArray, magic: Array) -> bool:
	if bytes.size() < magic.size():
		return false
	for i in magic.size():
		if bytes[i] != magic[i]:
			return false
	return true
