shader_type spatial;
render_mode blend_add, unshaded, depth_test_disabled, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled, specular_disabled;

// Additive overlay. Depth test stays off so the quad does not clip into the
// nearby fixture. Occlusion is a depth-buffer test at the projected origin.

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap, repeat_disable;
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest, repeat_disable;
uniform vec4 flare_color : source_color = vec4(1.0);
uniform float flare_alpha = 1.0;
// View-space slack so a flare sitting on its fixture is not treated as hidden.
// Default matches the classic Q3/Raven 24-unit test at unit_scale 32.
uniform float depth_bias = 0.75;
// Short view-space ease around the bias. A temporal fade would need last
// frame's alpha, which this shader cannot store without a CPU depth readback.
uniform float depth_fade = 0.15;
uniform vec3 flare_normal = vec3(0.0);
uniform float unit_scale = 32.0;
// Q3 r_flareSize / r_flareCoeff. Size is in 640-wide pixels.
uniform float flare_size = 40.0;
uniform float flare_coeff = 150.0;
// Raven portalRange. 0 means the vanilla default of 30.
uniform float portal_range = 0.0;
// 0 = Q3 screen-size + intensity. 1 = Raven world radius.
uniform float raven_mode = 0.0;
uniform float flares_enabled = 1.0;

varying vec2 origin_uv;
varying float origin_view_z;
varying float origin_valid;
varying float flare_intensity;

void vertex() {
	vec3 origin_world = MODEL_MATRIX[3].xyz;
	vec3 n = flare_normal;
	float nlen = length(n);
	if (nlen > 0.0001) {
		n /= nlen;
	} else {
		n = vec3(0.0);
	}

	// Same billboard path Godot emits for StandardMaterial3D.
	MODELVIEW_MATRIX = VIEW_MATRIX * mat4(
		MAIN_CAM_INV_VIEW_MATRIX[0],
		MAIN_CAM_INV_VIEW_MATRIX[1],
		MAIN_CAM_INV_VIEW_MATRIX[2],
		MODEL_MATRIX[3]);
	MODELVIEW_NORMAL_MATRIX = mat3(MODELVIEW_MATRIX);

	vec4 origin_view = VIEW_MATRIX * vec4(origin_world, 1.0);
	origin_view_z = -origin_view.z;
	float us = max(unit_scale, 0.0001);
	float dist_q = max(origin_view_z * us, 1.0);
	float half_view = 0.5;

	if (raven_mode > 0.5) {
		// Raven flare: world radius from portalRange, shrink inside 512 qu.
		float dist_world_q = max(length(CAMERA_POSITION_WORLD - origin_world) * us, 0.001);
		float radius_q = portal_range > 0.0 ? portal_range : 30.0;
		if (dist_world_q < 512.0) {
			radius_q *= dist_world_q / 512.0;
		}
		radius_q = max(radius_q, 5.0);
		half_view = radius_q / us;
		flare_intensity = 1.0;
	} else {
		// IBSP flare: nearly constant screen size, intensity falls with distance.
		float size_px = VIEWPORT_SIZE.x * (flare_size / 640.0 + 8.0 / dist_q);
		float proj_y = max(abs(PROJECTION_MATRIX[1][1]), 0.0001);
		half_view = size_px * max(origin_view_z, 0.0001) * 2.0 / (proj_y * max(VIEWPORT_SIZE.y, 1.0));
		float coeff = max(flare_coeff, 0.0001);
		float factor = dist_q + size_px * sqrt(coeff);
		flare_intensity = coeff * size_px * size_px / (factor * factor);
	}

	// QuadMesh vertices sit at ±0.5, so axis scale is twice the half-extent.
	float sc = max(half_view, 0.0001) * 2.0;
	MODELVIEW_MATRIX[0] *= sc;
	MODELVIEW_MATRIX[1] *= sc;
	MODELVIEW_MATRIX[2] *= sc;

	float facing = 1.0;
	if (nlen > 0.0001) {
		vec3 to_cam = CAMERA_POSITION_WORLD - origin_world;
		float tlen = length(to_cam);
		if (tlen > 0.0001) {
			facing = dot(to_cam / tlen, n);
		}
		if (raven_mode > 0.5) {
			facing = abs(facing);
		} else if (facing < 0.0) {
			facing = 0.0;
		}
	}
	flare_intensity *= facing * max(flares_enabled, 0.0);

	vec4 origin_clip = PROJECTION_MATRIX * origin_view;
	if (origin_clip.w > 0.0001 && origin_view_z > 0.0) {
		origin_uv = origin_clip.xy / origin_clip.w * 0.5 + 0.5;
		origin_valid = 1.0;
	} else {
		origin_uv = vec2(-1.0);
		origin_valid = 0.0;
	}
}

void fragment() {
	float vis = 0.0;
	if (origin_valid > 0.5 && origin_uv.x >= 0.0 && origin_uv.x <= 1.0 && origin_uv.y >= 0.0 && origin_uv.y <= 1.0) {
		float depth = texture(depth_tex, origin_uv).r;
		// Compatibility NDC z is [-1, 1]. Forward+ and Mobile are reverse-Z [0, 1].
		#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
		vec3 ndc = vec3(origin_uv, depth) * 2.0 - 1.0;
		#else
		vec3 ndc = vec3(origin_uv * 2.0 - 1.0, depth);
		#endif
		vec4 view = INV_PROJECTION_MATRIX * vec4(ndc, 1.0);
		view.xyz /= view.w;
		float scene_z = -view.z;
		// Hide the whole flare when scene depth at the origin is closer than the point.
		vis = smoothstep(origin_view_z - depth_bias - depth_fade, origin_view_z - depth_bias, scene_z);
	}
	float a = max(flare_alpha, 0.0) * vis * max(flare_intensity, 0.0);
	vec4 tex = texture(albedo_tex, UV);
	ALBEDO = tex.rgb * flare_color.rgb * a;
	ALPHA = tex.a * flare_color.a * a;
}
