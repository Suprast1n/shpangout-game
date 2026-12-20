extends Node3D
## Один игровой заказ: верфь → Мысовой причал. Ни телепорта, ни выплаты в море.
const DeckSurface := preload("res://scripts/deck_surface.gd")
const REST_SPEED := 0.35
const ORIGIN_COPY := "Прижмитесь бортом к причалу верфи."
const DEST_COPY := "Доставьте груз к Мысовому причалу."
const LAYOUT_IDS := ["balanced","fore","aft"]
const KIND_IDS := ["steel","coal"]
const KIND_NAMES := ["Сталь","Уголь"]

var ship: Node
var onboard: Node
var deck_model: Node3D
var cargo_crane: Node3D
var _panel := VBoxContainer.new()
var _hint := Label.new()
var _kind := OptionButton.new()
var _stow := OptionButton.new()
var _load := Button.new()
var _move := Button.new()
var _unload := Button.new()
var _strait_hint := Label.new()
var _strait_action := Button.new()
var _strait_cancel := Button.new()
var _strait_receipt := ""
var _lift_local := Vector3.ZERO
var _lift_size := Vector2.ZERO
var _lift_deck := Vector3.ZERO
var _boxes := StaticBody3D.new()
var _origin := {}
var _destination := {}
var _enabled := false
var _shown := ""
var _receipt := ""


func setup(vessel: Node, walker: Node, column: VBoxContainer, edge: PackedVector2Array,
		cape: Vector2) -> void:
	ship=vessel
	onboard=walker
	deck_model=walker.deck_model
	_boxes.collision_layer=1 << 8 # слой WALK_LAYER; не участвует в гидростатике
	_boxes.collision_mask=0
	_boxes.process_mode=Node.PROCESS_MODE_ALWAYS
	add_child(_boxes)
	if edge.size()>2:
		var mid:=edge.size() >> 1
		var point:=edge[mid]
		var tangent:=(edge[mid+1]-edge[mid-1]).normalized()
		_origin={"point":point,"tangent":tangent,"water":Vector2.LEFT,
			"half":maxf(24.0,edge[0].distance_to(edge[-1])*0.5)}
	_destination={"point":cape,"tangent":Vector2.RIGHT,"water":Vector2.UP,"half":153.0}
	_panel.name="WorkingHoldPanel"
	column.add_child(_panel)
	_hint.name="HoldReadout"
	_hint.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	_panel.add_child(_hint)
	for caption: String in ["Сталь · до 320 т","Уголь · до 200 т"]:
		_kind.add_item(caption)
	for caption: String in ["Поровну","В носовую часть","В кормовую часть"]:
		_stow.add_item(caption)
	var selectors:=HBoxContainer.new()
	_panel.add_child(selectors)
	for node: Control in [_kind,_stow]:
		node.focus_mode=Control.FOCUS_NONE
		node.size_flags_horizontal=Control.SIZE_EXPAND_FILL
		selectors.add_child(node)
	for node: Control in [_load,_move,_unload]:
		node.focus_mode=Control.FOCUS_NONE
		_panel.add_child(node)
	_load.text="Принять груз на верфи"
	_move.text="Переложить груз"
	_unload.text="Выгрузить"
	_load.pressed.connect(_order.bind(0))
	_move.pressed.connect(_order.bind(1))
	_unload.pressed.connect(_deliver)
	_strait_hint.name="StraitContract"
	_strait_hint.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	_panel.add_child(_strait_hint)
	_strait_action.name="StraitCargo"
	_strait_cancel.name="CancelStraitCargo"
	for node: Button in [_strait_action,_strait_cancel]:
		node.focus_mode=Control.FOCUS_NONE
		_panel.add_child(node)
	_strait_action.pressed.connect(_order_strait.bind(false))
	_strait_cancel.pressed.connect(_order_strait.bind(true))
	_strait_cancel.text="Вернуть груз отправителю"
	if cargo_crane:
		cargo_crane.finished.connect(_crane_finished)
	_panel.hide()


func _alongside(berth: Dictionary, speed: float) -> bool:
	if berth.is_empty() or speed>REST_SPEED:
		return false
	var p:=Vector2(global_position.x,global_position.z)
	var delta: Vector2=p-berth.point
	var heading:=Vector2(global_basis.x.x,global_basis.x.z).normalized()
	var along: Vector2=berth.tangent
	var water: Vector2=berth.water
	var distance:=delta.dot(water)
	return absf(delta.dot(along))<=float(berth.half) and distance>=0.0 and distance<30.0 		and absf(heading.dot(along))>=0.91


func _hatch_open(index: int) -> bool:
	if not deck_model:
		return false
	var id := DeckSurface.hatch_id(index)
	return deck_model.hatches.has(id) and bool(deck_model.hatches[id].open)


func refresh(afloat: bool) -> void:
	_enabled=afloat
	if not afloat:
		_panel.hide()
		return
	var status: Variant=JSON.parse_string(ship.working_hold_report())
	_panel.visible=status is Dictionary and not status.is_empty()
	if not _panel.visible:
		_sync_boxes(null,{})
		return
	onboard.set_openings(status.hatches)
	var m: Variant=status.manifest
	var route: PackedInt32Array=ship.strait_berth_report()
	var strait_cargo:=not route.is_empty() and route[0]%2==1
	var origin:=_alongside(_origin,status.speed)
	var destination:=_alongside(_destination,status.speed)
	var open_hatch:=_hatch_open(int(status.zones.get("hatch_index",0)))
	var berth:=origin or destination
	var paused:=not ship.can_process()
	var flooded: bool=status.flooded
	_kind.disabled=m!=null
	_load.visible=m==null
	_move.visible=m!=null and origin and not strait_cargo
	_unload.visible=m!=null and not strait_cargo
	_load.disabled=m!=null or not origin or not open_hatch or paused or flooded
	_move.disabled=m==null or not origin or not open_hatch or paused or flooded
	_unload.disabled=m==null or not berth or not open_hatch or paused or flooded or strait_cargo
	_unload.text="Сдать груз в Мысовом причале" if destination else "Снять груз на верфи"
	var line: String="Трюм пуст" if m==null else "%s · %.0f т · %s" % [
		KIND_NAMES[KIND_IDS.find(m.kind)],float(m.kg)*0.001,
		["поровну","в носовой части","в кормовой части"][LAYOUT_IDS.find(m.layout)]]
	var next:=ORIGIN_COPY if m==null else DEST_COPY
	if flooded:
		next="Грузовые операции недоступны на затопленном судне."
	elif paused:
		next="P — продолжить моделирование."
	elif (origin or (destination and m!=null)) and not open_hatch:
		next="F — выйти на палубу, E — открыть грузовой люк."
	elif origin and m==null:
		next="Заказ: верфь → Мысовой причал (M — карта)."
	elif destination and m!=null:
		next="Груз можно сдать."
	if strait_cargo:
		next="Заказ пролива: груз принимают только у указанного причала."
	_refresh_strait(route,m,paused or flooded,status.zones)

	if not _receipt.is_empty():
		next=_receipt+"\n"+next
	var label: String="ГРУЗОВОЙ ТРЮМ · %s\nОсадка %.2f м · Дифферент %+.2f°\n%s\nЗаработано за рейсы: %d" % [
		line,status.draft,status.trim,next,status.earnings]
	if _hint.text!=label:
		_hint.text=label
	_sync_boxes(m,status.zones)


func _refresh_strait(route: PackedInt32Array, manifest: Variant, blocked: bool, zones: Dictionary) -> void:
	var enabled:=route.size()==4
	_strait_hint.visible=enabled
	_strait_action.hide()
	_strait_cancel.hide()
	if not enabled:
		return
	var stage:=route[0]
	var at:=route[1]
	var hatch:=route[3]!=0
	var stop_at:=0 if stage==0 or stage==3 else 1
	var label: String="РЕЙС ЧЕРЕЗ ПРОЛИВ · %s" % [
		["Сталь: принять у Мысового причала","Сталь: сдать в Угольной гавани",
		"Уголь: принять в Угольной гавани","Уголь: сдать у Мысового причала"][stage]]
	if route[2]>0:
		label+="
Круговых рейсов: %d"%route[2]
	if at==stop_at and not hatch:
		label+="
F — на палубу, E — открыть грузовой люк."
	if stage%2==0 and at==stop_at and manifest!=null:
		label+="
Сначала освободите трюм от местного груза."
	if not _strait_receipt.is_empty():
		label+="
"+_strait_receipt
	var local_crane:=at==1 and stop_at==1 and cargo_crane!=null
	if cargo_crane and cargo_crane.busy():
		label+="
"+cargo_crane.status()
	if local_crane and hatch and not blocked and cargo_crane.ready_for_job():
		if not _set_lift(zones):
			label+="
Подведите грузовой люк под стрелу крана."
	if label!=_strait_hint.text:
		_strait_hint.text=label
	_strait_action.visible=at==stop_at
	_strait_action.disabled=blocked or not hatch or (stage%2==0 and manifest!=null)
	_strait_action.text=["Принять сталь","Сдать сталь","Принять уголь","Сдать уголь"][stage]
	_strait_cancel.visible=stage%2==1 and at==1-stop_at
	_strait_cancel.disabled=blocked or not hatch
	_strait_cancel.text="Вернуть груз отправителю"
	if local_crane:
		_strait_action.text=["","Выгрузить сталь краном","Погрузить уголь краном",""][stage]
		_strait_action.disabled=_strait_action.disabled or not cargo_crane.ready_for_job() or not _set_lift(zones)
	if cargo_crane and cargo_crane.busy():
		_strait_action.hide()
		_strait_cancel.show()
		_strait_cancel.disabled=not ship.can_process()
		_strait_cancel.text="Отменить подъём"


func _set_lift(zones: Dictionary) -> bool:
	_lift_size=Vector2.ZERO
	if not deck_model:
		return false
	var id:=DeckSurface.hatch_id(int(zones.get("hatch_index",-1)))
	if not deck_model.hatches.has(id):
		return false
	var leaf: Dictionary=deck_model.hatches[id]
	var mesh: MeshInstance3D=leaf.mesh
	# AABB крышки в корабельской СК: поворот створки не сдвигает сам проём.
	var box:=mesh.mesh.get_aabb()
	_lift_size=Vector2(box.size.x,box.size.z)
	_lift_deck=box.get_center()
	_lift_local=_lift_deck
	_lift_local.y=minf(_lift_deck.y-0.8,float(zones.floor_z)+0.70)
	return minf(_lift_size.x/2.7,_lift_size.y/1.82)>=0.35 and cargo_crane.can_reach(deck_model.to_global(_lift_deck))


func _target_cargo() -> Vector3:
	return deck_model.to_global(_lift_local)


func _permit_lift(stage: int) -> bool:
	if not _enabled or not is_instance_valid(deck_model):
		return false
	var route: PackedInt32Array=ship.strait_berth_report()
	return route.size()==4 and route[0]==stage and route[1]==1 and route[3]!=0 and cargo_crane.can_reach(deck_model.to_global(_lift_deck))


func _crane_finished(ok: bool, message: String) -> void:
	if not ok:
		_strait_receipt=message
	refresh(_enabled)


func _order_strait(cancel: bool) -> void:
	if not _enabled or not ship.can_process():
		return
	if cargo_crane and cargo_crane.busy():
		if cancel:
			cargo_crane.cancel()
		return
	var route: PackedInt32Array=ship.strait_berth_report()
	if route.size()!=4:
		return
	var action:=2 if cancel else route[0]%2
	if not cancel and route[1]==1 and route[0] in [1,2] and cargo_crane:
		var state: Dictionary=JSON.parse_string(ship.working_hold_report())
		if state.is_empty() or state.flooded or not _set_lift(state.zones):
			return
		var stage: int=route[0]
		var layout:=_stow.selected
		if cargo_crane.start(ship,_target_cargo,_permit_lift.bind(stage),
				_commit_strait.bind(action,layout),stage==2,_lift_size):
			_strait_receipt=""
			refresh(_enabled)
		return
	_commit_strait(action,_stow.selected)


func _commit_strait(action: int,layout: int) -> bool:
	var before: Dictionary=JSON.parse_string(ship.working_hold_report())
	if not ship.order_strait(action,layout):
		return false
	var after: Dictionary=JSON.parse_string(ship.working_hold_report())
	_strait_receipt=""
	if action==1:
		_strait_receipt="Груз принят · +%d"%(int(after.earnings)-int(before.earnings))
	refresh(_enabled)
	return true


func _order(action: int) -> void:
	if not _enabled:
		return
	refresh(true)
	match action:
		0:
			if _load.disabled:
				return
		1:
			if _move.disabled:
				return
		2,3:
			if _unload.disabled:
				return
			var state: Dictionary=JSON.parse_string(ship.working_hold_report())
			if (action==3)!=_alongside(_destination,state.speed):
				return
	var before: Dictionary=JSON.parse_string(ship.working_hold_report())
	if ship.order_working_hold(action,_kind.selected,_stow.selected):
		var after: Dictionary=JSON.parse_string(ship.working_hold_report())
		_receipt="" if action!=3 else "Груз принят. Выплата: +%d." % int(after.earnings-before.earnings)
		refresh(_enabled)


func _deliver() -> void:
	var state: Variant=JSON.parse_string(ship.working_hold_report())
	if state is Dictionary and not state.is_empty():
		_order(3 if _alongside(_destination,state.speed) else 2)


func _sync_boxes(m: Variant,zones: Dictionary) -> void:
	var key: String="" if m==null else "%s:%s:%s" % [m.kind,m.layout,m.kg]
	if key==_shown:
		return
	_shown=key
	for old in _boxes.get_children():
		_boxes.remove_child(old)
		old.queue_free()
	if m==null:
		return
	var coal: bool=m.kind=="coal"
	var size:=Vector3(2.35,1.3,1.65) if coal else Vector3(2.5,1.3,1.62)
	var material:=StandardMaterial3D.new()
	material.albedo_color=Color("#41372c") if coal else Color("#4a606b")
	material.roughness=0.93 if coal else 0.62
	material.metallic=0.0 if coal else 0.45
	var mesh:=BoxMesh.new()
	mesh.size=size
	mesh.material=material
	var collision:=BoxShape3D.new()
	collision.size=size
	for section in ["aft","fore"]:
		if m.layout!="balanced" and m.layout!=section:
			continue
		var x: float = zones.aft_x if section=="aft" else zones.fore_x
		var offsets := [-1.4,1.4] if m.layout=="balanced" else [-4.2,-1.4,1.4,4.2]
		for dx: float in offsets:
			for z in [-1.8,1.8]:
				var pos:=Vector3(x+dx,float(zones.floor_z)+size.y*0.5,z)
				var prop:=MeshInstance3D.new()
				prop.mesh=mesh
				prop.position=pos
				_boxes.add_child(prop)
				var col:=CollisionShape3D.new()
				col.position=pos
				col.shape=collision
				_boxes.add_child(col)
