extends RefCounted
## Общая осанка и настройки движения пешком на верфи и на борту.
const SNEAK_FACTOR := 0.47
const RUN_FACTOR := 1.65
const GRAVITY := 9.81
const JUMP_SPEED := 4.0
const SNEAK_DEPTH := 0.32
const EYE_RATE := 13.0

var crouch_blend := 0.0
var gait := 0.0
var pace := 0.0
var landing := 0.0


func reset() -> void:
	crouch_blend=0.0
	gait=0.0
	pace=0.0
	landing=0.0


static func speed_scale(sneaking: bool, running: bool) -> float:
	return SNEAK_FACTOR if sneaking else RUN_FACTOR if running else 1.0


func step(delta: float, move: float, sneaking: bool, airborne: bool, running := false) -> float:
	crouch_blend=move_toward(crouch_blend,1.0 if sneaking else 0.0,delta*6.8)
	pace=move_toward(pace,move*(1.18 if running else 1.0) if not airborne else 0.0,delta*7.0)
	gait=fposmod(gait+delta*pace*lerpf(12.0 if running else 10.0,6.6,crouch_blend),TAU)
	landing=move_toward(landing,0.0,delta*0.48)
	return sin(gait*2.0)*pace*lerpf(0.026,0.013,crouch_blend)-landing


func touchdown() -> void:
	landing=0.057
