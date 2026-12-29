// Lining and lamps of tunnels while the camera is outside (inside: structure.gdshader,
// StructureLayer._set_camera_in_tunnel); see structure.gdshaderinc.
shader_type spatial;
render_mode cull_back;

#define INSIDE
#include "res://shaders/structure.gdshaderinc"
