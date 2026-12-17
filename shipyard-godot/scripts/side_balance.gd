extends Control
## Объёмы и высоту над волной рассчитывает ядро в системе судна.
var volumes: Array = []
var gaps: Array = []

func _init() -> void:
	custom_minimum_size=Vector2(244,47)
	tooltip_text="Вода по сторонам от оси судна. Кромка — минимальная высота борта над местной волной. Минус означает погружение, прочерк — нет открытой кромки."
	hide()

func update_report(report: Dictionary) -> void:
	volumes=report.get("water_by_side_m3",[])
	gaps=report.get("gunwale_clearance_m",[])
	visible=volumes.size()==2 and gaps.size()==2
	queue_redraw()

func _draw() -> void:
	if not visible:
		return
	var w := size.x*0.5
	for i in 2:
		var x := i*w
		draw_rect(Rect2(x+1,0,w-2,46),Color("081e30"))
		var title := "%s  %.2f м³" % ["ЛБ" if i==0 else "ПБ",volumes[i]]
		draw_string(ThemeDB.fallback_font,Vector2(x,18),title,HORIZONTAL_ALIGNMENT_CENTER,w,13,Color("8aeaff"))
		var gap := "Кромка  —" if gaps[i]==null else "Кромка %+.2f м" % gaps[i]
		var tint := Color("ff9772") if gaps[i]!=null and gaps[i]<0 else Color("c1d5e0")
		draw_string(ThemeDB.fallback_font,Vector2(x,37),gap,HORIZONTAL_ALIGNMENT_CENTER,w,12,tint)
