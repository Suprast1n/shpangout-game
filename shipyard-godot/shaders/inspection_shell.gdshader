shader_type spatial;
render_mode unshaded, cull_back, depth_draw_never, fog_disabled;
#include "res://shaders/side_breaches.gdshaderinc"

uniform float opacity : hint_range(0.0,1.0) = 0.2;
uniform bool painted = false;

varying vec3 shell_pos;
void vertex() { shell_pos = VERTEX; }

void fragment() {
	if (cut_side(shell_pos)) { discard; }
	vec3 base = painted ? pow(COLOR.rgb,vec3(2.2)) : vec3(0.47,0.62,0.76);
	float edge = pow(1.0 - abs(dot(VIEW, NORMAL)), 3.0);
	float seam=plate_edge_damage(shell_pos);
	ALBEDO = mix(base,vec3(0.66,0.85,1.0),0.32+0.65*edge);
	if(seam<0.) ALBEDO=vec3(.39,.17,.065);
	ALPHA = opacity;
}
