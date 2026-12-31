extends "res://scripts/strike_trial.gd"
## Сравнение при одинаковых стойках и волне. В одном трюме заранее
## закрыт пластырем сквозной разрыв нижней кромки заданной длины.
const POST_ID := 6
const CENTRES := [-.9, -.3, .3, .9]
var reinforced := false
var damaged := false
var crack_mm := 360
var panels := []
var transfer := PackedFloat64Array()
var rates := PackedFloat64Array()
var first_flow := -1.

func drawing() -> String:
	var h: Dictionary = JSON.parse_string(super.drawing())
	for b in h.workbench.blocks:
		if b.id == POST_ID:
			b.gauge_mm = 3 if reinforced else 2
	return JSON.stringify(Squeeze.integers(h), "", false, true)

func start(with_crack: bool, thin: bool) -> bool:
	reinforced = not thin
	damaged = with_crack
	first_flow = -1.
	panels.clear()
	if not super.start(true, false):
		return false
	var posts: Array = JSON.parse_string(ship.brace_report())
	for i in posts.size():
		if posts[i].id == POST_ID:
			post = i
			capacity = posts[i].capacity_n
			return true
	return false

func prepare_wave(net: Dictionary) -> float:
	for x in CENTRES:
		for i in net.panels.size():
			var p: Dictionary = net.panels[i]
			var seam: Dictionary = net.openings[p.seam]
			if p.axis == 1 and p.height_m > 2. and absf(seam.xy[0] - x) < .001:
				var left: bool = net.compartments[seam.a.Compartment].y_center < 0.
				panels.append([i, 1. if left else -1.])
				break
	if panels.size() != CENTRES.size():
		return -1.
	if damaged:
		var torn: Dictionary = net.panels[panels[1][0]]
		torn.weld.depth_m = torn.gauge_m
		torn.weld.half_m = float(crack_mm) / 2000.
		torn.patched = true
	transfer.resize(panels.size())
	rates.resize(panels.size())
	# Оба пролёта по сторонам проверяемой стойки.
	strips = panels.slice(2)
	return .72

func step() -> bool:
	if not super.step():
		return false
	var forces: PackedFloat64Array = ship.panel_transfers_n()
	for k in panels.size():
		var i: int = panels[k][0]
		if i >= forces.size():
			return false
		transfer[k] = forces[i] * panels[k][1]
		rates[k] = ship.panel_sample(i)[8] * panels[k][1] * 1000.
		if rates[k] != 0. and first_flow < 0.:
			first_flow = ship.simulation_time()
	return true
