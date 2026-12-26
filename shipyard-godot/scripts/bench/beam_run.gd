extends RefCounted
## Примерка серии. Раскладку, пересечения и массу считает ядро тем же
## методом, который создаёт независимые детали при применении.
const Deck=preload("res://scripts/deck_surface.gd")
const NORMAL:=Color("55e4d7")
const STRONG:=Color("ffc266")
const SKIP:=Color("ff836d")
var yard
var saved:String
var stations:Array
var deck_ids:Array=[]
var deck:OptionButton
var stock:OptionButton
var apply:Button
var info:Label
var scope:Label
var issues:OptionButton
var timer:=Timer.new()
var command:Dictionary={}
var report:Dictionary={}

func setup(y):
	yard=y
	saved=y.e.canonical
	stations=y.stage.frame_profiles.stations
	y._note("БИМСЫ ПО РАМАМ",y.GOLD)
	y.e._status.text="Примерка. Выберите палубу и диапазон рам. Esc закроет примерку без установки."
	var actions=y._line()
	y._button(actions,"Назад",y._show_beam_run.bind(false))
	apply=y._button(actions,"Установить",commit,true)
	apply.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	apply.disabled=true
	var decks:Array=y.e.hull.get("decks",[])
	var labels:=[]
	var highest:=0
	for i in decks.size():
		if decks[i].get("follow_hull",false):
			if not deck_ids.is_empty() and decks[i].edge_z[1]>decks[deck_ids[highest]].edge_z[1]:
				highest=deck_ids.size()
			deck_ids.append(i)
			labels.append("%s   ·   %.2f м"%[decks[i].name,decks[i].edge_z[1]])
	if stations.is_empty() or labels.is_empty():
		y._note("Сначала установите серию шпангоутов." if stations.is_empty() else "Добавьте палубу по обводам в разделе «Палубы».")
		if not stations.is_empty(): y._button(y.form,"К палубам",y.open_page.bind(2))
		timer.free()
		return
	timer.one_shot=true
	timer.wait_time=0.16
	timer.timeout.connect(preview)
	y.form.add_child(timer)
	deck=y._menu(labels,changed,highest)
	var legend=y._line()
	for entry in [["● Обычный",NORMAL],["● Усиленный",STRONG],["× Пропуск",SKIP]]:
		var label=y._small(entry[0])
		legend.add_child(label)
		label.add_theme_color_override("font_color",entry[1])
		label.add_theme_font_size_override("font_size",13)
	info=y._note("",NORMAL)
	issues=y._menu([],inspect_skip,-1)
	issues.visible=false
	var first:=1
	var last:=stations.size()
	var runs:Array=y.e.hull.get("rib_runs",[])
	if y.selected_run>=0 and y.selected_run<runs.size():
		var extent:Array=runs[y.selected_run]
		while first<last and stations[first-1]<extent[0]-0.00001: first+=1
		while last>first and stations[last-1]>extent[1]+0.00001: last-=1
	var row=y._line()
	y._button(row,"Все рамы",all_frames)
	scope=Label.new()
	row.add_child(scope)
	scope.add_theme_color_override("font_color",y.MUTED)
	_number("first","С рамы №",first,1,stations.size())
	_number("last","По раму №",last,1,stations.size())
	_number("stride","Шаг в рамах",1,1,stations.size())
	stock=y._menu(["Сталь · двутавр","Дерево · брус","Алюминий · двутавр"],changed)
	_number("width_cm","Ширина",16,2,200,"см")
	_number("height_cm","Высота",24,3,400,"см")
	_number("gauge_mm","Стенка и полки",6,1,100,"мм")
	_number("knee_cm","Кницы · пара",45,0,300,"см")
	_number("strong_every","Усилить каждый",4,0,2048)
	_number("strong_height_cm","Высота усил.",36,4,400,"см")
	y._note("Задайте 0 в поле «Усилить каждый», чтобы оставить все балки обычными. Для установки без книц укажите 0 см.")
	y._note("Шаг отсчитывается от первой рамы. Пропуски сохраняют нумерацию. После установки каждую балку можно изменить отдельно.")
	preview()

func _number(key:String,title:String,v:int,lo:int,hi:int,unit:=""):
	var f:SpinBox=yard._field(key,title,v,lo,hi,1.)
	f.suffix=unit
	f.value_changed.connect(changed)

func all_frames():
	yard.fields.first.value=1
	yard.fields.last.value=stations.size()
	changed()

func changed(_v=0):
	apply.disabled=true
	yard.highlight.mesh=null
	issues.hide()
	info.text="Проверка мест установки…"
	timer.start()

func preview():
	if not is_instance_valid(timer) or not timer.is_inside_tree() or saved!=yard.e.canonical: return
	timer.stop()
	var y=yard
	var wood:=stock.selected==1
	command={"kind":"beam_run","deck":deck_ids[deck.selected],"material":y.b.STOCK[stock.selected]}
	for key in ["first","last","stride","width_cm","height_cm","gauge_mm","knee_cm","strong_every","strong_height_cm"]:
		command[key]=int(y._v(key))
	if wood: command.knee_cm=0
	for key in ["knee_cm","gauge_mm"]: y.fields[key].get_parent().visible=not wood
	y.fields.strong_height_cm.get_parent().visible=command.strong_every>0
	scope.text="X %.2f … %.2f м"%[stations[command.first-1],stations[command.last-1]]
	var json:String=y.e.ship.preview_beam_run(saved,JSON.stringify(command))
	report={} if json.is_empty() else JSON.parse_string(json)
	apply.disabled=report.get("placed",[]).is_empty()
	apply.text="Установить   ·   %d"%report.get("placed",[]).size()
	y.highlight.mesh=null
	issues.clear()
	issues.hide()
	info.add_theme_color_override("font_color",SKIP if apply.disabled else NORMAL)
	if report.is_empty():
		info.text=y.e.ship.last_error()
		return
	info.text="Бимсов %d   ·   усиленных %d\n%.1f м профиля   ·   %.1f кг"%[report.placed.size(),report.strong,report.length,report.mass]
	if not report.skipped.is_empty():
		issues.show()
		issues.add_theme_color_override("font_color",SKIP)
		issues.add_item("Пропущено %d · причины…"%report.skipped.size())
		for s in report.skipped:
			issues.add_item("№%d  ·  %s"%[s[0],s[2]])
		issues.select(0)
	draw_preview()

func inspect_skip(i:int):
	if i==0:
		preview()
		return
	var skip:Array=report.skipped[i-1]
	info.text="Рама №%d   ·   X %.2f м\n%s"%skip
	info.add_theme_color_override("font_color",SKIP)
	draw_preview(int(skip[0]))

func draw_preview(mark:=-1):
	var st:=SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for seat in report.placed:
		var path:Dictionary=seat.path
		var x:float=path.center[0]
		var dx:float=command.width_cm*0.005
		var down:=Vector3.DOWN*float(seat.height)
		var offset:=Vector3.RIGHT*dx
		st.set_color(STRONG if seat.strong else NORMAL)
		for j in range(1,path.top.size()):
			var a:=Vector3(x,path.top[j-1][1],-path.top[j-1][0])
			var b:=Vector3(x,path.top[j][1],-path.top[j][0])
			_quad(st,a-offset,a+offset,b+offset,b-offset)
			_quad(st,a,b,b+down,a+down)
		for tri in path.knees:
			for p in tri: st.add_vertex(Vector3(x,p[1],-p[0]))
	var surface:Dictionary=yard.e.hull.decks[command.deck]
	st.set_color(SKIP)
	for skip in report.skipped:
		var x:float=skip[1]
		var w:=0.55 if int(skip[0])==mark else 0.21
		var mid:=Vector3(x,Deck.height(surface,x)+0.12,0.)
		for side in [-1,1]:
			var d:=Vector3(w,0,w*side)
			var n:=Vector3(0,0,w*0.5)
			_quad(st,mid-d-n,mid+d-n,mid+d+n,mid-d+n)
	var mat:=StandardMaterial3D.new()
	mat.shading_mode=BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.cull_mode=BaseMaterial3D.CULL_DISABLED
	mat.vertex_color_use_as_albedo=true
	yard.highlight.material_override=mat
	yard.highlight.mesh=st.commit()

func _quad(st:SurfaceTool,a:Vector3,b:Vector3,c:Vector3,d:Vector3):
	for v in [a,b,c,a,c,d]: st.add_vertex(v)

func commit():
	if apply.disabled or saved!=yard.e.canonical or not timer.is_stopped(): return
	yard.e._edit_plan(command)
	if yard.e.canonical!=saved:
		yard.series_edit=false
		yard.e._status.text="Установлено %d бимсов. Пропущено %d. Выберите балку в 3D для правки."%[report.placed.size(),report.skipped.size()]
	else:
		info.text=yard.e._status.text
