extends RefCounted
## Оригинальные короткие звуки, синтезируемые один раз за сеанс.
const RATE := 22050
static var _slide: AudioStreamWAV
static var _splash: AudioStreamWAV


static func slide() -> AudioStreamWAV:
	if not _slide:
		_slide=_render(true)
	return _slide


static func splash() -> AudioStreamWAV:
	if not _splash:
		_splash=_render(false)
	return _splash


static func _render(wood: bool) -> AudioStreamWAV:
	var duration := 3.2 if wood else 2.4
	var count := roundi(RATE*duration)
	var samples := PackedByteArray()
	samples.resize(count*2)
	var rng := RandomNumberGenerator.new()
	rng.seed=21051911 if wood else 31051911
	var slow := 0.0
	var mid := 0.0
	var fast := 0.0
	for i in count:
		var t := float(i)/RATE
		var noise := rng.randf_range(-1.0,1.0)
		slow=lerpf(slow,noise,0.017)
		mid=lerpf(mid,noise,0.095)
		fast=lerpf(fast,noise,0.42)
		var sample: float
		if wood:
			var creak_t := fposmod(t,0.80)
			var creak := smoothstep(0.06,0.18,creak_t)*(1.0-smoothstep(0.32,0.68,creak_t))
			var bend := sin(7.85*t)*0.63
			var groan := sin(TAU*173.75*t+bend)+sin(TAU*263.75*t+bend*1.35)*0.35
			var rumble := sin(TAU*38.75*t+sin(5.89*t)*0.9)*0.075+slow*1.23
			var scratch := (fast-mid)*0.36+mid*0.50
			var seam := smoothstep(0.0,0.12,t)*(1.0-smoothstep(duration-0.12,duration,t))
			sample=(rumble+scratch*(0.62+0.38*creak)+groan*creak*0.10)*seam
		else:
			var attack := smoothstep(0.0,0.025,t)
			var wash := exp(-2.1*t)*(0.86+0.14*cos(28.0*t))
			var thump := (sin(TAU*(46.0*t+8.0*(1.0-exp(-7.0*t))))*0.16+slow*1.7)*exp(-9.0*t)
			sample=(thump+wash*(fast*0.76+mid*0.36+(noise-fast)*0.15))*attack
			sample*=1.0-smoothstep(1.65,duration,t)
		samples.encode_s16(i*2,roundi(clampf(sample,-0.91,0.91)*32767.0))
	var stream := AudioStreamWAV.new()
	stream.format=AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate=RATE
	stream.data=samples
	if wood:
		stream.loop_mode=AudioStreamWAV.LOOP_FORWARD
		stream.loop_end=count
	return stream
