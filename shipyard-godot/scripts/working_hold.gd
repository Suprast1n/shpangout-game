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
var deck_model: Node
var _panel := VBoxContainer.new()
var _hint := Label.new()
var _kind := OptionButton.new()
var _stow := OptionButton.new()
var _load := Button.new()
var _move := Button.new()
var _unload := Button.new()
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
	var origin:=_alongside(_origin,status.speed)
	var destination:=_alongside(_destination,status.speed)
	var open_hatch:=_hatch_open(int(status.zones.get("hatch_index",0)))
	var berth:=origin or destination
	var paused:=not ship.can_process()
	var flooded: bool=status.flooded
	_kind.disabled=m!=null
	_load.visible=m==null
	_move.visible=m!=null and origin
	_unload.visible=m!=null
	_load.disabled=m!=null or not origin or not open_hatch or paused or flooded
	_move.disabled=m==null or not origin or not open_hatch or paused or flooded
	_unload.disabled=m==null or not berth or not open_hatch or paused or flooded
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
	if not _receipt.is_empty():
		next=_receipt+"\n"+next
	var label: String="ГРУЗОВОЙ ТРЮМ · %s\nОсадка %.2f м · Дифферент %+.2f°\n%s\nЗаработано за рейсы: %d" % [
		line,status.draft,status.trim,next,status.earnings]
	if _hint.text!=label:
		_hint.text=label
	_sync_boxes(m,status.zones)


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
