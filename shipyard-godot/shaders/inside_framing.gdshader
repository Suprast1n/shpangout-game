shader_type spatial;
#include "res://shaders/loft_volume.gdshaderinc"

// Профиль идёт по линии наружной обшивки. В рейсе видна только часть
// сечения внутри обводов. Общая маска учитывает обе грани каждого квада.
uniform mat4 ship_world_to_local;
uniform vec3 steel_color : source_color = vec3(.32,.355,.37);
varying vec3 ship_point;

void vertex() {
	ship_point = (ship_world_to_local * MODEL_MATRIX * vec4(VERTEX, 1.)).xyz;
}

void fragment() {
	if (loft_frames > 0 && !loft_contains(ship_point)) discard;
	ALBEDO = steel_color;
	METALLIC = .35;
	ROUGHNESS = .65;
}
