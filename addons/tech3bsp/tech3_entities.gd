@tool
class_name Tech3Entities
extends Resource
# Classname string -> PackedScene table reused across BSP imports.
# Keys stay strings so they match BSP classnames.

@export var scenes: Dictionary[String, PackedScene] = {}


## PackedScene for a BSP classname, or null when the class is unmapped.
func packed_scene(classname: String) -> PackedScene:
	if classname.is_empty() or not scenes.has(classname):
		return null
	var packed = scenes[classname]
	if packed is PackedScene:
		return packed
	return null
