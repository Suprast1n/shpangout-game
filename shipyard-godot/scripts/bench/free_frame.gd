extends VBoxContainer
## Free post placement and chained connections. All edits go through the blueprint.
const Grid := preload("res://scripts/bench/chunks.gd")
const Select := preload("res://scripts/bench/selection.gd")
var bench
var fold: FoldableContainer
var mode := OptionButton.new()
var stock := OptionButton.new()
var height_cm := SpinBox.new()
var width_cm := SpinBox.new()
var wall_mm := SpinBox.new()
var sheet_mm := SpinBox.new()
var snap_deck := CheckBox.new()
var chain := CheckBox.new()
var finish := OptionButton.new()
var lining := OptionButton.new()
var opening_width := SpinBox.new()
var opening_height := SpinBox.new()
var sill := SpinBox.new()
var offset_cm := SpinBox.new()
var info := Label.new()
var first := -1
var outline := MeshInstance3D.new()

func setup(host, tab: FoldableContainer) -> void:
	bench=host
	fold=tab
	bench.stage.viewport.add_child(outline)
	bench.stage.manual=self
	for title in ["Стойки","Верхняя балка","Лист между стойками","Снять балку","Снять лист","Перенести стойку","Наклонить стойку","Проём и отделка"]:
		mode.add_item(title)
	add_child(mode)
	mode.item_selected.connect(reset)
	for title in ["Сталь","Дерево","Алюминий"]:
		stock.add_item(title)
	add_child(stock)
	for spec in [["Высота, см",height_cm,11,100000,240],["Стойка, см",width_cm,4,100,10],
			["Стенка профиля, мм",wall_mm,1,18,4],["Лист, мм",sheet_mm,1,50,6]]:
		var row := HBoxContainer.new()
		add_child(row)
		bench._label(row,spec[0].get_slice(",",0))
		bench._spin(row,spec[1],spec[2],spec[3],spec[4],0.001 if spec[0].ends_with("мм") else 0.01)
	for title in ["Целый лист","Окно","Дверь","Открытый проём"]:
		finish.add_item(title)
	add_child(finish)
	finish.item_selected.connect(_finish_changed)
	for spec in [["Ширина, см",opening_width,1,100],["Высота, см",opening_height,1,110],
			["Подоконник, см",sill,0,85],["От центра, см",offset_cm,-30000,0]]:
		var row := HBoxContainer.new()
		add_child(row)
		bench._label(row,spec[0].get_slice(",",0))
		bench._spin(row,spec[1],spec[2],30000,spec[3],0.01)
	for title in ["Без отделки","Дерево · слева","Дерево · справа"]:
		lining.add_item(title)
	lining.tooltip_text="Смотрите от первой выбранной стойки ко второй."
	add_child(lining)
	snap_deck.text="На верх настила"
	snap_deck.button_pressed=true
	add_child(snap_deck)
	chain.text="Продолжать с последней"
	chain.button_pressed=true
	add_child(chain)
	info.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	add_child(info)
	bench._button(self,"Сбросить выбор · Esc",reset)
	visibility_changed.connect(_toggle)

func _finish_changed(i: int) -> void:
	opening_height.value=110 if i==1 else 200
	sill.value=85 if i==1 else 0
	_fields()

func _fields() -> void:
	var visible_finish := mode.selected==7
	finish.visible=visible_finish
	lining.visible=visible_finish
	for spin in [opening_width,opening_height,offset_cm,sill]:
		spin.get_parent().visible=visible_finish and finish.selected!=0 and (spin!=sill or finish.selected!=2)

func active() -> bool:
	return is_visible_in_tree() and not fold.folded

func _toggle() -> void:
	if active():
		bench.house.fold.folded=true
		bench.frames.fold.folded=true
		bench.groups["Деталь и материал"].folded=true
		bench.stage.cancel_drag()
		bench.stage.ghost.hide()
		if bench.stage.handles:
			bench.stage.handles.toggle.button_pressed=false
			bench.stage.handles.plating.button_pressed=false
	reset()

func reset(_value=null) -> void:
	first=-1
	outline.mesh=null
	var post := mode.selected==0
	stock.visible=mode.selected<3
	height_cm.get_parent().visible=post
	width_cm.get_parent().visible=post
	wall_mm.get_parent().visible=mode.selected<=1
	sheet_mm.get_parent().visible=mode.selected==2
	snap_deck.visible=post
	_fields()
	chain.visible=not post and mode.selected not in [5,6]
	info.text="ЛКМ ставит стойку на сетке. Основание на плоскости Z или верхней грани настила." if post else "ЛКМ по первой стойке, затем по второй. Esc завершает цепочку."

	if mode.selected==6:
		info.text="Выберите стойку, затем укажите новую точку верха. Основание останется на месте."
	if mode.selected==7:
		info.text="Задайте проём и отделку. Щёлкните по двум стойкам листа. Параметры заменят прежние."
	if mode.selected==5:
		info.text="Выберите стойку и укажите новое место основания. Высота останется прежней."

func _move_post(pixel: Vector2, post: Dictionary) -> Dictionary:
	var stage=bench.stage
	var level: int=post.at[2]+(post.size[2] if mode.selected==6 else 0)
	var base=stage._point(pixel,2,level)
	if base==null:
		return {}
	var moved := post.duplicate(true)
	for axis in 2:
		var value := snappedi(roundi(base[axis]),stage.step)-(int(post.size[axis])>>1)
		if mode.selected==6:
			if not moved.has("tip"):
				moved.tip=[0,0]
			moved.tip[axis]=value-post.at[axis]
		else:
			moved.at[axis]=value
	return moved

func _anchor(pixel: Vector2) -> Variant:
	var stage=bench.stage
	var z: int=stage.plane
	if snap_deck.button_pressed:
		var hit: Dictionary=stage.pick(pixel,true)
		if hit.get("face",-1)==5:
			var b: Dictionary=bench._find(hit.id)
			if b.kind in ["solid","block"]:
				z=b.at[2]+b.size[2]
	var p=stage._point(pixel,2,z)
	if p==null:
		return null
	var r := int(width_cm.value)>>1
	return Vector3i(snappedi(roundi(p.x),stage.step)-r,snappedi(roundi(p.y),stage.step)-r,z)

func _post(pixel: Vector2) -> Dictionary:
	var stage=bench.stage
	var best := 14.0
	var picked := {}
	for p in bench.data.blocks:
		if p.kind!="pillar" or absi(p.axes[0])!=3:
			continue
		var lo := Grid.xyz(p.at)
		var hi := (lo+Grid.xyz(p.size)).min(stage.cut)
		if hi.x<=lo.x or hi.y<=lo.y or hi.z<=lo.z:
			continue
		var top := Grid.pos(Vector3((lo.x+hi.x)*0.5,(lo.y+hi.y)*0.5,hi.z))
		var low := Vector3(top.x,lo.z*0.01,top.z)
		top+=_shift(p)*float(hi.z-lo.z)/p.size[2]
		var cam: Camera3D=stage.camera
		if cam.is_position_behind(top) or cam.is_position_behind(low):
			continue
		var a := cam.unproject_position(top)
		var b := cam.unproject_position(low)
		var near := a if a.is_equal_approx(b) else Geometry2D.get_closest_point_to_segment(pixel,a,b)
		var dist := near.distance_to(pixel)
		if dist<best:
			best=dist
			picked=p
	return picked

func _shift(p: Dictionary) -> Vector3:
	var t: Array=p.get("tip",[0,0])
	return Vector3(t[0],0,-t[1])*0.01

func _top(p: Dictionary) -> Vector3:
	var d := Vector3(Grid.xyz(p.size))
	return Grid.pos(Vector3(Grid.xyz(p.at))+Vector3(d.x*0.5,d.y*0.5,d.z))+_shift(p)

func preview(pixel: Vector2) -> void:
	var lines := PackedVector3Array()
	var stage=bench.stage
	if mode.selected==0:
		var at=_anchor(pixel)
		if at!=null:
			stage._box(lines,AABB(Vector3(at),Vector3(width_cm.value,width_cm.value,height_cm.value)))
	else:
		var target := _post(pixel)
		var source: Dictionary=bench._find(first)
		if mode.selected in [5,6] and not source.is_empty():
			target=_move_post(pixel,source)
			if not target.is_empty():
				for span in bench.data.get("spans",[]):
					if first in [span.a,span.b]:
						var other: Dictionary=bench._find(span.a if span.b==first else span.b)
						lines.append_array([_top(other),_top(target)])
		for p in [source,target]:
			if not p.is_empty():
				var start := lines.size()
				stage._box(lines,Select.bounds([p]).grow(1))
				for i in range(start,lines.size()):
					if lines[i].y>p.at[2]*0.01:
						lines[i]+=_shift(p)
		if not source.is_empty() and not target.is_empty() and source.id!=target.id:
			var a := _top(source)
			var b := _top(target)
			lines.append_array([a,b])
			if mode.selected in [2,4,7]:
				var down := Vector3.DOWN*float(source.size[2])*0.01
				lines.append_array([a+down-_shift(source),b+down-_shift(target),a,b+down-_shift(target)])
	stage._lines(outline,lines,Color("ff946d") if mode.selected in [3,4] else Color("58f3d9"),true)

func click(pixel: Vector2) -> void:
	var data: Dictionary=bench.data.duplicate(true)
	var next := -1
	if mode.selected==0:
		var at=_anchor(pixel)
		if at==null:
			return
		var w := int(width_cm.value)
		var part := {"kind":"pillar","name":"Пиллерс","id":1,"at":Grid.array(at),
			"size":[w,w,int(height_cm.value)],"axes":[3,2,-1],"material":bench.STOCK[stock.selected],
			"gauge_mm":int(wall_mm.value),"limit":90,"active":false,"colors":[],"glow":[]}
		for i in 6:
			part.colors.append(["445e74","916341","96a8b7"][stock.selected])
			part.glow.append(false)
		Select.paste(data,{"blocks":[part],"links":[]},at)
	elif mode.selected in [5,6] and not bench._find(first).is_empty():
		var moved := _move_post(pixel,bench._find(first))
		if moved.is_empty():
			return
		for p in data.blocks:
			if p.id==first:
				p.at=moved.at
				if moved.has("tip"):
					p.tip=moved.tip
	else:
		var target := _post(pixel)
		if target.is_empty():
			info.text="Наведите на стойку до появления подсветки."
			return
		if first<0 or bench._find(first).is_empty():
			first=target.id
			info.text="Выбрана стойка №%d. Укажите следующую." % first
			if mode.selected==6:
				info.text="Укажите место верхушки на её высоте. Esc — отмена."
			if mode.selected==5:
				info.text="Укажите новое место основания. Esc — отмена."
			preview(pixel)
			return
		if first==target.id:
			reset()
			return
		var beam := mode.selected in [1,3]
		var spans: Array=data.get("spans",[])
		var existing := -1
		for i in spans.size():
			var s: Dictionary=spans[i]
			if s.beam==beam and first in [s.a,s.b] and target.id in [s.a,s.b]:
				existing=i
		if mode.selected==7:
			if existing<0:
				info.text="Сначала установите лист между этими стойками."
				return
			var direction := 1 if spans[existing].a==first else -1
			if finish.selected==0 and lining.selected==0:
				spans[existing].erase("finish")
			else:
				spans[existing].finish={"kind":finish.selected,"width":int(opening_width.value),
					"height":int(opening_height.value),"sill":0 if finish.selected==2 else int(sill.value),
					"offset":direction*int(offset_cm.value),"lining":direction*[0,-1,1][lining.selected]}
		elif mode.selected>=3:
			if existing<0:
				info.text="Между этими стойками такой детали нет."
				return
			spans.remove_at(existing)
		elif existing<0:
			spans.append({"a":first,"b":target.id,"beam":beam,"material":bench.STOCK[stock.selected],
				"mm":int(wall_mm.value if beam else sheet_mm.value)})
		else:
			info.text="Эта деталь уже установлена."
			return
		data.spans=spans
		if chain.button_pressed:
			next=target.id
	var before: String=bench.blueprint
	bench._commit(data)
	if before==bench.blueprint:
		info.text=bench.ship.last_error() if bench.ship.last_error()!="" else "Параметры не изменились."
		return
	reset()
	first=next
	if first>=0:
		info.text="Продолжайте от стойки №%d или нажмите Esc." % first
	preview(pixel)
