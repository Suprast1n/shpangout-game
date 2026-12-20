extends Node
## Полный понтон, два пробоя, затопление через борт, затем ещё 10 секунд.
## Время работы выводим для сравнения сборок, не привязывая тест к скорости CI.
func _ready() -> void:
	run.call_deferred()

func run() -> void:
	var ship: Node = ClassDB.instantiate("ShipSim")
	add_child(ship)
	var design := FileAccess.get_file_as_string("res://blueprints/cascade_long.json")
	var ok: bool = ship.load_design(design) and ship.attach_build() and ship.attach_structure("[]")
	if not ok:
		printerr("DEEP FLOOD: ",ship.last_error())
		get_tree().quit(1)
		return
	if OS.get_environment("WATER_COUPLED")=="1":
		ship.set_coupled_water(true)
	ship.set_blackbox_stride(12)
	ship.advance_ticks(120)
	var first: int = ship.make_breach(0,1.8,0.32)
	var second: int = ship.make_breach(ship.compartment_count()/2,1.8,0.32)
	ok = first>=0 and second>=0
	var started := Time.get_ticks_msec()
	ship.advance_ticks(31*120)
	print("DEEP FLOOD entering sea: ",Time.get_ticks_msec()-started," ms")
	var water: float = ship.flood_volume_m3()
	ok = ok and water>550. and ship.position.y< -10.
	var before: float = ship.position.y
	var tick_before: int = ship.tick()
	var slice: int = ship.advance_ticks_budgeted(240,0)
	ok = ok and slice==1 and ship.tick()==tick_before+1
	started = Time.get_ticks_msec()
	ship.advance_ticks(10*120-slice)
	print("DEEP FLOOD under sea: ",Time.get_ticks_msec()-started," ms")
	var after: float = ship.flood_volume_m3()
	ok = ok and absf(water-after)<0.001 and ship.position.y<before
	ok = ok and JSON.parse_string(ship.replay_verify()).ok
	print("hash deep flood: ",ship.state_hash())
	print("ACCEPTANCE DEEP FLOOD: ","PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)
