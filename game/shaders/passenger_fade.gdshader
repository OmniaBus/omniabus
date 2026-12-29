// Somebody dissolving after a walk away from the stop: apart, because discard costs early depth tests.
shader_type spatial;
render_mode cull_disabled, specular_disabled;  // clothes and hair are single sheets
#define FADE
#include "passenger.gdshaderinc"
