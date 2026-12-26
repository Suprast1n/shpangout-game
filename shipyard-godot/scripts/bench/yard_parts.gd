extends RefCounted
## Метрические размеры. X и Y проходят через центр детали, Z по её подошве.
const TYPES := {
	"bunker":["Угольный бункер",3.6,1.2,1.9,"394e55"],
	"uptake":["Дымоход",1.2,1.2,4.0,"52666c"],
	"stack":["Труба котельной",1.2,1.2,5.5,"ce904f"],
	"boiler":["Огнетрубный котёл",3.4,2.4,2.7,"426269"],
	"steamengine":["Паровая машина",4.2,1.8,3.2,"476467"],
	"condenser":["Конденсатор",2.4,1.2,1.4,"899493"],
	"pump":["Насос",0.6,0.4,0.75,"446a69"],
	"pillar":["Пиллерс",0.12,0.12,2.4,"bfaa82"],
	"beam":["Бимс",0.16,4.0,0.22,"709297"],
	"girder":["Карлингс",4.0,0.16,0.22,"709297"],
	"keel":["Кильсон",8.,0.15,0.3,"794d36"],
	"webframe":["Стойка",0.12,0.16,2.4,"948269"],
	"funnel":["Дымовая труба",1.6,1.6,5.6,"c68e4a"],
	"funnel_top":["Оголовок трубы",1.6,1.6,1.4,"1d262e"],
	"roof":["Крыша рубки",4.64,4.64,0.12,"d2c7ab"],
	"mast":["Мачта",0.32,0.32,10.5,"b58353"],
	"boat":["Шлюпка",4.4,1.4,1.05,"d1b582"],
	"winch":["Лебёдка",1.8,1.1,1.1,"64747c"],
	"vent":["Дефлектор",0.72,0.72,1.8,"c8b080"],
	"door":["Дверь",0.08,0.9,2.0,"83502e"],
	"stairs":["Трап",3.6,1.2,2.4,"8a6547"],
	"light":["Фонарь",0.16,0.16,0.25,"f0bf6a"],
	"shaft":["Вал",3.0,0.2,0.2,"77818a"],
	"propeller":["Винт",0.90,1.8,1.8,"b7894c"]
}
const FITTINGS := ["roof","mast","boat","funnel","funnel_top","winch","vent"]

static func seed(length: float, width: float, depth: float, count: int) -> Dictionary:
	var rise: Array=[]
	for i in count:
		var t:=2.*i/(count-1)-1.
		rise.append(0.42*pow(absf(t),10.))
	return {"kind":"shell_seed","seed":{"x0":-length/2,"length":length,"beam":width,"height":depth,
		"stern":width*0.21,"bow":maxf(0.1,width*0.025),"count":count,"z":0.},"keel_rise":rise,
		"workbench":{"bounds":[ceili(length*160),ceili(width*240),maxi(2500,ceili(depth*500))],"step_cm":1,"blocks":[],"links":[]}}

static func deck(index: int, title: String, start: float, end: float, z: float, upper := false) -> Dictionary:
	return {"kind":"deck_set","index":index,"deck":{"name":title,"x":[start,end],"width":1.,
		"edge_z":[z,z,z],"camber":0.,"thickness":0.009,"follow_hull":true,"guardrails":upper,"planked":upper}}

static func wall(across: bool, pos: float, start: float, end: float, low: float, high: float, stock: String) -> Dictionary:
	return {"kind":"place","fit":true,"part":{"kind":"wall","material":stock,
		"a":[pos,start,low] if across else [start,pos,low],"b":[pos,end,high] if across else [end,pos,high]}}

static func item(id: int, kind: String, x: float, y: float, z: float, dims := [], mat := "steel") -> Dictionary:
	var spec: Array=TYPES[kind]
	var size: Array=[]
	for k in 3:
		size.append(roundi(100.*(spec[k+1] if dims.is_empty() else dims[k])))
	if kind in ["propeller","shaft"]:
		size[2]=size[1]
	if kind=="propeller":
		size[0]=ceili(0.5*size[1]+0.4*maxf(0.,140.-1.6*size[1]))
	var at: Array=[roundi(100.*x-size[0]*0.5),roundi(100.*y-size[1]*0.5),roundi(z*100)]
	var colors: Array=[]
	colors.resize(6)
	colors.fill(spec[4])
	var axes: Array={"pillar":[3,2,-1],"webframe":[3,1,2],"beam":[2,-1,3]}.get(kind,[1,2,3])
	var b:={"id":id,"kind":kind,"at":at,"size":size,"material":mat,"axes":axes,"name":spec[0],
		"colors":colors,"glow":[false,false,false,false,false,false],"active":true,"limit":90}
	if kind=="bunker": b.coal_pct=75
	if kind in FITTINGS:
		b.kind="decor"
		b.decor_profile=kind
	if kind in ["propeller","shaft"]:
		b.drive={"diameter_cm":size[1],"length_cm":size[0],"blades":4,"pitch_cm":140}
	return b

static func link_posts(d: Dictionary, a: int,b: int, finish: int) -> void:
	if not d.has("spans"):
		d.spans=[]
	d.spans.append({"a":a,"b":b,"beam":true,"material":"steel","mm":6})
	if finish>=0:
		d.spans.append({"a":a,"b":b,"beam":false,"material":"wood","mm":25,
			"finish":{"kind":finish,"width":92,"height":90 if finish==1 else 198,"sill":95 if finish==1 else 0,"offset":0,"lining":0}})
