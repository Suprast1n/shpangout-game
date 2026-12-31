extends RefCounted
## Одинаковые приказы в свободном рейсе и в опыте. До окончания работы
## сохраняется прежнее состояние крепления. Время приходит из очереди Rust.
signal changed
var shore := Button.new()
var patch := Button.new()
var ship
var index := -1
var state := PackedFloat64Array()
var notice := ""

func _init() -> void:
	shore.pressed.connect(request.bind(false))
	patch.pressed.connect(request.bind(true))
	shore.tooltip_text = "Установка за 15 с. Брус воспринимает только сжатие. Снятие за 5 с."
	patch.tooltip_text = "Прижать накладку к сквозной трещине за 10 с. Снятие за 5 с. Трещина останется."

func refresh(source, panel: int, finished := false) -> void:
	if ship != source or panel != index:
		notice = ""
	ship = source
	index = panel
	state = ship.panel_work_sample(index)
	if state.is_empty():
		shore.disabled = true
		patch.disabled = true
		return
	update_button(shore, "Распорка", "Снять распорку", state[0] > 0., state[4], finished)
	update_button(patch, "Пластырь", "Снять пластырь", state[2] > 0., state[5], finished or state[3] == 0.)

func update_button(b: Button, put: String, remove: String, active: bool, delay: float, locked: bool) -> void:
	b.text = remove if active else put
	if delay >= 0.:
		b.text = ("%s · %.1f с" % ["Снятие" if active else put, delay]).replace(".", ",")
	b.disabled = locked or delay >= 0.

func request(cover: bool) -> void:
	if (patch if cover else shore).disabled or state.is_empty():
		return
	notice = ""
	if not ship.order_panel_work(index, cover, state[2 if cover else 0] == 0.):
		notice = ship.last_error()
	refresh(ship, index)
	changed.emit()
