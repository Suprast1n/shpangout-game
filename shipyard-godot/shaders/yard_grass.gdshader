shader_type spatial;
render_mode cull_disabled, diffuse_burley;

void vertex() {
	vec2 pos = MODEL_MATRIX[3].xz;
	float phase = dot(pos,vec2(0.67, 0.83));
	float lean = sin(TIME * 1.85 + phase) * 0.17 + sin(TIME * 0.93 + phase*0.13)*0.09;
	VERTEX.x += lean * VERTEX.y * VERTEX.y;
	VERTEX.z += lean * 0.44 * VERTEX.y * VERTEX.y;
}

void fragment() {
	vec3 base = vec3(0.084, 0.101, 0.043);
	vec3 tip = mix(vec3(0.206, 0.192, 0.081),vec3(0.139,0.192,0.065),UV.x);
	ALBEDO = mix(base,tip,pow(UV.y,0.77));
	ROUGHNESS = 0.94;
	SPECULAR = 0.20;
}
