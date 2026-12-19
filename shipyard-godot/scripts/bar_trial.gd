extends Node3D
## World marks and a depth plot. Physics and bathymetry samples are from Rust.
var profile: DepthProfile
var toggle := CheckButton.new()
var review: Button

class DepthProfile extends Control:
	var data := {}

	func _ready() -> void:
		custom_minimum_size=Vector2(205,96)
		mouse_filter=Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		if data.is_empty():
			return
		var l := 8.0
		var r := size.x-8.0
		var top := 22.0
		var lower := size.y-19.0
		var bed: Array=data.bed
		if bed.size()<2:
			return
		draw_rect(Rect2(Vector2.ZERO,size),Color("#142d43"))
		var curve := PackedVector2Array()
		for i in bed.size():
			var x:=lerpf(l,r,float(i)/float(bed.size()-1))
			var y:=lerpf(top,lower,float(bed[i])/maxf(float(data.deep),0.01))
			curve.append(Vector2(x,y))
		var soil:=curve.duplicate()
		soil.append(Vector2(r,size.y-16.0))
		soil.append(Vector2(l,size.y-16.0))
		draw_colored_polygon(soil,Color("#5d523e"))
		draw_polyline(curve,Color("#dbc49c"),1.7,true)
		draw_line(Vector2(l,top),Vector2(r,top),Color("#529cc2"),1.0)
		var font:=ThemeDB.fallback_font
		draw_string(font,Vector2(l,15),"Профиль дна по X",HORIZONTAL_ALIGNMENT_LEFT,-1,13,Color("#c1d9e7"))
		draw_string(font,Vector2(l,size.y-4),"Вход",HORIZONTAL_ALIGNMENT_LEFT,-1,11,Color("#a1c1d4"))
		draw_string(font,Vector2(r-38.0,size.y-4),"Выход",HORIZONTAL_ALIGNMENT_LEFT,-1,11,Color("#a1c1d4"))
		if float(data.gap_x) >= float(data.entry) and float(data.gap_x) <= float(data.exit):
			var t:=inverse_lerp(float(data.entry),float(data.exit),float(data.gap_x))
			var i:=clampi(roundi(t*(bed.size()-1)),0,bed.size()-1)
			var marker_x:=lerpf(l,r,t)
			var point:=Vector2(marker_x,curve[i].y)
			var color:=Color("#ec7770") if float(data.gap)<=0.0 else Color("#ffcd78")
			draw_line(Vector2(marker_x,top),point,color,1.3,true)
			draw_circle(point,3.8,color)

func build(data: Dictionary, container: Control) -> void:
	var size_hint:=clampf(0.021*float(data.length),0.52,2.1)
	var gates: Array=[data.entry,data.crest,data.exit]
	var names: Array[String]=["ВХОД","БАР","ВЫХОД"]
	var colors: Array[Color]=[Color("#70ccea"),Color("#e6b062"),Color("#64d4ac")]
	for i in gates.size():
		for side in [-1,1]:
			var anchor:=Node3D.new()
			add_child(anchor)
			anchor.position=Vector3(float(gates[i]),float(data.water_y),
				float(data.center_z)+float(side)*float(data.half_channel))
			var metal:=StandardMaterial3D.new()
			metal.albedo_color=colors[i]
			metal.roughness=0.55
			_cylinder(anchor,metal,size_hint*0.52,size_hint*0.54,size_hint*0.44,0.0)
			_cylinder(anchor,metal,size_hint*0.35,size_hint*0.21,size_hint*0.64,size_hint*0.49)
			var lamp:=StandardMaterial3D.new()
			lamp.albedo_color=colors[i].lightened(0.48)
			lamp.emission_enabled=true
			lamp.emission=colors[i]
			_cylinder(anchor,lamp,size_hint*0.12,size_hint*0.12,size_hint*0.16,size_hint*0.9)
			if side==-1:
				var label:=Label3D.new()
				label.text=names[i]
				label.font_size=42
				label.pixel_size=size_hint*0.018
				label.outline_size=8
				label.billboard=BaseMaterial3D.BILLBOARD_ENABLED
				label.modulate=colors[i]
				anchor.add_child(label)
				label.position.y=size_hint*2.15
	toggle.text="Профиль глубины"
	toggle.focus_mode=Control.FOCUS_NONE
	toggle.button_pressed=true
	profile=DepthProfile.new()
	profile.name="BarDepthProfile"
	container.add_child(toggle)
	container.add_child(profile)
	toggle.toggled.connect(func(on: bool):profile.visible=on)
	profile.data=data
	profile.queue_redraw()

func _cylinder(parent: Node3D, mat: Material, base: float, top: float, height: float, y: float) -> void:
	var item:=MeshInstance3D.new()
	var shape:=CylinderMesh.new()
	shape.bottom_radius=base
	shape.top_radius=top
	shape.height=height
	shape.radial_segments=12
	item.mesh=shape
	item.material_override=mat
	parent.add_child(item)
	item.position.y=y

func add_review(container: Control, handler: Callable) -> void:
	review=Button.new()
	review.name="StormBarReview"
	review.text="Разбор пробы (F8)"
	review.focus_mode=Control.FOCUS_NONE
	review.pressed.connect(handler)
	container.add_child(review)

func close_profile() -> void:
	profile.queue_free()
	toggle.queue_free()
	if review:
		review.queue_free()

func summary_for(data: Dictionary) -> String:
	profile.data=data
	profile.queue_redraw()
	var phase: int=int(data.stage)
	var text := "[color=#9edfe6][b]ПРОХОД ЧЕРЕЗ МЕЛКОВОДЬЕ[/b][/color]\n"
	if phase==0:
		text+="Держите курс между двумя голубыми буями. До входа %.0f м.\n" % maxf(0.0,float(data.entry)-float(data.bow_x))
	elif phase==1:
		text+="Идёт проход. Ведите корму за зелёные буи.\n"
	else:
		text+="[b]Бар пройден %s[/b] · %.1f с\n" % ["без касаний" if int(data.contacts)==0 else "с касаниями",data.elapsed]
	var gap: float=data.gap
	text+="Под килем: [color=%s]%.2f м[/color] · X %.1f м\n" % [
		"#ff8986" if gap<=0.0 else ("#ffce87" if gap<0.25 else "#c0e8d8"),gap,data.gap_x]
	text+="Минимум: %.2f м (X %.1f м) · касаний: %d\n" % [data.minimum,data.minimum_x,data.contacts]
	return text
