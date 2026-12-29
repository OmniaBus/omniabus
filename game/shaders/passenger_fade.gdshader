// Somebody dissolving after a walk away from the stop: apart, because discard costs early depth tests.
shader_type spatial;
// Clothes and hair are single sheets. Lit per vertex: figures may fill the screen inside the bus, and
// per pixel that costs up to 2 ms on the UHD 630 (vertex: 0.7).
render_mode cull_disabled, specular_disabled, vertex_lighting;
#define FADE
#include "passenger.gdshaderinc"
