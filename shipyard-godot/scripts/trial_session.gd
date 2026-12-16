extends Node
## Исходное состояние испытания. Текущее состояние физики принадлежит ShipSim.
var blueprint := ""

func reset() -> void:
	blueprint = ""

func launch(json: String) -> Error:
	var result := get_tree().change_scene_to_file("res://scenes/damage_control.tscn")
	if result == OK:
		blueprint = json
	return result
