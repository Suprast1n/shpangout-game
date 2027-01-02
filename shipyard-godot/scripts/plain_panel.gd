extends RefCounted
## Одиночная переборка без стоек. Стрелу и зазор даёт Rust.
## Для подрезанного листа закрепляем края по каждому сечению обводов.
static func layout(ship, design: Dictionary) -> Array:
	if not design.get("fit_walls",false):
		return []
	var walls: Array=[]
	for p in design.get("parts",[]):
		if p.kind=="wall":
			walls.append(p)
		elif p.kind in ["door","window","cut"]:
			return []
	if walls.size()!=1:
		return []
	var panels: Array=JSON.parse_string(ship.panel_directory())
	if panels.size()!=1 or panels[0].xy==null:
		return []
	var wall: Dictionary=walls[0]
	var axis:=int(wall.a[1]==wall.b[1])
	var at: float=wall.a[axis]
	if absf(panels[0].xy[axis]-at)>.0001:
		return []
	var report: Dictionary=JSON.parse_string(ship.flooding_report())
	for o in report.openings:
		if o.kind!="bulkhead_rupture" or o.name!=panels[0].name or o.a<0 or o.b<0:
			continue
		var a: Array=report.compartments[o.a].bounds_m
		var b: Array=report.compartments[o.b].bounds_m
		var direction:=signf(b[axis]+b[axis+3]-a[axis]-a[axis+3])
		var width: Array=[wall.a[1-axis],wall.b[1-axis]]
		var height: Array=[wall.a[2],wall.b[2]]
		# Чётное число интервалов оставляет точный узел посередине листа.
		var nx:=clampi(ceili((width[1]-width[0])*10.),8,192)
		var ny:=clampi(ceili((height[1]-height[0])*6.),4,32)
		return [{"slot":-1,"axis":axis,"at":at,"members":[],"doors":[],
			"width":width,"height":height,"size":[2*nx+1,2*ny+1],"direction":direction}]
	return []

static func fixed(t: float) -> Vector2:
	# Два профиля с нулевым уклоном на кромках и единичной стрелой.
	var u:=2.*t-1.
	var a:=1.-u*u
	var b:=1.-pow(u,8)
	return Vector2(a*a,b*b)

static func shape(w: Dictionary) -> PackedFloat32Array:
	var pts: PackedVector3Array=w.faces
	var cols: int=w.size[0]
	var rows: int=w.size[1]
	var result:=PackedFloat32Array()
	result.resize(cols*rows)
	var modes:=PackedVector2Array()
	modes.resize(cols*rows)
	var sums:=Vector2.ZERO
	for j in range(1,rows-1):
		var t:=float(j)/(rows-1)
		var vertical:=fixed(t)
		var z:=lerpf(w.height[0],w.height[1],t)
		var left:=INF
		var right:=-INF
		for i in range(0,pts.size(),3):
			for k in 3:
				var a:=pts[i+k]
				var b:=pts[i+(k+1)%3]
				if a.y==b.y or z<minf(a.y,b.y) or z>maxf(a.y,b.y):
					continue
				var x:=lerpf(a.x,b.x,inverse_lerp(a.y,b.y,z))
				left=minf(left,x)
				right=maxf(right,x)
		if right<=left:
			continue
		for i in range(1,cols-1):
			var x:=lerpf(w.width[0],w.width[1],float(i)/(cols-1))
			if x>left and x<right:
				var pair:=vertical*fixed(inverse_lerp(left,right,x))
				modes[j*cols+i]=pair
				sums+=pair
	# Средний прогиб полосы в Rust равен 8/15 стрелы. Сохраняем объём,
	# насколько позволяет подрезка по корпусу, не превышая саму стрелу.
	var target:=(cols-1)*(rows-1)*8./15.
	var blend:=clampf((target-sums.x)/maxf(1.e-6,sums.y-sums.x),0.,1.)
	for i in modes.size():
		result[i]=w.direction*lerpf(modes[i].x,modes[i].y,blend)
	return result

static func pixels(w: Dictionary, values: PackedFloat64Array) -> PackedFloat32Array:
	var data:=PackedFloat32Array()
	if values.size()<7:
		return data
	var weights: PackedFloat32Array=w.weights
	data.resize(2*weights.size())
	for i in weights.size():
		data[2*i]=weights[i]*values[3]
		data[2*i+1]=values[6]
	return data
