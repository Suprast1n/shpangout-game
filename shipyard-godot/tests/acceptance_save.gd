extends Node

var editor
var ok := true

func _ready() -> void:
	run.call_deferred()

func check(value: bool, label: String) -> void:
	print("SAVE: ",label," ",value)
	ok = ok and value

func save_key() -> void:
	for down in [true,false]:
		var event := InputEventKey.new()
		event.ctrl_pressed=true
		event.keycode=KEY_S
		event.physical_keycode=KEY_S
		event.pressed=down
		get_viewport().push_input(event,true)

func dialog() -> FileDialog:
	for child in editor.get_children():
		if child is FileDialog and child.visible:
			return child
	return null

func settle() -> void:
	for i in 4:
		await get_tree().process_frame

func run() -> void:
	var tree := get_tree()
	tree.root.size=Vector2i(1280,720)
	tree.root.gui_embed_subwindows=true
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	editor=tree.current_scene
	var folder := ProjectSettings.globalize_path("user://save-test-"+str(Time.get_ticks_usec()))
	DirAccess.make_dir_recursive_absolute(folder)
	var png := folder+"/ref.png"
	var img := Image.create(80,40,false,Image.FORMAT_RGB8)
	img.fill(Color.SKY_BLUE)
	img.save_png(png)
	for mode in [4,0]:
		editor.load_preset("Килевой катер · проба")
		editor._set_mode(0)
		await settle()
		editor.underlay_toggle.button_pressed=true
		editor.underlay._choose()
		await settle()
		var image_dialog: FileDialog=null
		for child in editor.underlay.get_children():
			if child is FileDialog and child.visible:
				image_dialog=child
				break
		check(image_dialog!=null and not image_dialog.use_native_dialog and image_dialog.filters[0].contains("*.jpeg"),"fallback image picker opens with image filters")
		if image_dialog==null:
			tree.quit(1)
			return
		image_dialog.current_path=png
		image_dialog.get_ok_button().pressed.emit()
		await settle()
		check(editor.underlay.texture!=null and not is_instance_valid(image_dialog),"image picker imports and closes")
		editor.underlay.locked.button_pressed=true
		var bytes: String=editor.underlay.encoded
		editor._set_mode(mode)
		await settle()
		var path := folder+"/ship"+str(mode)+".json"
		var initial: String=editor.current_json()
		save_key()
		await settle()
		var first := dialog()
		check(first!=null and first.title=="Сохранить как","first save dialog mode %d" % mode)
		if first==null:
			tree.quit(1)
			return
		first.current_path=path
		first.get_ok_button().pressed.emit()
		await settle()
		check(editor.project_path==path and FileAccess.file_exists(path),"first file")
		check(editor.move_point(7,1,Vector2(0.75,0.75)),"edit bow")
		var changed: String=editor.current_json()
		save_key()
		await settle()
		check(dialog()==null and changed!=initial,"repeat without dialog")
		check(editor.undo() and editor.current_json()==initial,"save leaves undo intact")
		editor._project_action(1)
		await settle()
		var open_existing := dialog()
		check(open_existing!=null and not open_existing.use_native_dialog and open_existing.file_mode==FileDialog.FILE_MODE_OPEN_FILE,"fallback project picker opens")
		if open_existing==null:
			tree.quit(1)
			return
		open_existing.current_path=path
		open_existing.get_ok_button().pressed.emit()
		await settle()
		check(dialog()==null and editor.current_json()==changed and bytes!="" and editor.underlay.encoded==bytes and editor.underlay.locked.button_pressed,"reopen bow and underlay")
		editor._project_action(3)
		await settle()
		var alternate := dialog()
		check(alternate!=null,"explicit save as")
		if alternate:
			alternate.current_path=folder+"/alternate.json"
			alternate.get_cancel_button().pressed.emit()
			await settle()
		check(dialog()==null and editor.project_path==path,"cancel keeps original path")
		editor.move_point(7,1,Vector2(1.0,0.75))
		var next: String=editor.current_json()
		save_key()
		await settle()
		check(dialog()==null and next!=changed and editor.load_from(path) and editor.current_json()==next,"reuse opened path")
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)
		var preview := path.get_basename()+".preview.png"
		if FileAccess.file_exists(preview):
			DirAccess.remove_absolute(preview)
	DirAccess.remove_absolute(png)
	DirAccess.remove_absolute(folder)
	print("ACCEPTANCE SAVE: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
