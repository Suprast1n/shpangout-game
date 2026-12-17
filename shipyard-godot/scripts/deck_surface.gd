extends Node3D
## Один меш Rust используется на верстаке, на воде и для коллизии игрока.
var meshes: Array[Mesh] = []

# Оценка для меток чертежа и начальной точки игрока. Сам контакт идёт по мешу.
static func height(d: Dictionary, x: float, y: float=0.0) -> float:
	var t := clampf((x-d.x[0])/(d.x[1]-d.x[0]),0.0,1.0)*2.0
	var i := 0 if t<1.0 else 1
	var u := t-i
	var s := u*u*(3.0-2.0*u)
	var side := clampf(2.0*y/d.width,-1.0,1.0)
	return lerpf(d.edge_z[i],d.edge_z[i+1],s)+d.camber*(1.0-side*side)

func rebuild(design: Dictionary, json: String, ship: Node) -> void:
	meshes.clear()
	for child in get_children():
		remove_child(child)
		child.queue_free()
	var decks: Array=design.get("decks",[])
	for i in decks.size():
		var m: Mesh = ship.deck_mesh(json,i)
		meshes.append(m)
		if m==null:
			continue
		var node := MeshInstance3D.new()
		node.name="Deck%d" % i
		node.mesh=m
		var mat := StandardMaterial3D.new()
		mat.albedo_color=Color("a3a097") if i%2==0 else Color("8ba3ae")
		mat.metallic=0.13
		mat.roughness=0.78
		node.material_override=mat
		add_child(node)
