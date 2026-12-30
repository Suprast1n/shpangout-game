extends RefCounted
## Мгновенная нагрузка на глухой лист. Два одинаковых опыта с разным учётом
## вытеснения. Количество воды за дверью считаем по расходу за каждый такт.
const Brace := preload("res://scripts/brace_trial.gd")
const Parts := preload("res://scripts/bench/yard_parts.gd")
const RATE := 120
const LEVEL := 0.70
const PROBES := [0.125,0.375,0.625,0.875,1.125,1.375,1.625,1.875]
var ship
var door := -1
var direction := 0.
var middle := -1
var far := -1
var rooms := []
var flow := 0.
var litres := 0.
var capacity := 0.
var depth := PackedFloat64Array()

func _init(sim) -> void:
	ship = sim

func drawing() -> String:
	return blueprint()

static func blueprint() -> String:
	var h := Brace.design(2)
	h.name = "Волна от переборки"
	h.parts = h.parts.filter(func(p):return p.kind!="door")
	h.parts.append(Parts.wall(true,2.,-3.,3.,0.,3.,"steel").part)
	h.parts.append({"kind":"floor","material":"steel","a":[-1.,-3.,.20],"b":[2.,3.,.20]})
	h.parts.append({"kind":"door","material":"steel","a":[1.,-.6,.20],"b":[1.,.6,2.4]})
	return JSON.stringify(h)

# После разбора JSON Godot хранит даже индексы как float. При сборке
# начального состояния возвращаем целые числа для serde.
static func integers(v):
	if v is Dictionary:
		for key in v:
			v[key] = integers(v[key])
	elif v is Array:
		for i in v.size():
			v[i] = integers(v[i])
	elif v is float and v==floorf(v):
		return int(v)
	return v

func start(moving: bool, opened: bool) -> bool:
	litres = 0.
	flow = 0.
	capacity = 0.
	rooms.clear()
	door = -1
	middle = -1
	far = -1
	if not ship.load_blueprint(blueprint(),243000.,1.1) or not ship.attach_build():
		return false
	var net: Dictionary = JSON.parse_string(JSON.parse_string(ship.trial_save()).recipe.flooding_json)
	# В обоих вариантах изолируем вытеснение воды от удара по опорам.
	net.erase("floor_strikes")
	for p in net.panels:
		p.erase("weld")
	if not moving:
		net.bracing.erase("local")
	for i in net.compartments.size():
		var c: Dictionary = net.compartments[i]
		if c.base_z==0.20 and c.x_start>=-1. and c.x_start<2.:
			c.water = c.length*c.breadth*(1.55 if c.x_start<0. else LEVEL)
			if c.x_start==0.:
				rooms.append(i)
				if absf(c.y_center)<.001:
					middle = i
			if c.x_start==1. and absf(c.y_center)<.001:
				far = i
	for k in net.openings.size():
		var o: Dictionary = net.openings[k]
		if o.kind=="Door":
			door = k
			direction = 1. if int(o.a.Compartment)==middle else -1.
			o.open = opened
	if mini(door,mini(middle,far))<0:
		return false
	return ship.attach_flooding(JSON.stringify(integers(net),"",false,true))

func step() -> bool:
	ship.advance_ticks(1)
	var sample: PackedFloat64Array = ship.opening_sample(door)
	if sample.size()!=4:
		return false
	flow = direction*sample[0]*1000.
	litres += flow/RATE
	depth.clear()
	for x in PROBES:
		var h: float = ship.floor_depth_at(middle if x<1. else far,x,.15)
		if h<0. or not is_finite(h):
			return false
		depth.append(h)
	capacity = 0.
	var shifts: PackedFloat64Array = ship.wall_volume_shifts()
	for room in rooms:
		capacity += shifts[room]*1000.
	return true
