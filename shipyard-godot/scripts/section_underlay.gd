extends VBoxContainer
const Units := preload("res://scripts/bench/length_units.gd")
const LengthInput := preload("res://scripts/bench/length_input.gd")

const ProjectFileDialog := preload("res://scripts/project_file_dialog.gd")
## Image coordinates are pixels relative to the centre, Y down.
## Ship coordinates are metres, Z up, with Y on the body view and X on the profile.
var view
var profile := false
var texture: ImageTexture
var encoded := ""
var center := Vector2.ZERO
var calibrated := false
var metres := 1.0
var angle := SpinBox.new()
var length_m := SpinBox.new()
var opacity := HSlider.new()
var shown := CheckBox.new()
var locked := CheckBox.new()
var tools := OptionButton.new()
var apply := Button.new()
var hint := Label.new()
var points: Array[Vector2] = []
var moving := false
var grab := Vector2.ZERO
enum Tool { EDIT, MOVE, SCALE, ALIGN }

func setup(canvas, side := false) -> void:
	view=canvas
	profile=side
	var bar := HFlowContainer.new()
	add_child(bar)
	var load_button := Button.new()
	load_button.text="PNG / JPG…"
	load_button.pressed.connect(_choose)
	bar.add_child(load_button)
	for pair in [[shown,"Видна"],[locked,"Замок"]]:
		pair[0].text=pair[1]
		bar.add_child(pair[0])
		pair[0].toggled.connect(func(_value): reset_tool())
	var edit_label := "Работа с корпусом" if profile else "Править точки"
	for title in [edit_label,"Сдвинуть","Две точки","Совместить ноль"]:
		tools.add_item(title)
	bar.add_child(tools)
	tools.item_selected.connect(func(i): reset_tool(i))
	length_m.min_value=0.001
	length_m.max_value=100000
	length_m.step=0.001
	length_m.value=1
	length_m.suffix="м"
	bar.add_child(length_m)
	LengthInput.bind(length_m,1.0,true)
	apply.text="Калибровать"
	apply.pressed.connect(calibrate)
	bar.add_child(apply)
	angle.min_value=-180
	angle.max_value=180
	angle.step=0.01
	angle.suffix="°"
	angle.tooltip_text="Поворот вокруг центра изображения"
	angle.value_changed.connect(func(_value): view.queue_redraw())
	bar.add_child(angle)
	var label := Label.new()
	label.text="Непрозрачность"
	bar.add_child(label)
	opacity.custom_minimum_size.x=115
	opacity.value=55
	opacity.value_changed.connect(func(_value): view.queue_redraw())
	bar.add_child(opacity)
	var remove := Button.new()
	remove.text="Убрать"
	remove.pressed.connect(clear)
	bar.add_child(remove)
	add_child(hint)
	visibility_changed.connect(func(): reset_tool())
	reset_tool()

func reset_tool(index := Tool.EDIT) -> void:
	moving=false
	points.clear()
	tools.disabled=texture==null or locked.button_pressed or not shown.button_pressed
	angle.editable=not tools.disabled
	tools.select(Tool.EDIT if tools.disabled else index)
	length_m.visible=tools.selected==Tool.SCALE
	apply.visible=length_m.visible
	apply.disabled=true
	var align_hint := "Отметьте точку X=0 на базовой линии профиля (нос справа)." if profile else "Нажмите на пересечение осевой и базовой линий рисунка."
	hint.text=["Средняя кнопка — панорама. Масштаб задайте по известному отрезку.","Тяните рисунок ЛКМ. Затем включите замок.","Отметьте два конца известного отрезка на рисунке.",align_hint][tools.selected]
	view.queue_redraw()
	refresh_units()

func refresh_units() -> void:
	if texture and tools.selected==Tool.EDIT:
		var scale_text := "%s на 100 пикселей" % Units.length(metres*100,1.0,4) if calibrated else "Масштаб условный · выберите «Две точки»"
		hint.text=scale_text+"   ·   Средняя кнопка — панорама"
	view.queue_redraw()

func _choose() -> void:
	var dialog := ProjectFileDialog.create(FileDialog.FILE_MODE_OPEN_FILE, PackedStringArray(["*.png, *.jpg, *.jpeg ; PNG / JPEG"]))
	dialog.file_selected.connect(func(path):
		if not import_file(path):
			hint.text="Не удалось прочитать изображение PNG или JPEG."
		dialog.queue_free())
	dialog.canceled.connect(dialog.queue_free)
	add_child(dialog)
	dialog.popup_centered(Vector2i(720,480))

func _decode(bytes: PackedByteArray) -> bool:
	var image := Image.new()
	var result := ERR_INVALID_DATA
	if bytes.size()>8 and bytes[0]==137 and bytes[1]==80:
		result=image.load_png_from_buffer(bytes)
	elif bytes.size()>2 and bytes[0]==255 and bytes[1]==216:
		result=image.load_jpg_from_buffer(bytes)
	if result!=OK or image.is_empty():
		return false
	texture=ImageTexture.create_from_image(image)
	encoded=Marshalls.raw_to_base64(bytes)
	return true

func import_file(path: String) -> bool:
	if not _decode(FileAccess.get_file_as_bytes(path)):
		return false
	center=view._to_world(view.size*0.5)
	var ratio: Vector2=view.size/texture.get_size()
	metres=0.85*minf(ratio.x,ratio.y)/view._scale
	calibrated=false
	angle.value=0
	opacity.value=55
	shown.button_pressed=true
	locked.button_pressed=false
	reset_tool(Tool.SCALE)
	return true

func clear() -> void:
	texture=null
	encoded=""
	shown.button_pressed=false
	locked.button_pressed=false
	reset_tool()

func snapshot() -> Dictionary:
	if texture==null:
		return {}
	return {"calibrated":calibrated,"image":encoded,"x":center.x,"z":center.y,"metres":metres,"angle":angle.value,
		"opacity":opacity.value,"visible":shown.button_pressed,"locked":locked.button_pressed}

func restore(data: Variant) -> bool:
	clear()
	if not data is Dictionary or not data.get("image") is String:
		return false
	for k in ["x","z","metres","angle","opacity"]:
		if typeof(data.get(k)) not in [TYPE_FLOAT,TYPE_INT] or not is_finite(data[k]):
			return false
	if data.metres<=0 or data.image.is_empty() or not _decode(Marshalls.base64_to_raw(data.image)):
		return false
	center=Vector2(data.x,data.z)
	metres=data.metres
	calibrated=data.get("calibrated",false)==true
	angle.value=data.angle
	opacity.value=data.opacity
	shown.button_pressed=bool(data.get("visible",true))
	locked.button_pressed=bool(data.get("locked",false))
	reset_tool()
	return true

func mapping() -> Transform2D:
	var factor: float=metres*view._scale
	return Transform2D(deg_to_rad(angle.value),Vector2.ONE*factor,0,view._to_screen(center))

func paint() -> void:
	if not texture or not shown.button_pressed:
		return
	view.draw_set_transform_matrix(mapping())
	view.draw_texture(texture,-texture.get_size()*0.5,Color(1,1,1,opacity.value/100.0))
	view.draw_set_transform_matrix(Transform2D.IDENTITY)

func marks() -> void:
	var map := mapping()
	if points.size()==2:
		view.draw_line(map*points[0],map*points[1],Color.DARK_ORANGE,2)
	for p in points:
		view.draw_circle(map*p,6,Color.BLACK)
		view.draw_circle(map*p,4,Color.ORANGE)

func calibrate() -> void:
	if points.size()!=2 or tools.disabled:
		return
	var anchor: Vector2=mapping()*points[0]
	calibrated=true
	metres=length_m.value/points[0].distance_to(points[1])
	center+=view._to_world(anchor)-view._to_world(mapping()*points[0])
	reset_tool(Tool.ALIGN)

func consume(event: InputEvent) -> bool:
	if tools.selected==Tool.EDIT or tools.disabled or not is_visible_in_tree():
		return false
	if event is InputEventMouseMotion and moving:
		center=view._to_world(event.position)+grab
		view.queue_redraw()
	if event is InputEventMouseButton and event.button_index==MOUSE_BUTTON_LEFT:
		moving=false
		if not event.pressed:
			return true
		var pixel: Vector2=mapping().affine_inverse()*event.position
		if tools.selected==Tool.MOVE:
			grab=center-view._to_world(event.position)
			moving=true
		elif not Rect2(-texture.get_size()*0.5,texture.get_size()).has_point(pixel):
			hint.text="Выберите точку внутри изображения."
		elif tools.selected==Tool.ALIGN:
			center-=view._to_world(event.position)
			reset_tool()
		else:
			if points.size()==2:
				points.clear()
			if points.is_empty() or points[0].distance_to(pixel)>0.001:
				points.append(pixel)
			apply.disabled=points.size()!=2
			hint.text="Укажите вторую точку." if apply.disabled else "Введите длину в метрах и нажмите «Калибровать»."
		view.queue_redraw()
	return true
