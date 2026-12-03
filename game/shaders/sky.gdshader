// Sky with a drifting cloud layer. The gradient and sun glow follow ProceduralSkyMaterial
// (colours are set by the sky clock); clouds are a flat layer at `cloud_height` above the
// camera, shaped from a tiling noise texture and lit by the sun.
// Cloud drift comes from the global `sky_cloud_offset` (set every frame by the sky clock):
// updating a global does not mark the sky dirty, so the costly radiance cubemap is only
// rebuilt when the sky colours change, never just because the clouds moved.
shader_type sky;

global uniform vec4 sky_cloud_offset;  // xy = base layer, zw = detail layer (texture UV)
global uniform float night_level;

uniform vec4 sky_top_color : source_color = vec4(0.35, 0.55, 0.85, 1.0);
uniform vec4 sky_horizon_color : source_color = vec4(0.72, 0.8, 0.9, 1.0);
uniform float sky_curve = 0.15;
uniform float sky_energy = 1.0;
uniform vec4 ground_bottom_color : source_color = vec4(0.2, 0.169, 0.133, 1.0);
uniform vec4 ground_horizon_color : source_color = vec4(0.72, 0.8, 0.9, 1.0);
uniform float ground_curve = 0.02;
uniform float sun_angle_max = 0.5236;  // 30 deg
uniform float sun_curve = 0.15;

uniform sampler2D cloud_noise : filter_linear_mipmap, repeat_enable;
uniform float cloud_coverage : hint_range(0.0, 1.0) = 0.4;
uniform float cloud_height = 1500.0;  // m above the camera
uniform float cloud_scale = 6000.0;  // m per base texture repeat
uniform float detail_scale = 1400.0;  // m per detail texture repeat
// Extra sunlight on the clouds around sunset (set by the sky clock): the sun still lights the
// cloud bases long after the light on the ground has faded.
uniform float cloud_glow = 0.0;
// Grey weather (0..1, set by the sky clock): thick, dark rain clouds without silver lining.
uniform float cloud_shade = 0.0;
uniform vec4 city_glow : source_color = vec4(0.45, 0.32, 0.2, 1.0);  // street lights on night clouds

float cloud_density(vec2 p) {
	float base = texture(cloud_noise, p / cloud_scale + sky_cloud_offset.xy).r;
	float detail = texture(cloud_noise, p / detail_scale + sky_cloud_offset.zw).r;
	float d = base * 0.72 + detail * 0.28;
	float edge = 1.0 - cloud_coverage;
	return smoothstep(edge - 0.04, edge + 0.22, d);
}

void sky() {
	vec3 dir = EYEDIR;
	float v_angle = acos(clamp(dir.y, -1.0, 1.0));
	vec3 col;
	if (dir.y >= 0.0) {
		float c = 1.0 - v_angle / (PI * 0.5);
		col = mix(sky_horizon_color.rgb, sky_top_color.rgb, clamp(1.0 - pow(1.0 - c, 1.0 / sky_curve), 0.0, 1.0));
	} else {
		float c = (v_angle - PI * 0.5) / (PI * 0.5);
		col = mix(ground_horizon_color.rgb, ground_bottom_color.rgb, clamp(1.0 - pow(1.0 - c, 1.0 / ground_curve), 0.0, 1.0));
	}
	col *= sky_energy;
	vec3 ambient = col;

	vec3 sun_col = LIGHT0_COLOR * LIGHT0_ENERGY;
	float to_sun = LIGHT0_ENABLED ? dot(LIGHT0_DIRECTION, dir) : -1.0;
	if (LIGHT0_ENABLED && dir.y > -0.05) {
		float sun_angle = acos(clamp(to_sun, -1.0, 1.0));
		float disc = max(LIGHT0_SIZE, 0.0047);  // at least the real sun's radius
		if (sun_angle < disc) {
			col = sun_col * 8.0;
		} else if (sun_angle < sun_angle_max) {
			float c2 = (sun_angle - disc) / (sun_angle_max - disc);
			col = mix(sun_col, col, clamp(1.0 - pow(1.0 - c2, 1.0 / sun_curve), 0.0, 1.0));
		}
	}

	if (dir.y > 0.01) {
		vec2 p = dir.xz / dir.y * cloud_height;
		float dens = cloud_density(p);
		if (dens > 0.0) {
			// Self-shadowing: cloud mass between this point and the sun darkens it.
			vec2 sun_step = LIGHT0_DIRECTION.xz / max(LIGHT0_DIRECTION.y, 0.08) * 120.0;
			float toward_sun = cloud_density(p + sun_step);
			float lit = clamp(1.0 - (toward_sun - dens * 0.5) * 1.1, 0.25, 1.0);
			vec3 sky_light = mix(sky_horizon_color.rgb, sky_top_color.rgb, 0.5) * sky_energy;
			vec3 sun_light = sun_col + LIGHT0_COLOR * cloud_glow;
			vec3 cloud = sky_light * 0.6 + sun_light * lit * 0.85 + city_glow.rgb * night_level * 0.2;
			// Thin cloud edges near the sun glow (forward scattering).
			float silver = pow(max(to_sun, 0.0), 12.0) * (1.0 - dens) * (1.0 - cloud_shade);
			cloud += sun_light * silver * 1.5;
			cloud *= 1.0 - cloud_shade * (0.3 + 0.35 * (1.0 - lit));
			// Far clouds sink into the horizon haze.
			float far = smoothstep(0.01, 0.2, dir.y);
			col = mix(col, cloud, dens * far);
		}
	}
	COLOR = col;
}
