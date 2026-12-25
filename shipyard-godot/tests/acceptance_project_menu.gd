extends Node

const MENU := "res://scenes/main_menu.tscn"
const EDITOR := "res://scenes/editor.tscn"
var ok := true
const Sleeves := preload("res://scripts/player_sleeves.gd")
const Appearance := preload("res://scripts/player_appearance.gd")
const HullCard := preload("res://scripts/menu_hull_card.gd")
var backup: Dictionary = {}


func _exit_tree() -> void:
	for path in backup:
		if backup[path]==null:
			if FileAccess.file_exists(path):
				DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
		else:
			var file := FileAccess.open(path,FileAccess.WRITE)
			if file:
				file.store_buffer(backup[path])
				file.close()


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
	for path in [Appearance.PATH,HullCard.RECENT]:
		backup[path]=FileAccess.get_file_as_bytes(path) if FileAccess.file_exists(path) else null
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	tree.current_scene=null
	tree.change_scene_to_file(MENU)
	await tree.scene_changed
	var menu: Control=tree.current_scene
	var card: Control=menu.get_node("%Blueprint")
	check(card.visible and not card.is_recent and card.lines.size()==17,"menu draws the 17 sections of Ladoga before first save")
	menu.get_node("%Appearance").pressed.emit()
	var dialog: Control=menu.appearance
	await settle()
	check(dialog.visible and dialog.options.item_count==8 and Appearance.current()==0,
		"appearance opens with eight selectable 3D outfits, default shipwright")
	dialog.options.select(1)
	dialog.options.item_selected.emit(1)
	check(dialog.model.get_child_count()>20 and dialog.pending==1,"selecting a kit changes the 3D preview")
	dialog.cancel_button.pressed.emit()
	check(Appearance.current()==0,"cancel does not change player preference")
	for i in range(4,8):
		menu.get_node("%Appearance").pressed.emit()
		dialog.options.select(i)
		dialog.options.item_selected.emit(i)
		var kit: Dictionary=Appearance.KITS[i]
		check(dialog.model.name==kit.id and dialog.model.get_child_count()>20
			and dialog.description.text==kit.detail,"distinct outfit preview: "+str(kit.id))
		dialog.get_ok_button().pressed.emit()
		var sleeve := Sleeves.new()
		add_child(sleeve)
		check(Appearance.current()==i and sleeve.kit.id==kit.id and sleeve.kit.coat==kit.coat,
			"chosen outfit supplies first-person sleeve: "+str(kit.id))
		sleeve.free()
	menu.get_node("%Appearance").pressed.emit()
	dialog.options.select(2)
	dialog.options.item_selected.emit(2)
	dialog.get_ok_button().pressed.emit()
	await settle()
	check(Appearance.current()==2 and menu.get_node("%Profile").text.contains("Механик"),
		"confirmed kit is persisted and reflected on the main menu")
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
	check(editor.hull.name=="Учебный лайнер с чертежом" and editor.hull.frames.size()==55 and editor.underlay.locked.button_pressed,"project and embedded drawing restored")
	check(editor.project_path==file_path and not TrialSession.new_project,"Ctrl+S path restored")
	tree.change_scene_to_file(MENU)
	await tree.scene_changed
	menu=tree.current_scene
	card=menu.get_node("%Blueprint")
	check(card.is_recent and card.status_caption=="Учебный лайнер с чертежом" and card.lines.size()>=30,
		"main menu redraws the actual last opened hull")
	check(Appearance.current()==2 and menu.get_node("%Profile").text.contains("Механик"),
		"appearance survives the editor and menu scene switch")
	menu.get_node("%Build").pressed.emit()
	await tree.scene_changed
	editor=tree.current_scene
	check(editor.scene_file_path==EDITOR and editor.hull.frames.is_empty() and editor.bench.data.blocks.is_empty(),"new hull starts on an empty slipway")
	check(editor.project_path.is_empty() and editor.underlay.texture==null,"new hull cannot overwrite the previous project")
	check(FileAccess.get_file_as_string(file_path)==good,"opening and creating did not write the file")
	DirAccess.remove_absolute(file_path)
	tree.change_scene_to_file(MENU)
	await tree.scene_changed
	tree.current_scene.get_node("%Ladoga").pressed.emit()
	await tree.scene_changed
	editor=tree.current_scene
	check(editor.hull.name=="Ладога" and editor.project_path.is_empty(),"образец открывается своей копией")
	editor._project_action(10)
	if tree.current_scene==editor:
		printerr(editor._status.text)
		tree.quit(1)
		return
	await tree.scene_changed
	var voyage=tree.current_scene
	check(voyage.slipway!=null and voyage.blocks.rounded.counts.get("boiler",0)==2,"собранное судно на стапеле")
	check(voyage.hull.get_node("LoftMembers").stations.size()==71,"набор сохранён в рейсе")
	print("ACCEPTANCE PROJECT MENU: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
