extends "res://tests/framework/test_case.gd"
## TileIndex (world/cdn/tile_index.gd): the global tile index of ADR 0019 §1.2, single file and
## shards (§1.4), strict validation.

const SHA := "0000000000000000000000000000000000000000000000000000000000000000"


func _entry(v := 1, cc := ["AT"], min_game := "0.1.0") -> Dictionary:
	return {"v": v, "fmt": "0.8", "min_game": min_game, "cc": cc, "b": "b1",
		"parts": {"tile.json": {"sha256": SHA, "size": 10, "raw_size": 20},
			"surface.bin": {"sha256": SHA, "size": 5, "raw_size": 9, "part_version": 2}}}


func _doc(t: Dictionary, retired := {}) -> PackedByteArray:
	return JSON.stringify({"format": "omniabus-tile-index", "format_version": 1, "major": 1, "generation": 7,
		"builds": {}, "retired": retired, "tiles": t}).to_utf8_buffer()


func test_parses_entries_and_queries() -> void:
	var r := TileIndex.parse(_doc({"14/8842/5674": _entry(3), "14/8843/5674": _entry(1, ["AT", "DE"]),
		"14/9000/5674": _entry(1, ["DE"])}, {"14/8850/5680": 4}))
	assert_eq(r.error, "")
	var idx: TileIndex = r.index
	assert_eq(idx.generation, 7)
	assert_true(idx.has("14/8842/5674"))
	assert_eq(idx.entry("14/8842/5674").v, 3)
	assert_eq(idx.entry("14/8842/5674").parts["surface.bin"].part_version, 2)
	assert_eq(idx.entry("14/1/1"), {})
	assert_eq(idx.retired("14/8850/5680"), 4)
	assert_eq(idx.retired("14/8842/5674"), 0)
	assert_eq(idx.bytes_of("14/8842/5674"), 15)
	var area := Rect2i(8840, 5670, 10, 10)
	var in_area := idx.ids_in(area)
	in_area.sort()
	assert_eq(in_area, ["14/8842/5674", "14/8843/5674"] as Array[String])
	assert_eq(idx.ids_in(Rect2i(8000, 5000, 2000, 2000), ["DE"]).size(), 2, "cc filter")
	assert_eq(idx.countries(), PackedStringArray(["AT", "DE"]))


func test_refuses_malformed_indexes() -> void:
	var bad_entries := [
		_entry(0),  # v must be >= 1
		_entry(1, ["at"]),  # cc uppercase
		_entry(1, ["AT"], "latest"),  # min_game no version
	]
	for e: Dictionary in bad_entries:
		assert_eq(TileIndex.parse(_doc({"14/1/1": e})).index, null, "refused: %s" % e)
	var no_sha := _entry()
	no_sha.parts["tile.json"].sha256 = "xyz"
	assert_eq(TileIndex.parse(_doc({"14/1/1": no_sha})).index, null, "part without sha256")
	assert_eq(TileIndex.parse(_doc({"14/99999/1": _entry()})).index, null, "tile id outside the grid")
	assert_eq(TileIndex.parse("[]".to_utf8_buffer()).index, null)
	assert_eq(TileIndex.parse(JSON.stringify({"format": "omniabus-tile-index", "format_version": 2, "major": 1,
		"generation": 1, "tiles": {}}).to_utf8_buffer()).index, null, "unknown format_version")


func test_decode_checks_the_reference() -> void:
	var raw := _doc({"14/8842/5674": _entry()})
	var stored := raw.compress(FileAccess.COMPRESSION_ZSTD)
	var ref := {"sha256": CdnFixture.sha256(stored), "size": stored.size(), "raw_size": raw.size()}
	assert_eq(TileIndex.decode(stored, ref).error, "")
	var wrong := ref.duplicate()
	wrong.sha256 = SHA
	assert_eq(TileIndex.decode(stored, wrong).index, null, "sha256 mismatch refused")
	wrong = ref.duplicate()
	wrong.raw_size = raw.size() + 1
	assert_eq(TileIndex.decode(stored, wrong).index, null, "raw_size mismatch refused")


func test_shards_merge_and_stay_in_their_cell() -> void:
	var a := TileIndex.parse(_doc({"14/8842/5674": _entry()}), [8, 138, 88])
	var b := TileIndex.parse(_doc({"14/8900/5674": _entry(2)}, {"14/8901/5675": 1}), [8, 139, 88])
	assert_eq(a.error, "")
	assert_eq(b.error, "")
	var idx := TileIndex.from_shards([a.index, b.index], 9)
	assert_true(idx.is_sharded)
	assert_eq(idx.generation, 9)
	assert_eq(idx.ids().size(), 2)
	assert_eq(idx.retired("14/8901/5675"), 1)
	assert_eq(TileIndex.parse(_doc({"14/8900/5674": _entry()}), [8, 138, 88]).index, null,
		"a tile outside the shard's z8 cell is refused")
	assert_eq(TileIndex.shard_cell("8/138/88"), [8, 138, 88] as Array[int])
	assert_eq(TileIndex.shard_cell("14/1/1"), [] as Array[int])


const CdnFixture := preload("res://tests/framework/cdn_fixture.gd")
