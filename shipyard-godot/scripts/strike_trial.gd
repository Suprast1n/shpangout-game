extends RefCounted
## Одна баржа в двух расчётах. Источник воды слева по борту, приёмник справа.
## Отказ стойки, остаточный изгиб, швы и расход определяет ядро.
const Brace := preload("res://scripts/brace_trial.gd")
const Squeeze := preload("res://scripts/squeeze_trial.gd")
const Parts := preload("res://scripts/bench/yard_parts.gd")
const DEPTH := 1.325
const PERIOD := 3.5
const AMPLITUDE := 0.85
var ship
var profile := 2
var strips := []
var post := -1
var capacity := 0.
var force := 0.
var peak := 0.
var dynamic := 0.
var max_dynamic := 0.
var failed := -1.
var leaked := -1.
var heel := 0.
var gap := 0.
var flow := 0.
var receivers := []
# За переборкой соединены три полосы настила. Суммируем их запас
# по запросу приборов. При прогибе стены плоскость Y=0 уже не граница трюмов.
var litres: float:
	get:
		var volume := 0.
		for room in JSON.parse_string(ship.flooding_report()).compartments:
			if receivers.has(int(room.index)):
				volume += room.water_m3
		return volume*1000.

func _init(sim) -> void:
	ship = sim

func drawing() -> String:
	var h := Brace.design(profile)
	h.name = "Удар в продольную переборку"
	h.parts = []
	for x in [-3.,3.]:
		var part: Dictionary = Parts.wall(true,x,-3.,3.,0.,3.,"steel").part
		part.gauge_mm = 24
		h.parts.append(part)
	var wall: Dictionary = Parts.wall(false,0.,-3.,3.,.20,3.,"steel").part
	wall.gauge_mm = 2
	h.parts.append(wall)
	h.parts.append({"kind":"floor","material":"steel","a":[-3.,-3.,.20],"b":[3.,3.,.20]})
	h.parts.append({"kind":"door","material":"steel","a":[3.,1.,.20],"b":[3.,2.,2.4]})
	for i in range(-4,5):
		var b := Parts.item(i+5,"webframe",i*.6,0.,0.,[.16,.12,3.])
		b.gauge_mm = profile if i==0 else 6
		h.workbench.blocks[i+4] = b
	return JSON.stringify(h)

func start(impact: bool,thin: bool) -> bool:
	profile = 2 if thin else 3
	strips.clear()
	receivers.clear()
	peak = 0.
	max_dynamic = 0.
	failed = -1.
	leaked = -1.
	post = -1
	if not ship.load_blueprint(drawing(),145000.,1.1) or not ship.attach_build():
		return false
	var net: Dictionary = JSON.parse_string(JSON.parse_string(ship.trial_save()).recipe.flooding_json)
	if not net.get("floor_strikes",false):
		return false
	if not impact:
		net.erase("floor_strikes")
	for i in net.compartments.size():
		var c: Dictionary = net.compartments[i]
		if c.base_z==.20 and c.x_start>=-3. and c.x_start<3.:
			if c.y_center<0.:
				c.water = c.length*c.breadth*DEPTH
			else:
				receivers.append(i)
	for o in net.openings:
		if o.kind=="Door":
			o.open = false
	for i in net.panels.size():
		var panel: Dictionary = net.panels[i]
		var seam: Dictionary = net.openings[panel.seam]
		if panel.axis==1 and absf(seam.xy[0])<.31 and panel.height_m>2.:
			var left: bool = net.compartments[seam.a.Compartment].y_center<0.
			strips.append([i,1. if left else -1.])
	if receivers.is_empty() or strips.size()!=2:
		return false
	var amplitude := prepare_wave(net)
	if amplitude<0. or not ship.attach_flooding(JSON.stringify(Squeeze.integers(net),"",false,true)):
		return false
	var posts: Array = JSON.parse_string(ship.brace_report())
	for i in posts.size():
		if posts[i].id==5:
			post = i
			capacity = posts[i].capacity_n
	return post>=0 and ship.set_beam_wave(PERIOD,amplitude)

func prepare_wave(_net: Dictionary) -> float:
	return AMPLITUDE

func step() -> bool:
	ship.advance_ticks(1)
	var posts: Array = JSON.parse_string(ship.brace_report())
	var pressures: PackedFloat64Array = ship.panel_strikes_pa()
	if post>=posts.size():
		return false
	var m: Dictionary = posts[post]
	if m.failed_at!=null:
		failed = m.failed_at
	force = absf(m.force_n)
	peak = maxf(peak,maxf(force,absf(m.failure_force_n)))
	var water: PackedFloat64Array = ship.transverse_water()
	if water.size()<3:
		return false
	heel = rad_to_deg(water[0])
	dynamic = 0.
	gap = 0.
	flow = 0.
	for strip in strips:
		var i: int = strip[0]
		var p: PackedFloat64Array = ship.panel_sample(i)
		if p.size()<11 or pressures.size()<=i:
			return false
		# Среднее двух равных по площади полос у пятой стойки.
		dynamic += strip[1]*pressures[i]*.5
		gap = maxf(gap,p[6]*1000.)
		flow += strip[1]*p[8]*1000.
	if gap>0. and leaked<0.:
		leaked = ship.simulation_time()
	max_dynamic = maxf(max_dynamic,dynamic)
	return true
