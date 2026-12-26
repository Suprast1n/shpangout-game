extends "res://scripts/bench/beam_run.gd"
## Целый ряд за одну команду. Предпросмотр получает подрезанные детали из Rust.
const Bindings=preload("res://scripts/bench/bindings.gd")
const Grid=preload("res://scripts/bench/chunks.gd")
const MODES=["carling","stringer","keelson","bent"]
var mode:OptionButton
var base_deck:OptionButton
var sides:OptionButton
var hint:Label
var jump:Button

func setup(y):
	yard=y
	saved=y.e.canonical
	stations=y.stage.frame_profiles.stations
	y._note("ПРОДОЛЬНЫЙ НАБОР",y.GOLD)
	var actions=y._line()
	y._button(actions,"Назад",y._show_beam_run.bind(false))
	apply=y._button(actions,"Установить",commit,true)
	apply.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	apply.disabled=true
	if stations.size()<2:
		y._note("Сначала установите хотя бы две рамы в разделе «Набор».")
		timer.free()
		return
	timer.one_shot=true
	timer.wait_time=0.16
	timer.timeout.connect(preview)
	y.form.add_child(timer)
	var decks:Array=y.e.hull.get("decks",[])
	var labels:Array=decks.map(func(d):return "%s   ·   %.2f м"%[d.name,d.edge_z[1]])
	var highest:=0
	var lowest:=0
	for i in decks.size():
		if decks[i].edge_z[1]>decks[highest].edge_z[1]: highest=i
		if decks[i].edge_z[1]<decks[lowest].edge_z[1]: lowest=i
	var arches:bool=y.e.hull.get("bindings",[]).any(func(b):return b.kind=="arch")
	mode=y._menu(["Карлингсы и пиллерсы","Прямые стрингеры","Кильсоны","Стрингеры по обводам"],_mode,0 if arches else 2)
	info=y._note("",NORMAL)
	issues=y._menu([],inspect_skip,-1)
	issues.hide()
	jump=y._button(y.form,"Установить бимсы…",y._show_beam_run.bind(true))
	if labels.is_empty(): labels.append("Нет палуб")
	deck=y._menu(labels,changed,highest)
	sides=y._menu(["Парно по бортам","Правый борт","Левый борт","По оси судна"],changed,0 if arches else 3)
	var row=y._line()
	y._button(row,"Все рамы",all_frames)
	scope=Label.new()
	row.add_child(scope)
	scope.add_theme_color_override("font_color",y.MUTED)
	var first:=1
	var last:=stations.size()
	var runs:Array=y.e.hull.get("rib_runs",[])
	if y.selected_run>=0 and y.selected_run<runs.size():
		var extent:Array=runs[y.selected_run]
		while first<last and stations[first-1]<extent[0]-0.00001: first+=1
		while last>first and stations[last-1]>extent[1]+0.00001: last-=1
	_number("first","С рамы №",first,1,stations.size())
	_number("last","По раму №",last,1,stations.size())
	_number("offset_cm","От оси",150,1,100000,"см")
	_number("level_cm","Низ от базы",roundi(y.e._depth()*50.),0,100000,"см")
	_number("every","Шаг стоек",4 if decks.size()>1 else 0,0,2048)
	base_deck=y._menu(labels.map(func(title):return "Опора · "+title),changed,lowest)
	_number("post_cm","Пиллерс",12,4,100,"см")
	stock=y._menu(["Сталь · двутавр","Дерево · брус","Алюминий · двутавр"],changed)
	_number("width_cm","Ширина",16,2,150,"см")
	_number("height_cm","Высота",24,3,250,"см")
	_number("gauge_mm","Стенка и полки",6,1,80,"мм")
	hint=y._note("")
	preview()

func _mode(i:int):
	sides.set_item_disabled(3,i in [1,3])
	sides.select(3 if i==2 else 0)
	changed()

func preview():
	if not is_instance_valid(timer) or not timer.is_inside_tree() or saved!=yard.e.canonical: return
	timer.stop()
	var y=yard
	var carling:=mode.selected==0
	var side:=mode.selected in [1,3]
	var props:bool=carling and y._v("every")>0
	sides.set_item_disabled(3,side)
	deck.visible=carling
	jump.visible=carling and not y.e.hull.get("bindings",[]).any(func(b):return b.kind=="arch" and b.deck==deck.selected)
	base_deck.visible=props
	y.fields.every.get_parent().visible=carling
	y.fields.post_cm.get_parent().visible=props
	y.fields.gauge_mm.get_parent().visible=stock.selected!=1
	y.fields.level_cm.get_parent().visible=side
	y.fields.offset_cm.get_parent().visible=not side and sides.selected!=3
	command={"kind":"long_run","mode":MODES[mode.selected],"deck":deck.selected,"floor":base_deck.selected,
		"pair":sides.selected==0,"right":sides.selected!=2,"material":y.b.STOCK[stock.selected]}
	for key in ["first","last","offset_cm","level_cm","width_cm","height_cm","gauge_mm","every","post_cm"]:
		command[key]=int(y._v(key))
	if sides.selected==2: command.offset_cm=-command.offset_cm-command.width_cm%2
	if sides.selected==3: command.offset_cm=0
	scope.text="X %.2f … %.2f м"%[stations[command.first-1],stations[command.last-1]]
	hint.text="Пролёты между бимсами по погиби. Пиллерсы у кормового конца первого и далее через заданное число пролётов. Шаг 0 отключает стойки." if carling else "Прямой профиль между крайними рамами. На изгибах борта и у подъёма киля выбирайте короткие участки."
	if mode.selected==3:
		hint.text="Профиль следует за бортом на заданной высоте. У штевня закончите ряд там, где ещё помещаются полки."
	y.e._status.text="Примерка. Бирюзовый — балка, золотой — пиллерс. Esc закрывает примерку."
	var result:String=y.e.ship.preview_beam_run(saved,JSON.stringify(command))
	report={} if result.is_empty() else JSON.parse_string(result)
	y.highlight.mesh=null
	issues.clear()
	issues.hide()
	var n:int=report.get("placed",[]).size()
	apply.disabled=n==0
	apply.text="Установить   ·   %d"%n
	info.add_theme_color_override("font_color",SKIP if apply.disabled else NORMAL)
	if report.is_empty():
		info.text=y.e.ship.last_error()
		return
	info.text="Балок %d   ·   пиллерсов %d\nМасса %.1f кг"%[n-report.posts,report.posts,report.mass]
	if not report.get("paths",{}).is_empty():
		for path in report.paths.values(): info.text+="   ·   %.2f м"%path.length
	if not report.skipped.is_empty():
		issues.show()
		issues.add_theme_color_override("font_color",SKIP)
		issues.add_item("Пропущено %d · причины…"%report.skipped.size())
		for s in report.skipped: issues.add_item("X %.2f м   ·   %s"%s)
		issues.select(0)
		if n==0: info.text=report.skipped[0][1]
	if n>0: draw_preview()

func inspect_skip(i:int):
	if i==0: preview()
	else: info.text="X %.2f м\n%s"%report.skipped[i-1]

func draw_preview(_mark:=-1):
	var st:=SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for p in report.placed:
		var box:AABB=yard.b.Select.bounds([p])
		st.set_color(STRONG if p.kind=="pillar" or p.get("rim",false) else NORMAL)
		var path:Dictionary=report.get("paths",{}).get(str(int(p.id)),{})
		if not path.is_empty():
			var mesh:=Grid.DeckBeam.new().build(p,path,yard.stage.cut)
			if mesh:
				for pt in mesh.get_faces(): st.add_vertex(pt)
			continue
		for f in [[0,1,3,2],[4,5,7,6],[0,1,5,4],[2,3,7,6],[0,2,6,4],[1,3,7,5]]:
			_quad(st,Grid.pos(box.get_endpoint(f[0])),Grid.pos(box.get_endpoint(f[1])),Grid.pos(box.get_endpoint(f[2])),Grid.pos(box.get_endpoint(f[3])))
	# Кромки выгородки оставляют видимым набор на нижних палубах.
	for wall in report.get("walls",[]):
		st.set_color(Color("92acc9"))
		var a:=Vector3(wall.a[0],wall.a[2],-wall.a[1])
		var b:=Vector3(wall.b[0],wall.a[2],-wall.b[1])
		var step:=(b-a).normalized()*0.045
		var rise:Vector3=Vector3.UP*(wall.b[2]-wall.a[2])
		_quad(st,a,a+step,a+rise+step,a+rise)
		_quad(st,b,b-step,b+rise-step,b+rise)
	var material:=StandardMaterial3D.new()
	material.shading_mode=BaseMaterial3D.SHADING_MODE_UNSHADED
	material.cull_mode=BaseMaterial3D.CULL_DISABLED
	material.vertex_color_use_as_albedo=true
	yard.highlight.material_override=material
	yard.highlight.mesh=st.commit()

func commit():
	if apply.disabled or saved!=yard.e.canonical or not timer.is_stopped(): return
	yard.e._edit_plan(command)
	if yard.e.canonical!=saved:
		yard.series_edit=false
		yard.e._status.text="Установлено деталей продольного набора %d. Пропущено %d."%[report.placed.size(),report.skipped.size()]
	else:
		info.text=yard.e._status.text

## Менять можно только свободные размеры. У пиллерса обе отметки задают опоры.
static func show_member(y,id:int) -> bool:
	var links:Array=y.e.hull.get("bindings",[])
	var index:=links.find_custom(func(b):return b.kind=="rail" and b.id==id)
	if index<0: return false
	var p:Dictionary=y.b._find(id)
	var route:Dictionary=links[index].route
	var row=y._line()
	y._button(row,"К набору",y._inspect.bind(-1))
	y._button(row,"К детали",func():y.b._fit_boxes([p]))
	y._button(row,"Удалить",func():
		y.b.ids=[id]
		y.b.erase()
		y.active_id=-1)
	y._note("%s №%d"%[p.name,id],y.GOLD)
	match route.type:
		"carling":
			y._note("Между бимсами №%d и №%d"%[route.aft,route.fore])
			row=y._line()
			y._button(row,"Бимс №%d"%route.aft,y._inspect.bind(int(route.aft)))
			y._button(row,"Бимс №%d"%route.fore,y._inspect.bind(int(route.fore)))
		"prop":
			y._note("Основание · "+y.e.hull.decks[route.deck].name)
			y._button(y.form,"К карлингсу №%d"%route.girder,y._inspect.bind(int(route.girder)))
		"stringer","bent": y._note("Правый борт" if route.right else "Левый борт")
		"keelson": y._note("По днищу или на киле")
	var pts:=PackedVector3Array()
	var path:Dictionary=y.stage.model.beams.get(str(id),{})
	if path.is_empty(): y.stage._box(pts,y.b.Select.bounds([p]))
	else:
		pts=Grid.DeckBeam.outline(path,p.size[2]*0.01)
		y._note("Длина %.2f м   ·   масса %.1f кг"%[path.length,path.mass])
	y.stage._lines(y.highlight,pts,y.GOLD,true)
	var post:bool=route.type=="prop"
	y._note("X %.2f … %.2f м   ·   Z %.2f м"%[p.at[0]*0.01,(p.at[0]+p.size[0])*0.01,p.at[2]*0.01])
	if route.type in ["keelson","carling"]:
		y._field("rail_y","От оси Y",p.at[1]+p.size[1]*0.5,-100000,100000,0.5).suffix="см"
	if route.type in ["rim","half"]:
		y._note("Палуба · "+y.e.hull.decks[route.deck].name)
		if route.has("slot"): y._note("Открытый проём №%d"%route.slot)
		if route.type=="rim": y._note("Комингс над настилом · %d см"%route.lip_cm)
		else: y._note("Бортовая кница · %d см"%route.knee_cm)
		return true
	if route.type in ["stringer","bent"]:
		y._field("rail_z","Низ от базы",p.at[2],0,100000,1).suffix="см"
	y._field("rail_width","Ширина",p.size[1],2,150,1).suffix="см"
	if not post: y._field("rail_height","Высота",p.size[2],3,250,1).suffix="см"
	var gauge:SpinBox=y._field("rail_gauge","Толщина",p.get("gauge_mm",6),1,80,1)
	gauge.suffix="мм"
	gauge.get_parent().visible=p.material!="wood"
	var material=y._menu(["Сталь","Дерево","Алюминий"],func(i):gauge.get_parent().visible=i!=1,y.b.STOCK.find(p.material))
	y._button(y.form,"Применить",func():
		var d:Dictionary=y.b.data.duplicate(true)
		for part in d.blocks:
			if part.id!=id: continue
			part.material=y.b.STOCK[material.selected]
			part.gauge_mm=int(y._v("rail_gauge"))
			part.size[1]=int(y._v("rail_width"))
			if post: part.size[0]=part.size[1]
			else: part.size[2]=int(y._v("rail_height"))
			if y.fields.has("rail_y"): part.at[1]=roundi(y._v("rail_y")-part.size[1]*0.5)
			if y.fields.has("rail_z"): part.at[2]=int(y._v("rail_z"))
			y.b._commit(d)
			return,true)
	y._button(y.form,"Снять привязку",func():
		var remaining:=links.filter(func(b):return b.get("id",-1)!=id)
		y.e._edit_plan({"kind":"bindings","bindings":remaining.map(Bindings.typed)}))
	if y.b.report.visible: y._note(y.b.report.text)
	return true
