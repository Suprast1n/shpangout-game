extends Node3D
## Greybox Фаза 2: загружает чертёж, строит меш из ядра, показывает HUD.
## Вся физика — в Rust (ShipSim). Здесь только ввод и отображение DTO.

@onready var ship: Node3D = $Ship
@onready var hull: MeshInstance3D = $Ship/Hull
@onready var report: RichTextLabel = $HUD/Panel/VBox/Report
@onready var state_label: Label = $HUD/Panel/VBox/State
@onready var ocean: MeshInstance3D = $Ocean

var _hud_accum := 0.0

func _ready() -> void:
	$Sun.rotation_degrees = Vector3(-55, 35, 0)
	var json := FileAccess.get_file_as_string("res://blueprints/barge.json")
	if not ship.load_blueprint(json, 123000.0, 1.5):
		push_error("Чертёж не загружен: " + ship.last_error())
		return
	hull.mesh = ship.build_mesh(24)
	_sync_ocean()
	_update_hud()

func _process(delta: float) -> void:
	_hud_accum += delta
	if _hud_accum >= 0.1:
		_hud_accum = 0.0
		_update_hud()

func _physics_process(_delta: float) -> void:
	# Ввод → Controls. Физику считает ядро, не GDScript.
	var thrust := 0.0
	if Input.is_key_pressed(KEY_W):
		thrust = 20000.0
	elif Input.is_key_pressed(KEY_S):
		thrust = -10000.0
	var rudder := 0.0
	if Input.is_key_pressed(KEY_A):
		rudder = -0.35
	elif Input.is_key_pressed(KEY_D):
		rudder = 0.35
	ship.set_controls(thrust, rudder)

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_F1:
				ship.set_calm()
				_sync_ocean()
			KEY_F2:
				ship.set_wave(0.3, 20.0, 0.0)
				_sync_ocean()
			KEY_F3:
				ship.shift_cargo(10000.0, 3.0)

func _sync_ocean() -> void:
	var p: PackedFloat64Array = ship.wave_params()
	var mat := ocean.mesh.material as ShaderMaterial
	if mat:
		mat.set_shader_parameter("amplitude", p[0])
		mat.set_shader_parameter("wavelength", p[1])
		mat.set_shader_parameter("phase", p[2])

func _update_hud() -> void:
	var h = JSON.parse_string(ship.hydro_report())
	if typeof(h) != TYPE_DICTIONARY:
		return
	var gm: float = h.get("gm_m", 0.0)
	var txt := "[b]Баржа 20×6×3 · 123 т[/b]\n"
	txt += "Осадка: %.3f м\n" % h.get("draft_m", 0.0)
	txt += "Крен: %+.2f°   Дифферент: %+.2f°\n" % [h.get("heel_deg", 0.0), h.get("trim_deg", 0.0)]
	txt += "GM: [color=%s]%.3f м[/color]\n" % [_gm_color(gm), gm]
	txt += "Водоизмещение: %.1f т\n" % h.get("displacement_t", 0.0)
	txt += "Запас плавучести: %.0f%%\n" % h.get("reserve_buoyancy_pct", 0.0)
	for w in h.get("warnings", []):
		txt += "[color=%s]• %s[/color]\n" % [_level_color(w.get("level", "info")), w.get("message", "")]
	report.text = txt
	var s = JSON.parse_string(ship.state_report())
	if typeof(s) == TYPE_DICTIONARY:
		state_label.text = "tick %d · t=%.2f с\nhash %s" % [ship.tick(), s.get("time_s", 0.0), ship.state_hash()]

func _gm_color(gm: float) -> String:
	if gm < 0.0:
		return "#C62828"
	if gm < 0.15:
		return "#EF6C00"
	if gm < 0.30:
		return "#F9A825"
	return "#2E7D32"

func _level_color(level: String) -> String:
	match level:
		"red":
			return "#C62828"
		"orange":
			return "#EF6C00"
		"yellow":
			return "#F9A825"
		"green":
			return "#2E7D32"
		_:
			return "#1565C0"
