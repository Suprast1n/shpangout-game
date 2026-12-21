extends VBoxContainer
## Контрольный опыт: один корпус, одна пробоина и один приказ.
## Физика работает в том же ShipSim; этот блок только задаёт условия и измеряет.
const HZ := 120
const END_SECONDS := 90
const END_TICK := END_SECONDS * HZ
const GAP_MM := 60
const DOOR_ID := 12
const LEAK_AREA := 0.20
const LEAK_POINT := Vector3(-10.51,-2.02,0.17)
const DOOR_DELAY := 5.0
const WET_ROUTE := 0.10

var vessel: Node3D
var trial: Node3D
var door_index := -1
var source_index := -1
var clock := 0
var first_ahead := -1
var sample_water := 0.0
var sample_door := ""
var running := false
var fast := false
var valid := false
var done := false
var result: Dictionary = {}
var current := Label.new()
var outcome := Label.new()
var play := Button.new()
var finish := Button.new()
var other := Button.new()

static func blueprint_for(jammed: bool) -> String:
	var raw := FileAccess.get_file_as_string("res://blueprints/corridors.json")
	var d: Dictionary = JSON.parse_string(raw)
	var w: Dictionary = d.workbench
	w.bounds = w.bounds.map(func(v):return int(v))
	w.step_cm = int(w.step_cm)
	for link in w.links:
		link.a = int(link.a)
		link.b = int(link.b)
	for b in w.blocks:
		b.id = int(b.id)
		for key in ["at","size","axes"]:
			b[key] = b[key].map(func(v):return int(v))
		if b.has("gauge_mm"):
			b.gauge_mm = int(b.gauge_mm)
		if b.id == DOOR_ID:
			b.size[2] = 191 # Полотно заканчивается под новым верхним настилом.
			if jammed:
				b.door_gap_mm = GAP_MM
	# Два подхода на один настил: с носовой и с кормовой стороны двери.
	var proto: Dictionary = w.blocks[0]
	w.blocks.append(_piece(proto,200,"stairs","Кормовой трап",[-800,-257,9],[400,110,200],[1,2,3]))
	w.blocks.append(_piece(proto,201,"stairs","Носовой трап",[400,-257,9],[400,110,200],[-1,2,3]))
	w.blocks.append(_piece(proto,202,"block","Верхняя палуба",[-400,-272,200],[800,140,9],[1,2,3]))
	w.blocks.append(_piece(proto,203,"block","Опора настила",[-400,-272,9],[25,10,191],[1,2,3]))
	d.name = "Один корпус, два исхода"
	return JSON.stringify(d)

static func _piece(proto: Dictionary, id: int, kind: String, title: String, at: Array, size: Array, axes: Array) -> Dictionary:
	var b := proto.duplicate(true)
	b.merge({"id":id,"kind":kind,"name":title,"at":at,"size":size,"axes":axes,"material":"wood"},true)
	return b

func mount(root: Node3D) -> void:
	trial = root
	vessel = root.ship
	vessel.process_mode = Node.PROCESS_MODE_DISABLED
	var title := Label.new()
	title.text = "Один корпус, два исхода"
	title.add_theme_font_size_override("font_size",18)
	add_child(title)
	var conditions := Label.new()
	conditions.custom_minimum_size.x = 275
	conditions.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	conditions.text = "%s\nШтиль · пробоина 0,20 м² · закрытие через 5 с.\nF — на борт · V — посмотреть воду" % (
		"Б. Дверь с помехой 60 мм" if TrialSession.comparison_jammed else "А. Исправная дверь")
	add_child(conditions)
	add_child(current)
	play.name = "ComparisonPlay"
	play.pressed.connect(toggle)
	add_child(play)
	finish.name = "ComparisonFinish"
	finish.text = "Промотать до итога"
	finish.pressed.connect(func(): fast = valid and not done; running = false; _refresh_buttons())
	add_child(finish)
	other.name = "ComparisonOther"
	other.text = "Повторить с другой дверью"
	other.pressed.connect(func(): TrialSession.launch_comparison(not TrialSession.comparison_jammed))
	add_child(other)
	outcome.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	outcome.custom_minimum_size.x = 275
	add_child(outcome)
	_arm()

func _arm() -> void:
	var flood: Dictionary = JSON.parse_string(vessel.flooding_report())
	for c in flood.compartments:
		var b: Array = c.bounds_m
		if b[0]<=LEAK_POINT.x and LEAK_POINT.x<b[3] and b[1]<=LEAK_POINT.y and LEAK_POINT.y<b[4] and b[2]<=LEAK_POINT.z and LEAK_POINT.z<b[5]:
			source_index = int(c.index)
			break
	for o in flood.openings:
		if o.component_id == DOOR_ID:
			door_index = int(o.index)
			break
	valid = source_index >= 0 and door_index >= 0 and vessel.make_breach(source_index,LEAK_AREA,LEAK_POINT.z) >= 0
	valid = valid and vessel.order_opening(door_index,false,DOOR_DELAY)
	if not valid:
		outcome.text = "Не удалось задать условия сравнения."
	_refresh_buttons()

func toggle() -> void:
	if not valid or done:
		return
	running = not running and not fast
	fast = false
	_refresh_buttons()

func _physics_process(_delta: float) -> void:
	if running:
		_advance(1)

func _process(_delta: float) -> void:
	if fast:
		_advance(240)

func _advance(count: int) -> void:
	while count>0 and clock<END_TICK:
		var sample_after := HZ - clock % HZ
		var step := mini(count,mini(sample_after,END_TICK-clock))
		var advanced: int = vessel.advance_ticks(step)
		if advanced != step:
			valid = false
			fast = false
			running = false
			outcome.text = "Не удалось продолжить расчёт."
			_refresh_buttons()
			return
		clock += advanced
		count -= advanced
		if clock % HZ == 0:
			_sample()

func _sample() -> void:
	var flood: Dictionary = JSON.parse_string(vessel.flooding_report())
	var hydro: Dictionary = JSON.parse_string(vessel.hydro_report())
	var ahead := 0.0
	var depth := 0.0
	for c in flood.compartments:
		var b: Array = c.bounds_m
		# Только нижний проход за дверью, не верхняя палуба и не соседний борт.
		if b[0]>=-0.0001 and b[1]<=LEAK_POINT.y and LEAK_POINT.y<b[4] and b[2]<0.15:
			ahead += float(c.water_m3)
			depth = maxf(depth,float(c.level_m)-float(b[2]))
	sample_water = ahead
	var leaf: Dictionary = flood.openings[door_index]
	match leaf.get("door_status"):
		"open": sample_door = "открыта"
		"obstructed": sample_door = "помеха · %.0f мм" % leaf.door_gap_mm
		"jammed": sample_door = "перекос · %.0f мм" % leaf.door_gap_mm
		_: sample_door = "закрыта"
	if first_ahead < 0 and depth >= WET_ROUTE:
		first_ahead = int(clock / HZ)
	if clock == END_TICK:
		done = true
		running = false
		fast = false
		result = {"ahead":ahead,"first":first_ahead,"heel":absf(float(hydro.heel_deg)), "hash":vessel.state_hash()}
		TrialSession.comparison_results[_variant()] = result
	_refresh_buttons()

func _variant() -> String:
	return "B" if TrialSession.comparison_jammed else "A"

func _refresh_buttons() -> void:
	play.disabled = not valid or done
	finish.disabled = not valid or done or fast
	other.disabled = not done
	play.text = "Пауза · P" if running or fast else "Пустить время · P"
	current.text = "Время %s / %s" % [_clock_text(int(clock / HZ)),_clock_text(END_SECONDS)]
	if not sample_door.is_empty():
		current.text += "\nДверь: %s · за дверью %.1f м³" % [sample_door,sample_water]
	var rows: PackedStringArray = []
	for key in ["A","B"]:
		if TrialSession.comparison_results.has(key):
			var data: Dictionary = TrialSession.comparison_results[key]
			var wet := "не достигла 10 см" if data.first < 0 else ("10 см к %s" % _clock_text(data.first))
			rows.append("%s · за дверью %.1f м³ · крен %.1f°\nПроход: %s" % ["А" if key=="A" else "Б",data.ahead,data.heel,wet])
	if TrialSession.comparison_results.has_all(["A","B"]):
		var a: Dictionary = TrialSession.comparison_results.A
		var b: Dictionary = TrialSession.comparison_results.B
		rows.append("Помеха оставила щель под полотном. За дверью: %+.1f м³ воды к 1:30." % (b.ahead-a.ahead))
	if not rows.is_empty():
		outcome.text = "\n\n".join(rows)

static func _clock_text(s: int) -> String:
	return "%d:%02d" % [floori(s/60.),s%60]
