extends Control
## Стрелка показывает результирующую набега на одну грань в поперечном сечении.
## Образцы берутся на каждом физическом шаге, в том числе при ускорении.
const STRIDE := 8
const AMBER := Color("ffbf64")
const INK := Color("0d1925")
var toggle := CheckBox.new()
var readout := Label.new()
var row := HBoxContainer.new()
var peak_n := 0.
var peak_time := 0.
var peak_face := ""
var current := PackedFloat64Array()
var tip := Vector2.ZERO
var direction := Vector2.ZERO

func attach(stack: VBoxContainer) -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	stack.add_child(row)
	toggle.text = "Удары воды"
	toggle.focus_mode = Control.FOCUS_NONE
	toggle.button_pressed = true
	toggle.tooltip_text = "Стрелка указывает на стенку с наибольшей силой набега.\nДавление усреднено по площади удара. Вес и статический напор сюда не входят."
	row.add_child(toggle)
	readout.add_theme_color_override("font_color",AMBER)
	readout.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	readout.tooltip_text = "Пик — наибольшая сила на одной грани после перехода к расчёту больших углов."
	row.add_child(readout)
	toggle.toggled.connect(func(on):
		readout.visible = on
		queue_redraw())

func reset() -> void:
	direction = Vector2.ZERO
	current.clear()
	peak_n = 0.
	peak_time = 0.
	peak_face = ""
	row.visible = false
	queue_redraw()

func sample(hits: PackedFloat64Array, seconds: float) -> void:
	current.clear()
	var strongest := -1
	for k in range(0,hits.size(),STRIDE):
		if strongest<0 or hits[k+7]>hits[strongest+7]:
			strongest = k
	if strongest>=0:
		current = hits.slice(strongest,strongest+STRIDE)
		if current[7]>peak_n:
			peak_n = current[7]
			peak_face = _face()
			peak_time = seconds

func _face() -> String:
	var face := int(current[1])
	var space: String = ["ЛБ","центр","ПБ"][int(current[0])]
	if face==5:
		return "Подволок · "+space
	if face==4:
		return "Настил · "+space
	if face==2 or face==3:
		if absf(current[3])>2.:
			return "Борт · "+space
		return "Переборка · "+("ЛБ" if current[3]<0. else "ПБ")
	return "Торец · "+space

func _force(n: float) -> String:
	return "%.2f кН"%(n/1000.) if n>=1000. else "%.0f Н"%n

func refresh(ship: Node3D, camera: Camera3D, section: bool) -> void:
	row.visible = peak_n>=1.
	direction = Vector2.ZERO
	queue_redraw()
	if not row.visible:
		return
	var now := "Набег стих"
	if not current.is_empty() and current[7]>=1.:
		var pressure := "%.2f кПа"%(current[6]/1000.) if current[6]>=100. else "%.0f Па"%current[6]
		now = "%s    %s  ·  %s  ·  %.2f м²"%[_face(),_force(current[7]),pressure,current[5]]
		var face := int(current[1])
		if section and face>=2:
			# Проекция на переднюю кромку разреза, а не на скрытую стенку за водой.
			var point := Vector3(2.07,current[4],-current[3])
			var outward := Vector3.UP if face>=4 else Vector3.FORWARD
			outward *= 1. if face%2 else -1.
			tip = camera.unproject_position(ship.to_global(point))
			direction = (tip-camera.unproject_position(ship.to_global(point-outward*0.25))).normalized()
	readout.text = "%s      /      Пик   %s  ·  %s  ·  %.2f с"%[now,_force(peak_n),peak_face,peak_time]

func _draw() -> void:
	if not row.visible or current.size()!=STRIDE or not toggle.button_pressed or direction==Vector2.ZERO:
		return
	var side := direction.orthogonal()
	var end := tip-direction*6.
	var tail := end-direction*clampf(15.+0.006*current[7],15.,42.)
	var arrow := PackedVector2Array([end-direction*9.+side*6.,end,end-direction*9.-side*6.])
	for ink in [INK,AMBER]:
		var width := 7. if ink==INK else 3.
		draw_line(tail,end,ink,width,true)
		draw_polyline(arrow,ink,width,true)
	draw_circle(tip,5.,INK,true,-1.,true)
	draw_circle(tip,3.,AMBER,true,-1.,true)
