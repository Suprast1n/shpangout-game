extends LineEdit
## Alternate read/write surface for a SpinBox; its Range and signals remain authoritative.
const Units := preload("res://scripts/bench/length_units.gd")
var spin: SpinBox
var metric_scale: float
var prefer_exact := false
var granularity := 1.0
var last_value := NAN

static func bind(target: SpinBox, scale: float, exact := false, rounding := 1.0) -> void:
	var entry := new()
	entry.spin = target
	entry.metric_scale = scale
	entry.prefer_exact = exact
	entry.granularity = rounding
	target.add_child(entry)

func _ready() -> void:
	add_to_group("editor_length_inputs")
	var source := spin.get_line_edit()
	set_anchors_and_offsets_preset(PRESET_TOP_LEFT)
	source.resized.connect(_layout)
	spin.resized.connect(_layout)
	tooltip_text = "Футы и дюймы: 6' 2 1/2\". Без штрихов число означает дюймы."
	text_submitted.connect(func(_text): _commit(); release_focus())
	focus_exited.connect(_commit)
	_layout.call_deferred()
	refresh_units()

func _layout() -> void:
	var source := spin.get_line_edit()
	position = source.position
	size = source.size

func refresh_units() -> void:
	spin.get_line_edit().visible = not Units.imperial
	visible = Units.imperial
	set_process(Units.imperial)
	_update()

func _update() -> void:
	last_value = spin.value
	text = _formatted(spin.value)

func _formatted(value: float) -> String:
	var caption := spin.prefix.strip_edges()
	return (caption+" " if not caption.is_empty() else "") + Units.length(value*metric_scale)

func _process(_dt: float) -> void:
	editable = spin.editable
	if not has_focus() and spin.value!=last_value:
		_update()

func _commit() -> void:
	# Do not round-trip the formatted text just by focusing and leaving a field.
	if text != _formatted(last_value):
		var meters := Units.parse_imperial(text.trim_prefix(spin.prefix.strip_edges()).strip_edges())
		if is_finite(meters) and spin.editable:
			if prefer_exact:
				# Geometry uses meters directly here. Keep the metric arrow increment,
				# but don't apply it to a typed dimension from a historical drawing.
				var increment := spin.step
				spin.step = 0.0
				spin.value = meters/metric_scale
				spin.step = increment
			else:
				spin.value = snappedf(meters/metric_scale,granularity)
	_update()
