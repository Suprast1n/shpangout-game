extends VBoxContainer
## Памятка учебного пресета. Не меняет корпус и не записывается в проект.
signal section_requested(focus_example: bool)
signal model_requested

const HEADINGS := ["Прочитай сечение", "Попробуй изменить обводы", "Посмотри результат в 3D"]
const HINTS := [
	"Красный контур можно править. Синий пунктир и зелёная линия показывают соседние шпангоуты. Кружки на подложке отмечают, куда подогнать две нижние точки правого борта.",
	"Приблизь днище колёсиком. Потяни одну из нижних точек с Shift по ширине: высота останется прежней. Затем отпусти Shift и совмести точку с кружком. Ctrl+Z отменяет перетаскивание.",
	"Поверни корпус и посмотри на переход от шпангоута к соседним. Хочешь продолжить? В «Листы» можно обшить открытые пролёты носа. Ctrl+S сохранит твою копию с чертежом."
]
var step := 0
var point_changed := false
var toggle := Button.new()
var content := PanelContainer.new()
var title_label := Label.new()
var hint := Label.new()
var back := Button.new()
var focus := Button.new()
var advance := Button.new()

func _ready() -> void:
	name = "LinerLessonGuide"
	toggle.text = "Подсказки урока"
	toggle.toggle_mode = true
	toggle.focus_mode = Control.FOCUS_NONE
	toggle.size_flags_horizontal = SIZE_SHRINK_BEGIN
	toggle.toggled.connect(func(on: bool): content.visible = on)
	add_child(toggle)
	var skin := StyleBoxFlat.new()
	skin.bg_color = Color("172b3b")
	skin.border_color = Color("435868")
	skin.set_border_width_all(1)
	skin.set_corner_radius_all(4)
	skin.set_content_margin_all(8)
	content.add_theme_stylebox_override("panel",skin)
	add_child(content)
	var inner := VBoxContainer.new()
	content.add_child(inner)
	title_label.add_theme_color_override("font_color",Color("ffcc92"))
	inner.add_child(title_label)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	inner.add_child(hint)
	var actions := HFlowContainer.new()
	inner.add_child(actions)
	for button in [back,focus,advance]:
		button.focus_mode = Control.FOCUS_NONE
		actions.add_child(button)
	back.text = "Назад"
	back.pressed.connect(_previous)
	focus.pressed.connect(_show_example)
	advance.pressed.connect(_next)
	hide()

func start() -> void:
	step = 0
	point_changed = false
	_refresh()
	toggle.button_pressed = true
	show()

func stop() -> void:
	hide()

func note_point_change() -> void:
	if visible and step==1 and not point_changed:
		point_changed = true
		_refresh()

func _refresh() -> void:
	title_label.text = "%d из %d  ·  %s" % [step+1,HEADINGS.size(),HEADINGS[step]]
	hint.text = HINTS[step]
	if step==1 and point_changed:
		hint.text = "Точка сдвинута. Сравни новый контур с подложкой или посмотри его в 3D. Ctrl+Z отменяет правку."
	back.visible = step>0
	focus.text = "Показать сечение №48" if step<2 else "Показать 3D"
	advance.text = ["Дальше: правка точки","Посмотреть в 3D","Свернуть подсказки"][step]

func _show_example() -> void:
	if step<2:
		section_requested.emit(true)
	else:
		model_requested.emit()

func _previous() -> void:
	step = maxi(0,step-1)
	section_requested.emit(false)
	_refresh()

func _next() -> void:
	if step==2:
		toggle.button_pressed = false
		return
	step += 1
	if step==1:
		section_requested.emit(false)
	else:
		model_requested.emit()
	_refresh()
