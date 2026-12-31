@tool
extends MeshInstance3D

@export var color: Color = Color.WHITE
@export var flare_normal := Vector3.ZERO
@export var portal_range := 0.0
@export var raven_mode := false
@export var unit_scale := 32.0

var mat: ShaderMaterial


func _ready() -> void:
	# Duplicate so each flare can keep its own texture, color, and normal.
	var src := get_surface_override_material(0)
	if src is ShaderMaterial:
		mat = (src as ShaderMaterial).duplicate()
	else:
		mat = ShaderMaterial.new()
		mat.shader = load("res://addons/tech3bsp/shaders/bsp_flare.gdshader")
	set_surface_override_material(0, mat)
	extra_cull_margin = 64.0
	_apply_local()
	_apply_scene()


func _process(_delta: float) -> void:
	_apply_scene()


func set_flare_texture(tex: Texture2D) -> void:
	if mat == null:
		_ready()
	if tex:
		mat.set_shader_parameter("albedo_tex", tex)


## Push the current raven_mode onto the shader. Called when the parent
## BSPScene.raven_flares flag changes.
## Usage: flare.apply_raven_mode()
func apply_raven_mode() -> void:
	_apply_local()


func _apply_local() -> void:
	if mat == null:
		return
	mat.set_shader_parameter("flare_color", color)
	mat.set_shader_parameter("flare_alpha", 1.0)
	mat.set_shader_parameter("flare_normal", flare_normal)
	mat.set_shader_parameter("portal_range", portal_range)
	mat.set_shader_parameter("raven_mode", 1.0 if raven_mode else 0.0)
	mat.set_shader_parameter("unit_scale", maxf(unit_scale, 0.0001))
	var us := maxf(unit_scale, 0.0001)
	# Classic Q3/Raven visibility slack is 24 Quake units.
	mat.set_shader_parameter("depth_bias", 24.0 / us)


func _apply_scene() -> void:
	if mat == null:
		return
	var scene := _find_bsp_scene()
	var enabled := true
	var size := 40.0
	var coeff := 150.0
	if scene:
		enabled = bool(scene.get("flares_enabled"))
		size = float(scene.get("flare_size"))
		coeff = float(scene.get("flare_coeff"))
		var scene_raven := bool(scene.get("raven_flares"))
		if raven_mode != scene_raven:
			raven_mode = scene_raven
			_apply_local()
		var scene_scale := float(scene.get("unit_scale"))
		if scene_scale > 0.0 and not is_equal_approx(scene_scale, unit_scale):
			unit_scale = scene_scale
			_apply_local()
	visible = enabled
	mat.set_shader_parameter("flares_enabled", 1.0 if enabled else 0.0)
	mat.set_shader_parameter("flare_size", size)
	mat.set_shader_parameter("flare_coeff", coeff)


func _find_bsp_scene() -> Node:
	var n: Node = self
	while n:
		if n is BSPScene:
			return n
		n = n.get_parent()
	return null
