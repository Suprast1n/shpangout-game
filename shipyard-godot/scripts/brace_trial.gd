extends RefCounted
## Обычный чертёж с верфи. Различается только толщина профиля №5.
const Parts := preload("res://scripts/bench/yard_parts.gd")
const RATE := 120
const MASS := 283000.
var ship
var door_panel := -1
var receivers := []

func _init(sim) -> void:
	ship = sim

static func blueprint(mm: int) -> String:
	return JSON.stringify(design(mm))

static func design(mm: int) -> Dictionary:
	var h: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://blueprints/barge.json"))
	h.name = "Нагрузка на стойки"
	h.parts = []
	for x in [-1.,0.,1.]:
		var part: Dictionary = Parts.wall(true,x,-3.,3.,0.,3.,"steel").part
		part.gauge_mm = 8 if x==0. else 24
		h.parts.append(part)
	h.parts.append({"kind":"door","material":"steel","a":[0.,0.15,0.2],"b":[0.,0.45,2.]})
	var blocks := []
	for i in range(-4,5):
		var b := Parts.item(i+5,"webframe",0.,i*0.6,0.,[0.12,0.16,3.])
		if i==0:
			b.axes = [3,2,-1]
			b.gauge_mm = mm
		else:
			b.gauge_mm = 4 if absi(i)==1 else 12
		blocks.append(b)
	h.workbench = {"step_cm":1,"bounds":[2400,800,400],"blocks":blocks,"links":[]}
	return h

func start(mm: int) -> bool:
	receivers.clear()
	door_panel = -1
	if not ship.load_blueprint(blueprint(mm),MASS,1.1) or not ship.attach_build():
		return false
	var net: Dictionary = JSON.parse_string(JSON.parse_string(ship.trial_save()).recipe.flooding_json)
	for i in net.compartments.size():
		if net.compartments[i].x_start==0.:
			receivers.append(i)
	for i in net.panels.size():
		if net.panels[i].door!=null:
			door_panel = i
			var door := int(net.panels[i].door)
			var source := int(net.openings[door].b.Compartment)
			return ship.order_opening(door,false,0.) and ship.make_breach(source,0.6,0.4)>=0
	return false

func behind_m3() -> float:
	var volume := 0.
	for c in JSON.parse_string(ship.flooding_report()).compartments:
		if receivers.has(int(c.index)):
			volume += c.water_m3
	return volume
