extends Node3D
## Два швартова свободного рейса. Положение и натяжение читаются из ядра.
const ENDS := ["Носовой","Кормовой"]
const LINKS := 8

var ship: Node
var _panel := VBoxContainer.new()
var _hint := Label.new()
var _buttons: Array[Button] = []
var _ropes: Array[Node3D] = []
var _slack := StandardMaterial3D.new()
var _taut := StandardMaterial3D.new()
var _afloat := false
var _report: Callable
var _set_line: Callable
var _port_name := "МЫСОВОЙ ПРИЧАЛ"


func setup(vessel: Node, column: Control, coal := false) -> void:
	ship=vessel
	_report=Callable(ship,"coal_mooring_report" if coal else "cape_mooring_report")
	_set_line=Callable(ship,"set_coal_mooring" if coal else "set_cape_mooring")
	var prefix: String="Coal" if coal else "Cape"
	if coal:
		_port_name="УГОЛЬНАЯ ГАВАНЬ"
	_panel.name=prefix+"MooringPanel"
	_panel.hide()
	column.add_child(_panel)
	_hint.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	_panel.add_child(_hint)
	var row:=HBoxContainer.new()
	_panel.add_child(row)
	_slack.albedo_color=Color("#917a58")
	_taut.albedo_color=Color("#d5aa72")
	var mesh:=CylinderMesh.new()
	mesh.top_radius=1.0
	mesh.bottom_radius=1.0
	mesh.height=1.0
	mesh.radial_segments=6
	for i in 2:
		var b:=Button.new()
		b.name=prefix+["BowLine","SternLine"][i]
		b.focus_mode=Control.FOCUS_NONE
		b.size_flags_horizontal=Control.SIZE_EXPAND_FILL
		row.add_child(b)
		b.pressed.connect(_toggle.bind(i))
		_buttons.append(b)
		var rope:=Node3D.new()
		rope.name=prefix+["BowRope","SternRope"][i]
		add_child(rope)
		rope.hide()
		_ropes.append(rope)
		for j in LINKS:
			var segment:=MeshInstance3D.new()
			segment.mesh=mesh
			segment.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			rope.add_child(segment)


func _toggle(end: int) -> void:
	if not _afloat or not ship.can_process():
		return
	var state: Dictionary=JSON.parse_string(_report.call())
	if state.has("lines"):
		_set_line.call(end,state.lines[end].rest==null)
	refresh(_afloat)


func refresh(afloat: bool) -> void:
	_afloat=afloat
	var raw: String=_report.call() if afloat else "{}"
	var data: Dictionary=JSON.parse_string(raw)
	_panel.visible=data.has("lines")
	if not _panel.visible:
		for rope in _ropes:
			rope.hide()
		return
	var count:=0
	var available:=false
	for i in 2:
		var line: Dictionary=data.lines[i]
		var secured: bool=line.rest!=null
		count+=int(secured)
		available=available or bool(line.available)
		var button:=_buttons[i]
		button.disabled=not ship.can_process() or not bool(line.available)
		button.text="Отдать: %s"%ENDS[i].to_lower() if secured else "Подать: %s"%ENDS[i].to_lower()
		button.tooltip_text="Натяжение %.1f кН"%(float(line.tension)*0.001) if secured else "Закрепить трос на причале"
		var rope:=_ropes[i]
		rope.visible=secured
		if secured:
			_draw_line(rope,line,clampf(float(data.length)*0.0011,0.028,0.11))
	var label: String="%s · швартовы %d/2"%[_port_name,count]
	if count==0 and not available:
		label+="\nПодойдите параллельно, сбавьте ход до 0,7 узла."
	elif count==2:
		label+="\nПеред отходом отдайте оба швартова."
	if label!=_hint.text:
		_hint.text=label


func _draw_line(rope: Node3D, line: Dictionary, radius: float) -> void:
	var a:=Vector3(line.from[0],line.from[1],line.from[2])
	var b:=Vector3(line.to[0],line.to[1],line.to[2])
	var span:=a.distance_to(b)
	var sag:=minf(0.8,0.45*sqrt(maxf(0.0,float(line.rest)-span)*span))
	var material:=_taut if float(line.tension)>0.1 else _slack
	var last:=a
	for j in LINKS:
		var t:=float(j+1)/LINKS
		var point:=a.lerp(b,t)-Vector3.UP*(4.0*t*(1.0-t)*sag)
		var delta:=point-last
		var segment: MeshInstance3D=rope.get_child(j)
		segment.visible=delta.length_squared()>0.00001
		if segment.visible:
			var basis:=Basis(Quaternion(Vector3.UP,delta.normalized()))
			segment.transform=Transform3D(basis.scaled_local(Vector3(radius,delta.length()+radius*0.4,radius)),(last+point)*0.5)
			segment.material_override=material
		last=point
