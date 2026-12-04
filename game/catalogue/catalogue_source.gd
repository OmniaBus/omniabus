class_name CatalogueSource
extends RefCounted
## Where a line catalogue comes from (ADR 0017 §1). The catalogue asks for files by name
## ("index.json", "<sha256>.<cc>.json.zst"); a source returns their bytes. Callers always
## `await fetch(...)`, so a remote source (CDN download, later) can be a coroutine while the
## local one returns at once. Content checks (sha256, size, format) are the catalogue's job.

## Largest file any source hands out (a country file of the biggest country is a few 10 MB).
const MAX_FILE_SIZE := 64 * 1024 * 1024

## Why the last fetch failed ("" after a success).
var last_error := ""


## The file `file_name`; empty with `last_error` set if it is missing or too large.
func fetch(_file_name: String) -> PackedByteArray:
	last_error = "not implemented"
	return PackedByteArray()


## Human-readable origin for logs and the browser's status line.
func describe() -> String:
	return "?"


## A catalogue in a local directory (the bundled one, a dev copy via OMNIABUS_CATALOGUE, or a
## cached download).
class Local extends CatalogueSource:
	var dir := ""

	func _init(directory: String) -> void:
		dir = directory

	func fetch(file_name: String) -> PackedByteArray:
		last_error = ""
		var path := dir.path_join(file_name)
		var f := FileAccess.open(path, FileAccess.READ)
		if f == null:
			last_error = "%s not found" % path
			return PackedByteArray()
		if f.get_length() > MAX_FILE_SIZE:
			last_error = "%s is larger than %d bytes" % [path, MAX_FILE_SIZE]
			return PackedByteArray()
		return f.get_buffer(f.get_length())

	func describe() -> String:
		return dir
