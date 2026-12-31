extends "res://scripts/fatigue_trial.gd"
## Даже контрольная баржа имеет тот же надрез. Различаться могут только приказы.
func start(_player: bool, _pause: bool) -> bool:
	return super.start(true, true)
