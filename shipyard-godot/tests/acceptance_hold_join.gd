extends "res://tests/acceptance_hold_surface.gd"
## Смотрим поперёк свободного прохода между №333 и №383 в настоящем рейсе.
func run_case() -> void:
	ship.advance_ticks(120)
	trial._process(0.0)
	trial._set_weather(18.,90.,42)
	var worst := 0.0
	var wet := 0
	var wall := false
	for tick in range(315,586,5):
		if directory.is_empty() and tick not in [315,385,465,545,585]:
			continue
		await capture(tick,0.,1.9)
		var a: Array = trial.inside.mesh.surface_get_arrays(0)
		var p: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		var uv: PackedVector2Array = a[Mesh.ARRAY_TEX_UV]
		var depths := [0.0,0.0]
		for k in range(0,p.size(),3):
			if uv[k].y==0. and minf(p[k].y,minf(p[k+1].y,p[k+2].y))>=4.859 and p[k].z>6.0:
				if absf(p[k].x)+absf(p[k+1].x)+absf(p[k+2].x)<0.00001:
					wall = true
			if uv[k].y not in [1.0,1.125] or absf(p[k].y-uv[k].x-4.86)>0.0001:
				continue
			for i in 3:
				var u := k+i
				var v := k+(i+1)%3
				if absf(p[u].x)+absf(p[v].x)>0.00001 or absf(p[u].z-p[v].z)<0.00001:
					continue
				var w := inverse_lerp(p[u].z,p[v].z,7.92)
				if w>=0.0 and w<=1.0:
					var side := int(p[k+(i+2)%3].x>0.)
					depths[side] = lerpf(uv[u].x,uv[v].x,w)
		worst = maxf(worst,absf(depths[0]-depths[1]))
		if minf(depths[0],depths[1])>0.001:
			wet+=1
		print("JOIN ",tick," ",depths)
	print("JOIN MAX ",worst," WET ",wet," WALL ",wall," HASH ",ship.state_hash())
	check(not wall and worst<0.00001 and wet>0,"Общая кромка в открытом трюме")
	check(ship.flood_volume_m3()>0.027 and ship.flood_volume_m3()<0.028,"Вода в рейсе")
	get_tree().quit(0 if ok else 1)
