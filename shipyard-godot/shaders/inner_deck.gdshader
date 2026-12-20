shader_type spatial;

#include "res://shaders/loft_volume.gdshaderinc"

uniform vec4 deck_tint : source_color = vec4(0.545,0.639,0.682,1.0);
varying vec3 deck_local;

void vertex() {
	deck_local = VERTEX;
}

void fragment() {
	// The construction mesh overlaps the shell slightly to keep a closed
	// joint. Only render the part inside the actual triangulated hull.
	// Treat an exactly flush deck edge as inside on the upper boundary.
	if (loft_frames > 0 && !loft_contains(deck_local + vec3(0.0,-0.0005,0.0))) {
		discard;
	}
	ALBEDO = deck_tint.rgb;
	METALLIC = 0.13;
	ROUGHNESS = 0.78;
}
