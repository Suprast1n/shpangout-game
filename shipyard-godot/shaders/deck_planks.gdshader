shader_type spatial;

varying vec3 plank_pos;

void vertex() {
	plank_pos = VERTEX;
}

float grain_hash(float index) {
	return fract(sin(index * 16.2307) * 43758.54);
}

void fragment() {
	vec2 deck = plank_pos.xz;
	float row = floor(deck.y / 0.20);
	vec2 staggered = vec2((deck.x + grain_hash(row)*3.5)/3.5,deck.y/0.20);
	vec2 edge = 0.5 - abs(fract(staggered)-0.5);
	vec2 aa = max(fwidth(staggered),vec2(0.0001));
	vec2 width = vec2(0.001,0.014);
	vec2 mask = smoothstep(max(vec2(0.0),width-aa),width+aa,edge);
	float variation = grain_hash(row*17.0 + floor(staggered.x));
	vec3 wood = mix(vec3(0.35,0.255,0.158),vec3(0.48,0.376,0.258),variation);
	ALBEDO = wood * mix(0.57,1.0,mask.x*mask.y);
	ROUGHNESS = 0.86;
}
