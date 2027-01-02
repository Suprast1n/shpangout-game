#include "res://shaders/water_optics.gdshaderinc"
#ifdef HOLD_REFRACTION
uniform sampler2D hold_scene : hint_screen_texture, filter_linear, repeat_disable;
uniform sampler2D hold_z : hint_depth_texture, filter_nearest, repeat_disable;
#endif
#include "res://shaders/hold_pulses.gdshaderinc"
uniform bool thin_film = false;
uniform float hold_base = -10000.0;
uniform vec4 impacts[8]; // xyz в корпусе, w в м³/с
varying vec3 along_x;
varying vec3 along_z;

#include "res://shaders/loft_volume.gdshaderinc"

uniform float sim_time = 0.0;
uniform bool surface_only = true;
varying vec3 local;
varying vec3 surface_up;
varying float roof;
// Координаты внутри капли и проекция направления полёта на экран.
varying vec4 spray_disk;
varying float spray_scale;

void vertex() {
	along_x = MODELVIEW_NORMAL_MATRIX[0];
	along_z = MODELVIEW_NORMAL_MATRIX[2];
	spray_disk = vec4(0.0);
	spray_scale = 0.0;
	if (UV.y >= 20.5 && UV.y < 31.5) {
		// В меше лежит центр. Разворачиваем каплю к камере, вытягивая
		// её только вдоль видимой составляющей скорости.
		vec2 corner = sign(vec2(UV.x, UV.y - 25.0));
		float radius = abs(UV.x);
		float speed = 4.0 * (abs(UV.y - 25.0) - 1.0);
		vec3 ray = normalize((MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz);
		vec3 axis = MODELVIEW_NORMAL_MATRIX * NORMAL;
		vec2 flow = (axis - ray * dot(ray, axis)).xy;
		float projection = length(flow);
		vec2 forward = projection > 0.0001 ? flow / projection : vec2(0.0, 1.0);
		vec2 side = vec2(forward.y, -forward.x);
		// В одной порции много мелких капель. Угол и объём определяют
		// видимую долю блика, одинаковую для всех вершин порции.
		spray_scale = 0.5 + 0.5*sin(radius*790.0 + dot(NORMAL,vec3(3.0,1.3,4.0)));
		float width = radius * (0.22+0.29*spray_scale);
		float extent = width + min(1.65 * radius, projection * speed * (0.0007+0.0009*spray_scale));
		vec2 offset = side * corner.x * width + forward * corner.y * extent;
		VERTEX += transpose(mat3(MODELVIEW_MATRIX)) * vec3(offset, 0.0);
		spray_disk = vec4(corner, forward);
	}
	if (abs(UV.y-11.25)<.01 || abs(UV.y-13.25)<.01) {
		// Общая волнистость вдоль шва. Обе стороны плёнки смещаем вместе.
		float phase = 37.0*(UV.x-sim_time);
		float flutter = sin(VERTEX.x*84.+phase)+.6*cos(VERTEX.x*35.-phase*1.7);
		float loose = smoothstep(.02,.23,UV.x);
		VERTEX.y += .008*flutter*loose;
		VERTEX.x += .005*sin(phase+VERTEX.x*37.)*loose;
	} else if (UV.y >= 9.5 && UV.y < 13.5) {
		// Небольшие неровности едут с потоком. У горловины радиус задан сечением.
		float wave = sin(31.41593*UV.y + 44.0*(UV.x-sim_time));
		float edge = cos(50.26548*UV.y - 61.0*(UV.x-sim_time));
		VERTEX += NORMAL*(wave+edge)*smoothstep(0.0,0.15,UV.x)*0.007;
	}
	local = VERTEX;
	surface_up = NORMAL;
	roof = step(0.999,NORMAL.y);
}

float hash2(vec2 point) {
	vec3 p = fract(point.xyx * vec3(0.1031,0.1030,0.0973));
	p += dot(p,p.yzx+33.33);
	return fract((p.x+p.y)*p.z);
}

float noise2(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f*f*(3.0-2.0*f);
	return mix(mix(hash2(i),hash2(i+vec2(1.0,0.0)),f.x),
	           mix(hash2(i+vec2(0.0,1.0)),hash2(i+vec2(1.0)),f.x),f.y);
}

#ifdef HOLD_REFRACTION
#include "res://shaders/hold_reflection.gdshaderinc"
#endif
void fragment() {
	bool jet = UV.y >= 9.5;
	bool weather_deck = UV.y >= 4.0 && !jet;
	float kind = UV.y - (weather_deck ? 4.0 : 0.0);
	bool seam = UV.y >= 31.5;
	if (!weather_deck && (seam || UV.y < 11.5 || (UV.y >= 13.5 && UV.y < 15.5)) && loft_frames > 0 && !loft_contains(local)) { discard; }
	ROUGHNESS = 0.21;
	SPECULAR = 0.357;
	if (dot(NORMAL,VIEW)<0.0) { NORMAL = -NORMAL; }
	if (seam) {
		// Вдоль наклонной кромки сохраняем непрерывную координату даже
		// на стыках. Отсчёт времени идёт по траектории из решателя.
		bool transverse = UV.y < 33.5;
		float x = transverse ? -local.z : local.x;
		float t = UV.y - (transverse ? 32.0 : 34.0);
		float birth = UV.x - sim_time;
		vec2 p = vec2(x * 46.0, birth * 66.0);
		float eddy = noise2(p * vec2(.32, .67) + vec2(3.1, 2.4));
		p.x += (eddy-.5) * (1.3 + 2.8*t);
		float thread = noise2(p + 1.7*eddy);
		float fine = noise2(p*vec2(4.2, 2.7) + thread*3.1);
		float grain = noise2(p*vec2(9.1, 7.7) + 2.0*fine);
		float ripple = .48*thread + .32*fine + .20*grain;
		float impact = smoothstep(.49, 1., t + .33*(eddy-.5));
		float fringe = smoothstep(.64, 1., t);
		if (ripple + .2*grain < .71*fringe) { discard; }
		float air = smoothstep(.39, .87, ripple + .22*impact + .10*(grain-.5));
		vec3 along = transverse ? along_z : along_x;
		vec3 across = transverse ? along_x : along_z;
		NORMAL = normalize(NORMAL + (thread-.50)*.51*along + (fine-.50)*.34*across);
		float rim = water_fresnel(abs(dot(NORMAL,VIEW)));
		float glint = smoothstep(.60,.88,grain) * (.22+.78*air);
		vec3 tint = mix(vec3(.026,.11,.14), vec3(.50,.73,.77), air);
		tint = mix(tint, vec3(.88,.96,1.), clamp(.42*rim+.58*glint,0.,1.));
		if (OUTPUT_IS_SRGB) { tint = sqrt(tint); }
		EMISSION = tint * .74;
#ifdef HOLD_REFRACTION
		vec2 uv = clamp(SCREEN_UV + NORMAL.xy*(.004+.008*fine), vec2(0.), vec2(1.));
		float raw = textureLod(hold_z,uv,0.).r;
		if (raw > .000001 && surface_only && sea_view_position(uv,raw,INV_PROJECTION_MATRIX).z < VERTEX.z) {
			vec3 behind = textureLod(hold_scene,uv,0.).rgb * exp(-WATER_SIGMA*.08);
			EMISSION = mix(behind, tint, clamp(.16+.48*air+.23*rim+.17*glint,0.,.92));
		}
#endif
		ALBEDO = tint * .10;
		SPECULAR = .21;
		ROUGHNESS = .18+.19*air;
	} else if (UV.y >= 20.5) {
		vec2 disk = spray_disk.xy;
		float d2 = dot(disk,disk);
		float edge = clamp(fwidth(d2)*0.45,0.06,0.8);
		if (d2 >= 1.0) { discard; }
		float coverage = 1.0-smoothstep(1.0-edge,1.0,d2);
		vec2 forward = spray_disk.zw;
		vec2 radial = vec2(forward.y,-forward.x)*disk.x + forward*disk.y;
		float cap = sqrt(1.0-d2);
		NORMAL = normalize(vec3(radial,cap));
		// На просвет виден настил. Свет из люка даёт узкий блик на капле.
		float glint = pow(max(dot(NORMAL,normalize(VIEW+cross(along_z,along_x))),0.0),16.0);
		float scatter = coverage*(0.09+0.24*d2+0.52*glint+0.19*spray_scale);
		vec3 light = vec3(0.64,0.80,0.85);
		if (OUTPUT_IS_SRGB) { light = sqrt(light); }
		EMISSION = light*scatter;
#ifdef HOLD_REFRACTION
		vec2 uv = clamp(SCREEN_UV + radial*coverage*0.002,vec2(0.0),vec2(1.0));
		float z = textureLod(hold_z,uv,0.0).r;
		if (surface_only && z>0.000001 && sea_view_position(uv,z,INV_PROJECTION_MATRIX).z<VERTEX.z) {
			vec3 behind = textureLod(hold_scene,uv,0.0).rgb;
			EMISSION = mix(behind,light,scatter);
		}
#endif
		ALBEDO = light*0.075*coverage;
		SPECULAR = 0.17*coverage;
		ROUGHNESS = 0.18;
	} else if (UV.y >= 17.5) {
		// Время отрыва движется вместе с водой. Ни одна координата
		// рисунка не начинается заново на границе проёма или проступи.
		float age = UV.x;
		float launch = age-sim_time;
		vec2 q = vec2(dot(local.xz,vec2(4.2,3.8)),launch*15.0);
		float swell = noise2(q*0.68+noise2(local.xz+launch*2.7));
		vec2 fine = q*vec2(4.7,2.4)+swell*3.1;
		float grain = noise2(fine)*0.63+noise2(fine*2.1)*0.37;
		// В вытянутых участках потока воздушные включения рассеивают
		// свет. Мелкие нити движутся с водой, не привязаны к экрану.
		float thread = noise2(q*vec2(12.7,1.9)+vec2(2.4*grain,swell));
		float fall = smoothstep(0.08,0.82,age);
		float air = smoothstep(0.32,0.98,0.69*grain+0.31*thread+fall*0.13+(swell-0.5)*0.28);
		NORMAL = normalize(NORMAL+(grain+thread-1.0)*0.36*along_x+(swell-0.5)*0.35*along_z);
		float rim = 1.0-clamp(abs(dot(NORMAL,VIEW)),0.0,1.0);
		float scatter = clamp(0.18+0.59*air+0.25*rim*rim,0.0,0.92);
		vec3 light = mix(vec3(0.10,0.22,0.24),vec3(0.60,0.74,0.76),air);
		if (OUTPUT_IS_SRGB) { light = sqrt(light); }
		EMISSION = light*0.74;
#ifdef HOLD_REFRACTION
		vec2 uv = SCREEN_UV + NORMAL.xy*(0.006+grain*0.014);
		float z = textureLod(hold_z,uv,0.0).r;
		if (surface_only && z>0.000001 && sea_view_position(uv,z,INV_PROJECTION_MATRIX).z<VERTEX.z) {
			vec3 behind = textureLod(hold_scene,uv,0.0).rgb*vec3(0.85,0.94,0.96);
			EMISSION = mix(behind,light,scatter);
		}
#endif
		ALBEDO = light*0.10;
		SPECULAR = 0.13;
		ROUGHNESS = 0.25+0.21*air;
	} else if (UV.y >= 13.5) {
		vec2 q = vec2(UV.y*42.0,UV.x*5.0-sim_time*9.0);
		float edge = noise2(q)*0.6+noise2(q*2.9)*0.4;
		if (UV.x>0.46+edge*0.57) { discard; }
		float spray = smoothstep(0.16,0.66,edge+0.25-0.52*UV.x);
		ALBEDO = mix(vec3(0.04,0.11,0.12),vec3(0.31,0.36,0.38),spray);
		// В тени трюма взвесь продолжает рассеивать свет из проёма.
		EMISSION = mix(vec3(0.085,0.23,0.28),vec3(0.59,0.71,0.75),spray);
		SPECULAR = 0.18;
		ROUGHNESS = 0.43;
	} else if (jet && ((UV.y > 11.1 && UV.y < 11.4) || UV.y > 13.1)) {
		// Вода уходит со всего края полосой. Время полёта и продольная
		// координата непрерывны при переходе между шагами клёпки.
		float age = UV.x;
		float launch = age-sim_time;
		vec2 q = vec2(local.x*32.0,launch*18.0);
		float eddy = noise2(q*vec2(.24,.56)+local.zy*5.0);
		q.x += 2.8*eddy;
		float thread = noise2(q)+.37*noise2(q*vec2(4.5,2.1));
		float fine = noise2(q*vec2(9.8,4.0)+thread*2.7);
		float fold = clamp(.68*thread+.32*fine,0.,1.);
		// В полёте тонкая плёнка разделяется на отдельные нити. У самой
		// кромки она непрерывна, её ширина и толщина заданы расходом.
		float loose = smoothstep(.055,.275,age);
		float strands = noise2(vec2(local.x*156.+1.4*eddy,launch*8.));
		float packing = .4*fold+.46*strands+.14*fine;
		if (packing < .49*loose) { discard; }
		float air = smoothstep(.57,1.05,fold+.29*age+.15*loose*strands);
		NORMAL = normalize(NORMAL+(thread-.68)*.38*along_x+(eddy-.5)*.24*along_z);
		float glint = pow(1.-abs(dot(NORMAL,VIEW)),3.);
		float scatter = clamp(.12+.54*air+.4*glint,.1,.94);
		vec3 light = mix(vec3(.085,.20,.225),vec3(.66,.79,.81),air+.16*glint);
		EMISSION = light*(.5+.25*glint);
#ifdef HOLD_REFRACTION
		vec2 uv = SCREEN_UV + NORMAL.xy*(.003+fold*.011);
		float raw = textureLod(hold_z,uv,0.).r;
		if (raw > .000001 && surface_only && sea_view_position(uv,raw,INV_PROJECTION_MATRIX).z < VERTEX.z) {
			vec3 behind = textureLod(hold_scene,uv,0.).rgb*exp(-WATER_SIGMA*.08);
			EMISSION = mix(behind,light,scatter);
		}
#endif
		ALBEDO = light*.13;
		SPECULAR = .21;
		ROUGHNESS = .16+.22*air;
	} else if (jet) {
		float s = UV.y - (UV.y >= 11.5 ? 12.0 : 10.0);
		vec2 q = vec2(s*42.0,(UV.x-sim_time)*29.0);
		q.x += 1.8*noise2(q*vec2(0.21,0.56));
		float strands = noise2(q)*0.68 + noise2(q*vec2(2.4,3.8))*0.32;
		float spray = smoothstep(0.34,0.86,strands+0.8*UV.x);
		float edge = 1.0-abs(dot(NORMAL,VIEW));
		NORMAL = normalize(NORMAL+(along_x*0.43+along_z*0.25)*(strands-0.5));
		// Светлая каёмка и пузырьки на неоднородной струе. Глубина за
		// отверстием может быть пустой, тогда остаётся рассеянный свет.
		float aeration = clamp(spray*0.8+edge*edge*0.45,0.0,1.0);
		vec3 light = mix(vec3(0.07,0.22,0.27),vec3(0.58,0.73,0.80),aeration);
		ALBEDO = light*0.32;
		EMISSION = light;
		SPECULAR = 0.17;
#ifdef HOLD_REFRACTION
		// В просветах струи видна стенка за ней. Небо в буфере без глубины отбрасываем.
		vec2 uv = SCREEN_UV + NORMAL.xy*(0.007+strands*0.012);
		float raw = textureLod(hold_z,uv,0.0).r;
		float scatter = 0.78 + 0.22*aeration;
		if (raw > 0.000001 && surface_only) {
			vec3 hit = sea_view_position(uv,raw,INV_PROJECTION_MATRIX);
			if (hit.z < VERTEX.z) {
				EMISSION = mix(textureLod(hold_scene,uv,0.0).rgb*exp(-WATER_SIGMA*0.3),light,scatter);
				ALBEDO *= scatter;
			}
		}
#endif
		ROUGHNESS = 0.22+0.32*spray;
	} else if (kind >= 1.75) {
		// Вытянутые полосы пены бегут от кромки к приёмнику.
		bool runoff = kind >= 4.0;
		float s = kind - (runoff ? 4.0 : 2.0);
		vec2 p = vec2(48.0*s, 4.0*UV.x - 6.0*sim_time);
		float foam = noise2(p)*0.63 + 0.37*noise2(p*vec2(2.4,1.75));
		float crest = 1.0-smoothstep(0.0,0.055,UV.x);
		ALBEDO = mix(vec3(0.026,0.40,0.64),vec3(0.8,0.99,1.0),
			clamp(0.68*crest+smoothstep(0.20,0.86,foam),0.0,1.0));
		if (runoff) {
			float side_fade = smoothstep(0.0,0.09,min(s,1.0-s));
			float tail = 1.0-smoothstep(0.36,1.0,UV.x);
			// Разбиваем слив на струйки, без полупрозрачной стенки между
			// морем и мокрым настилом.
			float coverage = side_fade*tail*mix(0.44,0.97,foam);
			if (hash2(floor(FRAGCOORD.xy)) > coverage) { discard; }
			ALBEDO = mix(vec3(0.079,0.27,0.32),vec3(0.67,0.83,0.85),
				smoothstep(0.28,0.84,foam));
		}
#ifdef HOLD_REFRACTION
	} else if (kind>0.5 && !weather_deck && (kind>1.2 || abs(local.y-UV.x-hold_base)<0.001)) {
		// В перевёрнутом трюме UV.x измеряется вдоль нормали до стенки.
		bool turned = kind>1.4 && kind<1.6;
		vec3 bed = turned ? local-surface_up*max(0.,UV.x-0.0001) : local-vec3(0.,UV.x,0.);
		if (UV.x<=0.0 || (kind>1.2 && UV.x<0.00005) ||
			(loft_frames>0 && !loft_contains(bed))) { discard; }
		vec2 p = local.xz;
		vec3 u_axis = along_x;
		vec3 v_axis = along_z;
		if (turned) {
			vec3 e = abs(surface_up.x)<0.95 ? vec3(1.,0.,0.) : vec3(0.,0.,1.);
			vec3 u = normalize(e-surface_up*dot(e,surface_up));
			vec3 v = cross(u,surface_up);
			p = vec2(dot(local,u),dot(local,v));
			mat3 basis = mat3(along_x,cross(along_z,along_x),along_z);
			u_axis = basis*u;
			v_axis = basis*v;
		}
		float t = sim_time;
		vec4 rings = turned ? vec4(0.) : hold_rings(p,t);
		vec2 waves = vec2(noise2(p*vec2(3.0,8.0)+vec2(t,-t)*0.37),
			noise2(p*vec2(11.0,5.0)-vec2(t,t)*0.61))-0.5;
		vec2 ripple = waves*0.065+rings.xy;
		ripple += 0.018*(vec2(noise2(p*vec2(22.0,35.0)-t),noise2(p*vec2(32.0,18.0)+t))-0.5);
		NORMAL = normalize(NORMAL+ripple.x*u_axis+ripple.y*v_axis);
		float mu = abs(dot(NORMAL,VIEW));
		float path = UV.x/max(mu,0.08);
		// Для плёнки читаем настил без сдвига. Исключаем небо,
		// переборки перед зеркалом и дальние объекты за кромкой листа.
		vec2 uv = SCREEN_UV + NORMAL.xy*min(path*0.033,0.018);
		float raw = textureLod(hold_z,uv,0.0).r;
		vec3 point = sea_view_position(uv,raw,INV_PROJECTION_MATRIX);
		if (raw<=0.000001 || point.z>=VERTEX.z || length(point-VERTEX)>path*1.6+0.035 ||
			any(lessThan(uv,vec2(0))) || any(greaterThan(uv,vec2(1)))) {
			uv = SCREEN_UV;
			raw = textureLod(hold_z,uv,0.0).r;
			point = sea_view_position(uv,raw,INV_PROJECTION_MATRIX);
		}
		float thickness = length(point-VERTEX);
		vec3 floor_light = vec3(0.0);
		if (raw>0.000001 && thickness<path*1.6+0.035) {
			floor_light = textureLod(hold_scene,uv,0.0).rgb;
			path = min(path,thickness);
		}
		float fresnel = water_fresnel(mu);
		vec3 transmission = exp(-WATER_SIGMA*path)*(1.0-fresnel);
		vec4 reflected = vec4(0.0);
		if (loft_frames>0) {
			reflected = hold_reflection(hold_z,hold_scene,VERTEX,reflect(-VIEW,NORMAL),PROJECTION_MATRIX,
				INV_PROJECTION_MATRIX,transpose(mat3(along_x,cross(along_z,along_x),along_z)),local);
		}
		float line = 1.0-smoothstep(0.0,max(0.0002,2.1*fwidth(UV.x)),UV.x);
		// В движущейся плёнке субмиллиметровая глубина постепенно
		// открывает настил. Микроскопический хвост не даёт белую полосу.
		bool film = thin_film || kind>1.2;
		float cover = film ? smoothstep(0.00003,0.0016,UV.x) : 1.0;
		if (film) {
			float coverage = smoothstep(0.00005,0.00032,UV.x);
			if (coverage<hash2(floor(p*800.0))) { discard; }
			line = 0.09*4.0*cover*(1.0-cover);
		}
		vec3 sheen = vec3(0.016,0.043,0.049)*(0.71+0.42*waves.x+0.47*fresnel);
		if (OUTPUT_IS_SRGB) { sheen = sqrt(sheen); }
		vec3 transmitted = floor_light*transmission*vec3(0.40,0.57,0.60);
		EMISSION = mix(transmitted,reflected.rgb,reflected.a*(0.28+0.67*fresnel));
		ALBEDO = sheen*(1.0+0.35*rings.w);
		ALBEDO += vec3(0.40,0.44,0.45)*(line+0.62*rings.w);
		ROUGHNESS = 0.11+0.06*abs(waves.x);
		SPECULAR = 0.36;
		if (film) {
			EMISSION = mix(textureLod(hold_scene,SCREEN_UV,0.0).rgb,EMISSION,cover);
			ALBEDO *= cover;
			SPECULAR *= cover;
			ROUGHNESS = mix(0.7,ROUGHNESS,cover);
		}
#endif
	} else if (kind > 0.5) {
		// Сухая часть сетки не должна перекрывать палубу.
		if (UV.x < 0.00025) { discard; }
		vec2 p = local.xz;
		float t = sim_time*0.6;
		float waves = 0.64*noise2(p*vec2(3.0,6.0)+vec2(t,-t))
			+ 0.36*noise2(p*vec2(7.0,13.0)+vec2(-t,2.0*t));
		// Нормали колец расходятся от точки пересечения струи с зеркалом.
		vec2 tilt = vec2(waves-0.5,noise2(4.0*p+t)-0.5)*0.065;
		float splash = 0.0;
		for (int i=0; i<8; i++) {
			vec4 hit = impacts[i];
			if (hit.w <= 0.0) { break; }
			vec2 d = p-hit.xz;
			float r = length(d);
			float w = min(1.0,sqrt(hit.w*4.0))*(1.0-smoothstep(0.06,0.27,abs(local.y-hit.y)));
			float ring = sin(27.0*r-15.0*sim_time+waves*1.6);
			tilt += d/max(0.04,r)*ring*0.43*w*exp(-1.5*r);
			splash += w*(0.14*max(ring,0.0)*exp(-1.7*r)+0.75*(1.0-smoothstep(0.08,0.36,r))*waves);
		}
		NORMAL = normalize(NORMAL+tilt.x*along_x+tilt.y*along_z);
		float mu = abs(dot(NORMAL,VIEW));
		float path = UV.x/max(0.15,mu);
		ALBEDO = mix(WATER_VOLUME,vec3(0.085,0.141,0.145),exp(-WATER_SIGMA*path));
#ifdef HOLD_REFRACTION
		// Подводная часть луча ограничена непрозрачным полом или набором.
		// В осмотре сквозь борт цвет наружной сцены в трюм не подмешивается.
		if (surface_only && mu>0.04) {
			vec2 uv = SCREEN_UV + tilt*min(0.055,path*0.22);
			float raw = textureLod(hold_z,uv,0.0).r;
			if (raw>0.000001 && all(greaterThan(uv,vec2(0.0))) && all(lessThan(uv,vec2(1.0)))) {
				vec3 hit = sea_view_position(uv,raw,INV_PROJECTION_MATRIX);
				if (hit.z<VERTEX.z && length(hit-VERTEX)<path+0.15) {
					vec3 thru = exp(-WATER_SIGMA*length(hit-VERTEX))*(1.0-water_fresnel(mu));
					EMISSION = textureLod(hold_scene,uv,0.0).rgb*thru*0.74;
					ALBEDO = WATER_VOLUME*(1.0-thru)+vec3(0.003);
				}
			}
		}
#endif
		ALBEDO += vec3(splash);
		ROUGHNESS = 0.12 + 0.14*waves;
		if (weather_deck) {
			// Свет на открытой палубе сильнее виден под скользящим углом.
			float glancing = pow(1.0-clamp(mu,0.0,1.0),3.0);
			vec3 sheet = mix(vec3(0.046,0.12,0.14),vec3(0.11,0.24,0.26),waves);
			sheet += vec3(0.38,0.46,0.51)*glancing;
			ALBEDO = sheet;
#ifdef HOLD_REFRACTION
			// В тонком слое видны доски, через более глубокую воду
			// проходит только часть света от мокрой палубы.
			float cover = smoothstep(0.00025,0.012,UV.x);
			EMISSION = mix(textureLod(hold_scene,SCREEN_UV,0.0).rgb,
				EMISSION*exp(-path*3.0)+ALBEDO*(0.39+glancing),cover);
			ALBEDO *= cover;
#endif
		}
	} else {
		// В осмотре нужны боковые грани объёма, в обычном виде и при прогулке это не поверхность воды.
		// Нижняя грань мелкой воды лежит точно на настиле. В разрезе
		// при малой толщине она иначе светится сквозь прозрачный край.
		if (surface_only || (UV.x<=0.0 && roof<0.5)) { discard; }
		// У заполненной до потолка ячейки нет свободной кромки на потолке.
		float depth = mix(max(0.0,UV.x),0.18,roof);
		float rim = 1.0 - smoothstep(0.0,max(0.035,fwidth(depth)*1.5),depth);
		vec3 body = mix(WATER_VOLUME,vec3(0.055,0.19,0.22),exp(-WATER_SIGMA*depth*3.0));
		ALBEDO = mix(body,vec3(0.45,0.98,1.0),rim);
	}
}
