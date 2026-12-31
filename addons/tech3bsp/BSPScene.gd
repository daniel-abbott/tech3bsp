@tool
class_name BSPScene extends Node3D
# Main scene for all imported BSP data
# Provides a public API for useful lightmap/lightgrid methods.


# Q3 / JA MAX_LIGHT_STYLES. Texture is 64 wide so index 0-63 map 1:1.
const STYLE_COUNT := 64
const STYLE_TEX_WIDTH := 64
# Default cl_lightstyle strings. 'a' = 0, 'm' = 0.5, 'z' = 1.
# Evaluated at 10 Hz like the idTech client.
const DEFAULT_STYLE_PATTERNS := [
	"m",
	"mmnmmommommnonmmonqnmmo",
	"abcdefghijklmnopqrstuvwxyzyxwvutsrqponmlkjihgfedcba",
	"mmmmmaaaaammmmmaaaaaabcdefgabcdefg",
	"mamamamamama",
	"jklmnopqrstuvwxyzyxwvutsrqponmlkj",
	"nmonqnmomnmomomno",
	"mmmaaaabcdefgmmmmaaaammmaamm",
	"mmmaaammmaaammmabcdefaaaammmmabcdefmmmaaaa",
	"aaaaaaaazzzzzzzz",
	"mmamammmmammamamaaamammma",
	"abcdefghijklmnopqrrqponmlkjihgfedcba",
]
const DEFAULT_STYLE_FUNC := Tech3Noise.WAVE_NOISE
const DEFAULT_STYLE_BASE := 0.5
const DEFAULT_STYLE_AMP := 1.0
const DEFAULT_STYLE_PHASE := 0.0
const DEFAULT_STYLE_FREQ := 5.37
# 0 = never wrap. Set > 0 to fposmod the clock, in seconds.
const DEFAULT_TIME_WRAP := 0.0
const STYLE_SWITCH_MIN := 32
const STYLE_ON := "m"
const STYLE_OFF := "a"

@export var worldspawn := {}

## Quake 2 / FTE worldspawn sky name. Empty when the map did not set sky.
@export var sky_name := ""
## skyrotate, degrees per second. 0 leaves the sky unrotated.
@export var sky_rotate := 0.0
## skyaxis after tech3_to_gd. Default Quake 0 0 1 becomes Godot +Y.
@export var sky_axis := Vector3(0.0, 1.0, 0.0)
## skyautorotate. True advances sky_rotate with tech3_time. False holds
## a static angle of sky_rotate degrees.
@export var sky_autorotate := true

# Runtime sky rotation. When false, apply_sky_rotation uses the worldspawn
# sky_rotate / sky_axis / sky_autorotate values above.
var _sky_runtime := false
var _sky_runtime_rotate := 0.0
var _sky_runtime_axis := Vector3(0.0, 1.0, 0.0)
var _sky_runtime_autorotate := true

## Quake units per Godot unit. Matches the importer unit_scale.
@export var unit_scale := 32.0
## Q3/Raven r_flares. When false, imported flares stay hidden.
@export var flares_enabled := true
## Q3 r_flareSize. Screen size is relative to a 640-wide view.
@export var flare_size := 40.0
## Q3 r_flareCoeff. Higher values keep flares brighter farther away.
@export var flare_coeff := 150.0
## True when flares use world-radius drawing (RBSP / Jedi Academy path).
## IBSP 46 and IBSP 47 use screen-size flares. Import sets the initial value
## from the BSP format. Toggle at runtime to switch every child flare at once.
## The RBSP 3-unit lift is baked into flare positions at import and stays put.
@export var raven_flares := false:
	set(value):
		raven_flares = value
		_sync_child_flare_mode()

## Raw lightgrid data kept for fast CPU lookup and for building the
## Texture3Ds that feed the entity shaders. Each slot is a PackedByteArray
## of cell_count * 8 bytes in IBSP layout: ambient R, G, B, direct R, G, B,
## lat, lng. Up to 4 slots (style 0–3). Stored in original BSP cell order.
@export var light_grid_raw_slots: Array[PackedByteArray] = []
## 4 style indices per cell (0–255; 255 = none). Same cell order as the slots.
@export var light_grid_styles_raw: PackedByteArray = PackedByteArray()
## Cell counts in Quake order (x, y, z).
@export var light_grid_dims: Vector3i = Vector3i.ZERO
@export var light_grid_normalize := Vector3.ZERO
@export var light_grid_offset := Vector3.ZERO
## When true, byte colors are treated as sRGB and converted to linear
## before they go into the Texture3Ds (matches the importer).
@export var light_grid_srgb := false

# 64 slots shared by RBSP face/grid pages, IBSP q3map2 style stages, and
# styled Omni/Spot. Index 0 is static (weight 1). 1-11 are Quake patterns
# unless worldspawn _styleNrgbGen / ls_N / ls_Nr|g|b overlays them. 12-31
# are static unless a harvested wave owns the slot. 32+ are switches.
# Raven packs three independent a-z patterns per style (configstring
# style*3+ch). pattern / on_pattern are the scalar form (all channels);
# pattern_r/g/b and on_pattern_r/g/b hold a per-channel override when set.
# Each entry: { "func": int, "base": float, "amp": float, "phase": float, "freq": float,
#               "pattern": String, "on_pattern": String,
#               "pattern_r": String, "pattern_g": String, "pattern_b": String,
#               "on_pattern_r": String, "on_pattern_g": String, "on_pattern_b": String }
@export var style_waves: Array[Dictionary] = []
@export var time_wrap: float = DEFAULT_TIME_WRAP

# Frame-delta clock written to the tech3_time shader global.
# Pausing this node (or the tree) freezes materials and styled lights together.
var tech3_time: float = 0.0
static var _sky_globals_ready: bool = false
var _style_weight_img: Image
var _style_weight_tex: ImageTexture
var _style_tick: int = -1
var _style_has_wave: bool = false
var _style_tex_bound: bool = false


func _ready() -> void:
	_init_style_table()
	Tech3Noise.ensure_shader_global()
	_ensure_style_weight_tex()
	_rebuild_and_bind_lightgrid()

	tech3_time = 0.0
	apply_sky_rotation()
	_sync_child_flare_mode()


func _process(delta: float) -> void:
	if time_wrap > 0.0:
		tech3_time = fposmod(tech3_time + delta, time_wrap)
	else:
		tech3_time += delta
	RenderingServer.global_shader_parameter_set(&"tech3_time", tech3_time)
	_upload_style_weights(false)


## Bind the active sky rotation to the sky shader globals.
## Uses the runtime override after set_sky_rotation; otherwise the
## worldspawn sky_rotate / sky_axis / sky_autorotate values.
## Usage: scene.apply_sky_rotation()
func apply_sky_rotation() -> void:
	_ensure_sky_globals()
	RenderingServer.global_shader_parameter_set(&"tech3_sky_axis", get_sky_axis())
	RenderingServer.global_shader_parameter_set(&"tech3_sky_rotate", get_sky_rotate())
	RenderingServer.global_shader_parameter_set(&"tech3_sky_autorotate", 1.0 if get_sky_autorotate() else 0.0)


## Current sky angle in degrees.
## Usage: var deg := scene.sky_rotation_degrees()
func sky_rotation_degrees() -> float:
	return Tech3BSPReader.sky_rotation_degrees(get_sky_rotate(), get_sky_autorotate(), tech3_time)


## Set sky rotation at runtime. Independent of worldspawn skyrotate /
## skyaxis / skyautorotate: those exported values stay as imported.
## rotate is degrees per second when autorotate is true, or a static
## angle in degrees when autorotate is false. axis is Godot space.
## A zero-length axis uses Godot +Y, the converted Quake 0 0 1 default.
## Applies immediately. Usage: scene.set_sky_rotation(12.0)
## Usage: scene.set_sky_rotation(45.0, Vector3.UP, false)
func set_sky_rotation(rotate: float, axis: Vector3 = Vector3.ZERO, autorotate: bool = true) -> void:
	_sky_runtime = true
	_sky_runtime_rotate = rotate
	_sky_runtime_axis = _normalized_sky_axis(axis)
	_sky_runtime_autorotate = autorotate
	apply_sky_rotation()


## Drop the runtime override and restore worldspawn sky rotation.
## Usage: scene.clear_sky_rotation()
func clear_sky_rotation() -> void:
	_sky_runtime = false
	apply_sky_rotation()


## True after set_sky_rotation until clear_sky_rotation.
## Usage: if scene.is_sky_rotation_overridden(): ...
func is_sky_rotation_overridden() -> bool:
	return _sky_runtime


## Active skyrotate: runtime override if set, else the worldspawn value.
## Degrees per second when autorotate is true; static degrees when false.
## Usage: var speed := scene.get_sky_rotate()
func get_sky_rotate() -> float:
	return _sky_runtime_rotate if _sky_runtime else sky_rotate


## Active skyaxis in Godot space. Zero-length values become Godot +Y.
## Usage: var axis := scene.get_sky_axis()
func get_sky_axis() -> Vector3:
	return _normalized_sky_axis(_sky_runtime_axis if _sky_runtime else sky_axis)


## Active skyautorotate. True advances rotate with tech3_time.
## Usage: if scene.get_sky_autorotate(): ...
func get_sky_autorotate() -> bool:
	return _sky_runtime_autorotate if _sky_runtime else sky_autorotate


## Push raven_flares onto every descendant flare so drawing matches the scene.
func _sync_child_flare_mode() -> void:
	var stack: Array[Node] = [self]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n != self and "raven_mode" in n:
			n.set("raven_mode", raven_flares)
			if n.has_method("apply_raven_mode"):
				n.call("apply_raven_mode")
		for c in n.get_children():
			stack.append(c)


func _normalized_sky_axis(axis: Vector3) -> Vector3:
	if axis.length_squared() < 0.000001:
		return Vector3.UP
	return axis.normalized()


func _ensure_sky_globals() -> void:
	if _sky_globals_ready:
		return
	_ensure_sky_global(&"tech3_sky_axis", RenderingServer.GLOBAL_VAR_TYPE_VEC3, Vector3(0.0, 1.0, 0.0))
	_ensure_sky_global(&"tech3_sky_rotate", RenderingServer.GLOBAL_VAR_TYPE_FLOAT, 0.0)
	_ensure_sky_global(&"tech3_sky_autorotate", RenderingServer.GLOBAL_VAR_TYPE_FLOAT, 1.0)
	_sky_globals_ready = true


func _ensure_sky_global(key: StringName, type: int, value: Variant) -> void:
	var path := "shader_globals/%s" % String(key)
	if ProjectSettings.has_setting(path):
		return
	RenderingServer.global_shader_parameter_add(key, type, value)


func _init_style_table() -> void:
	if style_waves.size() >= STYLE_COUNT:
		return
	style_waves = default_style_waves()


## One style-table slot: wave params plus Quake letter pattern fields.
## Usage: var slot := BSPScene.default_wave(); slot.pattern = "mmnmmomm"
static func default_wave() -> Dictionary:
	return {
		"func": DEFAULT_STYLE_FUNC,
		"base": DEFAULT_STYLE_BASE,
		"amp": DEFAULT_STYLE_AMP,
		"phase": DEFAULT_STYLE_PHASE,
		"freq": DEFAULT_STYLE_FREQ,
		"pattern": "",
		"on_pattern": STYLE_ON,
		"pattern_r": "",
		"pattern_g": "",
		"pattern_b": "",
		"on_pattern_r": "",
		"on_pattern_g": "",
		"on_pattern_b": "",
		"enabled": true,
	}


## 64-slot table: slot 0 static, 1–11 Quake patterns, 32+ on/off switches.
## Usage: style_waves = BSPScene.default_style_waves()
static func default_style_waves() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	out.resize(STYLE_COUNT)
	out[0] = { "func": 0, "base": 1.0, "amp": 0.0, "phase": 0.0, "freq": 0.0, "pattern": STYLE_ON, "on_pattern": STYLE_ON, "pattern_r": "", "pattern_g": "", "pattern_b": "", "on_pattern_r": "", "on_pattern_g": "", "on_pattern_b": "", "enabled": true }
	for i in range(1, STYLE_COUNT):
		var w: Dictionary = default_wave()
		if i < DEFAULT_STYLE_PATTERNS.size():
			w["pattern"] = DEFAULT_STYLE_PATTERNS[i]
			w["on_pattern"] = DEFAULT_STYLE_PATTERNS[i]
		elif i >= STYLE_SWITCH_MIN:
			w["pattern"] = STYLE_ON
			w["on_pattern"] = STYLE_ON
			w["func"] = 0
			w["amp"] = 0.0
			w["base"] = 1.0
		else:
			# Unused 12-31. Static full bright. A harvested wave or
			# _styleNrgbGen overwrites this and clears the pattern.
			w["pattern"] = "z"
			w["on_pattern"] = "z"
			w["func"] = 0
			w["amp"] = 0.0
			w["base"] = 1.0
		out[i] = w
	return out


func _ensure_style_weight_tex() -> void:
	if _style_weight_img == null:
		# RGB so Raven ls_Nr / ls_Ng / ls_Nb can animate independently.
		# Scalar patterns write the same value into all three channels.
		_style_weight_img = Image.create(STYLE_TEX_WIDTH, 1, false, Image.FORMAT_RGBF)
	if _style_weight_tex == null:
		_style_weight_tex = ImageTexture.create_from_image(_style_weight_img)
	if not ProjectSettings.has_setting("shader_globals/tech3_style_weights"):
		RenderingServer.global_shader_parameter_add(
			&"tech3_style_weights",
			RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D,
			_style_weight_tex
		)
		_style_tex_bound = true
	elif not _style_tex_bound:
		# Bind once so materials are not rebound every frame.
		RenderingServer.global_shader_parameter_set(&"tech3_style_weights", _style_weight_tex)
		_style_tex_bound = true
	_refresh_style_live()
	_upload_style_weights(true)


func _slot_is_live_wave(wave: Dictionary) -> bool:
	# Letter styles tick at 10 Hz. An empty pattern is a wave, and only
	# a harvested / _styleNrgbGen slot has one. Unused 12-31 are "z".
	if wave.is_empty() or not bool(wave.get("enabled", true)):
		return false
	if String(wave.get("pattern", "")) != "":
		return false
	return absf(float(wave.get("amp", 0.0))) > 0.0001 and absf(float(wave.get("freq", 0.0))) > 0.0001


func _refresh_style_live() -> void:
	_style_has_wave = false
	for i in range(1, style_waves.size()):
		var wave = style_waves[i]
		if wave is Dictionary and _slot_is_live_wave(wave):
			_style_has_wave = true
			return


func _upload_style_weights(force: bool = false) -> void:
	if _style_weight_img == null or _style_weight_tex == null:
		return
	var tick := int(floor(tech3_time * 10.0))
	if not force and not _style_has_wave and tick == _style_tick:
		return
	_style_tick = tick
	for i in STYLE_TEX_WIDTH:
		var c := Color.BLACK
		if i == 0:
			c = Color.WHITE
		elif i < 255:
			c = style_weight_rgb(i)
		_style_weight_img.set_pixel(i, 0, c)
	_style_weight_tex.update(_style_weight_img)


func _style_slot(index: int) -> Dictionary:
	_init_style_table()
	if index <= 0 or index >= style_waves.size():
		return {}
	var wave = style_waves[index]
	if wave is Dictionary:
		return wave
	return {}


## Replace the on-pattern for a slot (a–z letters). Clears any per-channel
## overrides, so every channel follows this pattern. Applies immediately
## if the slot is on. An empty pattern becomes the full-on string.
## Usage: scene.set_style_pattern(32, "mmmmaaaa")
func set_style_pattern(index: int, pattern: String) -> void:
	var wave := _style_slot(index)
	if wave.is_empty():
		return
	var p := pattern.strip_edges()
	if p.is_empty():
		p = STYLE_ON
	wave["on_pattern"] = p
	# A scalar set replaces every channel (Raven's full-style override).
	wave["on_pattern_r"] = ""
	wave["on_pattern_g"] = ""
	wave["on_pattern_b"] = ""
	if bool(wave.get("enabled", true)):
		wave["pattern"] = p
		wave["pattern_r"] = ""
		wave["pattern_g"] = ""
		wave["pattern_b"] = ""
	style_waves[index] = wave
	_refresh_style_live()
	_upload_style_weights(true)


## Replace any combination of channels on a slot (Raven ls_Nr / ls_Ng / ls_Nb).
## channel is any mix of "r", "g", "b": "r", "rg", "rgb", "b". Order and repeats
## do not matter. An empty pattern clears the override so those channels follow
## the scalar pattern again. Applies immediately if the slot is on.
## Usage: scene.set_style_channel(13, "rg", "zzzzmmmm")
func set_style_channel(index: int, channel: String, pattern: String) -> void:
	var wave := _style_slot(index)
	if wave.is_empty():
		return
	var mask := channel.strip_edges().to_lower()
	var p := pattern.strip_edges()
	var on := bool(wave.get("enabled", true))
	var wrote := false
	for ch in ["r", "g", "b"]:
		if not mask.contains(ch):
			continue
		wave["on_pattern_" + ch] = p
		if on:
			wave["pattern_" + ch] = p
		wrote = true
	if not wrote:
		return
	style_waves[index] = wave
	_refresh_style_live()
	_upload_style_weights(true)


## On-pattern for one channel. Empty means the channel follows the scalar pattern.
## Usage: var p := scene.get_style_channel(13, "r")
func get_style_channel(index: int, channel: String) -> String:
	var wave := _style_slot(index)
	if wave.is_empty():
		return ""
	var ch := channel.strip_edges().to_lower()
	if ch not in ["r", "g", "b"]:
		return ""
	return String(wave.get("on_pattern_" + ch, ""))


## On-pattern string for a slot (the pattern used when the style is enabled).
## Usage: var p := scene.get_style_pattern(2)
func get_style_pattern(index: int) -> String:
	var wave := _style_slot(index)
	if wave.is_empty():
		return STYLE_ON
	return String(wave.get("on_pattern", wave.get("pattern", STYLE_ON)))


## True when the slot is enabled (weight may still animate).
## Usage: if scene.is_style_on(32): ...
func is_style_on(index: int) -> bool:
	if index <= 0:
		return true
	var wave := _style_slot(index)
	if wave.is_empty():
		return true
	return bool(wave.get("enabled", true))


## Enable or disable a slot. Off forces pattern "a" (weight 0).
## Usage: scene.style_set(32, true)
func style_set(index: int, on: bool) -> void:
	var wave := _style_slot(index)
	if wave.is_empty():
		return
	wave["enabled"] = on
	if on:
		var p := String(wave.get("on_pattern", ""))
		wave["pattern"] = p if p != "" else STYLE_ON
		wave["pattern_r"] = String(wave.get("on_pattern_r", ""))
		wave["pattern_g"] = String(wave.get("on_pattern_g", ""))
		wave["pattern_b"] = String(wave.get("on_pattern_b", ""))
	else:
		wave["pattern"] = STYLE_OFF
		wave["pattern_r"] = ""
		wave["pattern_g"] = ""
		wave["pattern_b"] = ""
	style_waves[index] = wave
	_refresh_style_live()
	_upload_style_weights(true)


## Enable a style slot. Usage: scene.style_on(32)
func style_on(index: int) -> void:
	style_set(index, true)


## Disable a style slot. Usage: scene.style_off(32)
func style_off(index: int) -> void:
	style_set(index, false)


## Flip a slot and return the new enabled state.
## Usage: var on := scene.style_toggle(32)
func style_toggle(index: int) -> bool:
	var on := not is_style_on(index)
	style_set(index, on)
	return on


## Current 0–1 RGB weight for a style index this frame.
## Scalar patterns write the same value into every channel. A Raven
## ls_Nr / ls_Ng / ls_Nb override replaces only that channel; the others
## keep the slot's scalar pattern (or 1.0 when the slot has no pattern).
## Usage: var c := scene.style_weight_rgb(style_index)
func style_weight_rgb(index: int) -> Color:
	var w := style_weight(index)
	if index <= 0 or index >= 255:
		return Color(w, w, w, 1.0)
	_init_style_table()
	if index >= style_waves.size():
		return Color(w, w, w, 1.0)
	var wave: Dictionary = style_waves[index]
	if not bool(wave.get("enabled", true)):
		return Color.BLACK
	var r := _channel_weight(wave, "pattern_r", w)
	var g := _channel_weight(wave, "pattern_g", w)
	var b := _channel_weight(wave, "pattern_b", w)
	return Color(r, g, b, 1.0)


## Weight for one channel. An empty per-channel pattern falls back to the
## scalar weight for the slot (the Quake default or a full ls_N override).
func _channel_weight(wave: Dictionary, key: String, fallback: float) -> float:
	var pat := String(wave.get(key, ""))
	if pat == "":
		return fallback
	return _letter_weight(pat)


## a-z letter to 0-1. 'a' = 0, 'm' = 0.48, 'z' = 1.
## (c - 'a') / ('z' - 'a').
func _letter_weight(pattern: String) -> float:
	var n := pattern.length()
	if n <= 0:
		return 1.0
	var ch := pattern.unicode_at(int(floor(tech3_time * 10.0)) % n)
	return clampf(float(ch - 97) / 25.0, 0.0, 1.0)


## Current 0–1 scalar weight for a style index this frame (patterns at
## 10 Hz, else wave). Ignores per-channel overrides; use style_weight_rgb
## for those. Index 0 is always 1. Off is 0. Index >= 255 is 0.
## Usage: light.light_energy = base * scene.style_weight(style_index)
func style_weight(index: int) -> float:
	if index <= 0:
		return 1.0
	if index >= 255:
		return 0.0
	_init_style_table()
	if index >= style_waves.size():
		return 1.0
	var wave: Dictionary = style_waves[index]
	if not bool(wave.get("enabled", true)):
		return 0.0
	var pattern := String(wave.get("pattern", ""))
	if pattern != "":
		return _letter_weight(pattern)
	return clampf(Tech3Noise.wave(
		int(wave.get("func", DEFAULT_STYLE_FUNC)),
		tech3_time,
		float(wave.get("base", DEFAULT_STYLE_BASE)),
		float(wave.get("amp", DEFAULT_STYLE_AMP)),
		float(wave.get("phase", DEFAULT_STYLE_PHASE)),
		float(wave.get("freq", DEFAULT_STYLE_FREQ))
	), 0.0, 1.0)


## Build the lightgrid Texture3Ds from the raw arrays and bind them as
## global shader parameters. Called from _ready; also safe to call again
## if the raw data is replaced at runtime.
func _rebuild_and_bind_lightgrid() -> void:
	if light_grid_raw_slots.is_empty() or light_grid_dims == Vector3i.ZERO:
		_clear_lightgrid_globals()
		return

	var tex_w: int = light_grid_dims.x
	var tex_h: int = light_grid_dims.z
	var tex_d: int = light_grid_dims.y
	var slice_rgb := tex_w * tex_h * 3
	var slice_rgba := tex_w * tex_h * 4

	var amb_imgs: Array[Image] = _lightgrid_rgb_volume(0, tex_w, tex_h, tex_d, slice_rgb, true)
	var dir_imgs: Array[Image] = _lightgrid_rgb_volume(0, tex_w, tex_h, tex_d, slice_rgb, false)
	var cart_imgs: Array[Image] = _lightgrid_cartesian_volume(tex_w, tex_h, tex_d, slice_rgb)

	var extra_amb: Array[ImageTexture3D] = []
	var extra_dir: Array[ImageTexture3D] = []
	for k in range(1, 4):
		var ea := _lightgrid_rgb_volume(k, tex_w, tex_h, tex_d, slice_rgb, true)
		var ed := _lightgrid_rgb_volume(k, tex_w, tex_h, tex_d, slice_rgb, false)
		extra_amb.append(_make_tex3d(Image.FORMAT_RGB8, tex_w, tex_h, tex_d, ea))
		extra_dir.append(_make_tex3d(Image.FORMAT_RGB8, tex_w, tex_h, tex_d, ed))

	var style_imgs := _lightgrid_style_volume(tex_w, tex_h, tex_d, slice_rgba)

	var ambient_tex := _make_tex3d(Image.FORMAT_RGB8, tex_w, tex_h, tex_d, amb_imgs)
	var direct_tex := _make_tex3d(Image.FORMAT_RGB8, tex_w, tex_h, tex_d, dir_imgs)
	var cartesian_tex := _make_tex3d(Image.FORMAT_RGB8, tex_w, tex_h, tex_d, cart_imgs)
	var styles_tex := _make_tex3d(Image.FORMAT_RGBA8, tex_w, tex_h, tex_d, style_imgs)

	RenderingServer.global_shader_parameter_set(&"light_grid_ambient", ambient_tex)
	RenderingServer.global_shader_parameter_set(&"light_grid_direct", direct_tex)
	RenderingServer.global_shader_parameter_set(&"light_grid_cartesian", cartesian_tex)
	RenderingServer.global_shader_parameter_set(&"light_grid_ambient_1", extra_amb[0])
	RenderingServer.global_shader_parameter_set(&"light_grid_ambient_2", extra_amb[1])
	RenderingServer.global_shader_parameter_set(&"light_grid_ambient_3", extra_amb[2])
	RenderingServer.global_shader_parameter_set(&"light_grid_direct_1", extra_dir[0])
	RenderingServer.global_shader_parameter_set(&"light_grid_direct_2", extra_dir[1])
	RenderingServer.global_shader_parameter_set(&"light_grid_direct_3", extra_dir[2])
	RenderingServer.global_shader_parameter_set(&"light_grid_styles", styles_tex)
	RenderingServer.global_shader_parameter_set(&"light_grid_normalize", light_grid_normalize)
	RenderingServer.global_shader_parameter_set(&"light_grid_offset", light_grid_offset)


func _clear_lightgrid_globals() -> void:
	for key in [
		"light_grid_ambient", "light_grid_direct", "light_grid_cartesian",
		"light_grid_ambient_1", "light_grid_ambient_2", "light_grid_ambient_3",
		"light_grid_direct_1", "light_grid_direct_2", "light_grid_direct_3",
		"light_grid_styles",
	]:
		if ProjectSettings.has_setting("shader_globals/%s" % key):
			RenderingServer.global_shader_parameter_set(StringName(key), null)
	if ProjectSettings.has_setting("shader_globals/light_grid_normalize"):
		RenderingServer.global_shader_parameter_set(&"light_grid_normalize", Vector3.ZERO)
	if ProjectSettings.has_setting("shader_globals/light_grid_offset"):
		RenderingServer.global_shader_parameter_set(&"light_grid_offset", Vector3.ZERO)


func _make_tex3d(fmt: int, w: int, h: int, d: int, images: Array) -> ImageTexture3D:
	var tex := ImageTexture3D.new()
	tex.create(fmt, w, h, d, false, images)
	return tex


func _lightgrid_decode_color(r: int, g: int, b: int) -> Color:
	var c := Color(r / 255.0, g / 255.0, b / 255.0)
	if light_grid_srgb:
		c = c.srgb_to_linear()
	return c


func _lightgrid_rgb_volume(slot_index: int, tex_w: int, tex_h: int, tex_d: int, slice_len: int, ambient: bool) -> Array[Image]:
	var imgs: Array[Image] = []
	var slot: PackedByteArray = PackedByteArray()
	if slot_index < light_grid_raw_slots.size():
		slot = light_grid_raw_slots[slot_index]
	var channel_off: int = 0 if ambient else 3
	for tw in range(tex_d):
		var iy := tw
		var data := PackedByteArray()
		data.resize(slice_len)
		var pi := 0
		for ty in range(tex_h):
			var iz := ty
			for tx in range(tex_w):
				var ix: int = tex_w - 1 - tx
				var cell: int = ((iz * light_grid_dims.y + iy) * light_grid_dims.x + ix) * 8
				if cell + channel_off + 2 >= slot.size():
					pi += 3
					continue
				var col := _lightgrid_decode_color(slot[cell + channel_off], slot[cell + channel_off + 1], slot[cell + channel_off + 2])
				data[pi] = col.r8
				data[pi + 1] = col.g8
				data[pi + 2] = col.b8
				pi += 3
		var img := Image.new()
		img.set_data(tex_w, tex_h, false, Image.FORMAT_RGB8, data)
		imgs.append(img)
	return imgs


func _lightgrid_cartesian_volume(tex_w: int, tex_h: int, tex_d: int, slice_len: int) -> Array[Image]:
	var imgs: Array[Image] = []
	var slot: PackedByteArray = light_grid_raw_slots[0] if not light_grid_raw_slots.is_empty() else PackedByteArray()
	for tw in range(tex_d):
		var iy := tw
		var data := PackedByteArray()
		data.resize(slice_len)
		var pi := 0
		for ty in range(tex_h):
			var iz := ty
			for tx in range(tex_w):
				var ix: int = tex_w - 1 - tx
				var cell: int = ((iz * light_grid_dims.y + iy) * light_grid_dims.x + ix) * 8
				if cell + 7 >= slot.size():
					pi += 3
					continue
				var cart: Vector3 = _lightgrid_spherical_to_cartesian(slot[cell + 6], slot[cell + 7])
				data[pi] = int((cart.x * 0.5 + 0.5) * 255.0)
				data[pi + 1] = int((cart.y * 0.5 + 0.5) * 255.0)
				data[pi + 2] = int((cart.z * 0.5 + 0.5) * 255.0)
				pi += 3
		var img := Image.new()
		img.set_data(tex_w, tex_h, false, Image.FORMAT_RGB8, data)
		imgs.append(img)
	return imgs


func _lightgrid_style_volume(tex_w: int, tex_h: int, tex_d: int, slice_len: int) -> Array[Image]:
	var imgs: Array[Image] = []
	var styles: PackedByteArray = light_grid_styles_raw
	for tw in range(tex_d):
		var iy := tw
		var data := PackedByteArray()
		data.resize(slice_len)
		data.fill(255)
		var pi := 0
		for ty in range(tex_h):
			var iz := ty
			for tx in range(tex_w):
				var ix: int = tex_w - 1 - tx
				var cell: int = ((iz * light_grid_dims.y + iy) * light_grid_dims.x + ix) * 4
				if cell + 3 < styles.size():
					data[pi] = styles[cell]
					data[pi + 1] = styles[cell + 1]
					data[pi + 2] = styles[cell + 2]
					data[pi + 3] = styles[cell + 3]
				pi += 4
		var img := Image.new()
		img.set_data(tex_w, tex_h, false, Image.FORMAT_RGBA8, data)
		imgs.append(img)
	return imgs


## Fast lightgrid sample at a world-space position.
## Aggregates the (up to 8) surrounding cells with trilinear weights, applies
## current style weights, and returns the combined ambient color, directional
## contribution, and main lighting direction. Designed for frequent
## (per-frame or short-timer) queries with low overhead.
## Returns: { "ambient": Color, "directional": Color, "direction": Vector3 }
## Usage: var lg := scene.sample_lightgrid(player.global_position)
func sample_lightgrid(world_pos: Vector3) -> Dictionary:
	var result := {
		"ambient": Color.BLACK,
		"directional": Color.BLACK,
		"direction": Vector3.UP,
	}
	if light_grid_raw_slots.is_empty() or light_grid_dims == Vector3i.ZERO:
		return result
	var norm := light_grid_normalize
	if norm.x < 0.0001 or norm.y < 0.0001 or norm.z < 0.0001:
		return result

	# Texture axes: (Quake x flipped, Quake z, Quake y)
	var tex_size := Vector3i(light_grid_dims.x, light_grid_dims.z, light_grid_dims.y)
	var uv: Vector3 = (world_pos - light_grid_offset) / norm
	uv = uv.clamp(Vector3.ZERO, Vector3.ONE)
	var tex_coord: Vector3 = uv * Vector3(tex_size)
	var base_f: Vector3 = tex_coord - Vector3(0.5, 0.5, 0.5)
	var base: Vector3i = Vector3i(floori(base_f.x), floori(base_f.y), floori(base_f.z))
	var frac: Vector3 = (base_f - Vector3(base)).clamp(Vector3.ZERO, Vector3.ONE)

	var amb_sum := Color.BLACK
	var dir_sum := Color.BLACK
	var dir_vec_sum := Vector3.ZERO
	var dir_weight_sum := 0.0
	var max_tex := tex_size - Vector3i(1, 1, 1)

	for dz in 2:
		var wz: float = (1.0 - frac.z) if dz == 0 else frac.z
		for dy in 2:
			var wy: float = (1.0 - frac.y) if dy == 0 else frac.y
			for dx in 2:
				var wx: float = (1.0 - frac.x) if dx == 0 else frac.x
				var w: float = wx * wy * wz
				if w < 0.0001:
					continue
				var cell_tex: Vector3i = base + Vector3i(dx, dy, dz)
				cell_tex = cell_tex.clamp(Vector3i.ZERO, max_tex)
				# Reverse the texture remapping back to Quake cell indices
				var qx: int = light_grid_dims.x - 1 - cell_tex.x
				var qy: int = cell_tex.z
				var qz: int = cell_tex.y
				var raw_cell: int = (qz * light_grid_dims.y + qy) * light_grid_dims.x + qx
				var byte_off: int = raw_cell * 8
				var style_off: int = raw_cell * 4

				var cell_amb := Color.BLACK
				var cell_dir := Color.BLACK
				var cell_dir_vec := Vector3.UP
				var got_dir := false

				var slot_count: int = mini(light_grid_raw_slots.size(), 4)
				for k in slot_count:
					var slot: PackedByteArray = light_grid_raw_slots[k]
					if byte_off + 7 >= slot.size():
						continue
					var style_idx: int = 0
					if style_off + k < light_grid_styles_raw.size():
						style_idx = light_grid_styles_raw[style_off + k]
					if style_idx == 255:
						continue
					var sw: Color = style_weight_rgb(style_idx)
					if sw.r + sw.g + sw.b < 0.0001:
						continue
					var ar := slot[byte_off] / 255.0
					var ag := slot[byte_off + 1] / 255.0
					var ab := slot[byte_off + 2] / 255.0
					var dr := slot[byte_off + 3] / 255.0
					var dg := slot[byte_off + 4] / 255.0
					var db := slot[byte_off + 5] / 255.0
					cell_amb.r += ar * sw.r
					cell_amb.g += ag * sw.g
					cell_amb.b += ab * sw.b
					cell_dir.r += dr * sw.r
					cell_dir.g += dg * sw.g
					cell_dir.b += db * sw.b
					if not got_dir:
						cell_dir_vec = _lightgrid_spherical_to_cartesian(slot[byte_off + 6], slot[byte_off + 7])
						got_dir = true

				amb_sum.r += cell_amb.r * w
				amb_sum.g += cell_amb.g * w
				amb_sum.b += cell_amb.b * w
				dir_sum.r += cell_dir.r * w
				dir_sum.g += cell_dir.g * w
				dir_sum.b += cell_dir.b * w
				var mag: float = cell_dir.r + cell_dir.g + cell_dir.b
				if mag > 0.0001 and got_dir:
					dir_vec_sum += cell_dir_vec * (mag * w)
					dir_weight_sum += mag * w

	result["ambient"] = amb_sum
	result["directional"] = dir_sum
	if dir_weight_sum > 0.0001:
		result["direction"] = dir_vec_sum.normalized()
	return result


## Match the importer's lat/lng to Godot direction conversion.
func _lightgrid_spherical_to_cartesian(latitude: int, longitude: int) -> Vector3:
	var theta := deg_to_rad(float(longitude) * 360.0 / 255.0)
	var phi := deg_to_rad(float(latitude) * 360.0 / 255.0)
	var dir := Vector3(-cos(theta) * sin(phi), cos(phi), sin(theta) * sin(phi))
	if dir.length_squared() < 0.0001:
		return Vector3.UP
	return dir.normalized()


## Raven surface sprite / weather control (JK2 / JA / SoF2).
## Multiplies the per-stage ss_wind from the shader script. Direction zero
## keeps the material's ss_wind_dir (default +X). Applies immediately.
## Usage: scene.set_ss_wind(0.5, Vector3(1, 0, 0.3))
func set_ss_wind(strength: float, direction: Vector3 = Vector3.ZERO) -> void:
	RenderingServer.global_shader_parameter_set(&"tech3_ss_wind_scale", strength)
	RenderingServer.global_shader_parameter_set(&"tech3_ss_wind_dir", direction)


## Current wind scale (1 = shader-script strength).
## Usage: var s := scene.get_ss_wind_scale()
func get_ss_wind_scale() -> float:
	return float(RenderingServer.global_shader_parameter_get(&"tech3_ss_wind_scale"))


## Current wind direction override (zero = use per-material).
## Usage: var d := scene.get_ss_wind_dir()
func get_ss_wind_dir() -> Vector3:
	return RenderingServer.global_shader_parameter_get(&"tech3_ss_wind_dir")


## Show or hide surface sprites by type, anywhere under this scene.
## kind is "flattened", "vertical", "oriented", "effect", "weather", or "all".
## Nodes are named ss_<type>_... by the importer.
## Usage: scene.set_ss_visible("weather", false)
func set_ss_visible(kind: String, visible: bool) -> void:
	var k := kind.strip_edges().to_lower()
	var prefix := "ss_" if k == "all" or k.is_empty() else "ss_" + k
	var stack: Array[Node] = [self]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is MultiMeshInstance3D and String(n.name).begins_with(prefix):
			n.visible = visible
		for c in n.get_children():
			stack.append(c)


## All surface-sprite MultiMeshInstance3D nodes under this scene.
## Usage: for n in scene.get_ss_nodes(): ...
func get_ss_nodes() -> Array[MultiMeshInstance3D]:
	var out: Array[MultiMeshInstance3D] = []
	var stack: Array[Node] = [self]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is MultiMeshInstance3D and String(n.name).begins_with("ss_"):
			out.append(n as MultiMeshInstance3D)
		for c in n.get_children():
			stack.append(c)
	return out


## Force the frame of every animMap / oneshotAnimMap stage on surfaces
## whose tech3_shader meta matches shader_name (case-insensitive).
## Global by shader name: every MeshInstance3D using that shader gets the
## same instance uniform. Not a remap - remap_shader swaps the material.
## oneshot clamps to last frame, looping wraps. frame < 0 restores
## time-based playback.
## Usage: scene.set_shader_frame("textures/foo/bar", 2)
func set_shader_frame(shader_name: String, frame: int) -> int:
	var key := shader_name.strip_edges().to_lower()
	var n := 0
	for mi in _iter_mesh_instances():
		if not (mi is MeshInstance3D):
			continue
		if not _instance_uses_shader(mi as MeshInstance3D, key):
			continue
		(mi as MeshInstance3D).set_instance_shader_parameter("anim_frame_override", frame)
		n += 1
	return n


## Current anim_frame_override on the first surface using shader_name,
## or -1 if the shader is not in the scene or still on time-based playback.
## Usage: var frame := scene.get_shader_frame("textures/foo/bar")
func get_shader_frame(shader_name: String) -> int:
	var key := shader_name.strip_edges().to_lower()
	for mi in _iter_mesh_instances():
		if not (mi is MeshInstance3D):
			continue
		if not _instance_uses_shader(mi as MeshInstance3D, key):
			continue
		return _instance_anim_frame(mi as MeshInstance3D)
	return -1


## Flip every surface using shader_name between frame 0 and frame 1.
## Time-based (-1) is treated as "not on frame 0", so the first toggle
## lands on 0. Returns the frame it landed on, or -1 if not found.
## Usage: scene.toggle_shader_frame("textures/wedge/w_door_onoff")
func toggle_shader_frame(shader_name: String) -> int:
	var cur := get_shader_frame(shader_name)
	var nxt := 0 if cur != 0 else 1
	if set_shader_frame(shader_name, nxt) == 0:
		return -1
	return nxt


## Force the frame on one entity. node may be the MeshInstance3D itself
## or any parent; every MeshInstance3D under it is written. This is the
## Raven RF_SETANIMINDEX + skinNum path: other entities sharing the
## shader are left alone. frame < 0 restores time-based playback.
## Usage: scene.set_node_shader_frame($Door1, 1)
func set_node_shader_frame(node: Node, frame: int) -> int:
	if node == null:
		return 0
	var n := 0
	for mi in _mesh_instances_under(node):
		mi.set_instance_shader_parameter("anim_frame_override", frame)
		n += 1
	return n


## Current anim_frame_override on the first MeshInstance3D under node,
## or -1 if none or still on time-based playback.
## Usage: var frame := scene.get_node_shader_frame($Door1)
func get_node_shader_frame(node: Node) -> int:
	if node == null:
		return -1
	var meshes := _mesh_instances_under(node)
	if meshes.is_empty():
		return -1
	return _instance_anim_frame(meshes[0])


## Flip every MeshInstance3D under node between frame 0 and frame 1,
## based on the first mesh's current frame. Time-based (-1) lands on 0.
## Returns the frame it landed on, or -1 if node has no mesh.
## Usage: scene.toggle_node_shader_frame($Door1)
func toggle_node_shader_frame(node: Node) -> int:
	if node == null:
		return -1
	var cur := get_node_shader_frame(node)
	var nxt := 0 if cur != 0 else 1
	if set_node_shader_frame(node, nxt) == 0:
		return -1
	return nxt


func _instance_anim_frame(mi: MeshInstance3D) -> int:
	var frame: Variant = mi.get_instance_shader_parameter("anim_frame_override")
	if frame == null:
		return -1
	return int(frame)


func _instance_uses_shader(mi: MeshInstance3D, key: String) -> bool:
	if mi.material_override is ShaderMaterial and _material_shader_key(mi.material_override) == key:
		return true
	var mesh: Mesh = mi.mesh
	if mesh == null:
		return false
	for si in mesh.get_surface_count():
		var m: Material = mesh.surface_get_material(si)
		if m is ShaderMaterial and _material_shader_key(m) == key:
			return true
	return false


func _mesh_instances_under(node: Node) -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	var stack: Array[Node] = [node]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is MeshInstance3D:
			out.append(n as MeshInstance3D)
		for c in n.get_children():
			stack.append(c)
	return out


## Remap every surface using old_name onto the material already built for
## new_name. Same effect as the entity keys targetshadername /
## targetshadernewname. Returns the number of surfaces updated, or 0 if
## no material for new_name exists in the scene.
## Usage: scene.remap_shader("textures/foo/old", "textures/bar/new")
func remap_shader(old_name: String, new_name: String) -> int:
	var old_key := old_name.strip_edges().to_lower()
	var new_key := new_name.strip_edges().to_lower()
	var new_mat: Material = null
	for mat in _iter_shader_materials():
		if _material_shader_key(mat) == new_key:
			new_mat = mat
			break
	if new_mat == null:
		push_warning("BSPScene.remap_shader: no material for '%s'" % new_name)
		return 0
	var n := 0
	for mi in _iter_mesh_instances():
		if mi is MeshInstance3D:
			var mesh: Mesh = (mi as MeshInstance3D).mesh
			if mesh == null:
				continue
			for si in mesh.get_surface_count():
				var surf_mat: Material = mesh.surface_get_material(si)
				if surf_mat is ShaderMaterial and _material_shader_key(surf_mat) == old_key:
					mesh.surface_set_material(si, new_mat)
					n += 1
		if mi.material_override is ShaderMaterial and _material_shader_key(mi.material_override) == old_key:
			mi.material_override = new_mat
			n += 1
	return n


func _material_shader_key(mat: Material) -> String:
	if mat == null or not mat.has_meta("tech3_shader"):
		return ""
	return str(mat.get_meta("tech3_shader")).strip_edges().to_lower()


func _iter_shader_materials() -> Array[ShaderMaterial]:
	var out: Array[ShaderMaterial] = []
	var seen := {}
	for mi in _iter_mesh_instances():
		if mi is MeshInstance3D:
			var mesh: Mesh = (mi as MeshInstance3D).mesh
			if mesh:
				for si in mesh.get_surface_count():
					var m: Material = mesh.surface_get_material(si)
					if m is ShaderMaterial and not seen.has(m):
						seen[m] = true
						out.append(m)
		if mi.material_override is ShaderMaterial and not seen.has(mi.material_override):
			seen[mi.material_override] = true
			out.append(mi.material_override)
	return out


func _iter_mesh_instances() -> Array[GeometryInstance3D]:
	var out: Array[GeometryInstance3D] = []
	var stack: Array[Node] = [self]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is MeshInstance3D or n is MultiMeshInstance3D:
			out.append(n)
		for c in n.get_children():
			stack.append(c)
	return out
