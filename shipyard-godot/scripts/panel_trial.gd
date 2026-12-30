extends RefCounted
## Два помещения на одной барже. Единицы и состояния приходят из ShipSim.
const RATE := 120
const WATER := 19.2
const RIGHT_PITCH := [0.8,0.9,1.0,1.1]

static func start(ship, pitch: float) -> bool:
	if not ship.load_blueprint(FileAccess.get_file_as_string("res://blueprints/barge.json"),145000.,1.10):
		return false
	var a := {"Compartment":0}
	var b := {"Compartment":1}
	var graph := {
		"spatial":true,"sea_level":0.,"time":0.,"energy_j":0.,"rho":1025.,
		"power_budget_w":60000.,"bulkheads":[],"compartments":[],
		"openings":[
			{"name":"Непроницаемая дверь","kind":"Door","a":a,"b":b,"open":false,
				"area":1.8,"span":1.8,"z":1.1,"xy":[0.,0.],"cd":0.62,
				"door_seal":{"axis":1,"cabin":false,"frame":[-0.5,0.5,0.2,2.0]}},
			{"name":"Нижний шов","kind":"BulkheadRupture","a":a,"b":b,"open":false,
				"area":0.032,"span":0.008,"z":0.004,"xy":[0.,0.],"cd":0.62,"patch_factor":0.}
		],
		"panels":[{"seam":1,"door":0,"axis":0,"height_m":2.4,"pitch_m":pitch,"gauge_m":0.004}],
		"pumps":[{"name":"Осушение","from":0,"to":"Sea","on":false,
			"capacity_m3s":1.0,"power_w":50000.}]
	}
	for i in 2:
		graph.compartments.append({"name":"За дверью" if i else "Трюм","x_start":-2.+2.*i,
			"length":2.,"breadth":4.,"height":3.,"base_z":0.,"water":0. if i else WATER,
			"vented":true,"gamma":1.4,"air_volume0":24.})
	return ship.attach_flooding(JSON.stringify(graph))
