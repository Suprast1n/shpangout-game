extends "res://tests/acceptance_hold_surface.gd"
## Раньше слой возникал у X=0 сразу. Теперь проверяем пройденный фронтом
## стык №383 и №386 у Y=−6 м. Продольный стык пока должен быть сухим.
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
		advance_with_flow(tick)
		await capture(tick,5.,2.5)
		check(absf(ship.flood_volume_m3()-admitted)<1e-9, "Баланс пробоины на тике %d" % tick)
		if tick == 315:
			check(ship.flood_volume_m3()>0.027 and ship.flood_volume_m3()<0.028,"Вода на первом кадре")
		var report: Dictionary = JSON.parse_string(ship.flooding_report())
		check(report.compartments[332].water_m3<1e-8,"На удалённом стыке ещё сухо")
		var a: Array = trial.inside.mesh.surface_get_arrays(0)
		var p: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		var uv: PackedVector2Array = a[Mesh.ARRAY_TEX_UV]
		var depths := [0.0,0.0]
		for k in range(0,p.size(),3):
			if uv[k].y==0. and minf(p[k].y,minf(p[k+1].y,p[k+2].y))>=4.859 and p[k].x>0. and p[k].x<10.:
				if absf(p[k].z-6.)+absf(p[k+1].z-6.)+absf(p[k+2].z-6.)<0.00001:
					wall = true
			if uv[k].y!=1.25 or absf(p[k].y-uv[k].x-4.86)>0.0001:
				continue
			for i in 3:
				var u := k+i
				var v := k+(i+1)%3
				if absf(p[u].z-6.)+absf(p[v].z-6.)>0.00001 or absf(p[u].x-p[v].x)<0.00001:
					continue
				var w := inverse_lerp(p[u].x,p[v].x,5.05)
				if w>=0.0 and w<=1.0:
					var side := int(p[k+(i+2)%3].z>6.)
					depths[side] = lerpf(uv[u].x,uv[v].x,w)
		worst = maxf(worst,absf(depths[0]-depths[1]))
		if minf(depths[0],depths[1])>0.001:
			wet+=1
		print("JOIN ",tick," ",depths)
	print("JOIN MAX ",worst," WET ",wet," WALL ",wall," HASH ",ship.state_hash())
	check(not wall and worst<0.00001 and wet>0,"Общая кромка в открытом трюме")
	check(absf(ship.flood_volume_m3()-0.030657)<0.00001,"Вода после первой волны")
	get_tree().quit(0 if ok else 1)
