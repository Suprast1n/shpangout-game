extends ConfirmationDialog

signal weather_selected(wind: float, direction: float, seed_value: int, wind_only: bool)
const WINDS := [0.0, 8.0, 18.0, 12.0, 26.0]
var weather := OptionButton.new()
var direction := SpinBox.new()
var seed_field := SpinBox.new()

func _ready() -> void:
	title = "Условия испытания"
	ok_button_text = "Применить"
	cancel_button_text = "Отмена"
	var form := VBoxContainer.new()
	form.add_theme_constant_override("separation", 10)
	add_child(form)
	for item in ["Штиль", "Умеренное волнение · 8 м/с", "Шторм · 18 м/с", "Ветер без волн · 12 м/с", "Сильный шторм · 26 м/с · разгон 500 км"]:
		weather.add_item(item)
	form.add_child(weather)
	direction.max_value = 359
	direction.suffix = "°"
	seed_field.max_value = 2147483647
	seed_field.value = 42
	for row in [["Направление ветра и волн · 0° по +X, 90° по +Y", direction], ["Зерно генератора волн (seed)", seed_field]]:
		var label := Label.new()
		label.text = row[0]
		form.add_child(label)
		form.add_child(row[1])
	weather.item_selected.connect(_selection)
	confirmed.connect(_apply)

func show_settings(settings: Dictionary) -> void:
	var index := 3 if settings.get("wind_only",false) else WINDS.find(float(settings.get("wind", 0.0)))
	weather.select(maxi(index, 0))
	direction.value = roundf(float(settings.get("direction", direction.value)))
	seed_field.value = int(settings.get("seed", seed_field.value))
	_selection(weather.selected)
	popup_centered(Vector2i(430, 270))

func _selection(index: int) -> void:
	direction.editable = index != 0
	seed_field.editable = index in [1,2,4]

func _apply() -> void:
	direction.apply()
	seed_field.apply()
	weather_selected.emit(WINDS[weather.selected], direction.value, int(seed_field.value), weather.selected==3)
