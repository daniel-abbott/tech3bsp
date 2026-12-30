shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, unshaded, specular_disabled;

#define TECH3_TIME
#include "res://addons/tech3bsp/shaders/options.gdshaderinc"

uniform sampler2D t3_fb : hint_screen_texture, filter_linear, repeat_disable;
uniform sampler2D t3_depth : hint_depth_texture, filter_nearest, repeat_disable;
uniform sampler2D albedo_texture : source_color, hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float tech3_has_albedo = 0.0;
uniform sampler2D normal_texture : filter_linear_mipmap_anisotropic, repeat_enable;
uniform float tech3_has_normal = 0.0;
uniform samplerCube reflect_cube : source_color, filter_linear;
uniform float tech3_has_cube = 0.0;
uniform vec2 uv_scale = vec2(1.0);
uniform vec2 uv_scroll = vec2(0.0);
uniform float water_refract_distort = 1.0;
uniform float water_reflect_distort = 1.0;
uniform vec3 water_refract_rgb = vec3(1.0);
uniform vec3 water_reflect_rgb = vec3(1.0);
uniform float water_reflect_min = 0.0;
uniform float water_reflect_max = 1.0;
uniform float water_alpha = 1.0;
uniform vec2 water_scroll = vec2(0.0);
uniform float water_scroll_on = 0.0;

varying vec4 vert_color;

void vertex() {
	vert_color = COLOR;
}

vec2 water_normal_xy(vec2 uv) {
	if (tech3_has_normal < 0.5) {
		return vec2(0.0);
	}
	if (water_scroll_on > 0.5) {
		vec2 uv1 = (uv + vec2(0.08, 0.08) * tech3_time * water_scroll.x * 0.5) * water_scroll.y;
		vec2 uv2 = (uv + vec2(-0.06, -0.09) * tech3_time * water_scroll.x) * water_scroll.y * 0.75;
		vec3 nrm = texture(normal_texture, uv1).rgb - vec3(1.0);
		nrm += texture(normal_texture, uv2).rgb;
		return (normalize(nrm) + vec3(0.15)).xy;
	}
	return normalize(texture(normal_texture, uv).rgb - vec3(0.5)).xy;
}

// Cheap screen-space reflection: mirror the rippled view ray across the
// water, keep the first thickness-valid hit, then fade and soften the copy.
vec2 view_to_screen_uv(mat4 proj, vec3 view_pos) {
	vec4 clip = proj * vec4(view_pos, 1.0);
	float w = max(abs(clip.w), 0.0001);
	vec2 uv = clip.xy / w * 0.5 + 0.5;
	return uv;
}

vec3 screen_uv_to_view(mat4 inv_proj, vec2 uv, float depth) {
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	vec3 ndc = vec3(uv, depth) * 2.0 - 1.0;
#else
	vec3 ndc = vec3(uv * 2.0 - 1.0, depth);
#endif
	vec4 view = inv_proj * vec4(ndc, 1.0);
	return view.xyz / max(abs(view.w), 0.0001);
}

float screen_reflect_fade(vec2 uv) {
	vec2 inset = min(uv, vec2(1.0) - uv);
	float edge = min(inset.x, inset.y);
	// Off-screen samples go negative here and drop out.
	float edge_fade = smoothstep(0.0, 0.18, edge);
	// Keep some of the refraction under the copy so it is not a pasted screen.
	float copy_fade = 0.74;
	return clamp(edge_fade * copy_fade, 0.0, 1.0);
}

bool uv_on_screen(vec2 uv) {
	return uv.x > 0.0 && uv.x < 1.0 && uv.y > 0.0 && uv.y < 1.0;
}

vec3 sample_screen_reflection(mat4 proj, mat4 inv_proj, vec3 view_pos, vec3 march_n, vec3 plane_n, vec2 screen_uv, vec3 fallback) {
	vec3 incident = normalize(view_pos);
	vec3 refl_dir = reflect(incident, normalize(march_n));
	vec3 pos = view_pos;
	vec3 prev = view_pos;
	float step_len = max(length(view_pos) * 0.035, 0.05);
	float travel = 0.0;
	float fade_end = max(length(view_pos) * 2.4, 10.0);
	float thickness = step_len * 2.5 + 0.12;
	vec2 hit_uv = vec2(-1.0);
	vec3 hit_vs = view_pos;
	float hit_travel = 0.0;
	float hit = 0.0;
	for (int i = 0; i < 56; i++) {
		prev = pos;
		pos += refl_dir * step_len;
		travel += step_len;
		if (pos.z > 0.0) {
			break;
		}
		vec2 uv = view_to_screen_uv(proj, pos);
		if (!uv_on_screen(uv)) {
			break;
		}
		// Reflected geometry sits above the water pixel
		if (uv.y >= screen_uv.y) {
			continue;
		}
		float depth = textureLod(t3_depth, uv, 0.0).r;
		// Empty far depth is a miss, not an immediate background hit.
		if (depth <= 0.0001) {
			continue;
		}
		vec3 scene_vs = screen_uv_to_view(inv_proj, uv, depth);
		// A coarse step can jump past the surface. Accept the first
		// crossing, refine it, then keep the hit only if it stays inside
		// the thickness window.
		if (pos.z < scene_vs.z - 0.02) {
			vec3 lo = prev;
			vec3 hi = pos;
			for (int r = 0; r < 5; r++) {
				vec3 mid = (lo + hi) * 0.5;
				vec2 mid_uv = view_to_screen_uv(proj, mid);
				vec2 safe_uv = clamp(mid_uv, vec2(0.001), vec2(0.999));
				float mid_depth = textureLod(t3_depth, safe_uv, 0.0).r;
				vec3 mid_scene = screen_uv_to_view(inv_proj, safe_uv, mid_depth);
				if (mid.z < mid_scene.z) {
					hi = mid;
				} else {
					lo = mid;
				}
			}
			vec2 refined_uv = view_to_screen_uv(proj, hi);
			vec2 safe_hit = clamp(refined_uv, vec2(0.001), vec2(0.999));
			float hit_depth = textureLod(t3_depth, safe_hit, 0.0).r;
			vec3 hit_scene = screen_uv_to_view(inv_proj, safe_hit, hit_depth);
			float behind = hit_scene.z - hi.z;
			if (hit_depth > 0.0001 && behind > 0.0 && behind < thickness && uv_on_screen(refined_uv) && refined_uv.y < screen_uv.y) {
				hit_vs = hi;
				hit_uv = refined_uv;
				hit_travel = travel;
				hit = 1.0;
				break;
			}
		}
	}
	if (hit < 0.5 || !uv_on_screen(hit_uv)) {
		return fallback;
	}

	float depth_fade = 1.0 - smoothstep(fade_end * 0.28, fade_end, hit_travel);
	float contact_h = max(dot(hit_vs - view_pos, normalize(plane_n)), 0.0);
	float height_fade = 1.0 - smoothstep(0.8, 4.8, contact_h);
	float fade = screen_reflect_fade(hit_uv) * depth_fade * height_fade;
	vec2 sample_uv = clamp(hit_uv, vec2(0.001), vec2(0.999));
	vec3 flipped = textureLod(t3_fb, sample_uv, 0.0).rgb;
	// Keep the contact sharp. Soften only the far end of the reflection.
	float soft = smoothstep(fade_end * 0.35, fade_end, hit_travel);
	if (soft > 0.01) {
		vec2 o = vec2(0.0018) * soft;
		vec3 blur = flipped;
		blur += textureLod(t3_fb, clamp(sample_uv + vec2(o.x, 0.0), vec2(0.001), vec2(0.999)), 0.0).rgb;
		blur += textureLod(t3_fb, clamp(sample_uv - vec2(o.x, 0.0), vec2(0.001), vec2(0.999)), 0.0).rgb;
		blur += textureLod(t3_fb, clamp(sample_uv + vec2(0.0, o.y), vec2(0.001), vec2(0.999)), 0.0).rgb;
		blur += textureLod(t3_fb, clamp(sample_uv - vec2(0.0, o.y), vec2(0.001), vec2(0.999)), 0.0).rgb;
		flipped = mix(flipped, blur / 5.0, soft);
	}
	return mix(fallback, flipped, fade);
}

void fragment() {
	// First-stage tcMod moves the texcoord DP uses for Texture_Normal,
	// so tcMod scroll also moves the refraction and reflection distortion.
	vec2 n_uv = UV * uv_scale + uv_scroll * tech3_time;
	vec2 t3_uv = n_uv;
	vec2 water_n = water_normal_xy(n_uv);
	float refr_scale = 0.01 * water_refract_distort;
	float refl_scale = 0.01 * water_reflect_distort;
	vec2 refr_uv = clamp(SCREEN_UV + water_n * refr_scale, vec2(0.001), vec2(0.999));
	vec3 refr = textureLod(t3_fb, refr_uv, 0.0).rgb * water_refract_rgb;

	float floor_depth = textureLod(t3_depth, SCREEN_UV, 0.0).r;
	if (floor_depth > 0.0001) {
		vec3 floor_vs = screen_uv_to_view(INV_PROJECTION_MATRIX, SCREEN_UV, floor_depth);
		float water_thick = max(dot(VERTEX - floor_vs, normalize(NORMAL)), 0.0);
		float transmit = exp(-water_thick * 0.55);
		refr = mix(refr * vec3(0.35, 0.48, 0.58), refr, transmit);
	}

	vec3 n_vs = NORMAL;
	if (length(TANGENT) > 0.5) {
		n_vs = normalize(TANGENT * water_n.x * refl_scale * 12.0 + BINORMAL * water_n.y * refl_scale * 12.0 + NORMAL);
	} else {
		n_vs = normalize(NORMAL + vec3(water_n.x, 0.0, water_n.y) * refl_scale * 12.0);
	}
	vec3 world_n = normalize((INV_VIEW_MATRIX * vec4(n_vs, 0.0)).xyz);
	vec3 world_v = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);
	vec3 cube_dir = reflect(-world_v, world_n);
	vec3 refl = refr;
	if (tech3_has_cube > 0.5) {
		vec3 cube_r = vec3(-cube_dir.x, cube_dir.z, cube_dir.y);
		refl = texture(reflect_cube, cube_r).rgb;
	} else {
		refl = sample_screen_reflection(PROJECTION_MATRIX, INV_PROJECTION_MATRIX, VERTEX, n_vs, NORMAL, SCREEN_UV, refr);
	}
	refl *= water_reflect_rgb;

	float ndotv = clamp(dot(normalize(n_vs), normalize(VIEW)), 0.0, 1.0);
	float fresnel = pow(min(1.0, 1.0 - ndotv), 5.0) * (water_reflect_max - water_reflect_min) + water_reflect_min;
	vec3 color = mix(refr, refl, clamp(fresnel, 0.0, 1.0));

	if (tech3_has_albedo > 0.5) {
		vec4 base = texture(albedo_texture, t3_uv + water_n * 0.02);
		float overlay = clamp(base.a * water_alpha * vert_color.a, 0.0, 1.0);
		color = mix(color, base.rgb * vert_color.rgb, overlay);
	}

	ALBEDO = color;
	ALPHA = 1.0;
}
