extends Node
## Проверка на тестовом причале: штатная панель, кран и пространственная
## геометрия; часы можно двигать отдельно от физики. Грузовые команды
## полного рейса отдельно проверены в ядре и в сцене acceptance_strait.
const Crane := preload("res://scripts/coal_crane.gd")
const Hold := preload("res://scripts/working_hold.gd")
const Deck := preload("res://scripts/deck_surface.gd")
var ok:=true

class FixtureShip extends Node3D:
	var seconds:=0.0
	var stage:=1
	var berth:=1
	var hatch:=true
	var earnings:=0
	var manifests:=0
	var current: Variant={"kind":"steel","layout":"balanced","kg":320000.0}

	func simulation_time() -> float:
		return seconds

	func strait_berth_report() -> PackedInt32Array:
		return PackedInt32Array([stage,berth,0,int(hatch)])

	func working_hold_report() -> String:
		return JSON.stringify({"zones":{"hatch_index":0,"floor_z":2.5,"aft_x":-20.,"fore_x":20.},
			"hatches":[],"manifest":current,"earnings":earnings,"speed":0.0,"flooded":false,"draft":4.65,"trim":0.})

	func order_strait(action: int, layout: int) -> bool:
		if berth!=1 or not hatch:
			return false
		if stage==1 and action==1:
			current=null
			earnings+=1600
			stage=2
		elif stage==2 and action==0:
			current={"kind":"coal","layout":["balanced","fore","aft"][layout],"kg":200000.0}
			stage=3
		else:
			return false
		manifests+=1
		return true


class FixtureWalker extends Node:
	var deck_model: Node3D
	func set_openings(_rows: Array) -> void:
		pass


func _ready() -> void:
	exercise.call_deferred()


func check(value: bool, label: String) -> void:
	print("COAL CRANE: ",label,": ",value)
	ok=ok and value


func _advance(crane: Node3D,ship: FixtureShip,limit: int) -> void:
	for i in limit:
		ship.seconds+=0.1
		crane._process(0.1)
		if crane.ready_for_job():
			return


func exercise() -> void:
	var crane:=Crane.new()
	add_child(crane)
	crane.build(Vector2(-5100.,200.))
	var vessel:=FixtureShip.new()
	add_child(vessel)
	# Люк в створе портального крана, с осью в стороне от миделя.
	vessel.position=Vector3(-5031.,-4.65,186.)
	var deck:=Deck.new()
	vessel.add_child(deck)
	var cover:=MeshInstance3D.new()
	var solid:=BoxMesh.new()
	solid.size=Vector3(3.2,0.12,2.4)
	var surface:=SurfaceTool.new()
	surface.append_from(solid,0,Transform3D(Basis.IDENTITY,Vector3(24.,10.,1.15)))
	cover.mesh=surface.commit()
	deck.add_child(cover)
	deck.hatches[Deck.hatch_id(0)]={"mesh":cover,"open":true}
	var walker:=FixtureWalker.new()
	walker.deck_model=deck
	add_child(walker)
	var column:=VBoxContainer.new()
	add_child(column)
	var hold:=Hold.new()
	vessel.add_child(hold)
	hold.cargo_crane=crane
	hold.setup(vessel,walker,column,PackedVector2Array(),Vector2(-2300.,200.))
	hold.refresh(true)
	check(hold._strait_action.visible and not hold._strait_action.disabled
		and hold._strait_action.text=="Выгрузить сталь краном","на панели доступна выгрузка краном")
	hold._strait_action.pressed.emit()
	check(crane.busy() and vessel.manifests==0 and vessel.current.kind=="steel",
		"нажатие запускает подъём, но не удаляет груз")
	var parked: Vector3=crane.hook.position
	crane._process(2.0)
	check(crane.hook.position==parked,"пауза часов останавливает крюк")
	var suspended:=false
	var above_hatch:=false
	var went_to_quay:=false
	for i in 550:
		vessel.seconds+=0.1
		crane._process(0.1)
		if crane.bundle.visible:
			var p: Vector3=crane.bundle.global_position
			suspended=true
			above_hatch=above_hatch or p.distance_to(hold._target_cargo())<1.6
			went_to_quay=went_to_quay or p.z>205.0
		if crane.ready_for_job():
			break
	check(suspended and above_hatch and went_to_quay and vessel.manifests==1 and vessel.earnings==1600,
		"сталь идёт от люка к берегу; выплата ровно один раз после переноса")
	hold.refresh(true)
	hold._strait_action.pressed.emit()
	check(crane.busy() and vessel.current==null and vessel.manifests==1,"погрузка начинается с пустым трюмом")
	vessel.hatch=false
	_advance(crane,vessel,400)
	check(crane.ready_for_job() and vessel.manifests==1 and vessel.current==null
		and not crane.bundle.visible,"закрытие люка не создаёт и не оплачивает груз")
	vessel.hatch=true
	hold.refresh(true)
	hold._stow.select(2)
	hold._strait_action.pressed.emit()
	var below:=false
	for i in 550:
		vessel.seconds+=0.1
		crane._process(0.1)
		if crane.bundle.visible and crane.bundle.global_position.y<4.8 and crane.bundle.global_position.z<198.:
			below=true
		if crane.ready_for_job():
			break
	check(below and vessel.manifests==2 and vessel.current!=null and vessel.current.kind=="coal"
		and vessel.current.layout=="aft" and vessel.earnings==1600,"уголь опускается в люк и появляется в выбранной укладке")
	hold._strait_action.pressed.emit()
	check(vessel.manifests==2,"повторное нажатие после погрузки не дублирует груз")
	print("ACCEPTANCE COAL CRANE: ","PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)
