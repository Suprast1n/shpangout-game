extends Node
## Собрать пример заново через редактор. Сохраняет только в каталог теста.
const Parts=preload("res://scripts/bench/yard_parts.gd")
var e
func _ready():
	call_deferred("build")

func build():
	e=load("res://scenes/editor.tscn").instantiate()
	add_child(e)
	e.load_preset("Пустой стапель")
	var changes: Array=[Parts.seed(48,8.4,4.6,17),
		{"kind":"yard_layout","runs":[[-23.5,-18.,0.5],[-18.,18.,0.75],[18.,23.5,0.5]]},
		{"kind":"shell_stringers"},{"kind":"shell_plate"},
		{"kind":"shell_paint","paint":["293642","8b4333"]},
		Parts.deck(0,"Второе дно",-19.,19.,0.75),Parts.deck(1,"Верхняя палуба",-24.,24.,4.6,true)]
	for x in [-18.,-7.5,6.,18.]:
		changes.append(Parts.wall(true,x,-4.2,4.2,0.,4.6,"steel"))
	for edit in changes:
		var old: String=e.canonical
		e._edit_plan(edit)
		if old==e.canonical:
			print("FAIL ",edit," ",e._status.text)
			get_tree().quit(1)
			return
	var d:Dictionary=e.bench.data.duplicate(true)
	var items: Array=[
		["steamengine",-4.,0.,0.75],["condenser",-4.,1.95,0.75],["boiler",1.,-1.4,0.75],["boiler",1.,1.4,0.75],
		["pump",-4.,-1.75,0.75],["funnel",1.,0.,4.6],["funnel_top",0.61,0.,10.2],
		["mast",-15.,0.,4.6],["mast",15.,0.,4.6],
		["boat",-5.,2.55,4.6],["boat",-5.,-2.55,4.6],["winch",18.,0.,4.6],["winch",-19.,0.,4.6],
		["vent",1.,1.8,4.6],["vent",1.,-1.8,4.6],
		["keel",0.,0.,0.06,[32.,0.18,0.26]],["beam",9.,0.,4.35,[0.15,6.9,0.24]],
		["shaft",-14.3,0.,0.38,[16.4,0.18,0.18]],["propeller",-22.9,0.,-0.33,[0.8,1.6,1.6]]]
	for spec in items:
		d.blocks.append(Parts.item.callv([d.blocks.size()+1]+spec))
	d.links=[{"a":5,"b":3,"channel":"fluid"},{"a":5,"b":4,"channel":"fluid"},{"a":1,"b":18,"channel":"torque"},{"a":3,"b":1,"channel":"steam"},{"a":4,"b":1,"channel":"steam"},{"a":1,"b":2,"channel":"steam"},{"a":2,"b":5,"channel":"fluid"}]
	var start: int=d.blocks.size()+1
	for pt in [[4,-2],[6,-2],[8,-2],[8,0],[8,2],[6,2],[4,2],[4,0]]:
		d.blocks.append(Parts.item(d.blocks.size()+1,"pillar",pt[0],pt[1],4.6))
	for i in 8:
		Parts.link_posts(d,start+i,start+(i+1)%8,2 if i==0 else 1)
	for i in 5:
		d.blocks.append(Parts.item(d.blocks.size()+1,"beam",4.+i,0.,7.,[0.14,4.5,0.16]))
	d.blocks.append(Parts.item(d.blocks.size()+1,"roof",6.,0.,7.16))
	e.bench._commit(d)
	if e.bench.data.blocks.size()!=d.blocks.size():
		print("FAIL ",e._status.text)
		get_tree().quit(1)
		return
	e.load_json(e.canonical.replace("Свободная постройка","Ладога"))
	print("BUILD ",e.hull.name," ",e.bench.stage.frame_profiles.stations.size()," ",e.refresh_panel().get("draft_m")," ",e._status.text)
	get_tree().quit(0 if e.save_to("user://ladoga.json") else 1)
