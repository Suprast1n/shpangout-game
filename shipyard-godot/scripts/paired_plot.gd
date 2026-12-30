extends Control
const TEXT := Color("ecf2ee")
const MUTED := Color("a3bdc9")
const LINE := Color("294655")
const SEA := Color("5bdece")
const BRASS := Color("ffc479")
const BLUE := Color("8fbaff")
const CARD := Color("112936")
var lab

func text(x: float,y: float,s: String,px:=16,tint:=TEXT,w:=-1.,align:=HORIZONTAL_ALIGNMENT_LEFT) -> void:
	draw_string(get_theme_default_font(),Vector2(x,y),s,align,w,px,tint)

func num(v: float,decimals:=2) -> String:
	var value := ("%.*f"%[decimals,v]).replace(".",",")
	return value.trim_prefix("-") if absf(v)<0.5*pow(10.,-decimals) else value

func card(x: int,y: int,w: int,h: int) -> void:
	var box := StyleBoxFlat.new()
	box.bg_color = CARD
	box.set_corner_radius_all(10)
	draw_style_box(box,Rect2(x,y,w,h))
