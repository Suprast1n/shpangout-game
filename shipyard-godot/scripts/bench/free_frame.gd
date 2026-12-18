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
var info := Label.new()
var first := -1
var outline := MeshInstance3D.new()

func setup(host, tab: FoldableContainer) -> void:
	bench=host
	fold=tab
	bench.stage.viewport.add_child(outline)
	bench.stage.manual=self
	for title in ["Стойки","Верхняя балка","Лист между стойками","Снять балку","Снять лист","Перенести стойку"]:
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
		bench._label(row,spec[0])
		bench._spin(row,spec[1],spec[2],spec[3],spec[4])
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
	chain.visible=not post and mode.selected!=5
	info.text="ЛКМ ставит стойку на сетке. Основание на плоскости Z или верхней грани настила." if post else "ЛКМ по первой стойке, затем по второй. Esc завершает цепочку."

	if mode.selected==5:
		info.text="Выберите стойку и укажите новое место основания. Высота останется прежней."

func _move_post(pixel: Vector2, post: Dictionary) -> Dictionary:
	var stage=bench.stage
	var base=stage._point(pixel,2,post.at[2])
	if base==null:
		return {}
	var moved := post.duplicate(true)
	for axis in 2:
		moved.at[axis]=snappedi(roundi(base[axis]),stage.step)-(int(post.size[axis])>>1)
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

func _top(p: Dictionary) -> Vector3:
	var d := Vector3(Grid.xyz(p.size))
	return Grid.pos(Vector3(Grid.xyz(p.at))+Vector3(d.x*0.5,d.y*0.5,d.z))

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
		if mode.selected==5 and not source.is_empty():
			target=_move_post(pixel,source)
			if not target.is_empty():
				for span in bench.data.get("spans",[]):
					if first in [span.a,span.b]:
						var other: Dictionary=bench._find(span.a if span.b==first else span.b)
						lines.append_array([_top(other),_top(target)])
		for p in [source,target]:
			if not p.is_empty():
				stage._box(lines,Select.bounds([p]).grow(1))
		if not source.is_empty() and not target.is_empty() and source.id!=target.id:
			var a := _top(source)
			var b := _top(target)
			lines.append_array([a,b])
			if mode.selected in [2,4]:
				var down := Vector3.DOWN*float(source.size[2])*0.01
				lines.append_array([a+down,b+down,a,b+down])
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
	elif mode.selected==5 and not bench._find(first).is_empty():
		var moved := _move_post(pixel,bench._find(first))
		if moved.is_empty():
			return
		for p in data.blocks:
			if p.id==first:
				p.at=moved.at
	else:
		var target := _post(pixel)
		if target.is_empty():
			info.text="Наведите на стойку до появления подсветки."
			return
		if first<0 or bench._find(first).is_empty():
			first=target.id
			info.text="Выбрана стойка №%d. Укажите следующую." % first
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
		if mode.selected>=3:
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
		info.text="Проверьте пересечения, высоту стоек и границы верфи."
		return
	reset()
	first=next
	if first>=0:
		info.text="Продолжайте от стойки №%d или нажмите Esc." % first
	preview(pixel)
