shader_type spatial;
// Read opaque scenery, then write the composite water depth for spray and glass.
render_mode blend_mix, depth_draw_always, cull_back, shadows_disabled, diffuse_burley, specular_schlick_ggx;

#define SEA_OPTICS
#include "res://shaders/ocean_surface.gdshaderinc"
