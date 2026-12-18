extends Node

const MENU := "res://scenes/main_menu.tscn"
const EDITOR := "res://scenes/editor.tscn"
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("PROJECT MENU: ",label," ",value)
	ok = ok and value

func settle() -> void:
	for i in 4:
		await get_tree().process_frame

func picker(menu: Control) -> FileDialog:
	for child in menu.get_children():
		if child is FileDialog and child.visible:
			return child
	return null

func exercise() -> void:
	var tree := get_tree()
	tree.root.size = Vector2i(1280, 720)
	tree.root.gui_embed_subwindows = true
	tree.current_scene=null
	tree.change_scene_to_file(MENU)
	await tree.scene_changed
	var menu: Control=tree.current_scene
	var file_path := ProjectSettings.globalize_path("user://menu-test-"+str(Time.get_ticks_usec())+".json")
	var good: String=FileAccess.get_file_as_string("res://blueprints/liner_lesson.json")
	var file := FileAccess.open(file_path,FileAccess.WRITE)
	file.store_string("invalid project")
	file.close()
	menu.get_node("%OpenProject").pressed.emit()
	await settle()
	var cancel := picker(menu)
	check(cancel!=null,"open starts file picker in the main menu")
	if cancel==null:
		tree.quit(1)
		return
	cancel.get_cancel_button().pressed.emit()
	await settle()
	check(tree.current_scene==menu and picker(menu)==null and TrialSession.blueprint.is_empty(),"cancel leaves session alone")
	menu.get_node("%OpenProject").pressed.emit()
	await settle()
	var invalid := picker(menu)
	invalid.current_path=file_path
	invalid.get_ok_button().pressed.emit()
	await settle()
	check(tree.current_scene==menu and menu.get_node("%Status").text.begins_with("Не удалось открыть проект"),"invalid file leaves menu with an explanation")
	file=FileAccess.open(file_path,FileAccess.WRITE)
	file.store_string(good)
	file.close()
	menu.get_node("%OpenProject").pressed.emit()
	await settle()
	var valid := picker(menu)
	valid.current_path=file_path
	valid.get_ok_button().pressed.emit()
	await settle()
	var editor=tree.current_scene
	check(editor.scene_file_path==EDITOR,"valid selection opens editor")
	if editor.scene_file_path!=EDITOR:
		tree.quit(1)
		return
	check(editor.hull.name=="Лайнер · по чертежу" and editor.hull.frames.size()==55 and editor.underlay.locked.button_pressed,"project and embedded drawing restored")
	check(editor.project_path==file_path and not TrialSession.new_project,"Ctrl+S path restored")
	tree.change_scene_to_file(MENU)
	await tree.scene_changed
	menu=tree.current_scene
	menu.get_node("%Build").pressed.emit()
	await tree.scene_changed
	editor=tree.current_scene
	check(editor.scene_file_path==EDITOR and editor.hull.frames.is_empty() and editor.bench.data.blocks.is_empty(),"new hull starts on an empty slipway")
	check(editor.project_path.is_empty() and editor.underlay.texture==null,"new hull cannot overwrite the previous project")
	check(FileAccess.get_file_as_string(file_path)==good,"opening and creating did not write the file")
	DirAccess.remove_absolute(file_path)
	print("ACCEPTANCE PROJECT MENU: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
