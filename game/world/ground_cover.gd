extends RefCounted
## Ground colours per ground-cover class (tile `groundcover.palette`, docs/formats/tile-v0.md).
## The tile names the class, the game decides the look: sRGB colours as the 0.3 importer baked
## them into the terrain vertices. The terrain mesher puts them into the vertex colour
## (`lit_surface.gdshader` with `use_vertex_rgb`). Unknown classes get the default colour.

const DEFAULT := Color(0.36, 0.48, 0.27)  # no land-use area: grass
const COLOURS := {
	"forest": Color(0.20, 0.32, 0.16), "wood": Color(0.20, 0.32, 0.16), "scrub": Color(0.33, 0.40, 0.22),
	"meadow": Color(0.42, 0.55, 0.28), "grass": Color(0.40, 0.54, 0.29), "village_green": Color(0.40, 0.54, 0.29),
	"park": Color(0.38, 0.52, 0.28), "garden": Color(0.37, 0.50, 0.27), "orchard": Color(0.38, 0.49, 0.25),
	"farmland": Color(0.52, 0.47, 0.30), "farmyard": Color(0.47, 0.44, 0.36),
	"residential": Color(0.43, 0.46, 0.36), "commercial": Color(0.47, 0.47, 0.44), "retail": Color(0.47, 0.47, 0.44),
	"industrial": Color(0.46, 0.45, 0.42), "railway": Color(0.42, 0.39, 0.35), "cemetery": Color(0.36, 0.45, 0.28),
	"allotments": Color(0.40, 0.48, 0.28), "construction": Color(0.50, 0.45, 0.38), "parking": Color(0.40, 0.40, 0.40),
	"water": Color(0.22, 0.33, 0.40), "wetland": Color(0.32, 0.40, 0.30),
}


## Riverbed under real water (tiles with a water part, format 0.8): the water surface shows the
## water, the ground below it and the 4 m raster's fringe on the banks should look like mud.
const RIVERBED := Color(0.30, 0.29, 0.22)


## Colour per palette index; index 0 is always "default". `has_water`: the tile draws its water
## as surfaces, so the class "water" becomes riverbed.
static func palette_colours(palette: Array, has_water := false) -> PackedColorArray:
	var out := PackedColorArray()
	for name in palette:
		out.append(RIVERBED if has_water and str(name) == "water" else COLOURS.get(str(name), DEFAULT))
	return out
