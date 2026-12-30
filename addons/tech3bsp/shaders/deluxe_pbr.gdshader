shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;
// Optional PBR-ish shader for deluxemapped BSPs
// Nothing in the importer actually uses this, it's to produce your own
// materials as needed.

#include "res://addons/tech3bsp/shaders/options.gdshaderinc"

uniform sampler2D albedo_texture : source_color, hint_default_white, TEXTURE_FILTER, repeat_enable;
uniform sampler2D normal_texture : hint_normal, TEXTURE_FILTER, repeat_enable;
uniform sampler2D roughness_texture : hint_roughness_r, TEXTURE_FILTER, repeat_enable;
uniform sampler2D metallic_texture : hint_default_black, TEXTURE_FILTER, repeat_enable;
uniform sampler2D specular_texture : hint_default_white, TEXTURE_FILTER, repeat_enable;
uniform sampler2D ao_texture : hint_default_white, TEXTURE_FILTER, repeat_enable;
uniform sampler2D emission_texture : source_color, hint_default_black, TEXTURE_FILTER, repeat_enable;
uniform sampler2D displacement_texture : hint_default_white, TEXTURE_FILTER, repeat_enable;

uniform sampler2D lightmap_texture : hint_default_white, filter_linear, repeat_disable;
uniform sampler2D deluxemap_texture : hint_default_white, filter_linear, repeat_disable;

uniform vec4 albedo_color : source_color = vec4(1.0);
uniform float roughness_factor : hint_range(0.0, 1.0) = 1.0;
uniform float metallic_factor : hint_range(0.0, 1.0) = 1.0;
uniform float specular_factor : hint_range(0.0, 1.0) = 1.0;
uniform float normal_strength : hint_range(0.0, 2.0) = 1.0;
uniform float ao_strength : hint_range(0.0, 1.0) = 1.0;
uniform vec4 emission_color : source_color = vec4(1.0);
uniform float emission_strength = 1.0;
uniform float displacement_scale = 0.02;
uniform float displacement_bias = 0.0;

uniform float tech3_has_deluxemap = 1.0;

global uniform sampler2D tech3_style_weights : hint_default_white, filter_nearest, repeat_disable;

varying vec4 lm_uv_a;
varying vec4 lm_uv_b;
varying vec4 lm_styles;
varying vec4 lm_cell;
varying vec4 vert_color;
varying vec3 v_geom_n;
varying vec3 v_tangent;
varying vec3 v_binormal;
varying float v_ao;
varying float v_specular;

vec3 tech3_style_rgb(float s255) {
	if (s255 > 254.5) {
		return vec3(0.0);
	}
	if (s255 < 0.5) {
		return vec3(1.0);
	}
	return texture(tech3_style_weights, vec2((s255 + 0.5) / 64.0, 0.5)).rgb;
}

// GGX / Smith helpers for the deluxemap specular term.
float D_GGX(float ndoth, float a) {
	float a2 = a * a;
	float d = ndoth * ndoth * (a2 - 1.0) + 1.0;
	return a2 / max(3.14159265 * d * d, 1e-6);
}

float G_Smith(float ndotv, float ndotl, float a) {
	float k = (a + 1.0) * (a + 1.0) * 0.125;
	float gv = ndotv / max(ndotv * (1.0 - k) + k, 1e-6);
	float gl = ndotl / max(ndotl * (1.0 - k) + k, 1e-6);
	return gv * gl;
}

vec3 F_Schlick(float vdoth, vec3 f0) {
	return f0 + (1.0 - f0) * pow(1.0 - vdoth, 5.0);
}

void vertex() {
	lm_uv_a = CUSTOM1;
	lm_uv_b = CUSTOM2;
	lm_styles = CUSTOM3;
	lm_cell = CUSTOM0;
	vert_color = COLOR;
	v_geom_n = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	v_tangent = normalize((MODEL_MATRIX * vec4(TANGENT, 0.0)).xyz);
	v_binormal = normalize((MODEL_MATRIX * vec4(BINORMAL, 0.0)).xyz);
}

void fragment() {
	vec2 uv = UV;

	// Displacement. options.gdshaderinc supplies tech3_parallax when
	// OFFSET_MAPPING is true; RELIEF_MAPPING selects the 8+4 march.
	// White height is flush, so a missing map is a no-op.
	#if OFFSET_MAPPING
	if (displacement_scale > 0.0001 && length(TANGENT) > 0.5) {
		vec3 eye_ts = normalize(vec3(dot(VIEW, TANGENT), dot(VIEW, BINORMAL), dot(VIEW, NORMAL)));
		uv += tech3_parallax(displacement_texture, uv, eye_ts, displacement_scale, displacement_bias, dFdx(UV), dFdy(UV));
	}
	#endif

	ALBEDO = texture(albedo_texture, uv).rgb * albedo_color.rgb;

	NORMAL_MAP = texture(normal_texture, uv).rgb;
	NORMAL_MAP_DEPTH = normal_strength;

	ROUGHNESS = clamp(texture(roughness_texture, uv).r * roughness_factor, 0.04, 1.0);
	METALLIC = clamp(texture(metallic_texture, uv).r * metallic_factor, 0.0, 1.0);
	float spec = clamp(texture(specular_texture, uv).r * specular_factor, 0.0, 1.0);
	SPECULAR = spec;
	v_specular = spec;

	// mix so strength 0 is full AO (no darkening) and 1 is the map.
	// White default map keeps AO at 1 regardless of strength.
	float ao = mix(1.0, texture(ao_texture, uv).r, ao_strength);
	AO = ao;
	v_ao = ao;

	// Black default map means no emission until a texture is assigned.
	// Color tints, strength scales. Set both to get a solid color glow
	// without a map (assign a white texture, or raise strength on a map).
	EMISSION = texture(emission_texture, uv).rgb * emission_color.rgb * emission_strength;
}

void light() {
	vec3 geom_l = normalize((VIEW_MATRIX * vec4(v_geom_n, 0.0)).xyz);
	bool tech3_lm_pass = LIGHT_IS_DIRECTIONAL && LIGHT_COLOR == vec3(0.0);

	vec2 lm_uv;
	bool by_vertex = lm_cell.z + lm_cell.w < 0.000001;
	if (!by_vertex) {
		lm_uv = lm_cell.xy + UV2 * lm_cell.zw;
	} else {
		lm_uv = UV2;
	}

	if (tech3_lm_pass) {
		vec3 lm = texture(lightmap_texture, lm_uv).rgb * tech3_style_rgb(lm_styles.r * 255.0);
		lm += texture(lightmap_texture, lm_uv_a.xy).rgb * tech3_style_rgb(lm_styles.g * 255.0);
		lm += texture(lightmap_texture, lm_uv_a.zw).rgb * tech3_style_rgb(lm_styles.b * 255.0);
		lm += texture(lightmap_texture, lm_uv_b.xy).rgb * tech3_style_rgb(lm_styles.a * 255.0);
		vec3 irradiance = lm;

		if (by_vertex) {
			DIFFUSE_LIGHT = ALBEDO * vert_color.rgb * tech3_style_rgb(lm_styles.r * 255.0) * v_ao * ATTENUATION;
		} else if (tech3_has_deluxemap > 0.5) {
			vec3 l_w = normalize(texture(deluxemap_texture, lm_uv).rgb * 2.0 - 1.0);

			// Undo the Lambert that was baked into the lightmap, then re-apply
			// against the (possibly bumped) normal. 0.25 floor on the undo,
			// 0.35 floor on the re-apply so a normal facing away does not punch black.
			float baked = max(dot(normalize(v_geom_n), l_w), 0.25);
			irradiance = lm / baked;

			vec3 l_view = normalize((VIEW_MATRIX * vec4(l_w, 0.0)).xyz);
			vec3 n = normalize(NORMAL);
			vec3 v = normalize(VIEW);
			float ndotl = max(dot(n, l_view), 0.0);
			float ndotv = max(dot(n, v), 0.0);
			float floor_ndotl = max(ndotl, 0.35);

			vec3 f0 = mix(vec3(0.04), ALBEDO, METALLIC) * v_specular * SPECULAR_AMOUNT;
			vec3 h = normalize(l_view + v);
			float ndoth = max(dot(n, h), 0.0);
			float vdoth = max(dot(v, h), 0.0);
			float a = ROUGHNESS * ROUGHNESS;

			float d = D_GGX(ndoth, a);
			float g = G_Smith(ndotv, ndotl, a);
			vec3 f = F_Schlick(vdoth, f0);
			vec3 spec = (d * g * f) / max(4.0 * ndotv * ndotl, 1e-4);

			vec3 kd = (1.0 - f) * (1.0 - METALLIC);
			// AO multiplies the lightmap term. The built-in AO only affects
			// the engine ambient, which this custom light() replaces.
			DIFFUSE_LIGHT = kd * ALBEDO * irradiance * floor_ndotl * v_ao * ATTENUATION;// / PI;
			SPECULAR_LIGHT += spec * irradiance * ndotl * v_ao * ATTENUATION;
		} else {
			DIFFUSE_LIGHT = ALBEDO * lm * v_ao * ATTENUATION;
		}
	} else if (dot(geom_l, LIGHT) > 0.0) {
		vec3 n = normalize(NORMAL);
		vec3 l = normalize(LIGHT);
		vec3 v = normalize(VIEW);
		float ndotl = max(dot(n, l), 0.0);
		float ndotv = max(dot(n, v), 0.0);

		vec3 f0 = mix(vec3(0.04), ALBEDO, METALLIC) * v_specular * SPECULAR_AMOUNT;
		vec3 h = normalize(l + v);
		float ndoth = max(dot(n, h), 0.0);
		float vdoth = max(dot(v, h), 0.0);
		float a = ROUGHNESS * ROUGHNESS;

		float d = D_GGX(ndoth, a);
		float g = G_Smith(ndotv, ndotl, a);
		vec3 f = F_Schlick(vdoth, f0);
		vec3 spec = (d * g * f) / max(4.0 * ndotv * ndotl, 1e-4);

		vec3 kd = (1.0 - f) * (1.0 - METALLIC);
		DIFFUSE_LIGHT += kd * ALBEDO * LIGHT_COLOR * ndotl * v_ao * ATTENUATION;
		SPECULAR_LIGHT += spec * LIGHT_COLOR * ndotl * v_ao * ATTENUATION;
	}
}
