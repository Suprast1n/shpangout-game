extends RefCounted
## Модельный срез баржи. Все варианты несут один и тот же начальный слой воды.
enum Layout { FREE, DIVIDED, FULL, PORTS, LOW, ACCIDENT }
const LENGTH := 4.0
const WIDTH := 6.0
const DEPTH := 0.4
const DRY_KG := 145000.0
const SETTLE := 600
const AMPLITUDE := 0.28
const HIGH_KG := 3.10
const HOLE_X := [-16./13., 0., 16./13.]
const HOLE_W := 0.24
const HOLE_H := 0.22
const SILL := 0.05
const RIM := 0.41
const STRIPS := 13
const WINDOW_Z := 2.46
const WINDOW_W := 0.5625
const WINDOW_H := 0.64
const WINDOW := 6

static func has_ports(layout: int) -> bool:
	return layout in [Layout.PORTS, Layout.LOW, Layout.ACCIDENT]

static func _cut(k: int, x: float, z: float, w: float, h: float) -> Dictionary:
	return {
		"name":"Проём №%d" % (k+1), "kind":"Door", "open":true, "cd":0.62,
		"a":{"Compartment":k}, "b":{"Compartment":k+1},
		"xy":[x,2.*k-1.], "area":w*h, "span":h, "z":z+h/2.
	}

static func _openings(layout: int) -> Array:
	var result := []
	# Створки всех шести вырезов управляются одной командой.
	for k in 2:
		for x in HOLE_X:
			var port := _cut(k,x,SILL,HOLE_W,HOLE_H)
			port.component_id = 1
			result.append(port)
	if layout==Layout.LOW:
		# Вдоль открытой кромки берём местный напор, каждая полоса
		# покрывает только свою часть длины. Направление может различаться.
		var dx := LENGTH/STRIPS
		for k in 2:
			for i in STRIPS:
				var top := _cut(k,(i+0.5)*dx-LENGTH/2.,RIM,dx,3.-RIM)
				top.name = "Над кромкой №%d" % (k+1)
				result.append(top)
	elif layout==Layout.ACCIDENT:
		result.append({
			"name":"Бортовое окно ЛБ", "kind":"Window", "open":true, "operable":true,
			"a":"Sea", "b":{"Compartment":0}, "xy":[0.,-WIDTH/2.], "cd":0.62,
			"area":WINDOW_W*WINDOW_H, "z":WINDOW_Z, "span":WINDOW_H
		})
	return result

static func start(ship, layout: int) -> bool:
	var hull := FileAccess.get_file_as_string("res://blueprints/barge.json")
	var kg := HIGH_KG if layout==Layout.ACCIDENT else 1.1
	if not ship.load_blueprint(hull, DRY_KG, kg):
		return false
	var net := {
		"compartments": [], "openings": [], "bulkheads": [], "pumps": [],
		"spatial": true, "inertial": true, "current_feedback": true,
		"time": 0., "energy_j": 0., "power_budget_w": 0., "sea_level": 0., "rho": 1025.
	}
	if layout != Layout.FULL:
		net.flow_floor = 0.
		net.floor_reflection = true
		net.floor_meeting = true
		net.distributed_inertia = true
	if has_ports(layout):
		net.local_heads = true
		net.large_angles = true
		net.wall_contact = true
		net.openings = _openings(layout)
	var count := 3 if layout == Layout.DIVIDED or has_ports(layout) else 1
	var span := WIDTH / count
	var height := DEPTH if layout == Layout.FULL else 3.
	for i in count:
		net.compartments.append({
			"name":"Трюм %d" % (i+1), "x_start": -LENGTH/2.,
			"length": LENGTH, "breadth": span, "base_z": 0., "height": height,
			"y_center": (i+0.5)*span-WIDTH/2., "vented": true, "gamma": 1.4,
			"air_volume0": LENGTH*span*height, "water": LENGTH*span*DEPTH
		})
	if not ship.attach_flooding(JSON.stringify(net)):
		return false
	ship.advance_ticks(SETTLE)
	return true
