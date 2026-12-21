extends RefCounted
## Editor presentation only. Project data, snapping distances and physics stay in SI.
const INCH := 0.0254
const FOOT := 0.3048
const PREFS := "user://editor_units.cfg"
static var imperial := false

static func load_preference() -> void:
	var cfg := ConfigFile.new()
	imperial = cfg.load(PREFS)==OK and cfg.get_value("editor", "feet_inches", false)

static func save_preference(on: bool) -> void:
	imperial = on
	var cfg := ConfigFile.new()
	cfg.set_value("editor", "feet_inches", on)
	cfg.save(PREFS)

static func length(meters: float, metric_scale: float = 1.0, digits: int = 2) -> String:
	if not imperial:
		var suffix := " м" if metric_scale==1.0 else (" см" if metric_scale==0.01 else " мм")
		return String.num(meters/metric_scale, digits) + suffix
	var total := roundf(absf(meters)/INCH * 10000.0)/10000.0
	var feet := floori(total/12.0)
	var inches := total-feet*12.0
	var sign_text := "-" if meters<0.0 and total>0.0 else ""
	return sign_text + (str(feet) + "' " if feet>0 else "") + (str(roundi(inches)) if is_equal_approx(inches, roundf(inches)) else String.num(inches,4)) + "\""

static func _inches(value: String) -> float:
	var words := value.strip_edges().split(" ", false)
	if words.is_empty() or words.size()>2:
		return NAN
	var sum := 0.0
	for term in words:
		var frac := term.split("/")
		if frac.size()==2 and frac[0].is_valid_int() and frac[1].is_valid_int() and float(frac[1])>0.0 and float(frac[0])>=0.0:
			sum += float(frac[0])/float(frac[1])
		elif frac.size()==1 and term.is_valid_float() and float(term)>=0.0:
			sum += float(term)
		else:
			return NAN
	return sum

static func parse_imperial(value: String) -> float:
	var t := value.strip_edges().replace("′", "'").replace("″", "\"").replace(",", ".")
	var sign_value := -1.0 if t.begins_with("-") else 1.0
	t = t.trim_prefix("-").trim_prefix("+").strip_edges()
	var parts := t.split("'")
	if parts.size()>2:
		return NAN
	var feet := 0.0
	var inches_text := parts[-1].strip_edges().trim_suffix("\"").strip_edges()
	if parts.size()==2:
		var head := parts[0].strip_edges()
		if not head.is_valid_float() or float(head)<0.0:
			return NAN
		feet = float(head)
	var inches := 0.0 if inches_text.is_empty() and parts.size()==2 else _inches(inches_text)
	return sign_value * (feet*FOOT+inches*INCH)
