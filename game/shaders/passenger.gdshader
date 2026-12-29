// Passengers (ADR 0020 §2): vertex animation textures (VAT) on MultiMeshes, no skeletons.
// One texel column per mesh vertex (UV2.x = its centre), one row per frame: the row filter blends
// two frames in one fetch. The row after a clip's last frame repeats its first one: no loop seam.
// INSTANCE_CUSTOM: x = first row of the clip, y = its frames (0 = a still), z = phase 0..1,
// w = cycles per second. Instance colour = clothes dye, UV2.y = how much of it a vertex takes.
shader_type spatial;
render_mode cull_back, specular_disabled;

uniform sampler2D vat_position : filter_linear, repeat_disable;
uniform sampler2D vat_normal : filter_linear, repeat_disable;
uniform sampler2D albedo_map : source_color, filter_linear_mipmap, repeat_enable;

void vertex() {
	float rows = float(textureSize(vat_position, 0).y);
	float row = INSTANCE_CUSTOM.x + fract(TIME * INSTANCE_CUSTOM.w + INSTANCE_CUSTOM.z) * INSTANCE_CUSTOM.y;
	vec2 at = vec2(UV2.x, (row + 0.5) / rows);
	VERTEX = textureLod(vat_position, at, 0.0).xyz;
	NORMAL = normalize(textureLod(vat_normal, at, 0.0).xyz * 2.0 - 1.0);
	COLOR.rgb = mix(vec3(1.0), COLOR.rgb, UV2.y);
}

void fragment() {
	ALBEDO = texture(albedo_map, UV).rgb * COLOR.rgb;
	ROUGHNESS = 0.9;
}
