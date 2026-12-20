extends Node
## Открытие отдельной сцены из меню, проход через порог без смены камеры.
var ok:=true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("PROMENADE: ",label,": ",value)
	ok=ok and value


func key(scene: Node,key_code: Key) -> void:
	var event:=InputEventKey.new()
	event.physical_keycode=key_code
	event.keycode=key_code
	event.pressed=true
	scene._unhandled_input(event)


func exercise() -> void:
	var tree:=get_tree()
	tree.current_scene=null
	tree.change_scene_to_file(TrialSession.MENU)
	await tree.scene_changed
	var menu:=tree.current_scene
	var launch: Button=menu.get_node_or_null("%Promenade")
	if launch==null:
		tree.quit(1)
		return
	launch.pressed.emit()
	await tree.scene_changed
	var deck=tree.current_scene
	if deck.scene_file_path!="res://scenes/promenade_trial.tscn" or deck.get("view")==null:
		tree.quit(1)
		return
	check(deck.view.current and deck.actor.position.x<2.0 and deck.gallery_glass.get_child_count()==6,
		"меню открывает закрытую галерею с шестью настоящими прозрачными проёмами")
	var first_camera: Camera3D=deck.view
	var was_energy: float=deck.sun.light_energy
	key(deck,KEY_T)
	check(deck._cloudy and deck.sun.light_energy<was_energy and deck._heading.text.contains("Пасмурно"),
		"пасмурный режим меняет источники света и материал моря")
	key(deck,KEY_T)
	Input.action_press("walk_forward")
	for i in 590:
		await tree.physics_frame
		if deck.actor.position.x>14.1:
			break
	Input.action_release("walk_forward")
	check(deck.actor.position.x>12.0 and deck.actor.is_on_floor() and deck.view==first_camera and
		deck._heading.text.contains("Открытый борт"),"игрок проходит через порог той же камерой, по непрерывной палубе")
	Input.action_press("walk_right")
	for i in 90:
		await tree.physics_frame
	Input.action_release("walk_right")
	check(deck.actor.position.z<5.29 and deck.actor.position.z>4.0 and deck.actor.is_on_floor(),
		"ограждение удерживает игрока у открытого борта")
	var before: float=deck.actor.position.y
	Input.action_press("walk_jump")
	var raised:=false
	for i in 20:
		await tree.physics_frame
		raised=raised or deck.actor.position.y>before+0.12
	Input.action_release("walk_jump")
	check(raised,"доступна привычная команда прыжка")
	key(deck,KEY_ESCAPE)
	await tree.scene_changed
	check(tree.current_scene.scene_file_path==TrialSession.MENU and Input.mouse_mode==Input.MOUSE_MODE_VISIBLE,
		"Esc возвращает в меню и освобождает указатель")
	print("ACCEPTANCE PROMENADE: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
