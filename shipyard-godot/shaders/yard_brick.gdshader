shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

varying vec3 world_p;
varying vec3 world_normal;
varying float brick_height;

float hash21(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

void vertex() {
	world_p = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize(MODEL_NORMAL_MATRIX * NORMAL);
	brick_height = VERTEX.y;
}
void fragment() {
	vec2 p = vec2(abs(world_normal.x) > abs(world_normal.z) ? world_p.z : world_p.x,world_p.y);
	vec2 wall = p / vec2(0.255, 0.084);
	wall.x += mod(floor(wall.y),2.0)*0.5;
	vec2 edge = min(fract(wall),1.0-fract(wall));
	float footprint = dot(abs(dFdx(p)) + abs(dFdy(p)),vec2(0.5));
	float gap = 1.0 - smoothstep(0.002,0.008+footprint*0.36,min(edge.x*0.255,edge.y*0.084));
	float readable = 1.0 - smoothstep(0.023,0.12,footprint);
	float brick = hash21(floor(wall));
	float rough = hash21(floor(p*139.0)) - 0.5;
	float runoff = pow(0.5+0.5*sin(p.x*3.1+sin(p.x*1.43)*1.8),6.0);
	vec3 clay = mix(vec3(0.125,0.070,0.052),vec3(0.263,0.126,0.075),0.23+brick*0.65*readable);
	clay *= 0.84 + 0.16*(1.0-runoff) + rough*0.17*readable;
	float damp = 1.0 - smoothstep(-0.49,-0.22,brick_height);
	ALBEDO = mix(clay, vec3(0.242,0.202,0.158), gap * readable * 0.75) * (1.0-damp*0.18);
	ROUGHNESS = 0.90;
	SPECULAR = 0.23;
}
