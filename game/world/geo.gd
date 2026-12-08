class_name Geo
## WGS84 geodesy for tile frames (ADR 0007, ADR 0012): Web-Mercator tile corners, ECEF and the
## rigid transform between the East-North-Up frames of two tiles. Godot axes: x = east,
## y = up, z = -north. All arithmetic in doubles (GDScript floats); only the final Transform3D
## is single precision (sub-millimetre over a region of a few kilometres).

const A := 6378137.0  # WGS84 semi-major axis, m
const F := 1.0 / 298.257223563
const E2 := F * (2.0 - F)


## Longitude (degrees) of the west edge of Web-Mercator tile column `x` at zoom `z`.
static func tile_lon(x: float, z: int) -> float:
	return x / float(1 << z) * 360.0 - 180.0


## Latitude (degrees) of the north edge of Web-Mercator tile row `y` at zoom `z`.
static func tile_lat(y: float, z: int) -> float:
	return rad_to_deg(atan(sinh(PI * (1.0 - 2.0 * y / float(1 << z)))))


## ECEF position (m) of a geodetic point; returned as [x, y, z] doubles.
static func ecef(lon_deg: float, lat_deg: float, h: float) -> Array[float]:
	var lon := deg_to_rad(lon_deg)
	var lat := deg_to_rad(lat_deg)
	var n := A / sqrt(1.0 - E2 * sin(lat) * sin(lat))
	return [(n + h) * cos(lat) * cos(lon), (n + h) * cos(lat) * sin(lon), (n * (1.0 - E2) + h) * sin(lat)]


## Godot axes of the ENU frame at (lon, lat) in ECEF: [x (east), y (up), z (south)], each [x, y, z].
static func godot_axes(lon_deg: float, lat_deg: float) -> Array:
	var lon := deg_to_rad(lon_deg)
	var lat := deg_to_rad(lat_deg)
	var east := [-sin(lon), cos(lon), 0.0]
	var north := [-sin(lat) * cos(lon), -sin(lat) * sin(lon), cos(lat)]
	var up := [cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat)]
	return [east, up, [-north[0], -north[1], -north[2]]]


## Rigid transform from the frame of the tile with origin `from` to the frame of the tile with
## origin `to` (dictionaries with lon, lat and optional h, ellipsoidal metres): a point given in
## `from` coordinates times the result is the same point in `to` coordinates.
static func frame_transform(from: Dictionary, to: Dictionary) -> Transform3D:
	var fa := godot_axes(float(from.lon), float(from.lat))
	var ta := godot_axes(float(to.lon), float(to.lat))
	var fo := ecef(float(from.lon), float(from.lat), float(from.get("h", 0.0)))
	var to_o := ecef(float(to.lon), float(to.lat), float(to.get("h", 0.0)))
	var d := [fo[0] - to_o[0], fo[1] - to_o[1], fo[2] - to_o[2]]
	var cols := []
	for i in 3:  # image of each `from` axis: its ECEF direction expressed on the `to` axes
		cols.append(Vector3(_dot(fa[i], ta[0]), _dot(fa[i], ta[1]), _dot(fa[i], ta[2])))
	var origin := Vector3(_dot(d, ta[0]), _dot(d, ta[1]), _dot(d, ta[2]))
	return Transform3D(Basis(cols[0], cols[1], cols[2]), origin)


## [lon, lat] (degrees) of point `p` given in the frame of the tile with origin `origin` (lon, lat,
## optional h), on the WGS84 ellipsoid (Bowring's formula; sub-millimetre for local points).
static func lonlat_of(origin: Dictionary, p: Vector3) -> Vector2:
	var axes := godot_axes(float(origin.lon), float(origin.lat))
	var o := ecef(float(origin.lon), float(origin.lat), float(origin.get("h", 0.0)))
	var v := [o[0], o[1], o[2]]
	for i in 3:
		v[i] += axes[0][i] * p.x + axes[1][i] * p.y + axes[2][i] * p.z
	var lon := atan2(v[1], v[0])
	var r := sqrt(v[0] * v[0] + v[1] * v[1])
	var b := A * (1.0 - F)
	var ep2 := (A * A - b * b) / (b * b)
	var th := atan2(v[2] * A, r * b)
	var lat := atan2(v[2] + ep2 * b * pow(sin(th), 3), r - E2 * A * pow(cos(th), 3))
	return Vector2(rad_to_deg(lon), rad_to_deg(lat))


static func _dot(a: Array, b: Array) -> float:
	return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
