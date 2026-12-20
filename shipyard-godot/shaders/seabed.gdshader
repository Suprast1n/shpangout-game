shader_type spatial;
render_mode unshaded, cull_disabled;
varying vec2 world_floor;

void vertex() {
	world_floor = (MODEL_MATRIX * vec4(VERTEX,1.0)).xz;
}

float hash_floor(vec2 p) {
	return fract(sin(dot(mod(p,4096.0),vec2(31.731,72.19)))*13487.913);
}

float silt(vec2 p) {
	vec2 cell = floor(p);
	vec2 f = fract(p);
	f = f*f*(3.0-2.0*f);
	return mix(mix(hash_floor(cell),hash_floor(cell+vec2(1.0,0.0)),f.x),
		mix(hash_floor(cell+vec2(0.0,1.0)),hash_floor(cell+vec2(1.0,1.0)),f.x),f.y);
}

void fragment() {
	float patch = silt(world_floor * 0.075);
	float sand = 0.5 + 0.5*sin(world_floor.x*5.2 + world_floor.y*0.83 + silt(world_floor*0.23)*8.0);
	float grain = (silt(world_floor*4.4)-0.5)*(1.0-smoothstep(0.05,0.4,length(fwidth(world_floor))));
	// Low-albedo sand/silt, not artificial underwater caustics.
	ALBEDO = mix(vec3(0.12,0.112,0.086),vec3(0.29,0.259,0.198),patch)
		* (0.90 + 0.12*sand + 0.18*grain);
}
