shader_type spatial;

#include "res://shaders/loft_volume.gdshaderinc"

#include "res://shaders/hold_steel.gdshaderinc"
varying vec3 axis_x;
varying vec3 axis_z;
uniform vec4 deck_tint : source_color = vec4(0.545,0.639,0.682,1.0);
varying vec3 deck_local;

void vertex() {
	deck_local = VERTEX;
	axis_x = MODELVIEW_NORMAL_MATRIX[0];
	axis_z = MODELVIEW_NORMAL_MATRIX[2];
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
	if (hold_floor) {
		float relief;
		vec3 steel = hold_plate(deck_local.xz,relief);
		if (OUTPUT_IS_SRGB) { steel = sqrt(steel); }
		vec4 rings = hold_rings(deck_local.xz,sim_time);
		float wet = clamp(rings.z+0.65*rings.w,0.0,1.0);
		vec2 dp = dFdx(deck_local.xz);
		vec2 dq = dFdy(deck_local.xz);
		vec2 gradient = dp*dFdx(relief)/max(dot(dp,dp),1e-8)+dq*dFdy(relief)/max(dot(dq,dq),1e-8);
		vec2 slope = rings.xy-gradient*(1.0-wet);
		NORMAL = normalize(NORMAL+axis_x*slope.x+axis_z*slope.y);
		ALBEDO = mix(steel,steel*vec3(0.30,0.46,0.51),wet);
		ALBEDO += vec3(0.15,0.19,0.20)*rings.w;
		ROUGHNESS = mix(0.76,0.16,wet);
		METALLIC = 0.16*(1.0-wet);
		SPECULAR = 0.27+wet*0.1;
	}
}
