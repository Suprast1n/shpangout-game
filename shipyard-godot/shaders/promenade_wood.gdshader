shader_type spatial;

varying vec3 plank_pos;

void vertex() {
	plank_pos = VERTEX;
}

float hash1(float f) {
	return fract(sin(f * 14.13 + 36.2) * 43758.54);
}

void fragment() {
	vec2 deck = plank_pos.xz;
	float row = floor(deck.y / 0.17);
	float shift = 3.35 * hash1(row);
	vec2 cells = vec2((deck.x + shift) / 3.35, deck.y / 0.17);
	float board = floor(cells.x);
	vec2 edge = 0.5 - abs(fract(cells) - 0.5);
	vec2 aa = max(fwidth(cells), vec2(0.00005));
	vec2 width = vec2(0.0008, 0.012);
	vec2 clean = smoothstep(max(vec2(0.0), width - aa), width + aa, edge);
	float grain = sin(deck.y * 318.0 + 1.2 * sin(deck.x * 9.0 + row)
		+ 0.45 * sin(deck.y * 15.0 + deck.x * 5.0));
	grain *= 1.0 - smoothstep(0.022, 0.09, fwidth(deck.y));
	float seam = clean.x * clean.y;
	vec3 wood = mix(vec3(0.26, 0.16, 0.083), vec3(0.46, 0.33, 0.195),
		hash1(row * 2.73 + board * 6.1));
	ALBEDO = wood * mix(0.37, 1.0, seam) * (1.0 + 0.022 * grain);
	ROUGHNESS = 0.66 + 0.11 * hash1(row * 3.7) + 0.04 * grain;
	SPECULAR = 0.32;
}
