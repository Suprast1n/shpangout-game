extends RefCounted
## Модельный срез баржи. Все варианты несут один и тот же начальный слой воды.
enum Layout { FREE, DIVIDED, FULL }
const LENGTH := 4.0
const WIDTH := 6.0
const DEPTH := 0.4
const DRY_KG := 145000.0
const SETTLE := 600
const AMPLITUDE := 0.28

static func start(ship, layout: int) -> bool:
	var hull := FileAccess.get_file_as_string("res://blueprints/barge.json")
	if not ship.load_blueprint(hull, DRY_KG, 1.1):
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
	var count := 3 if layout == Layout.DIVIDED else 1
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
