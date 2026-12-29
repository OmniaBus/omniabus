// The soft dark spot under a standing person: they cast no shadow (ADR 0020 §2). One MultiMesh per group.
shader_type spatial;
render_mode unshaded, depth_draw_never, shadows_disabled;

uniform float strength = 0.5;

void vertex() {
	// Towards the eye by 1.5 %: above the ground it lies on, also from far away.
	VERTEX = (MODELVIEW_MATRIX * vec4(VERTEX + vec3(0.0, 0.01, 0.0), 1.0)).xyz * 0.985;
	POSITION = PROJECTION_MATRIX * vec4(VERTEX, 1.0);
	NORMAL = vec3(0.0, 0.0, 1.0);
}

void fragment() {
	float r = length(UV * 2.0 - 1.0);
	ALBEDO = vec3(0.0);
	ALPHA = strength * COLOR.a * smoothstep(1.0, 0.15, r);
}
