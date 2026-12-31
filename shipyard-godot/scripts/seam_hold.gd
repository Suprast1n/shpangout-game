extends "res://scripts/strike_hold.gd"

const Builder := preload("res://scripts/skin_mesh.gd")
var trial
var marks := Control.new()

func build(t, thin: bool) -> void:
	trial = t
	super.build(t, thin)
	marks.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(marks)
	marks.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	marks.draw.connect(draw_rates)

func _enclose(stage: Node3D) -> void:
	super(stage)
	# Используем ту же текстуру прогиба, что у приваренных профилей.
	for sheet in skin.sheets:
		var w: Dictionary = sheet.layout
		if w.axis != 1 or absf(w.at) > .001:
			continue
		var steel := ShaderMaterial.new()
		steel.shader = WallSkin.STEEL
		steel.set_shader_parameter("limits", Vector4(w.width[0], w.height[0], w.width[1], w.height[1]))
		steel.set_shader_parameter("sign_axis", -1.)
		steel.set_shader_parameter("skin", sheet.texture)
		var b := Builder.new()
		b.box(Vector3(-.53, .2, -.014), Vector3(-.07, .36, 0.), Color("182428"))
		b.box(Vector3(-.52, .21, -.026), Vector3(-.08, .35, -.01), Color("c48c4e"))
		for x in [-.48, -.30, -.12]:
			for y in [.238, .322]:
				b.box(Vector3(x - .009, y - .009, -.035), Vector3(x + .009, y + .009, -.025), Color("473d32"))
		for y in [.68, .75]:
			b.box(Vector3(.518, y, -.062), Vector3(.682, y + .035, .062), Builder.BRASS)
		skin._attach(sheet.root, b, steel)

func angle(low: bool) -> void:
	camera.fov = 57.
	if low:
		camera.position = Vector3(.04, .40, -.98)
		camera.look_at(Vector3(.60, .30, 0.))
	else:
		camera.position = Vector3(1., .73, -1.92)
		camera.look_at(Vector3(.32, .43, 0.))
	marks.queue_redraw()

func refresh() -> void:
	super()
	marks.queue_redraw()

func draw_rates() -> void:
	var font := marks.get_theme_default_font()
	for i in [2, 3]:
		var flow: float = trial.rates[i]
		var point := camera.unproject_position(Vector3(trial.CENTRES[i], .20, 0.))
		var end := point + Vector2(26. if i == 2 else -26., -97.)
		var color := Color("79ebd8") if flow != 0. else Color("b0c1c6")
		marks.draw_line(point, end, color, 1.5, true)
		marks.draw_circle(point, 4., color)
		marks.draw_rect(Rect2(end - Vector2(54., 56.), Vector2(108., 56.)), Color("091722ea"))
		var title := "Шов №%d" % (trial.panels[i][0] + 1)
		var rate := ("%.1f л/с" % flow).replace(".", ",") if flow != 0. else "Сухо"
		marks.draw_string(font, end - Vector2(54., 35.), title, HORIZONTAL_ALIGNMENT_CENTER, 108., 15)
		marks.draw_string(font, end - Vector2(54., 11.), rate, HORIZONTAL_ALIGNMENT_CENTER, 108., 17, color)
