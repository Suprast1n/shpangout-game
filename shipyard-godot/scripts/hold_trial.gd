extends RefCounted
## Один корпус и один проём во всех опытах. X=0, левый борт Y=-3.
const HULL := "res://blueprints/barge.json"
const LIP := Vector3(0,1.52,3)
const SIZE := Vector2(0.55,0.36)
const OPEN := 0
const CLOSED := 1
const RETURN := 2

static func start(ship, mode: int, legacy_probe := false) -> int:
	var net: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://blueprints/barge_flooding.json"))
	net.spatial = true
	net.compartments = [net.compartments[1]]
	net.compartments[0].water = 84. if mode == RETURN else 0.
	net.openings = []
	net.bulkheads = []
	net.pumps = []
	# В опыте с обратным течением часть балласта заменена водой, осадка та же.
	var dry_mass: float = 1025.0*(120.*1.26 - net.compartments[0].water)
	if not ship.load_blueprint(FileAccess.get_file_as_string(HULL),dry_mass,1.2) or not ship.attach_flooding(JSON.stringify(net)):
		push_error(ship.last_error())
		return -1
	ship.set_coupled_water(true)
	ship.set_directed_spectrum("jonswap",12.,40000.,42,80.)
	if legacy_probe:
		return ship.make_breach(0,SIZE.x*SIZE.y,LIP.y)
	var index: int = ship.make_side_breach(0,SIZE.x*SIZE.y,LIP.y,SIZE.y,true)
	if mode == CLOSED:
		ship.order_opening(index,false,0.)
	return index
