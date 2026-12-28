extends Node
const Comparison := preload("res://scripts/storm_comparison.gd")
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("HULL COMPARISON: ",label,": ",value)
	ok=ok and value

func finish(window: Comparison) -> Dictionary:
	if not window.start():
		return {}
	window.set_process(false)
	while window.active:
		window.pump(960,100000000)
	return window.result.duplicate(true)

func exercise() -> void:
	var tree:=get_tree()
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Баржа"):
		tree.quit(1)
		return
	var menu: MenuButton=editor.find_child("ProjectMenu",true,false)
	menu.get_popup().id_pressed.emit(9)
	var cmp: Comparison=editor.get_node_or_null("StormComparison")
	if cmp==null:
		tree.quit(1)
		return
	var a:=finish(cmp)
	check(Comparison.valid_reference(a) and a.length>1.0 and a.breadth>0.0 and a.draft>0.0
		and a.mass>0.0 and absf(a.seconds-180.0)<0.00001
		and a.review.frames.size()>50,"реальные размеры, весь прогон и самописец")
	if a.is_empty():
		tree.quit(1)
		return
	var old:=a.duplicate(true)
	for row in Comparison.END_FIELDS:
		old.erase(row[0])
	check(Comparison.valid_reference(old) and a.has("stern_force") and a.has("bow_wet")
		and Comparison.conclusion(old,a).contains("другой версии"),
		"старый эталон доступен для разбора, разница между версиями отключена")
	cmp.pin_result()
	var b:=finish(cmp)
	check(a==b and a.hash==b.hash and Comparison.conclusion(a,b).begins_with("Без заметной"),
		"два полных прогона одного чертежа совпали побитово")
	var path := "user://acceptance_hull_comparison.json"
	check(editor.save_to(path) and editor.load_from(path) and editor.storm_reference.hash==a.hash,
		"эталон и разбор сохранились в файле проекта")
	var changed: Dictionary=JSON.parse_string(editor.current_json())
	var points: Array=[]
	for i in changed.frames.size():
		var section: Array=changed.frames[i].section
		for j in section.size():
			points.append([i,j,float(section[j].x)*0.64,section[j].y])
	check(editor._apply_edit({"kind":"section_drag","frame":0,"points":points})
		and editor.storm_reference.hash==a.hash,"правка сечений не перезаписывает эталон")
	cmp.show_for(editor.current_json(),editor.storm_reference)
	var c:=finish(cmp)
	check(Comparison.valid_reference(c) and c.breadth<a.breadth and cmp.baseline.hash==a.hash
		and not Comparison.conclusion(a,c).begins_with("Без заметной"),
		"изменённый корпус даёт заметную разницу и не заменяет эталон")
	if not c.is_empty():
		print("HULL COMPARISON: хеш %s/%s; крен %.3f/%.3f; удары %d/%d; вода %.3f/%.3f"%[
			a.hash,c.hash,a.heel,c.heel,a.hits,c.hits,a.water_peak,c.water_peak])
	cmp.open_review(a)
	check(is_instance_valid(cmp.review) and cmp.review.get_child_count()>0,"разбор эталона открывается")
	cmp.open_review(c)
	check(is_instance_valid(cmp.review) and cmp.review.get_child_count()>0,"разбор текущего открывается")
	var shortened:=a.duplicate(true)
	shortened.seconds=25.0
	shortened.stop="submerged"
	check(Comparison.conclusion(shortened,b).contains("по-разному"),"при ранней остановке время сравнения оговорено")
	DirAccess.remove_absolute(path)
	print("ACCEPTANCE HULL COMPARISON: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
