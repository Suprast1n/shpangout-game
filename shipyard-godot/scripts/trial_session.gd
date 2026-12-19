extends Node
## JSON мира читает только ShipSim для сохранения точности f64 и u64.
const TRIAL := "res://scenes/damage_control.tscn"
const EDITOR := "res://scenes/editor.tscn"
const MENU := "res://scenes/main_menu.tscn"
const MAX_BYTES := 64 * 1024 * 1024
var save_path := "user://trial.save"
var project_path := ""
var new_project := false
var section_image := {}
var profile_image := {}
var blueprint := ""
var pending := ""
var mode := "sandbox"
var notice := ""
var start_onboard := false
var start_slipway := false
var start_port := false
var start_storm := false
var start_bar := false
var start_deck := -1
var comparison_jammed := false
var comparison_results := {}
var storm_reference := {}

func reset() -> void:
	new_project = false
	project_path=""
	section_image.clear()
	profile_image.clear()
	blueprint = ""
	pending = ""
	mode = "sandbox"
	start_onboard = false
	start_slipway = false
	start_port = false
	start_storm = false
	start_bar = false
	start_deck = -1
	comparison_results.clear()
	storm_reference.clear()


func enter_editor(json: String, path: String) -> Error:
	var result := get_tree().change_scene_to_file(EDITOR)
	if result == OK:
		new_project = path.is_empty()
		blueprint = json
		project_path = path
		section_image.clear()
		profile_image.clear()
		storm_reference.clear()
	return result

func launch(json: String, walk := false, deck := -1, slipway := false, port := false, storm := false, shoal := false) -> Error:
	var result := get_tree().change_scene_to_file(TRIAL)
	if result == OK:
		project_path=""
		section_image.clear()
		profile_image.clear()
		storm_reference.clear()
		blueprint = json
		mode = "editor"
		start_onboard = walk
		start_slipway = slipway
		start_port = port
		start_storm = storm
		start_bar = shoal
		start_deck = deck
	return result

func launch_comparison(jammed := false) -> Error:
	var design: String = load("res://scripts/door_comparison.gd").blueprint_for(jammed)
	var result := launch(design)
	if result == OK:
		mode = "comparison"
		comparison_jammed = jammed
	return result

func save_trial(ship: Node) -> Error:
	if mode == "comparison":
		return ERR_UNAVAILABLE
	var payload: String = ship.trial_save()
	if payload.is_empty():
		return ERR_INVALID_DATA
	var data := mode + "\n" + payload
	var bytes := (data.sha256_text() + "\n" + data).to_utf8_buffer()
	if bytes.size() > MAX_BYTES:
		return ERR_OUT_OF_MEMORY
	var tmp := save_path + ".tmp"
	var file := FileAccess.open(tmp, FileAccess.WRITE)
	if not file:
		return FileAccess.get_open_error()
	var written := file.store_buffer(bytes)
	file.flush()
	var success := written and file.get_error() == OK and file.get_length() == bytes.size()
	file.close()
	if not success:
		DirAccess.remove_absolute(tmp)
		return ERR_FILE_CANT_WRITE
	return DirAccess.rename_absolute(tmp, save_path)

func resume_trial() -> Error:
	var file := FileAccess.open(save_path, FileAccess.READ)
	if not file:
		return FileAccess.get_open_error()
	if file.get_length() > MAX_BYTES:
		return ERR_FILE_CORRUPT
	var data := file.get_as_text().split("\n", true, 2)
	var checksum := data[0]
	file.close()
	if data.size() != 3 or data[1] not in ["editor", "sandbox", "demo"] or data[2].is_empty():
		return ERR_FILE_CORRUPT
	if checksum != (data[1] + "\n" + data[2]).sha256_text():
		return ERR_FILE_CORRUPT
	var result := get_tree().change_scene_to_file(TRIAL)
	if result == OK:
		project_path=""
		section_image.clear()
		profile_image.clear()
		storm_reference.clear()
		mode = data[1]
		start_onboard = false
		start_slipway = false
		start_port = false
		start_storm = false
		start_bar = false
		start_deck = -1
		pending = data[2]
	return result
