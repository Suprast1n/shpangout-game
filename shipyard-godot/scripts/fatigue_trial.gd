extends "res://scripts/strike_trial.gd"
## Одинаковые баржи с усиленной стойкой. В правом опыте у одной
## полосы листа есть исходный надрез. Остальные швы штатные.
const AGED_DEPTH := 0.00169
const WAVE := 0.72
var aged := false
var waves := true
var index := -1
var thickness := 0.
var depth := 0.
var cycles := 0.
var length_mm := 0.
var area_mm2 := 0.
var stress := 0.
var integrated_ml := 0.
var ml_s := 0.
var through := -1.
var largest := 0.

func start(damaged: bool,rough: bool) -> bool:
	aged = damaged
	waves = rough
	through = -1.
	integrated_ml = 0.
	largest = 0.
	return super.start(true,false)

func prepare_wave(net: Dictionary) -> float:
	index = strips[0][0]
	if not net.panels[index].has("weld"):
		return -1.
	if aged:
		net.panels[index].weld.depth_m = AGED_DEPTH
	return WAVE if waves else 0.

func step() -> bool:
	ship.advance_ticks(1)
	var w: PackedFloat64Array = ship.weld_sample(index)
	var p: PackedFloat64Array = ship.panel_sample(index)
	if w.size()!=6 or p.size()<11:
		return false
	depth = w[0]*1000.
	thickness = w[1]*1000.
	cycles = w[2]
	length_mm = w[3]*1000.
	area_mm2 = w[4]*1e6
	stress = w[5]*strips[0][1]*1e-6
	largest = maxf(largest,absf(stress))
	ml_s = p[8]*strips[0][1]*1e6
	integrated_ml += ml_s/120.
	if length_mm>0. and through<0.:
		through = ship.simulation_time()
	return true
