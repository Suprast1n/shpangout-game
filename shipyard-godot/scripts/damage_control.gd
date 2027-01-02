extends Node3D
## ПАКЕТ 009 (Фаза 4): Damage Control Console поверх greybox-баржи.
## ПАКЕТ 010 (Фаза 5): панель прочности, эпюры M/V/GZ, «чёрный ящик»,
## обломки после разлома и replay-сверка — всё из DTO ядра.
## Вся физика — в Rust (ShipSim). GDScript только рисует DTO и отдаёт приказы.
## Контракт: flooding_report() / state_report() (JSON ядра), приказы order_*
## исполняются в модельном времени с задержкой (дверь 5 с, насос 10 с,
## пластырь 60 с, контрзатопление 90 с — CONTEXT §4.8).

@onready var ship: Node3D = $Ship
@onready var hull: MeshInstance3D = $Ship/Hull
@onready var overview_panel: PanelContainer = $HUD/Panel
@onready var help_label: Label = $HUD/Panel/VBox/Help
@onready var report: RichTextLabel = $HUD/Panel/VBox/Report
@onready var state_label: Label = $HUD/Panel/VBox/State
@onready var ocean: MeshInstance3D = $Ocean
@onready var dcc: PanelContainer = $HUD/DCC
@onready var summary: RichTextLabel = $HUD/DCC/Scroll/DCCBox/Summary
@onready var comp_box: VBoxContainer = $HUD/DCC/Scroll/DCCBox/Compartments
@onready var open_box: VBoxContainer = $HUD/DCC/Scroll/DCCBox/Openings
@onready var pump_box: VBoxContainer = $HUD/DCC/Scroll/DCCBox/Pumps
@onready var pending_label: Label = $HUD/DCC/Scroll/DCCBox/Pending
@onready var log_view: RichTextLabel = $HUD/DCC/Scroll/DCCBox/Log

const LoftVolume := preload("res://scripts/loft_volume.gd")
const MESH_SAMPLES := 24
const Slipway := preload("res://scripts/slipway.gd")
const WorkbenchStage := preload("res://scripts/bench/stage.gd")
var slipway: Slipway
var free_sail: Node3D
var cape_moorings: Node3D
var coal_moorings: Node3D
var working_hold: Node3D
var traffic_wake: Node3D
var sea_material: ShaderMaterial
var coastal_region: Node3D
var ocean_atlas: Node3D
var nautical_chart: Control
var chart_previous_mouse := Input.MOUSE_MODE_VISIBLE
var harbor: Node3D
var bar_trial: Node3D
var _storm_bar := false
var _trial_column: VBoxContainer
var _voyage_controls: PanelContainer
const VoyagePanels := preload("res://scripts/voyage_panels.gd")
var voyage_panels: VoyagePanels
var river_camera: Camera3D
var river_trial_view := CheckButton.new()
var yard_trial_walk := Button.new()
var onboard := preload("res://scripts/onboard_walk.gd").new()
var walk_button := Button.new()
var comparison: VBoxContainer
var _inertia_dialog: AcceptDialog
var legacy_hull_skin: Material
var steam_panel
var stack_plume
var telegraph: VBoxContainer
const HelmStation := preload("res://scripts/helm_station.gd")
var helm_station: HelmStation
var _manual_helm_order := -1
var passing := preload("res://scripts/passing_view.gd").new()
var wake := preload("res://scripts/hull_wake.gd").new()
var shared_water := preload("res://scripts/coupled_water.gd").new()
var water_choice: OptionButton
var water_foam: CheckButton
var reactive_water := preload("res://scripts/reactive_water.gd").new()
var bow_wave := preload("res://scripts/bow_wave.gd").new()
var slam_spray := preload("res://scripts/slam_spray.gd").new()
var has_loft_mask := false
var frame_steel: ShaderMaterial
var sea_mask := preload("res://scripts/sea_mask.gd").new()
var wall_skin := preload("res://scripts/wall_skin.gd").new()
var inside := preload("res://scripts/flood_view.gd").new()
var blocks := preload("res://scripts/bench/chunks.gd").new()
var flood_plan := preload("res://scripts/flood_plan.gd").new()
var skip_ticks := 0
var _hud_accum := 0.0
var _trial_thrust := 20000.0
var _prop_visual := false
var _comp_rows: Array = []   # [{name: Label, info: Label}]
var _open_rows: Array = []   # [{state: Label, button: Button, patch: Button, kind: String}]
var _pump_rows: Array = []   # [{state: Label, button: Button}]
var _open_count := -1
var _pump_count := -1
var repairs := preload("res://scripts/repair_console.gd").new()

# ---- ПАКЕТ 010 (Фаза 5) ----
const SeaOptics := preload("res://scripts/sea_optics.gd")
const PlotScript := preload("res://scripts/plot.gd")
var strength_panel: PanelContainer = null
var strength_label: RichTextLabel = null
var rivet_probe
var replay_label: Label = null
var report_window: Window = null
var _debris_root: Node3D = null
var _debris_nodes: Array = []
var _debris_built := false

const KIND_RU := {
	"breach": "пробоина", "door": "дверь", "hatch": "люк",
	"window": "окно", "passage": "проход", "gunwale": "кромка борта", "scupper": "шпигат",
	"valve": "клапан", "vent": "вентиляция", "bulkhead_rupture": "пролом переборки",
}

func _ready() -> void:
	$Sun.rotation_degrees = Vector3(-55, 35, 0)
	trial_lighting.setup($WorldEnvironment,$Sun)
	var resuming := not TrialSession.pending.is_empty()
	var loaded: bool = ship.load_trial(TrialSession.pending) if resuming else _start_new()
	TrialSession.pending = ""
	if not loaded:
		TrialSession.notice = "Ошибка запуска: " + ship.last_error()
		process_mode = Node.PROCESS_MODE_DISABLED
		get_tree().change_scene_to_file.call_deferred(TrialSession.MENU)
		return
	if resuming and TrialSession.mode == "editor":
		TrialSession.blueprint = ship.trial_blueprint()
	_trial_thrust=ship.trial_thrust_limit()
	# Настройки моря и глубины принадлежат только этому запуску.
	ocean.mesh = ocean.mesh.duplicate()
	sea_material = ocean.mesh.material.duplicate()
	ocean.mesh.material=sea_material
	ocean.material_override=sea_material
	add_child(slam_spray)
	slam_spray.setup(sea_material)
	hull.add_child(blocks)
	hull.add_child(fittings)
	hull.add_child(fasteners)
	legacy_hull_skin=hull.material_override
	var design: Dictionary = {} if TrialSession.blueprint.is_empty() else JSON.parse_string(TrialSession.blueprint)
	if not design.get("block_hull",false):
		hull.mesh = ship.build_mesh(MESH_SAMPLES)
	if design.get("lofted_shell",false):
		var steel := ShaderMaterial.new()
		steel.shader=preload("res://shaders/lofted_steel.gdshader")
		WorkbenchStage.set_hull_colors(steel,design)
		hull.material_override=steel
		skin_steel=steel
		initial_wear=float(design.get("steel_wear",0))*0.01
		var profiles := preload("res://scripts/bench/loft_members.gd").new()
		hull.add_child(profiles)
		profiles.name="LoftMembers"
		profiles.rebuild(design,ship,TrialSession.blueprint)
		# Вспомогательные цвета стапеля и выступающие половины профиля
		# иначе видны сквозь наружные листы в свободном рейсе.
		frame_steel = ShaderMaterial.new()
		frame_steel.shader = preload("res://shaders/inside_framing.gdshader")
		for batch in profiles.get_children():
			if batch is MultiMeshInstance3D:
				batch.material_override = frame_steel
		blocks.beams=profiles.beams
		onboard.fitted_walls=profiles.walls.mesh
		fittings.rebuild(design)
		fasteners.rebuild(design, ship, TrialSession.blueprint)
	elif not design.get("block_hull",false) and WorkbenchStage.has_all_steel_frames(design):
		# Контурные стальные корпуса используют тот же базовый цвет, что верстак.
		# Не включаем листы и заклёпки: эта сетка не размечена на листы.
		var steel := legacy_hull_skin.duplicate() as StandardMaterial3D
		steel.albedo_color=Color(WorkbenchStage.BARE_STEEL)
		hull.material_override=steel
	if design.has("workbench"):
		flood_plan.panels=design.workbench.blocks.filter(func(b):return b.kind in ["solid","block"])
	hull.add_child(inside)
	inside.setup(self,flood_plan.panels)
	var rings := LoftVolume.rings_for(design,hull.mesh,MESH_SAMPLES)
	has_loft_mask=not rings.is_empty()
	var materials: Array[ShaderMaterial] = [sea_material,inside.water]
	if frame_steel:
		materials.append(frame_steel)
	LoftVolume.bind(rings,materials)
	if not design.is_empty():
		# Запасной вариант только для блочного корпуса, у которого нет лофта.
		if not has_loft_mask:
			sea_mask.build(ship.flood_render_boxes())
		_sync_sea_mask(true)
	wake.setup(rings,Slipway.design_bounds(design,hull.mesh),sea_material,hull.global_transform)
	bow_wave.setup(sea_material,wake)
	reactive_water.setup(sea_material,wake.rings,Slipway.design_bounds(design,hull.mesh).size.x)
	inside.show_outside_surface(design.get("lofted_shell",false) or design.get("block_hull",false))
	if design.has("workbench"):
		var spans := preload("res://scripts/bench/span_mesh.gd").new()
		hull.add_child(spans)
		spans.name="DeckhouseSpans"
		spans.rebuild(design.workbench,ship,TrialSession.blueprint)
		onboard.span_layout=spans.layout
		onboard.span_model=spans
		blocks.sync(design.workbench.blocks,Vector3i(2147483647,2147483647,2147483647),inside.shell_ids,design.workbench.get("links",[]))
		blocks.rounded.connect_shafts(design.workbench.get("links",[]))
		blocks.sync_drives(ship.drive_motion())
		if (blocks.rounded.counts.has("stack") or not blocks.pipes.branches.is_empty()) and ship.steam_report()!="{}":
			stack_plume=preload("res://scripts/stack_plume.gd").new()
			add_child(stack_plume)
			stack_plume.sync(ship)
	var decks := preload("res://scripts/deck_surface.gd").new()
	decks.name="ProfiledDecks"
	hull.add_child(decks)
	decks.rebuild(design,TrialSession.blueprint,ship)
	onboard.deck_model=decks
	ship.add_child(onboard)
	onboard.setup(ship,$Camera,blocks,design.get("workbench",{}).get("blocks",[]),hull.mesh,
		design.get("decks",[]),decks.meshes,TrialSession.start_deck if TrialSession.start_onboard else -1)
	onboard.active_changed.connect(_walk_visibility)
	onboard.notice.connect(func(message): trial_notice.text = message; trial_notice.show())
	hull.add_child(wall_skin)
	var loft = hull.get_node_or_null("LoftMembers")
	wall_skin.setup(ship,design,blocks,loft.walls if loft else null)
	onboard.wall_skin = wall_skin
	summary.get_parent().add_child(flood_plan)
	flood_plan.leak_requested.connect(func(index,area,z):
		if _flood_breach(index,area,z)<0:
			flood_plan.label.text=ship.last_error()
		else:
			_update_hud())
	flood_plan.skip_requested.connect(func(seconds):
		if ship.can_process():
			_toggle_pause()
		skip_ticks=seconds*120)
	flood_plan.smoke_requested.connect(func(index):
		if not ship.smoke_test(index):
			flood_plan.label.text="Выберите сухую ячейку нового проекта"
		else:
			_update_hud())
	summary.get_parent().move_child(flood_plan, summary.get_index()+1)
	# На узком экране консоль перекрывается кнопками рейса.
	var console_box := summary.get_parent()
	console_box.add_child(repairs)
	console_box.move_child(repairs, summary.get_index() + 1)
	$HUD/DCC/Scroll/DCCBox/Heading/Close.pressed.connect(dcc.hide)
	add_child(passing)
	_build_trial_controls()
	if not TrialSession.free_sail:
		dcc.visibility_changed.connect(_fit_console)
		dcc.resized.connect(_fit_console)
		get_viewport().size_changed.connect(_fit_console)
	_build_strength_panel()
	_sync_ocean()
	_build_compartment_rows()
	_update_hud()

	var port_report: Dictionary=JSON.parse_string(ship.port_trial_report())
	if not port_report.is_empty():
		_setup_harbor(port_report)
	var shallow: Dictionary=JSON.parse_string(ship.bar_trial_report())
	if not shallow.is_empty():
		bar_trial=preload("res://scripts/bar_trial.gd").new()
		bar_trial.name="BarTrial"
		add_child(bar_trial)
		bar_trial.build(shallow,_trial_column)
		bar_trial.follow_sea(ship)
		_storm_bar=ship.is_storm_trial()
		if _storm_bar:
			bar_trial.add_review(_trial_column,_open_storm_bar_review)
		passing.menu.hide()
		_update_hud()
	if TrialSession.free_sail:
		_setup_slipway(design,resuming)
		if resuming:
			_toggle_pause()
			trial_notice.text="Рейс загружен · P — продолжить"
			trial_notice.show()
	elif TrialSession.start_slipway and not resuming:
		_setup_slipway(design)
	elif resuming:
		_toggle_pause()
		trial_notice.text = "Загружено · нажмите P"
		trial_notice.show()
	elif TrialSession.mode == "demo":
		_load_weak_demo()
	elif TrialSession.start_onboard:
		onboard.request_start(true)
	TrialSession.start_slipway = false
	TrialSession.start_port = false
	TrialSession.start_storm = false
	TrialSession.start_bar = false
	TrialSession.start_onboard = false
	TrialSession.start_deck = -1

func _setup_harbor(report: Dictionary) -> void:
	harbor=preload("res://scripts/harbor_trial.gd").new()
	harbor.name="HarborTrial"
	add_child(harbor)
	harbor.build(report)
	var camera := $Camera
	harbor.bind_map(_trial_column,camera)
	harbor.bind_current(_trial_column,ship)
	harbor.bind_moorings(_trial_column,ship)
	harbor.update_port(report)
	if weather_label.text=="Штиль":
		weather_label.text="Ветра и волн нет"
	passing.menu.hide()
	inside.button.toggled.connect(func(on: bool):
		if on and harbor.map_button.button_pressed:
			harbor.map_button.button_pressed=false)
	var length: float=report.length
	camera.distance=maxf(28.0,length*1.14)
	camera.max_distance=maxf(210.0,length*3.0)
	camera.far=maxf(camera.far,length*9.0+350.0)
	camera.yaw=-1.05
	camera.pitch=0.56
	var size:=maxf(512.0,10.5*length+120.0)
	ocean.mesh.size=Vector2(size,size)
	sea_material.set_shader_parameter("yard_ripple",true)
	sea_material.set_shader_parameter("deep_color",Color(0.026,0.091,0.131))
	sea_material.set_shader_parameter("shallow_color",Color(0.07,0.20,0.22))
	_update_hud()


func _setup_slipway(design: Dictionary, resuming := false) -> void:
	ship.process_mode=Node.PROCESS_MODE_DISABLED
	$HUD.hide()
	var air: Environment=$WorldEnvironment.environment.duplicate()
	air.fog_density=0.0004
	air.ambient_light_source=Environment.AMBIENT_SOURCE_COLOR
	air.ambient_light_color=Color("#b9c9d3")
	air.ambient_light_energy=0.45
	$WorldEnvironment.environment=air
	$Sun.light_energy=0.72
	slipway=Slipway.new()
	slipway.name="Slipway"
	add_child(slipway)
	var box := Slipway.design_bounds(design,hull.mesh)
	var saved_pose: Variant=TrialSession.free_launch_pose if resuming else null
	slipway.rig(hull,box,design.get("frames",[]),saved_pose)
	if TrialSession.free_sail:
		SeaOptics.use_surface(sea_material)
		TrialSession.free_launch_pose=slipway.rest_world
		free_sail=preload("res://scripts/free_sail.gd").new()
		free_sail.name="FreeSail"
		add_child(free_sail)
		free_sail.build(slipway.riverbank.walk_shore[1].edges,_trial_column)
		helm_station=HelmStation.new()
		add_child(helm_station)
		helm_station.setup(free_sail,telegraph,self)
		# Старый рейс без кранцев получает запись при продолжении.
		if ship.free_quay_report().is_empty() and not ship.set_free_quay(free_sail.fender_edge):
			push_warning("Не удалось подключить кранцы причала")
		free_sail.mount_hint(onboard.overlay)
		strength_panel.hide()
		pause_button.reparent(_trial_column)
		passing.menu.hide()
		var inertia_button := _trial_column.get_node_or_null("AddedInertiaButton")
		if inertia_button:
			inertia_button.hide()
		_free_sail_instruments(false)
		free_sail.details.toggled.connect(_free_sail_instruments)
		help_label.text="↑/↓ — держать тягу · ←/→ — руль · End — стоп
WASD — ручное управление · F — на борт · N — вечер
G — прогулка по верфи · P — пауза · F11 — в редактор"
	slipway.back_requested.connect(_back_from_slipway)
	slipway.afloat.connect(_hand_off_slipway)
	var camera := $Camera
	camera.target_path=camera.get_path_to(hull)
	camera.center_offset=box.get_center()+Vector3(0,clampf(box.size.x*0.045,1.0,12.0),0)
	camera.follow_local_offset=true
	camera.distance=maxf(22.0,box.size.length()*1.23)
	camera.max_distance=maxf(300.0,camera.distance*2.5)
	camera.min_distance=10.0
	camera.far=maxf(camera.far,camera.max_distance*2.5+slipway.travel_m)
	camera.yaw=-1.1
	camera.pitch=0.39
	var sea_size := maxf(512.0,2.4*(slipway.travel_m+camera.max_distance+box.size.x))
	ocean.mesh.size=Vector2(sea_size,sea_size)
	sea_material.set_shader_parameter("yard_ripple",true)
	sea_material.set_shader_parameter("wake_coast",slipway.coast_x)
	sea_material.set_shader_parameter("deep_color",Color(0.035,0.105,0.11))
	sea_material.set_shader_parameter("shallow_color",Color(0.085,0.18,0.18))
	river_camera=Camera3D.new()
	river_camera.name="RiverCamera"
	river_camera.far=camera.far
	if free_sail:
		vessel_lights=NavigationLights.new()
		vessel_lights.name="NavigationLights"
		hull.add_child(vessel_lights)
		vessel_lights.build_for_hull(design,box)
		coastal_region=preload("res://scripts/coastal_region.gd").new()
		coastal_region.name="CoastalRegion"
		add_child(coastal_region)
		coastal_region.build(slipway.coast_x,slipway.riverbank.walk_shore,free_sail.quay)
		var aft := (slipway.rest_world*box).position.x
		var route_start:=Vector2(minf(slipway.rest_world.origin.x-48.0,aft+25.0),
			slipway.rest_world.origin.z+76.0)
		if ship.has_traffic_wake() or ship.set_traffic_wake(route_start,Vector2(-0.45,-1.0).normalized(),610.0,5.8):
			traffic_wake=preload("res://scripts/traffic_wake_view.gd").new()
			traffic_wake.name="CoastalTraffic"
			add_child(traffic_wake)
			traffic_wake.setup(ship,sea_material,_trial_column)
		if not ship.has_coastal_current():
			if not ship.set_coastal_current(JSON.stringify(coastal_region.current_patch)):
				push_warning("Течение не подключено к модели района.")
		if ship.has_coastal_depth() or ship.set_coastal_depth(JSON.stringify(coastal_region.depth_patch)):
			coastal_region.add_depth_buoys()
		else:
			push_warning("Профиль глубин не подключён к модели района.")
		coastal_region.build_strait(slipway.coast_x)
		if ship.has_strait() or ship.set_strait(coastal_region.strait_json()):
			coastal_region.enable_strait()
		else:
			push_warning("Пролив не подключён к модели района.")
		if ship.has_coastal_depth():
			SeaOptics.draw_charted_bed(coastal_region,ship,coastal_region.depth_patch,ocean.position.y)
		if ship.has_strait():
			SeaOptics.draw_charted_bed(coastal_region,ship,coastal_region.strait_bank,ocean.position.y)
		sea_material.set_shader_parameter("water_turbidity",0.30)
		SeaOptics.sync_sky(sea_material,$WorldEnvironment.environment,1.0)

		if ship.has_cape_berth() or ship.set_cape_berth(coastal_region.landmarks[2].point):
			cape_moorings=preload("res://scripts/cape_moorings.gd").new()
			cape_moorings.name="CapeMoorings"
			add_child(cape_moorings)
			cape_moorings.setup(ship,_trial_column)
		if ship.has_strait():
			coal_moorings=preload("res://scripts/cape_moorings.gd").new()
			coal_moorings.name="CoalMoorings"
			add_child(coal_moorings)
			coal_moorings.setup(ship,_trial_column,true)

		if ship.working_hold_report()!="{}":
			working_hold=preload("res://scripts/working_hold.gd").new()
			working_hold.name="WorkingHold"
			hull.add_child(working_hold)
			working_hold.cargo_crane=coastal_region.coal_crane
			working_hold.setup(ship,onboard,_trial_column,free_sail.fender_edge,coastal_region.landmarks[2].point)
			var zones: Dictionary = JSON.parse_string(ship.working_hold_report()).zones
			inside.hold.setup(onboard.deck_model,inside,zones.floor_z)
		if not ship.has_coastal_land() and not ship.set_coastal_land(coastal_region.physics_json()):
			push_warning("Берег района не подключён к модели контакта.")
		ocean_atlas=preload("res://scripts/ocean_atlas.gd").new()
		ocean_atlas.name="OceanAtlas"
		add_child(ocean_atlas)
		ocean_atlas.build(slipway.coast_x)
		if not ship.has_coastal_atlas() and not ship.set_coastal_atlas(ocean_atlas.physics_json()):
			push_warning("Берега материков не подключены к модели контакта.")
		# В открытом мире дальнее море уже покрывают кольца. Мелкие
		# ячейки оставляем возле судна: иначе на 136 м корпусе шаг
		# поверхности достигает нескольких метров и съедает гребни.
		var near_size:=maxf(160.0,box.size.x*2.9)
		ocean.mesh=coastal_region.ocean_mesh(Vector2(near_size,near_size))
		_water_controls()
		camera.far=maxf(camera.far,6200.)
		river_camera.far=camera.far
		slipway.walk.view.far=maxf(slipway.walk.view.far,6200.)
		onboard.view.far=maxf(onboard.view.far,6200.)
		var layer := CanvasLayer.new()
		layer.layer=6
		add_child(layer)
		nautical_chart=preload("res://scripts/coastal_chart.gd").new()
		nautical_chart.name="NauticalChart"
		layer.add_child(nautical_chart)
		nautical_chart.setup(coastal_region,ocean_atlas)
		if ship.has_coastal_depth() or ship.has_strait():
			nautical_chart.depth_ship=ship
		if ship.has_coastal_current():
			nautical_chart.current_ship=ship
		nautical_chart.close_requested.connect(_toggle_chart.bind(false))
		var chart_button := Button.new()
		chart_button.text="Морская карта · M"
		chart_button.focus_mode=Control.FOCUS_NONE
		chart_button.pressed.connect(_toggle_chart.bind(true))
		_trial_column.add_child(chart_button)
		slipway.status.text+=" · M — карта"
		voyage_panels=VoyagePanels.new()
		add_child(voyage_panels)
		voyage_panels.setup()
		voyage_panels.register("overview","Сводка",overview_panel,374.0)
		voyage_panels.register("voyage","Рейс",_voyage_controls,360.0,0.0,0.72)
		voyage_panels.register("helm","Управление",helm_station.panel,306.0)
		voyage_panels.register("strength","Приборы",strength_panel,364.0,0.43)
		voyage_panels.register("damage","Живучесть",dcc,584.0,0.71)
		help_label.text+="\nH — скрыть или вернуть панели"
	add_child(river_camera)
	var length := maxf(box.size.x,4.0)
	var base := slipway.rest_world.origin
	river_camera.position=Vector3(base.x-maxf(13.0,length*0.63),
		clampf(length*0.011,1.65,2.85),base.z-maxf(10.0,length*0.49))
	slipway.river_view_requested.connect(_set_river_view)
	slipway.walk_requested.connect(_toggle_yard_walk)
	slipway.walk.changed.connect(_yard_walk_visibility)
	river_trial_view.toggled.connect(_set_river_view)
	inside.button.toggled.connect(func(on: bool):
		if on and inside.button.button_pressed:
			_set_river_view(false))
	_aim_river_camera()
	camera._process(0.0)
	_sync_sea_mask()
	if resuming:
		_hand_off_slipway()
		free_sail.follow_ocean(ocean,hull.global_position,coastal_region.near_window)


# На плане пробоина попадает на ближайший к борту край расчётной ячейки.
# В старых схемах без координат сохраняем прежний точечный ввод.
func _flood_breach(cell: int, area: float, z: float) -> int:
	var boxes: PackedVector3Array = ship.flood_render_boxes()
	if cell >= 0 and 2*cell+1 < boxes.size() and ship.coupled_water():
		var a := boxes[2*cell]
		var b := boxes[2*cell+1]
		var span := minf(sqrt(area),2.0*minf(z-a.y,b.y-z))
		var k: int = ship.make_side_breach(cell,area,z,maxf(0.0,span),a.z+b.z>=0.)
		if k >= 0:
			# Вырез должен появиться и при пробитии на паузе.
			inside.refresh(true)
			return k
	return ship.make_breach(cell,area,z)


func _water_controls() -> void:
	var row := HBoxContainer.new()
	_trial_column.add_child(row)
	water_choice = OptionButton.new()
	water_choice.add_item("Вода · обычная сетка")
	water_choice.add_item("Вода · мелкая сетка у борта")
	water_choice.focus_mode = Control.FOCUS_NONE
	water_choice.tooltip_text = "Мелкая сетка уточняет волну у борта. Дальний след сохраняется."
	row.add_child(water_choice)
	water_foam = CheckButton.new()
	water_foam.text = "Пена"
	water_foam.focus_mode = Control.FOCUS_NONE
	water_foam.button_pressed = true
	row.add_child(water_foam)
	water_foam.toggled.connect(func(on): sea_material.set_shader_parameter("show_foam",on))
	# Рейсы до появления общего поля продолжаются на своём решателе.
	# Автоматическое включение изменило бы хеш уже при загрузке.
	water_choice.visible = ship.coupled_water()
	if water_choice.visible:
		water_choice.select(int(ship.detailed_water()))
		water_choice.item_selected.connect(_change_water)
		_change_water(water_choice.selected)


func _change_water(index: int) -> void:
	ship.set_detailed_water(index==1)
	shared_water.clear(sea_material)
	shared_water.publish(ship,sea_material)
	var window: Vector2 = coastal_region.near_window
	ocean.mesh = coastal_region.ocean_mesh(window,clampi(ceili(window.x),200,512))
	_sync_ocean()


func _toggle_chart(open: bool) -> void:
	if not nautical_chart or nautical_chart.visible==open:
		return
	if open:
		chart_previous_mouse=Input.mouse_mode
		Input.mouse_mode=Input.MOUSE_MODE_VISIBLE
		nautical_chart.track(hull.global_transform)
	else:
		Input.mouse_mode=chart_previous_mouse
		nautical_chart.drag=false
	nautical_chart.visible=open
	_sync_helm_station()


func _free_sail_instruments(detailed: bool) -> void:
	strength_panel.visible=detailed
	report.custom_minimum_size.y=184.0 if detailed else 0.0
	report.fit_content=not detailed
	report.scroll_active=detailed
	overview_panel.reset_size()
	if voyage_panels:
		voyage_panels.queue_layout()
	_update_hud()


func _aim_river_camera() -> void:
	var box := slipway.bounds
	var focus := hull.to_global(box.get_center()+Vector3(-box.size.x*0.095,clampf(box.size.x*0.042,0.8,11.0),0))
	var distance := river_camera.position.distance_to(focus)
	river_camera.fov=clampf(rad_to_deg(2.0*atan2(maxf(7.5,box.size.x*0.41),distance)),18.0,60.0)
	river_camera.look_at(focus)


func _set_river_view(on: bool) -> void:
	if not river_camera or onboard.active or (slipway and slipway.walk.active):
		return
	river_trial_view.set_pressed_no_signal(on)
	slipway.river_view.set_pressed_no_signal(on)
	if on:
		if inside.button.button_pressed:
			inside.button.button_pressed=false
		_aim_river_camera()
		river_camera.make_current()
	else:
		$Camera.make_current()


func _back_from_slipway() -> void:
	slipway.walk.stop()
	get_tree().change_scene_to_file(TrialSession.EDITOR)


func _hand_off_slipway() -> void:
	if ship.coupled_water():
		reactive_water.clear()
		shared_water.clear(sea_material)
		shared_water.publish(ship,sea_material)
	if slipway.skipped_launch:
		wake.follow(hull.global_transform,0.0,false)
	_sync_sea_mask()
	if river_camera.current:
		_aim_river_camera()
	river_trial_view.show()
	yard_trial_walk.show()
	$HUD.visible=not slipway.walk.active
	trial_notice.text="Судно на плаву · F11 — обратно в редактор"
	if free_sail:
		trial_notice.text="Сошли кормой: чтобы отойти от берега, дайте задний ход."
	trial_notice.show()
	ship.process_mode=Node.PROCESS_MODE_INHERIT
	_update_hud()


func _toggle_yard_walk() -> void:
	if not slipway or onboard.active:
		return
	if slipway.walk.active:
		slipway.walk.stop()
	elif not slipway.walk.start():
		slipway.status.text="Сейчас нет свободного места для прогулки."


func _yard_walk_visibility(walking: bool) -> void:
	var afloat := slipway.phase==Slipway.Phase.AFLOAT
	if walking and inside.button.button_pressed:
		inside.button.button_pressed=false
	$HUD.visible=afloat and not walking
	slipway.controls.visible=not afloat and not walking
	_sync_helm_station()


func _start_new() -> bool:
	var json := TrialSession.blueprint
	if json.is_empty():
		json = FileAccess.get_file_as_string("res://blueprints/barge.json")
	var custom := not TrialSession.blueprint.is_empty()
	var loaded: bool
	if custom and TrialSession.start_bar and TrialSession.start_storm:
		loaded=ship.load_storm_bar_design(json)
	elif custom and TrialSession.start_bar:
		loaded=ship.load_bar_design(json)
	elif custom and TrialSession.start_storm:
		loaded=ship.load_storm_design(json)
	elif custom:
		loaded=ship.load_port_design(json) if TrialSession.start_port else ship.load_trial_design(json)
	else:
		loaded=ship.load_blueprint(json,123000.0,1.5)
	if not loaded:
		return false
	var net_json := FileAccess.get_file_as_string("res://blueprints/barge_flooding.json")
	var attached: bool
	if custom:
		attached = ship.attach_build()
		var initial:=TrialSession.initial_water
		if attached and not initial.is_empty():
			attached=ship.start_hold_water(initial.room,initial.water,initial.full)
	elif TrialSession.mode == "sandbox":
		attached = ship.attach_template(net_json, true)
	else:
		attached = ship.attach_flooding(net_json)
	if not attached:
		return false
	# Фаза 5: корпусная балка с умеренным палубным грузом (2×15 т на ±8 м).
	var cargo_json := "[]" if custom else FileAccess.get_file_as_string("res://blueprints/barge_cargo.json")
	if not ship.attach_structure(cargo_json):
		return false
	# Только новый рейс или новая проба построенного судна. Неподвижный
	# учебный стенд и кинематический спуск не используют поле движения.
	if custom and (TrialSession.free_sail or not TrialSession.start_slipway):
		if not ship.set_coupled_water(true):
			return false
	# Offshore test: head seas. On the bar, following seas let small
	# boats with the stock trial drive make headway under their own power.
	if TrialSession.start_storm:
		var direction := 0.0 if TrialSession.start_bar else 180.0
		if not ship.set_directed_spectrum("jonswap",24.0,125000.0,613,direction):
			return false
	ship.set_blackbox_stride(12)  # самописец 10 Гц для длинной интерактивной сессии
	return true

func _sync_sea_mask(bind: bool = false) -> void:
	var mat := sea_material as ShaderMaterial
	if ship.is_broken():
		mat.set_shader_parameter("loft_frames",0)
	if bind and sea_mask.count > 0:
		mat.set_shader_parameter("ship_water_boxes",sea_mask.texture)
	mat.set_shader_parameter("ship_water_nodes",0 if ship.is_broken() else sea_mask.count)
	if has_loft_mask or sea_mask.count > 0:
		var ship_from_world := hull.global_transform.affine_inverse()
		mat.set_shader_parameter("ship_world_to_local", ship_from_world)
		if fasteners.count > 0:
			fasteners.plate.set_shader_parameter("ship_from_world", ship_from_world)
		if frame_steel:
			frame_steel.set_shader_parameter("ship_world_to_local", ship_from_world)
			var lens:=get_viewport().get_camera_3d()
			if lens:
				trial_lighting.close_shadow(ship_from_world*lens.global_position,inside.bounds)

var fittings := preload("res://scripts/bench/fixtures.gd").new()
var trial_lighting := preload("res://scripts/trial_lighting.gd").new()
var fasteners := preload("res://scripts/bench/rivet_view.gd").new()
var skin_steel: ShaderMaterial
var initial_wear := 0.0
var last_hit_json := ""
var skin_form := preload("res://scripts/skin_form.gd").new()
var ice_probe

func _steel_state() -> void:
	if skin_steel==null:
		return
	var changed := false
	if fasteners.count > 0:
		changed=fasteners.update_damage(ship.rivet_report(), ship.rivet_cuts())
	skin_form.sync(self,changed)
	skin_steel.set_shader_parameter("steel_wear",minf(1,initial_wear+ship.simulation_time()/31536000.0))
	# Для точечного попадания сохраняем прежний след. После смятия листа
	# его форму уже изменил сам меш, второй сдвиг вершин недопустим.
	var report: String = ship.last_impact_report()
	if not skin_form.field.is_empty():
		report="{}"
	if report==last_hit_json:
		return
	last_hit_json=report
	var data: Dictionary = JSON.parse_string(report)
	var p: Array = data.get("hit_m",[])
	var dent := Vector4.ZERO
	if p.size()==3 and not data.get("plastic_skin",false):
		dent=Vector4(p[0],p[1],p[2],minf(2.5,sqrt(float(data.energy_j)/900000.0)))
	skin_steel.set_shader_parameter("dent",dent)

func _sync_bow_wave() -> void:
	var afloat := slipway==null or slipway.phase==Slipway.Phase.AFLOAT
	bow_wave.sync(hull.global_transform,ship.forward_water_speed(),ship.simulation_time(),
		afloat and not ship.is_broken(),slipway.coast_x if slipway else INF)


func _sync_prop_foam() -> void:
	var mat := sea_material as ShaderMaterial
	var prop: PackedFloat64Array=ship.propeller_report()
	if prop.size()<10 or prop[5]<0.008:
		if _prop_visual:
			mat.set_shader_parameter("prop_strength",0.0)
			_prop_visual=false
		return
	var axis := Vector2(prop[8],prop[9])
	if axis.length_squared()<0.01:
		mat.set_shader_parameter("prop_strength",0.0)
		_prop_visual=false
		return
	_prop_visual=true
	# Реверс направляет струю к носу, а не за корму.
	mat.set_shader_parameter("prop_origin",Vector2(prop[6],prop[7]))
	mat.set_shader_parameter("prop_axis",-axis.normalized()*signf(prop[10] if prop.size()>10 else prop[1]))
	mat.set_shader_parameter("prop_size",Vector2(12.0*prop[4],prop[4]))
	mat.set_shader_parameter("prop_strength",minf(0.85,0.85*sqrt(prop[5])))
	mat.set_shader_parameter("prop_time",ship.simulation_time())


func _process(delta: float) -> void:
	var sliding := slipway != null and slipway.phase==Slipway.Phase.SLIDING
	var flow: Vector2 = ship.water_current_at(hull.global_position.x,hull.global_position.z) if harbor or free_sail else Vector2.ZERO
	if not ship.coupled_water():
		wake.follow(hull.global_transform,delta,not ship.is_broken() and (ship.can_process() or sliding),
			slipway.coast_x if slipway else INF,flow)
	# При сходе со стапеля корабль двигает анимация, часы Rust стоят.
	# После спуска единственным источником высот снова будет карта рейса.
	if sliding and ship.coupled_water() and shared_water.texture != null:
		shared_water.clear(sea_material)
	if sliding or not ship.coupled_water():
		reactive_water.follow(hull.global_transform,delta,not ship.is_broken() and (ship.can_process() or sliding),
			slipway.coast_x if slipway else INF,flow)
	if passing.menu.visible:
		passing.update()
	_sync_prop_foam()
	if river_camera and river_camera.current:
		_aim_river_camera()
	if vessel_lights:
		vessel_lights.sync(get_viewport().get_camera_3d())
	if traffic_wake:
		traffic_wake.sync(slipway.phase==Slipway.Phase.AFLOAT,hull.global_position)
		if nautical_chart:
			nautical_chart.traffic_marker=traffic_wake.marker
			nautical_chart.traffic_heading=traffic_wake.heading
	if nautical_chart and nautical_chart.visible:
		nautical_chart.track(hull.global_transform)
	if slipway and slipway.phase!=Slipway.Phase.AFLOAT:
		if has_loft_mask or sea_mask.count > 0:
			_sync_sea_mask()
		return
	if onboard.available and ship.is_broken():
		onboard.stop()
		onboard.available = false
		walk_button.disabled = true
	if skip_ticks>0:
		skip_ticks-=ship.advance_ticks_budgeted(mini(skip_ticks,240),5000)
		if skip_ticks==0:
			_update_hud()
	if stack_plume:
		stack_plume.sync(ship)
		blocks.pipes.jets(ship.simulation_time(),stack_plume.multimesh.mesh)
	if not blocks.drives.is_empty():
		blocks.sync_drives(ship.drive_motion())
	if not ship.coupled_water():
		_sync_bow_wave()
	# Fast-forward advances the visible hull inside this callback. Bind the
	# ocean cutout afterwards so it never remains at the previous pose.
	if has_loft_mask or sea_mask.count > 0:
		_sync_sea_mask()
	flood_plan.stop.visible=skip_ticks>0
	if bar_trial:
		bar_trial.follow_sea(ship)
	if free_sail:
		var visual_focus := hull.global_position
		if slipway.walk.active or river_camera.current:
			visual_focus=get_viewport().get_camera_3d().global_position
		free_sail.follow_ocean(ocean,visual_focus,coastal_region.near_window)
	if ship.coupled_water() and not ship.is_broken():
		shared_water.publish(ship,sea_material)
	var visual_time: float = ship.simulation_time()
	sea_material.set_shader_parameter("sim_time", visual_time)
	slam_spray.sync(ship.slam_visual_events(),visual_time,inside.button.button_pressed or ship.is_broken()
		or (water_foam!=null and not water_foam.button_pressed))
	_hud_accum += delta
	if _hud_accum >= 0.1:
		_steel_state()  # Обновляем обводы до проекции пробоин и кромок.
	inside.refresh()
	wall_skin.visible = not ship.is_broken()
	if wall_skin.visible:
		wall_skin.refresh(2 if onboard.active or inside.button.button_pressed else 12)
	if _hud_accum >= 0.1:  # debounce 100 мс (конвенция Фазы 3)
		_hud_accum = 0.0
		_update_hud()

func _physics_process(_delta: float) -> void:
	if not ship.can_process():
		return
	var chart_open := nautical_chart!=null and nautical_chart.visible
	var helm_keys := not chart_open and not onboard.active and not (slipway and slipway.walk.active)
	var roam_helm := not chart_open and free_sail!=null and not slipway.walk.active
	var thrust := float(free_sail.order())*_trial_thrust if free_sail else 0.0
	_manual_helm_order=-1
	if helm_keys and Input.is_physical_key_pressed(KEY_W):
		thrust = _trial_thrust
		_manual_helm_order=5
	elif helm_keys and Input.is_physical_key_pressed(KEY_S) and not Input.is_key_pressed(KEY_CTRL):
		thrust = -0.5*_trial_thrust
		_manual_helm_order=0
	var rudder := helm_station.mouse_rudder() if helm_station and roam_helm else 0.0
	if (helm_keys and Input.is_physical_key_pressed(KEY_A)) or (roam_helm and Input.is_physical_key_pressed(KEY_LEFT)):
		rudder = -HelmStation.WHEEL_LIMIT
	elif (helm_keys and Input.is_physical_key_pressed(KEY_D)) or (roam_helm and Input.is_physical_key_pressed(KEY_RIGHT)):
		rudder = HelmStation.WHEEL_LIMIT
	ship.set_controls(thrust, rudder)
	if _debris_built:
		_sync_debris()

func _walk_visibility(walking: bool) -> void:
	if walking and harbor:
		harbor.map_button.set_pressed_no_signal(false)
	if walking and river_camera:
		river_trial_view.set_pressed_no_signal(false)
		slipway.river_view.set_pressed_no_signal(false)
	if walking and inside.button.button_pressed:
		inside.button.button_pressed = false
	inside.show_onboard(walking)
	$HUD.visible = not walking
	_sync_helm_station()

func _walk_toggle() -> void:
	if onboard.active:
		onboard.stop()
	else:
		onboard.request_start()

func _unhandled_input(event: InputEvent) -> void:
	if nautical_chart:
		if event is InputEventKey and event.pressed and not event.echo:
			if event.physical_keycode==KEY_M or event.keycode==KEY_M or (
				nautical_chart.visible and event.keycode==KEY_ESCAPE):
				_toggle_chart(not nautical_chart.visible)
				get_viewport().set_input_as_handled()
				return
		if nautical_chart.visible:
			return
	if slipway:
		if event is InputEventKey and event.pressed and not event.echo:
			if event.physical_keycode==KEY_G or event.keycode==KEY_G:
				_toggle_yard_walk()
				get_viewport().set_input_as_handled()
				return
			if slipway.walk.active and event.keycode in [KEY_ESCAPE,KEY_F11]:
				get_viewport().set_input_as_handled()
				if event.keycode==KEY_F11:
					_back_from_slipway()
				else:
					slipway.walk.stop()
				return
		if slipway.walk.active:
			if event is InputEventKey and event.pressed and not event.echo:
				if event.is_action_pressed("walk_jump"):
					slipway.walk.jump()
				elif event.is_action_pressed("walk_interact"):
					slipway.release_from_crane()
			if event is InputEventMouseMotion:
				slipway.walk.look(event.screen_relative)
			get_viewport().set_input_as_handled()
			return
	if slipway and slipway.phase!=Slipway.Phase.AFLOAT:
		if event is InputEventKey and event.pressed and not event.echo and event.keycode in [KEY_F11,KEY_ESCAPE]:
			get_viewport().set_input_as_handled()
			_back_from_slipway()
		return
	if free_sail and event is InputEventKey and event.pressed and not event.echo and not event.ctrl_pressed:
		if voyage_panels and (event.physical_keycode==KEY_H or event.keycode==KEY_H):
			voyage_panels.toggle_clean()
			get_viewport().set_input_as_handled()
			return
		if event.physical_keycode==KEY_N or event.keycode==KEY_N:
			_set_dusk(not trial_lighting.dusk)
			get_viewport().set_input_as_handled()
			return
	if ice_probe and ice_probe.aim.button_pressed and not onboard.active:
		if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
			ice_probe.aim.button_pressed = false
			get_viewport().set_input_as_handled()
			return
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT and strength_panel.is_visible_in_tree():
			ice_probe.strike(self,event.position)
			get_viewport().set_input_as_handled()
			return
	if event is InputEventMouseMotion and onboard.active:
		onboard.look(event.relative)
		get_viewport().set_input_as_handled()
		return
	if event is InputEventKey and event.pressed and not event.echo:
		if not onboard.active and not comparison and event.ctrl_pressed and event.keycode == KEY_S:
			_save()
			return
		if event.is_action_pressed("walk_toggle"):
			_walk_toggle()
			get_viewport().set_input_as_handled()
			return
		if free_sail and ship.can_process():
			var code: Key = event.physical_keycode if event.physical_keycode!=0 else event.keycode
			var independent: bool=telegraph!=null and telegraph.active
			if code==KEY_END and independent:
				telegraph.stop_all()
			if (code==KEY_END or not independent) and free_sail.order_key(code):
				_update_hud()
				get_viewport().set_input_as_handled()
				return
		if onboard.active:
			if event.keycode==KEY_F11 and free_sail:
				onboard.stop()
				_back_from_slipway()
			elif event.is_action_pressed("walk_jump"):
				onboard.jump()
			elif event.is_action_pressed("walk_interact"):
				onboard.interact()
			elif event.keycode == KEY_ESCAPE:
				onboard.stop()
			elif event.keycode == KEY_P:
				_toggle_pause()
			else:
				return
			get_viewport().set_input_as_handled()
			return
		if event.keycode == KEY_V:
			if not inside.button.disabled:
				inside.button.button_pressed=not inside.button.button_pressed
			return
		if comparison:
			match event.keycode:
				KEY_P:
					comparison.toggle()
				KEY_ESCAPE:
					_confirm_main_menu()
			return
		if not ship.can_process() and event.keycode not in [KEY_P, KEY_F4, KEY_F7, KEY_F11, KEY_ESCAPE, KEY_F8, KEY_F9]:
			return
		match event.keycode:
			KEY_P:
				_toggle_pause()
			KEY_F1:
				_set_weather(0.0, 0.0, 0)
			KEY_F2:
				ship.clear_wave_field()
				ship.set_wave(0.3, 20.0, 0.0)
				_sync_ocean()
			KEY_F3:
				ship.shift_cargo(10000.0, 3.0)
			KEY_F4:
				dcc.visible = not dcc.visible
			KEY_F5:
				# Удар в правый борт среднего отсека (оси Godot: z = −Y).
				# Снаряд 20 кг · 300 м/с — эталонный сценарий ПАКЕТА 003.
				if not ship.queue_impact(20.0, 300.0, Vector3(0, 0.5, -3), Vector3(0, 0, -1), "shell"):
					push_warning("Удар: " + ship.last_error())
			KEY_F6:
				if flood_plan.cells.is_empty():
					return
				var cell := flood_plan.selected
				if cell < 0:
					cell = mini(1, ship.compartment_count() - 1)
				var z: float = flood_plan.cells[cell].bounds_m[2]
				var idx: int = _flood_breach(cell, 0.06, z)
				if idx < 0:
					push_warning("Пробоина: " + ship.last_error())
			KEY_F7:
				if strength_panel:
					strength_panel.visible = not strength_panel.visible
					_update_strength()
			KEY_F8:
				if _storm_bar:
					_open_storm_bar_review()
				else:
					_open_blackbox_window()
			KEY_F9:
				_run_replay_verify()
			KEY_F10:
				_load_weak_demo()
			KEY_F11:
				get_tree().change_scene_to_file("res://scenes/editor.tscn")
			KEY_ESCAPE:
				_confirm_main_menu()

const WeatherDialog := preload("res://scripts/weather_dialog.gd")
var weather_dialog := WeatherDialog.new()
var weather_label := Label.new()
var save_button := Button.new()
var weather_button := Button.new()
var dusk_button := CheckButton.new()
const NavigationLights := preload("res://scripts/navigation_lights.gd")
var vessel_lights: NavigationLights
var _spectral := false
var trial_notice := Label.new()

func _style_panel(panel: PanelContainer) -> void:
	var style := StyleBoxFlat.new()
	style.bg_color = Color("#0D2334ED")
	style.set_corner_radius_all(8)
	style.set_content_margin_all(10)
	style.border_color = Color("#436680")
	style.set_border_width_all(1)
	panel.add_theme_stylebox_override("panel", style)


# В свободном рейсе положением окон управляет VoyagePanels.
func _fit_console() -> void:
	if not is_inside_tree() or not is_instance_valid(_voyage_controls):
		return
	_voyage_controls.visible = not (dcc.visible and dcc.get_rect().intersects(_voyage_controls.get_rect()))

func _build_trial_controls() -> void:
	var panel := PanelContainer.new()
	_style_panel(overview_panel)
	_style_panel(dcc)
	_style_panel(panel)
	panel.position = Vector2(394, 16)
	panel.custom_minimum_size.x = 270
	$HUD.add_child(panel)
	_voyage_controls=panel
	var column := VBoxContainer.new()
	panel.add_child(column)
	_trial_column=column
	var row := HBoxContainer.new()
	column.add_child(row)
	save_button.text = "Сохранить"
	save_button.tooltip_text = "Заменить последнее сохранение испытания (Ctrl+S)"
	save_button.pressed.connect(_save)
	row.add_child(save_button)
	weather_button.text = "Погода"
	weather_button.pressed.connect(func(): weather_dialog.show_settings(JSON.parse_string(ship.active_weather())))
	row.add_child(weather_button)
	var console := Button.new()
	console.text = "Живучесть"
	console.tooltip_text = "Борьба за живучесть"
	console.pressed.connect(func(): dcc.visible = not dcc.visible)
	row.add_child(console)
	if TrialSession.free_sail:
		dusk_button.text="Вечерний свет · N"
		dusk_button.focus_mode=Control.FOCUS_NONE
		dusk_button.tooltip_text="Только освещение. Ветер, волны и ход судна не меняются."
		dusk_button.toggled.connect(_set_dusk)
	else:
		dusk_button.hide()
	column.add_child(dusk_button)
	weather_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	weather_label.add_theme_font_size_override("font_size", 14)
	inside.controls(column)
	walk_button.text = "На борт · F"
	walk_button.focus_mode = Control.FOCUS_NONE
	walk_button.disabled = not onboard.available
	walk_button.tooltip_text = "Вид от первого лица на палубах собственной постройки"
	walk_button.pressed.connect(_walk_toggle)
	column.add_child(walk_button)
	river_trial_view.text="Вид с воды"
	river_trial_view.hide()
	column.add_child(river_trial_view)
	yard_trial_walk.text="Прогулка по верфи · G"
	yard_trial_walk.focus_mode=Control.FOCUS_NONE
	yard_trial_walk.pressed.connect(_toggle_yard_walk)
	yard_trial_walk.hide()
	column.add_child(yard_trial_walk)
	passing.setup(ship,column)
	passing.menu.visible=TrialSession.mode=="editor"
	if TrialSession.mode=="editor" and not ship.added_inertia_report().is_empty():
		var inertia_button := Button.new()
		inertia_button.name="AddedInertiaButton"
		inertia_button.text="Сравнить инерцию воды"
		inertia_button.focus_mode=Control.FOCUS_NONE
		inertia_button.pressed.connect(_show_inertia_comparison)
		column.add_child(inertia_button)
	if TrialSession.mode=="editor":
		telegraph=preload("res://scripts/telegraph.gd").new()
		column.add_child(telegraph)
		telegraph.setup(ship)
		if ship.steam_report()!="{}":
			steam_panel=preload("res://scripts/steam_panel.gd").new()
			column.add_child(steam_panel)
			steam_panel.setup(ship,blocks)
	column.add_child(weather_label)
	trial_notice.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	trial_notice.add_theme_color_override("font_color", Color("#7AEDD1"))
	trial_notice.add_theme_font_size_override("font_size", 13)
	trial_notice.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	trial_notice.hide()
	column.add_child(trial_notice)
	for button in [save_button, weather_button, console]:
		button.add_theme_font_size_override("font_size", 14)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(weather_dialog)
	weather_dialog.weather_selected.connect(_set_weather)
	if TrialSession.mode == "comparison":
		row.hide()
		help_label.text = "P — время · F — на борт · V — вода внутри\nEsc — меню · мышь — орбита и масштаб"
		comparison = preload("res://scripts/door_comparison.gd").new()
		column.add_child(comparison)
		comparison.mount(self)

func _show_inertia_comparison() -> void:
	var a: PackedFloat64Array=ship.added_inertia_report()
	if a.size()!=6:
		return
	if not _inertia_dialog:
		_inertia_dialog=AcceptDialog.new()
		_inertia_dialog.name="AddedInertiaDialog"
		_inertia_dialog.title="Один корпус, два расчёта"
		add_child(_inertia_dialog)
	var lateral := 100.0*(1.0-a[3]/a[2])
	var yaw := 100.0*(1.0-a[5]/a[4])
	_inertia_dialog.dialog_text=(
		"Судно в покое. Сила и момент одинаковы в обоих расчётах.\n" +
		"\nБоковой толчок: %.3f → %.3f м/с² (−%.0f%%)" +
		"\nРазворот: %.2f → %.2f °/с² (−%.0f%%)" +
		"\n\nСлева без инерции воды, справа с ней." +
		"\nМасса судна и осадка не меняются."
	) % [a[2],a[3],lateral,rad_to_deg(a[4]),rad_to_deg(a[5]),yaw]
	var motion: PackedFloat64Array=ship.seakeeping_report()
	if motion.size()==4:
		var periods: Array[String]=[]
		for i in 3:
			periods.append("%.2f с" % motion[i] if motion[i]>0.0 else "—")
		_inertia_dialog.dialog_text+=(
			"\n\nПериоды малой качки при спуске" +
			"\nБортовая   %s       Килевая   %s" +
			"\nВертикальная   %s" +
			"\nПрисоединённая масса по вертикали   %.1f т" +
			"\nОценка по каждой оси отдельно."
		) % [periods[1],periods[2],periods[0],motion[3]/1000.0]
	_inertia_dialog.popup_centered()


func _save() -> void:
	var result := TrialSession.save_trial(ship)
	trial_notice.show()
	if result == OK:
		trial_notice.text = "Рейс сохранён" if free_sail else "Испытание сохранено · %.1f с" % ship.simulation_time()
	else:
		trial_notice.text = "Ошибка сохранения · " + error_string(result)

func _set_weather(wind: float, direction: float, seed_value: int, wind_only := false) -> void:
	var fetch := 500000.0 if wind == 26.0 else (125000.0 if wind >= 18.0 else 50000.0)
	if wind_only:
		if not ship.set_wind_only(wind,direction):
			trial_notice.text="Ветер без волн доступен в новом испытании."
			trial_notice.show()
			return
	elif wind == 0.0:
		ship.clear_wave_field()
		ship.set_calm()
	elif not ship.set_directed_spectrum("jonswap", wind, fetch, seed_value, direction):
		replay_label.text = ship.last_error()
		return
	_sync_ocean()

func _set_dusk(on: bool) -> void:
	if not free_sail:
		return
	trial_lighting.set_dusk(on)
	dusk_button.set_pressed_no_signal(on)
	sea_material.set_shader_parameter("evening_grade",1.0 if on else 0.0)
	SeaOptics.sync_sky(sea_material,$WorldEnvironment.environment,0.54 if on else 1.0)
	onboard.deck_model.set_dusk(on)
	vessel_lights.set_active(on)
	var viewer:=get_viewport().get_camera_3d()
	vessel_lights.sync(viewer)
	if traffic_wake:
		traffic_wake.navigation.set_active(on)
		traffic_wake.navigation.sync(viewer)


func _uniforms(values: PackedFloat32Array) -> PackedVector4Array:
	var packed := PackedVector4Array()
	for i in range(0, values.size(), 4):
		packed.append(Vector4(values[i], values[i+1], values[i+2], values[i+3]))
	return packed

func _sync_ocean() -> void:
	# При возврате на учебный стенд сбрасываем оставшуюся карту рейса.
	if not ship.coupled_water() and shared_water.texture != null:
		shared_water.clear(sea_material)
	var p: PackedFloat64Array = ship.wave_params()
	var mat := sea_material as ShaderMaterial
	var count: int = ship.wave_count()
	_spectral = count > 0
	var settings: Dictionary=JSON.parse_string(ship.active_weather())
	var dusk := trial_lighting.dusk
	if dusk:
		trial_lighting.set_dusk(false)
	var wetness := trial_lighting.weather(settings,_spectral)
	if dusk:
		trial_lighting.set_dusk(true)
	SeaOptics.sync_sky(mat,$WorldEnvironment.environment,0.54 if dusk else 1.0)
	mat.set_shader_parameter("wind_chop",smoothstep(6.0,24.0,float(settings.get("wind",0.0))) if _spectral else 0.0)
	var direction:=deg_to_rad(float(settings.get("direction",0.0)))
	mat.set_shader_parameter("wind_axis",Vector2(cos(direction),-sin(direction)) if _spectral else Vector2(0.82,0.5723635))
	if skin_steel:
		skin_steel.set_shader_parameter("weather_wetness",wetness)
	mat.set_shader_parameter("amplitude", p[0])
	mat.set_shader_parameter("wavelength", p[1])
	mat.set_shader_parameter("phase", p[2])
	mat.set_shader_parameter("wave_count", count)
	if _spectral:
		var waves := _uniforms(ship.wave_uniforms_a())
		mat.set_shader_parameter("waves_a", waves)
		mat.set_shader_parameter("waves_b", _uniforms(ship.wave_uniforms_b()))
		mat.set_shader_parameter("sim_time", ship.simulation_time())
		# В старой записи с одной поперечной волной нет параметров спектра.
		if not settings.has("height"):
			var amplitude := absf(waves[0].z)
			mat.set_shader_parameter("height_scale", amplitude)
			weather_label.text = "Регулярная волна · %.2f м" % (2. * amplitude)
			return
		mat.set_shader_parameter("height_scale", settings.height * 0.5)
		weather_label.text = "Ветер %d м/с · Hs %.2f м\nВолны %d° · seed %s" % [
			settings.wind, settings.height, roundi(settings.direction), settings.seed]
	else:
		var air: Dictionary=JSON.parse_string(ship.active_weather())
		if air.get("wind_only",false):
			weather_label.text="Ветер %.0f м/с · направление %.0f°\nБез волн" % [air.wind,air.direction]
		else:
			weather_label.text = ("Ветра и волн нет" if harbor else "Штиль") if p[0] == 0.0 else "Регулярная волна"

# ---------------- построение строк консоли ----------------

func _build_compartment_rows() -> void:
	for c in comp_box.get_children():
		c.queue_free()
	_comp_rows.clear()
	var n: int = ship.compartment_count()
	for i in range(n):
		var row := HBoxContainer.new()
		var name_l := Label.new()
		name_l.custom_minimum_size = Vector2(90, 0)
		name_l.text = "Отсек %d" % i
		var info := Label.new()
		info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(name_l)
		row.add_child(info)
		comp_box.add_child(row)
		_comp_rows.append({"name": name_l, "info": info})

func _rebuild_opening_rows(openings: Array) -> void:
	for c in open_box.get_children():
		c.queue_free()
	_open_rows.clear()
	for o in openings:
		var row := HBoxContainer.new()
		var name_l := Label.new()
		name_l.custom_minimum_size = Vector2(150, 0)
		name_l.text = "%s (%s)" % [o.get("name", "?"), KIND_RU.get(o.get("kind", ""), "?")]
		name_l.tooltip_text = "Площадь %.3f м², отметка %.2f м" % [o.get("area_m2", 0.0), o.get("z_m", 0.0)]
		var st := Label.new()
		st.custom_minimum_size = Vector2(80, 0)
		var btn: Button = null
		var patch: Button = null
		var idx: int = int(o.get("index", 0))
		var kind: String = o.get("kind", "")
		if kind == "breach":
			patch = Button.new()
			patch.text = "Пластырь ×0.3"
			patch.pressed.connect(_on_patch.bind(idx, float(o.get("patch_factor", 1.0))))
			row.add_child(name_l)
			row.add_child(st)
			row.add_child(patch)
			if free_sail:
				btn = Button.new()
				btn.text = "Заделать"
				btn.tooltip_text = "Полностью перекрыть пробоину после установки пластыря (60 с)"
				btn.pressed.connect(_seal_breach.bind(idx))
				row.add_child(btn)
		elif kind in ["door", "hatch", "valve", "vent"] or o.get("operable",false):
			btn = Button.new()
			btn.pressed.connect(_on_opening.bind(idx, kind, bool(o.get("open", false))))
			row.add_child(name_l)
			row.add_child(st)
			row.add_child(btn)
		else:
			row.add_child(name_l)
			row.add_child(st)
		open_box.add_child(row)
		_open_rows.append({"name": name_l, "state": st, "button": btn, "patch": patch, "kind": kind, "index": idx})
	_open_count = openings.size()

func _rebuild_pump_rows(pumps: Array) -> void:
	for c in pump_box.get_children():
		c.queue_free()
	_pump_rows.clear()
	if pumps.any(func(p):return p.has("bilge")):
		var column:=pump_box.get_parent()
		column.move_child(column.get_node("SepPump"),summary.get_index()+1)
		column.move_child(pump_box,summary.get_index()+2)
	var boxes:={}
	for p in pumps:
		if p.has("intakes"):
			var key:=str(p.bilge.junction_cm)
			if not boxes.has(key): boxes[key]=boxes.size()+1
	for p in pumps:
		var row := HBoxContainer.new()
		var name_l := Label.new()
		name_l.custom_minimum_size = Vector2(150, 0)
		name_l.text = "%s (%.2f м³/с)" % [p.get("name", "?"), p.get("capacity_m3s", 0.0)]
		if p.has("bilge"):
			name_l.text="%s\nКотёл №%d"%[p.name,p.bilge.boiler]
			if p.has("intakes"):
				name_l.text="Насос №%d  ·  К%d\nКотёл №%d"%[p.bilge.pump,boxes[str(p.bilge.junction_cm)],p.bilge.boiler]
		var st := Label.new()
		st.custom_minimum_size = Vector2(80, 0)
		var btn := Button.new()
		btn.pressed.connect(_on_pump.bind(int(p.get("index", 0)), bool(p.get("on", false))))
		row.add_child(name_l)
		row.add_child(st)
		row.add_child(btn)
		pump_box.add_child(row)
		var controls := {"state": st, "button": btn}
		if p.has("bilge") and not p.has("intakes") and TrialSession.mode == "editor" and not TrialSession.free_sail:
			var breach := Button.new()
			breach.text = "Пробить"
			breach.tooltip_text = "Проба осушения · пробоина 600 см² в отсеке приёмника, на 2 см выше его кромки."
			breach.pressed.connect(_test_bilge.bind(int(p["from"]), float(p.bilge.intake[2]) + 0.02))
			row.add_child(breach)
			controls.breach = breach
		controls.intakes=[]
		if p.has("bilge"): controls.number=p.bilge.pump
		_pump_rows.append(controls)
	for key in boxes:
		var title:=Label.new()
		title.text="К%d  ·  Приёмники общей магистрали"%boxes[key]
		title.modulate=Color("f5ca89")
		pump_box.add_child(title)
		for i in pumps.size():
			var p:Dictionary=pumps[i]
			if not p.has("intakes") or str(p.bilge.junction_cm)!=key: continue
			for j in p.intakes.size():
				var t:Dictionary=p.intakes[j]
				var row:=HBoxContainer.new()
				var label:=Label.new()
				var side:="ЛБ" if t.at[1]<0 else ("ПБ" if t.at[1]>0 else "ДП")
				label.text="%s  ·  X %.2f м"%[side,t.at[0]]
				label.tooltip_text="Кромка Z %.2f м · Y %.2f м · ветвь %d.%d"%[t.at[2],t.at[1],p.bilge.pump,j+1]
				label.custom_minimum_size.x=128
				row.add_child(label)
				var state:=Label.new()
				state.custom_minimum_size.x=145
				row.add_child(state)
				var button:=Button.new()
				button.tooltip_text="Переключить клапан за 5 с. Ветвь доступна всем насосам этой коробки."
				row.add_child(button)
				var inlet:={"state":state,"button":button}
				if TrialSession.mode=="editor" and not TrialSession.free_sail:
					var breach:=Button.new()
					breach.text="Борт"
					breach.tooltip_text="Пробоина 600 см² в отсеке приёмника"
					breach.pressed.connect(_test_bilge.bind(int(t["from"]), float(t.at[2])+0.02))
					row.add_child(breach)
					inlet.breach=breach
				var coupling:=Button.new()
				row.add_child(coupling)
				inlet.coupling=coupling
				pump_box.add_child(row)
				var damage:=Label.new()
				damage.hide()
				damage.add_theme_font_size_override("font_size",15)
				pump_box.add_child(damage)
				inlet.damage=damage
				_pump_rows[i].intakes.append(inlet)
	_pump_count = pumps.size()

# ---------------- приказы (исполняет ядро, с задержкой) ----------------

func _on_opening(idx: int, kind: String, open_now: bool) -> void:
	# Клапан контрзатопления — задержка 90 с (CONTEXT §4.8), дверь/люк — 5 с.
	var delay := 90.0 if kind == "valve" else -1.0
	if not ship.order_opening(idx, not open_now, delay):
		push_warning("Приказ: " + ship.last_error())

func _test_bilge(cell: int, z: float) -> void:
	if _flood_breach(cell, 0.06, z) < 0:
		push_warning("Пробоина: " + ship.last_error())
	_update_hud()

func _on_intake(i:int,j:int,open:bool):
	if not ship.order_intake(i,j,open,-1.):
		push_warning(ship.last_error())

func _on_coupling(i:int,j:int,damaged:bool):
	if not ship.order_coupling(i,j,damaged):
		push_warning(ship.last_error())
	_update_hud()

func _show_intakes(i:int,p:Dictionary,row:Dictionary,pending:Array,now:float):
	for j in row.intakes.size():
		var view:Dictionary=row.intakes[j]
		var t:Dictionary=p.intakes[j]
		blocks.bilges.set_open(Vector2i(p.bilge.pump,j),t.open)
		var status:="В воде" if t.wet else "Сухо"
		if t.open:
			status="Сухо" if not t.wet else "%.1f л/с"%(1000.*t.rate)
		view.state.text="%s · %.0f л"%[status,t.total*1000.]
		view.state.modulate=Color("89e3d1") if t.rate>0. else Color("afc8d6")
		if t.wet and not t.open: view.state.modulate=Color("f5ca89")
		view.state.tooltip_text="Клапан %s · через приёмник откачано %.1f л"%["открыт" if t.open else "закрыт",t.total*1000.]
		view.button.text="Закрыть" if t.open else "Открыть"
		_rebind(view.button.pressed,_on_intake.bind(i,j,not t.open))
		var repair:=-1.
		var changing:=false
		for po in pending:
			var order:Dictionary=po.order
			var op:Dictionary=order.get("Coupling",order.get("SetIntake",{}))
			if op.get("index",-1)!=i or op.get("branch",-1)!=j: continue
			changing=true
			if order.has("Coupling") and not op.damaged:
				repair=maxf(0.,po.time_s-now)
		view.button.disabled=changing
		view.coupling.visible=t.damaged or view.has("breach")
		view.coupling.disabled=changing or (t.damaged and t.open)
		view.coupling.text="Хомут" if t.damaged else "Разрыв"
		view.coupling.tooltip_text="Испытание · разгерметизировать муфту на ветви" if not t.damaged else "Закройте клапан и установите ремонтный хомут за 30 с"
		_rebind(view.coupling.pressed,_on_coupling.bind(i,j,not t.damaged))
		blocks.bilges.set_damage(Vector2i(p.bilge.pump,j),t)
		view.damage.visible=t.damaged
		if t.damaged:
			var note:="Изолировано · можно ставить хомут"
			if repair>=0.: note="Установка хомута · %.0f с"%ceilf(repair)
			elif t.open:
				if t.submerged: note="Через трещину идёт вода · %.1f л/с"%(1000.*t.leak_rate)
				elif t.air_rate>0.: note="Подсос воздуха · %.1f л/с · закройте клапан"%(1000.*t.air_rate)
				else: note="Нет подсоса · закройте клапан для ремонта"
			view.damage.text="Муфта %.1f см²   ·   %s"%[t.crack_area*10000.,note]
			view.damage.modulate=Color("ff9c78") if t.open else Color("f5ca89")

func bilge_status(p:Dictionary)->String:
	var d:Dictionary=p.bilge
	var status:="Закрыт"
	if p.on:
		if d.bar<=0.: status="Нет пара"
		elif d.air_rate>0. and d.rate<=0.: status="Только воздух"
		elif not d.wet: status="Нет забора" if p.has("intakes") else "Сухой приёмник"
		elif d.rate<=0.: status="Мало напора"
		else: status="%.1f л/с"%(1000.*d.rate)
	return "%s · %.2f бар\n%.3f м³ · %.2f кг пара"%[status,d.bar,d.total,d.consumed]

func _on_pump(idx: int, on_now: bool) -> void:
	if not ship.order_pump(idx, not on_now, -1.0):
		push_warning("Приказ: " + ship.last_error())

func _seal_breach(idx: int) -> void:
	if not ship.order_patch(idx, 0.0, -1.0):
		push_warning("Приказ: " + ship.last_error())

func _on_patch(idx: int, factor_now: float) -> void:
	var target := 1.0 if factor_now < 1.0 else 0.3
	if not ship.order_patch(idx, target, -1.0):
		push_warning("Приказ: " + ship.last_error())

func _rebind(sig: Signal, callable: Callable) -> void:
	for conn in sig.get_connections():
		sig.disconnect(conn["callable"])
	sig.connect(callable)

# ---------------- обновление HUD и консоли ----------------

func _sync_helm_station() -> void:
	if not helm_station:
		return
	helm_station.sync(slipway.phase==Slipway.Phase.AFLOAT and not slipway.walk.active and not ship.is_broken(),
		onboard.active,nautical_chart!=null and nautical_chart.visible,ship.forward_water_speed(),
		ship.rudder_report(),ship.can_process(),_manual_helm_order)
	if voyage_panels:
		voyage_panels.sync(slipway.phase==Slipway.Phase.AFLOAT and not slipway.walk.active
			and (nautical_chart==null or not nautical_chart.visible),onboard.active)


func _update_hud() -> void:
	if steam_panel: steam_panel.refresh()
	if telegraph:
		telegraph._refresh()
	_sync_helm_station()
	var h = JSON.parse_string(ship.hydro_report())
	if typeof(h) != TYPE_DICTIONARY:
		return
	var gm: float = h.get("gm_fluid_m", 0.0)
	var resistance: PackedFloat64Array=ship.resistance_detail()
	var txt := "[color=#95D8ED][b]ИСПЫТАНИЕ СУДНА[/b][/color]\n"
	if free_sail:
		if cape_moorings:
			cape_moorings.refresh(slipway.phase==Slipway.Phase.AFLOAT)
		if coal_moorings:
			coal_moorings.refresh(slipway.phase==Slipway.Phase.AFLOAT)
		if working_hold:
			working_hold.refresh(slipway.phase==Slipway.Phase.AFLOAT)
		var p := hull.global_position
		var knots := resistance[0]*1.943844 if resistance.size()>=3 else 0.0
		free_sail.update_area(p,slipway.bounds.size.x,slipway.coast_x)
		txt=free_sail.summary(knots,p,telegraph!=null and telegraph.active,ship.free_quay_report(),ship.coastal_depth_report(),ship.coastal_current_report())+"\n\n"
		state_label.visible=free_sail.details.button_pressed
		if not free_sail.details.button_pressed:
			if ship.is_broken():
				txt+="[color=#ff8986]Корпус разломился.[/color]"
			elif gm<0.0:
				txt+="[color=#ffc47d]Судно теряет остойчивость.[/color]"
			if dcc.visible or not blocks.bilges.couplings.is_empty():
				var live: Dictionary=JSON.parse_string(ship.state_report())
				_update_dcc(live)
			_update_strength()
			if ship.is_broken() and not _debris_built:
				_build_debris_nodes()
			report.text=txt.strip_edges()
			return
	if harbor:
		var port: Dictionary=JSON.parse_string(ship.port_trial_report())
		txt+=harbor.update_port(port)+"\n\n"
	if bar_trial:
		var shallow: Dictionary=JSON.parse_string(ship.bar_trial_report())
		if not shallow.is_empty():
			txt+=bar_trial.summary_for(shallow)+"\n"
	var storm: Dictionary=JSON.parse_string(ship.slamming_report())
	if not storm.is_empty() and (ship.is_storm_trial() or storm.count>0 or
			(storm.has("bow") and (storm.bow.wet_s>0 or storm.stern.wet_s>0))):
		txt += "[b]Удары днища и накрытие борта[/b]\n"
		if storm.has("bow"):
			for end in ["bow","stern"]:
				var exposure: Dictionary=storm[end]
				txt += "%s · ударов %d" % ["Нос" if end=="bow" else "Корма", storm[end+"_hits"]]
				if storm.loads_enabled and storm[end+"_hits"]>0:
					txt += " · пик %.1f кН" % storm[end+"_force_kn"]
				if exposure.wet_s>0:
					txt += " · над бортом до %.2f м (%s), всего %.2f с" % [
						exposure.peak_m, "ПБ" if exposure.side_m>=0 else "ЛБ", exposure.wet_s]
				else:
					txt += " · кромка сухая"
				txt += "\n"
		if _storm_bar and int(storm.breach_count)>0:
			txt += "[color=#ffc47d]F4: пластырь на «Слемминг» и управление установленными насосами.[/color]\n"
		if int(storm.count)==0:
			txt += "Ударов о воду пока нет\n\n"
		else:
			var last: Dictionary=storm.latest
			var peak: Dictionary=storm.strongest
			txt += "Ударов: %d · последний: %.1f с, станция X %+.1f м\n" % [storm.count,last.time_s,last.station_m]
			txt += "Сближение с водой: %.2f м/с · скоростной напор: %.1f кПа\n" % [last.closing_m_s,last.velocity_head_kpa]
			txt += "Самый сильный: %.2f м/с при %.1f с, X %+.1f м\n" % [peak.closing_m_s,peak.time_s,peak.station_m]
			if not storm.loads_enabled:
				txt += "Только наблюдение · ударные нагрузки отключены.\n"
			elif storm.load is Dictionary:
				var load_data: Dictionary = storm.load
				txt += "Ударная нагрузка: %.1f кН · напряжение: %.0f%% от текучести\n" % [
					load_data.peak_force_kn,load_data.utilization*100.0]
				if storm.last_breach is Dictionary:
					var breach: Dictionary=storm.last_breach
					txt += "[color=#FF8986]Пробоин от ударов: %d · последняя: X %+.1f м · отсек %s · %.3f м²[/color]\n" % [
						storm.breach_count,breach.station_m,breach.compartment,breach.area_m2]
				elif load_data.utilization >= 1.0:
					txt += "Обшивка перегружена, пробоина не обнаружена.\n"
				else:
					txt += "Пробоин от ударов нет.\n"
			txt += "\n"
	txt += "Осадка: %.3f м\n" % h.get("draft_m", 0.0)
	txt += "Крен: %+.2f°   Дифферент: %+.2f°\n" % [h.get("heel_deg", 0.0), h.get("trim_deg", 0.0)]
	txt += "GM с водой: [color=%s]%.3f м[/color]\n" % [_gm_color(gm), gm]
	txt += "Водоизмещение: %.1f т\n" % h.get("displacement_t", 0.0)
	txt += "Запас плавучести: %.0f%%\n" % h.get("reserve_buoyancy_pct", 0.0)
	if resistance.size()>=3:
		txt += "Ход: %.2f уз  ·  Сопротивление: %.2f кН\n" % [resistance[0]*1.943844, resistance[1]*0.001]
		var area_label := "Смоченная обшивка" if ship.dynamic_resistance() else "Смоченная обшивка при спуске"
		txt += "%s: %.2f м²\n" % [area_label, resistance[2]]
		if resistance.size()==4:
			var moment := resistance[3]
			var direction := "вправо" if moment>0.0 else "влево"
			var turn := "≈ 0 Н·м"
			if absf(moment)>=1000.0:
				turn="%.2f кН·м %s" % [absf(moment)*0.001,direction]
			elif absf(moment)>=0.05:
				turn="%.1f Н·м %s" % [absf(moment),direction]
			txt += "Момент рыскания от обшивки: %s\n" % turn
		var extra: float=ship.wave_drag_n()
		if extra>0.5:
			txt += "Встречная волна: +%.2f кН\n" % (extra*0.001)
	var side_wave: float=ship.wave_side_load_n()
	if absf(side_wave)>3.0:
		txt += "Волна в борт: %+.2f кН (+ вправо)\n" % (side_wave*0.001)
	var deck_water: float=ship.deck_water_m3()
	if deck_water>0.005:
		txt += "Вода на палубе: %.2f м³\n" % deck_water
		var flow: PackedFloat64Array=ship.deck_water_report()
		if flow.size()==9:
			txt += "На палубе %.2f т · центр воды X %+.1f м, Y %+.1f м\n" % [
				flow[0]/1000.0, flow[1], flow[2]]
			txt += "Через борт +%.1f / −%.1f л/с · внутрь %+.1f л/с\n" % [
				flow[6]*1000.0, flow[7]*1000.0, flow[8]*1000.0]
		var drain: float=ship.deck_scupper_lps()
		if drain>0.005:
			txt += "Сток через шпигаты: %.2f л/с\n" % drain
	var helm: PackedFloat64Array=ship.rudder_report()
	if helm.size()==3:
		txt += "Руль: %+.0f°  ·  Сила: %.2f кН\n" % [helm[0], helm[1]*0.001]
	var wind: PackedFloat64Array=ship.windage_report()
	if wind.size()==5:
		txt += "Воздух: %.2f кН  ·  Парусность: %.0f м²\n" % [wind[2]*0.001,wind[1]]
	var prop: PackedFloat64Array=ship.propeller_report()
	if prop.size()>=10 and not (telegraph and telegraph.active):
		var drive := "Вперёд" if prop[0]>0.5 else "Назад" if prop[0]<-0.5 else "Нейтраль"
		txt += "Винт: %s · %.0f об/мин · %+.2f кН\n" % [drive,absf(prop[0]),prop[1]*0.001]
	var added: PackedFloat64Array=ship.added_inertia_report()
	if added.size()==6:
		txt += "Добавочная инерция вбок: %.1f т\n" % (added[0]*0.001)
	if not blocks.drives.is_empty():
		var shafts: PackedFloat64Array=ship.installed_drive_report()
		var connected:=0
		for i in range(0,shafts.size(),5):
			connected+=1 if shafts[i+1]>=0 else 0
		if not shafts.is_empty():
			txt += "Винты на валах: %d из %d\n" % [connected,shafts.size()/5]
	for w in h.get("warnings", []):
		txt += "[color=%s]• %s[/color]\n" % [_level_color(w.get("level", "info")), w.get("message", "")]
	report.text = txt.strip_edges()
	var s = JSON.parse_string(ship.state_report())
	if typeof(s) == TYPE_DICTIONARY:
		state_label.text = "%.2f с  ·  тик %d  ·  %s" % [ship.simulation_time(), ship.tick(), ship.state_hash()]
		_update_dcc(s)
	_update_strength()
	if ship.is_broken() and not _debris_built:
		_build_debris_nodes()

## Номер детали совпадает с верфью. Сравниваем нагрузку с пределом её профиля.
static func brace_summary(members: Array) -> String:
	var broken := 0
	var peak := 0.
	var critical: Dictionary = {}
	for m in members:
		if m.failed_at!=null:
			broken += 1
			continue
		var share := absf(m.force_n)/float(m.capacity_n)
		if share>peak:
			peak = share
			critical = m
	var lines := ""
	if broken:
		lines += "\n[color=#FF8986]Вышло из строя опор переборок %d из %d[/color]"%[broken,members.size()]
	if peak>=0.01:
		var color := "#FFAD65" if peak>=0.8 else "#95D8ED"
		var kind := "Стойка" if critical.post else "Балка"
		lines += "\n[color=%s]%s №%d · %.1f из %.1f кН · прогиб %.1f мм[/color]"%[
			color,kind,critical.id,absf(critical.force_n)*0.001,critical.capacity_n*0.001,absf(critical.bow_m)*1000.]
	return lines

func _update_dcc(s: Dictionary) -> void:
	if dcc.visible:
		repairs.sync(ship)
	var f = JSON.parse_string(ship.flooding_report())
	if typeof(f) != TYPE_DICTIONARY:
		summary.text = "[i]Граф затопления не подключён[/i]"
		return
	var status: String = f.get("hull_status", "intact")
	var st_color := "#72E5BB"
	if status == "compromised":
		st_color = "#FFAD65"
	elif status == "critical" or status == "broken":
		st_color = "#FF8986"
	var names := {"intact": "цел", "compromised": "повреждён", "critical": "критическое состояние", "broken": "разломлен"}
	var txt := "[b]Корпус: [color=%s]%s[/color][/b]\n" % [st_color, names.get(status, status)]
	txt += "Вода: %.3f м³ · %.3f т · пробоины %+.3f м³/с\n" % [f.get("total_water_m3", 0.0), f.get("water_mass_t", 0.0), f.get("breach_inflow_m3s", 0.0)]
	var cg = f.get("water_center_m")
	if cg is Array:
		var side := "по центру" if absf(cg[1]) < 0.005 else ("левый борт" if cg[1] < 0 else "правый борт")
		txt += "[color=#95D8ED]Центр воды: X %+.2f · Y %+.2f · Z %.2f м · %s[/color]\n" % [cg[0], cg[1], cg[2], side]
	txt += "ΔGM (свободные поверхности): −%.3f м\n" % f.get("free_surface_loss_gm_m", 0.0)
	txt += "Насосы: %d вкл · электричество %.2f кВт·ч" % [f.get("pumps_on", 0), f.get("power_used_kwh", 0.0)]
	var warning: String = ship.weld_warning()
	if not warning.is_empty():
		txt += "\n[color=#FFAD65]"+warning+"[/color]"
	summary.text = txt + brace_summary(JSON.parse_string(ship.brace_report()))

	var comps: Array = f.get("compartments", [])
	flood_plan.update_cells(comps,f.get("openings",[]))
	if inside.button.button_pressed:
		inside.balance.update_report(f)
		inside.section.update_section(f,s.get("heel_deg",0.0),flood_plan.selected)
		inside.refresh(true)
	if _comp_rows.size() != comps.size():
		_build_compartment_rows()
	for i in range(mini(comps.size(), _comp_rows.size())):
		var c: Dictionary = comps[i]
		var row: Dictionary = _comp_rows[i]
		row["name"].text = c.get("name", "Отсек %d" % i)
		row["name"].get_parent().visible = comps.size() < 12 or c.water_m3 > 0.00001 or c.smoke_g > 0.00001 or i == flood_plan.selected
		var ttf = c.get("time_to_full_s", null)
		var ttf_txt := "—" if ttf == null else "%.0f с" % ttf
		row["info"].add_theme_font_size_override("font_size", 14)
		row["info"].text = "Z %.2f м · %.3f м³ · %+.3f м³/с · до верха %s" % [
			c.get("level_m", 0.0), c.get("water_m3", 0.0), c.get("net_flow_m3s", 0.0),
			ttf_txt]
		if c.smoke_g>0.00001:
			row["info"].text += " · дым %.3f г" % c.smoke_g
		if c.get("bulkhead_load", 0.0) > 0.0:
			row["info"].text += " · ПБ %.0f%%" % (c.bulkhead_load * 100.0)

	fittings.sync(f.get("openings",[]))
	blocks.update_joints(f.get("openings",[]))
	onboard.set_openings(f.get("openings",[]))
	var seen: Dictionary = {}
	var openings: Array = []
	for o in f.get("openings",[]):
		if o.kind in ["passage","gunwale","scupper"]:
			continue
		# Поглощённый более крупной пробоиной отрезок сохраняет индекс для приказов.
		if o.kind == "breach" and o.get("area_m2", 1.) <= 0.:
			continue
		# В списке повреждений показываем только раскрывшиеся швы.
		if o.kind == "bulkhead_rupture" and not o.open:
			continue
		if o.get("profile_hatch")!=null:
			var group := int(o.profile_hatch)
			if seen.has(group):
				continue
			seen[group]=true
		openings.append(o)
	# Один шов может закрыться в тот же такт, когда открылся другой.
	var rebuild := openings.size() != _open_count
	if not rebuild:
		for i in openings.size():
			if int(openings[i].index) != _open_rows[i].index:
				rebuild = true
				break
	if rebuild:
		_rebuild_opening_rows(openings)
	for i in range(mini(openings.size(), _open_rows.size())):
		var o: Dictionary = openings[i]
		var row: Dictionary = _open_rows[i]
		var is_open: bool = o.get("open", false)
		var pf: float = o.get("patch_factor", 1.0)
		var idx: int = int(o.get("index", i))
		if row["kind"] == "breach":
			row["name"].tooltip_text = "Площадь %.2f см², отметка %.2f м" % [o.get("area_m2", 0.)*10000., o.get("z_m", 0.)]
			row["state"].text = "заделана" if pf <= 0.0 else ("×%.2f" % pf if pf < 1.0 else "открыта")
			row["patch"].text = "Снять пластырь" if pf < 1.0 else "Пластырь ×0.3"
			_rebind(row["patch"].pressed, _on_patch.bind(idx, pf))
			if row["button"]:
				row["button"].visible = pf > 0.0
		elif row["kind"] in ["door", "hatch", "valve", "vent"] or o.get("operable",false):
			row["state"].text = "открыта" if is_open else "закрыта"
			match o.get("door_status"):
				"cabin":
					row["state"].text = "закрыта · со щелями"
				"obstructed":
					row["state"].text = "помеха · %.0f мм" % o.door_gap_mm
				"jammed":
					row["state"].text = "перекос · %.2f мм" % o.door_gap_mm
			row["button"].text = "Закрыть" if is_open else "Открыть"
			if o.get("operable",false):
				row["button"].disabled=o.get("shattered",false)
				row["state"].text="выбито" if o.get("shattered",false) else ("открыто" if is_open else ("трещина" if o.cracked else "закрыто"))
			_rebind(row["button"].pressed, _on_opening.bind(idx, row["kind"], is_open))
		elif row["kind"] == "bulkhead_rupture":
			if o.effective_area_m2 < 0.0001:
				row["state"].text = "раскрытие %.3f мм²" % (1e6 * o.effective_area_m2)
			else:
				row["state"].text = "раскрытие %.2f см²" % (10000.0 * o.effective_area_m2)
		elif row["kind"] == "window":
			row["state"].text = "выбито" if is_open else ("трещина" if o.get("cracked", false) else "целое")
		else:
			row["state"].text = "свободно"
		var flow: float = o.get("flow_m3s", 0.0)
		if absf(flow) > 0.00001:
			row["state"].text += "  %+.2f л/с" % (1000.0 * flow)

	var pumps: Array = f.get("pumps", [])
	if pumps.size() != _pump_count:
		_rebuild_pump_rows(pumps)
	for i in range(mini(pumps.size(), _pump_rows.size())):
		var p: Dictionary = pumps[i]
		var row: Dictionary = _pump_rows[i]
		var on: bool = p.get("on", false)
		row["state"].text = "включён" if on else "выключен"
		if p.has("bilge"):
			blocks.bilges.set_open(int(p.bilge.pump),on)
			if p.has("intakes"): _show_intakes(i,p,row,s.get("pending_orders",[]),s.get("time_s",0.))
			row.state.text=bilge_status(p)
			row.state.modulate=Color("89e3d1") if p.bilge.rate>0. else Color("f5ca89")
			row.button.tooltip_text="Паровой кран насоса. Экипаж выполнит приказ через 10 секунд."
		row["button"].text = "Выключить" if on else "Включить"
		_rebind(row["button"].pressed, _on_pump.bind(int(p.get("index", i)), on))

	# Очередь приказов с обратным отсчётом (из state_report).
	var now: float = s.get("time_s", 0.0)
	var pend: Array = s.get("pending_orders", [])
	if pend.is_empty():
		pending_label.text = "Очередь приказов пуста"
	else:
		var lines := PackedStringArray()
		for po in pend:
			var dt: float = po.get("time_s", 0.0) - now
			lines.append("⏳ %s — через %.1f с" % [_order_text(po.get("order", {})), maxf(dt, 0.0)])
		pending_label.text = "\n".join(lines)

	# Журнал: события затопления + исполненные приказы (последние 14).
	var entries: Array = []
	for e in f.get("events", []):
		entries.append(e)
	for e in s.get("order_log", []):
		entries.append({"time_s": e.get("time_s", 0.0), "kind": "order", "message": e.get("message", "")})
	entries.sort_custom(func(a, b): return a.get("time_s", 0.0) < b.get("time_s", 0.0))
	var log_txt := ""
	for e in entries.slice(maxi(0, entries.size() - 14)):
		var color := "#B0BEC5"
		match e.get("kind", ""):
			"order": color = "#4FC3F7"
			"breach", "impact": color = "#EF9A9A"
			"bulkhead": color = "#FFCC80"
			"full": color = "#FF8986"
		log_txt += "[color=%s]t=%6.1f  %s[/color]\n" % [color, e.get("time_s", 0.0), e.get("message", "")]
	log_view.text = log_txt

func _order_text(order: Dictionary) -> String:
	if order.has("SetOpening"):
		var d: Dictionary = order["SetOpening"]
		return "отверстие #%d → %s" % [int(d.get("index", 0)), "открыть" if d.get("open", false) else "закрыть"]
	if order.has("Coupling"):
		var d:Dictionary=order.Coupling
		var pump_no:int=_pump_rows[int(d.index)].number
		return "муфта %d.%d → %s"%[pump_no,d.branch+1,"разрыв" if d.damaged else "хомут"]
	if order.has("SetIntake"):
		var d:Dictionary=order.SetIntake
		var pump_no:int=_pump_rows[int(d.index)].number
		return "приёмник %d.%d → %s"%[pump_no,d.branch+1,"открыть" if d.open else "закрыть"]
	if order.has("SetPump"):
		var d: Dictionary = order["SetPump"]
		return "насос #%d → %s" % [int(d.get("index", 0)), "вкл" if d.get("on", false) else "выкл"]
	if order.has("PanelWork"):
		var work: Dictionary = order.PanelWork
		var tool := "пластырь" if work.patch else "распорку"
		return "%s %s · лист №%d" % ["Установить" if work.install else "Снять", tool, int(work.index) + 1]
	if order.has("PatchBreach"):
		var d: Dictionary = order["PatchBreach"]
		return "пластырь #%d ×%.2f" % [int(d.get("index", 0)), d.get("factor", 1.0)]
	return "приказ"

func _gm_color(gm: float) -> String:
	if gm < 0.0:
		return "#FF8986"
	if gm < 0.15:
		return "#FFAD65"
	if gm < 0.30:
		return "#FFDE80"
	return "#72E5BB"

func _level_color(level: String) -> String:
	match level:
		"red":
			return "#FF8986"
		"orange":
			return "#FFAD65"
		"yellow":
			return "#FFDE80"
		"green":
			return "#72E5BB"
		_:
			return "#85CEFF"

# ---------------- ПАКЕТ 010 (Фаза 5): прочность / обломки / отчёты ----------------

var pause_button: Button

func _toggle_pause() -> void:
	if comparison:
		comparison.toggle()
		return
	skip_ticks=0
	trial_notice.hide()
	var paused := ship.process_mode != Node.PROCESS_MODE_DISABLED
	ship.process_mode = Node.PROCESS_MODE_DISABLED if paused else Node.PROCESS_MODE_INHERIT
	pause_button.text = "Продолжить (P)" if paused else "Пауза (P)"
	_sync_helm_station()
	_update_strength()

func _impact_step() -> void:
	if comparison or skip_ticks>0 or ship.process_mode!=Node.PROCESS_MODE_DISABLED:
		return
	if ship.is_broken() or (slipway and slipway.phase!=Slipway.Phase.AFLOAT):
		return
	ship.advance_ticks(1)
	_steel_state()
	inside.refresh(true)
	wall_skin.refresh()
	_update_hud()

func _build_strength_panel() -> void:
	strength_panel = PanelContainer.new()
	strength_panel.offset_left = 16.0
	_style_panel(strength_panel)
	strength_panel.offset_top = 392.0
	strength_panel.offset_right = 380.0
	strength_panel.anchor_bottom = 1.0
	strength_panel.offset_bottom = -16.0
	$HUD.add_child(strength_panel)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	strength_panel.add_child(scroll)
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(box)
	var actions := HBoxContainer.new()
	box.add_child(actions)
	pause_button = Button.new()
	pause_button.text = "Пауза (P)"
	pause_button.pressed.connect(_toggle_pause)
	actions.add_child(pause_button)
	var restart := Button.new()
	restart.text = "Начать заново"
	restart.pressed.connect(func():
		TrialSession.start_storm=ship.is_storm_trial()
		TrialSession.start_bar=ship.bar_trial_report()!="{}"
		get_tree().reload_current_scene())
	actions.add_child(restart)
	var title := Label.new()
	title.add_theme_color_override("font_color", Color("#95D8ED"))
	title.add_theme_font_size_override("font_size", 14)
	title.text = "ПРОЧНОСТЬ КОРПУСА (F7)"
	box.add_child(title)
	strength_label = RichTextLabel.new()
	strength_label.add_theme_font_size_override("normal_font_size", 14)
	strength_label.add_theme_font_size_override("italics_font_size", 14)
	strength_label.bbcode_enabled = true
	strength_label.fit_content = true
	strength_label.custom_minimum_size = Vector2(310, 72)
	box.add_child(strength_label)
	if skin_steel and not ship.skin_damage().is_empty():
		ice_probe = preload("res://scripts/ice_probe.gd").new()
		box.add_child(ice_probe)
		ice_probe.bottom.text_submitted.connect(ice_probe.strike_bottom.bind(self))
		ice_probe.repeat_hit.pressed.connect(ice_probe.repeat_at_point.bind(ship))
		ice_probe.step_button.pressed.connect(_impact_step)
		ice_probe.refresh(ship,not slipway or slipway.phase == Slipway.Phase.AFLOAT)
		strength_panel.visibility_changed.connect(func():
			if not strength_panel.visible:
				ice_probe.aim.button_pressed=false)
	if fasteners.count > 0 and not ship.rivet_report().is_empty():
		rivet_probe = preload("res://scripts/rivet_probe.gd").new()
		box.add_child(rivet_probe)
		rivet_probe.setup(ship, fasteners)
	var btns := HFlowContainer.new()
	box.add_child(btns)
	var b_plots := Button.new()
	b_plots.text = "Эпюры"
	b_plots.pressed.connect(_open_plots_window)
	btns.add_child(b_plots)
	var b_bb := Button.new()
	b_bb.text = "Чёрный ящик"
	b_bb.pressed.connect(_open_blackbox_window)
	btns.add_child(b_bb)
	var b_export := Button.new()
	b_export.text = "Экспорт Replay"
	b_export.pressed.connect(_export_replay)
	btns.add_child(b_export)
	var b_replay := Button.new()
	b_replay.text = "Проверить Replay (F9)"
	b_replay.pressed.connect(_run_replay_verify)
	btns.add_child(b_replay)
	replay_label = Label.new()
	replay_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	replay_label.custom_minimum_size = Vector2(310, 26)
	replay_label.add_theme_font_size_override("font_size", 14)
	replay_label.text = "Replay · идёт запись"
	box.add_child(replay_label)

func _update_strength() -> void:
	if strength_label == null:
		return
	if ice_probe:
		ice_probe.refresh(ship,not slipway or slipway.phase == Slipway.Phase.AFLOAT)
	var st = JSON.parse_string(ship.structural_report())
	if typeof(st) != TYPE_DICTIONARY:
		strength_label.text = "[i]Прочность не подключена (attach_structure)[/i]"
		return
	var u: float = st.get("max_utilization", 0.0)
	var color := "#72E5BB"
	if u > 1.0:
		color = "#FF8986"
	elif u > 0.75:
		color = "#FFAD65"
	elif u > 0.5:
		color = "#FFDE80"
	var n_crack := 0
	var n_rup := 0
	for d in st.get("damage", []):
		if d == "cracked":
			n_crack += 1
		elif d == "ruptured":
			n_rup += 1
	var txt := "Общий изгиб · нагрузка [color=%s]%.0f%%[/color]\n" % [color, u * 100.0]
	txt += "Критическая станция: x = %.2f м\n" % st.get("critical_x_m", 0.0)
	txt += "В балке корпуса · трещин %d · разрывов %d\n" % [n_crack, n_rup]
	if ship.is_broken():
		txt += "[color=#FF8986]КОРПУС РАЗЛОМЛЕН: %d обломков[/color]\n" % ship.debris_count()
	if fasteners.missing.is_empty() and not skin_form.field.is_empty():
		txt += "Остаточная деформация обшивки"
	elif fasteners.missing.is_empty():
		txt += "[i]%s[/i]" % st.get("explain", "")
	else:
		txt += "[color=#ffc47d]Срезано заклёпок %d из %d[/color]" % [fasteners.missing.size(), fasteners.count]
	if fasteners.count > 0:
		var joints: PackedFloat64Array = ship.rivet_report()
		if rivet_probe:
			rivet_probe.refresh(joints)
			if slipway and slipway.phase != Slipway.Phase.AFLOAT:
				rivet_probe.strike.disabled = true
		var failed := 0
		var critical := -1
		var highest := -1.
		for i in range(0, joints.size(), 4):
			if joints[i+3] >= 0.:
				failed += 1
			elif joints[i+2] > 0. and joints[i+1] / joints[i+2] > highest:
				highest = joints[i+1] / joints[i+2]
				critical = i
		txt += "\nОтказ соединений · %d из %d" % [failed, joints.size()/4]
		if critical >= 0 and highest > 0.0001:
			var key := int(joints[critical])
			txt += "\nМакс. · шп. %d–%d · %s · %.1f / %.1f кН" % [key/11, key/11+1, "ПБ" if key%11 < 5 else "ЛБ", joints[critical+1]/1000., joints[critical+2]/1000.]
	strength_label.text = txt

func _build_debris_nodes() -> void:
	# Разлом (ПАКЕТ 005): целый меш прячем, каждый фрагмент — свой узел с мешем
	# из лофта под-корпуса и трансформом из ядра. Физика фрагментов — в Rust.
	inside.clear_view()
	_debris_built = true
	reactive_water.clear()
	hull.visible = false
	_debris_root = Node3D.new()
	_debris_root.name = "Debris"
	add_child(_debris_root)
	var n: int = ship.debris_count()
	for i in range(n):
		var mi := MeshInstance3D.new()
		mi.mesh = ship.debris_mesh(i, 16)
		mi.material_override = hull.material_override
		_debris_root.add_child(mi)
		_debris_nodes.append(mi)
	_sync_debris()

func _sync_debris() -> void:
	for i in range(_debris_nodes.size()):
		_debris_nodes[i].transform = ship.debris_transform(i)

func _clear_debris() -> void:
	if _debris_root:
		_debris_root.queue_free()
	_debris_root = null
	_debris_nodes.clear()
	_debris_built = false

func _load_weak_demo() -> void:
	# Демо Фазы 5 (F10): ослабленная середина (1 мм, шов 0.3) + концевой груз
	# 2×86.1 т → перегиб → разрыв в слабой зоне → обломки тонут самостоятельно.
	# Груз больше, чем в тестах ядра (0.7·m): мост считает по Simpson, где
	# момент от концевых грузов меньше (защищено phase5_breakup_scenario_simpson).
	var json := FileAccess.get_file_as_string("res://blueprints/barge_weak.json")
	if not ship.load_blueprint(json, 123000.0, 1.5):
		push_warning("Слабый корпус: " + ship.last_error())
		return
	var net_json := FileAccess.get_file_as_string("res://blueprints/barge_flooding.json")
	if not ship.attach_flooding(net_json):
		push_warning("Граф: " + ship.last_error())
	var cargo_json := FileAccess.get_file_as_string("res://blueprints/barge_cargo_end.json")
	if not ship.attach_structure(cargo_json):
		push_warning("Грузы: " + ship.last_error())
	ship.enable_breakup()
	if bar_trial:
		bar_trial.close_profile()
		bar_trial.queue_free()
		bar_trial=null
		_storm_bar=false
	trial_notice.hide()
	inside.clear_view()
	TrialSession.mode = "demo"
	onboard.stop()
	onboard.available = false
	walk_button.disabled = true
	blocks.hide()
	wall_skin.hide()
	wall_skin.sheets.clear()
	wall_skin.replaced_profiles.clear()
	wall_skin.fixed_walls = null
	for layer in wall_skin.get_children():
		layer.queue_free()
	flood_plan.cells.clear()
	flood_plan.panels.clear()
	flood_plan.selected = -1
	TrialSession.blueprint = ""
	_trial_thrust=ship.trial_thrust_limit()
	passing.menu.hide()
	passing.readout.hide()
	passing.update()
	var decks := hull.get_node_or_null("ProfiledDecks")
	if decks:
		decks.hide()
		decks.queue_free()
	var profiles := hull.get_node_or_null("LoftMembers")
	if profiles:
		profiles.hide()
		profiles.queue_free()
	hull.material_override=legacy_hull_skin
	inside.original=legacy_hull_skin
	fasteners.rebuild({}, null, "")
	skin_steel=null
	has_loft_mask=false
	sea_material.set_shader_parameter("loft_frames",0)
	inside.water.set_shader_parameter("loft_frames",0)
	sea_mask.build(PackedVector3Array())
	_sync_sea_mask()
	_sync_ocean()
	hull.mesh = ship.build_mesh(MESH_SAMPLES)
	wake.setup([],hull.get_aabb(),sea_material,hull.global_transform)
	hull.visible = true
	_clear_debris()
	_open_count = -1
	_pump_count = -1
	_build_compartment_rows()
	_update_hud()

func _make_report_window(title_text: String) -> Window:
	if report_window and is_instance_valid(report_window):
		report_window.queue_free()
	report_window = Window.new()
	report_window.visible = false
	report_window.title = title_text
	report_window.size = Vector2i(760, 640)
	report_window.initial_position = Window.WINDOW_INITIAL_POSITION_CENTER_MAIN_WINDOW_SCREEN
	var scroll := ScrollContainer.new()
	scroll.name = "Scroll"
	scroll.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	report_window.add_child(scroll)
	var box := VBoxContainer.new()
	box.name = "Box"
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(box)
	add_child(report_window)
	report_window.close_requested.connect(report_window.queue_free)
	if DisplayServer.get_name() != "headless":
		report_window.popup_centered()
	return report_window

func _plot(x: PackedFloat64Array, y: PackedFloat64Array, p_title: String, unit: String, color: Color) -> Control:
	var p := PlotScript.new()
	p.custom_minimum_size = Vector2(700, 200)
	p.set_data(x, y, p_title, unit, color)
	return p

func _open_plots_window() -> void:
	var win := _make_report_window("Эпюры корпусной балки и кривая GZ")
	var box: VBoxContainer = win.get_node("Scroll/Box")
	var st = JSON.parse_string(ship.structural_report())
	if typeof(st) == TYPE_DICTIONARY:
		var x := PackedFloat64Array(st.get("x_m", []))
		box.add_child(_plot(x, PackedFloat64Array(st.get("moment_knm", [])),
			"Изгибающий момент M(x): + провис / − перегиб", "кН·м", Color("#C41E3A")))
		box.add_child(_plot(x, PackedFloat64Array(st.get("shear_kn", [])),
			"Поперечная сила V(x)", "кН", Color("#1565C0")))
	var gz = JSON.parse_string(ship.gz_curve_report(90.0, 5.0))
	if typeof(gz) == TYPE_DICTIONARY:
		box.add_child(_plot(PackedFloat64Array(gz.get("heel_deg", [])),
			PackedFloat64Array(gz.get("gz_m", [])),
			"Кривая GZ(θ) — плечо остойчивости", "м", Color("#2E7D32")))

func _open_storm_bar_review() -> void:
	if ship.can_process():
		_toggle_pause()
	_open_blackbox_window()

func _storm_bar_overview() -> String:
	var depth: Dictionary=JSON.parse_string(ship.bar_trial_report())
	var impacts: Dictionary=JSON.parse_string(ship.slamming_report())
	var flooding: Dictionary=JSON.parse_string(ship.flooding_report())
	var reached_exit:=int(depth.get("stage",0))==2
	var contacts:=int(depth.get("contacts",0))
	var status: String=flooding.get("hull_status","")
	var outcome: String
	if reached_exit:
		outcome="Бар пройден без касаний." if contacts==0 else "Бар пройден с касаниями грунта."
	elif status in ["critical","broken"]:
		outcome="Бар не пройден. Корпус в критическом состоянии."
	else:
		outcome="Бар ещё не пройден. Это промежуточный разбор."
	var breaches: int=int(impacts.get("breach_count",0))
	var peak=impacts.get("strongest")
	var text:=outcome+"\n"
	text+="Минимум под килем: %.2f м (X %.1f м) · касаний: %d\n" % [
		depth.get("minimum",0.0),depth.get("minimum_x",0.0),contacts]
	text+="Удары днища: %d · пробоины от ударов: %d" % [impacts.get("count",0),breaches]
	if peak is Dictionary:
		text+=" · самый сильный: %.2f м/с при %.1f с" % [peak.closing_m_s,peak.time_s]
	text+="\n"
	var treatable: Array=flooding.get("openings",[]).filter(func(o):
		return o.kind=="breach" and str(o.name).begins_with("Слемминг ·"))
	var patched: int=treatable.filter(func(o): return float(o.patch_factor)<1.0).size()
	var wet: Array=flooding.get("compartments",[]).filter(func(c): return float(c.water_m3)>0.001)
	text+="На момент разбора: %.2f м³ воды в %d отсеках · приток %.1f л/с\n" % [
		flooding.get("total_water_m3",0.0),wet.size(),1000.0*maxf(0.0,float(flooding.get("breach_inflow_m3s",0.0)))]
	text+="Пластырей на таких пробоинах: %d · насосов включено: %d\n" % [patched,flooding.get("pumps_on",0)]
	return text

func _open_blackbox_window() -> void:
	var title := "Штормовой бар — разбор пробы" if _storm_bar else "Почему это произошло? — чёрный ящик"
	var win := _make_report_window(title)
	var box: VBoxContainer = win.get_node("Scroll/Box")
	if _storm_bar:
		var overview:=Label.new()
		overview.name="StormBarOverview"
		overview.text=_storm_bar_overview()
		box.add_child(overview)
	var bb = JSON.parse_string(ship.blackbox_report())
	if typeof(bb) != TYPE_DICTIONARY:
		return
	var chain := RichTextLabel.new()
	chain.bbcode_enabled = false
	chain.fit_content = true
	chain.custom_minimum_size = Vector2(700, 150)
	chain.text = str(bb.get("causal_chain", ""))
	box.add_child(chain)
	var frames: Array = bb.get("frames", [])
	if frames.is_empty():
		return
	var t := PackedFloat64Array()
	var draft := PackedFloat64Array()
	var gm := PackedFloat64Array()
	var water := PackedFloat64Array()
	var util := PackedFloat64Array()
	for fr in frames:
		t.append(fr.get("time_s", 0.0))
		draft.append(fr.get("draft_m", 0.0))
		gm.append(fr.get("gm_fluid_m", 0.0))
		water.append(fr.get("total_water_m3", 0.0))
		util.append(fr.get("max_utilization", 0.0) * 100.0)
	box.add_child(_plot(t, draft, "Осадка(t)", "м", Color("#1565C0")))
	box.add_child(_plot(t, gm, "GM со свободными поверхностями(t)", "м", Color("#2E7D32")))
	box.add_child(_plot(t, water, "Затопленная вода(t)", "м³", Color("#C41E3A")))
	box.add_child(_plot(t, util, "Использование прочности(t)", "%", Color("#EF6C00")))

func _run_replay_verify() -> void:
	# Replay-сверка (ПАКЕТ 004/010): ядро пересобирает мир из рецепта и
	# покадрово сверяет state_hash. Живой мир не затрагивается.
	var v = JSON.parse_string(ship.replay_verify())
	if typeof(v) != TYPE_DICTIONARY:
		replay_label.text = "Replay: нет ответа моста"
		return
	if v.get("ok", false):
		replay_label.text = "Replay: %d тиков совпали ✓" % int(v.get("ticks_compared", 0))
	else:
		var mm = v.get("first_mismatch", null)
		if mm == null:
			replay_label.text = "Replay: ошибка — %s" % str(v.get("error", "?"))
		else:
			replay_label.text = "Replay: расхождение на тике %d" % int(mm)
	print(replay_label.text)


func _confirm_main_menu() -> void:
	if get_node_or_null("ReturnToMenu") != null:
		return
	var dialog := ConfirmationDialog.new()
	dialog.name = "ReturnToMenu"
	dialog.title = "Завершить испытание"
	dialog.dialog_text = "Текущая симуляция будет завершена. Вернуться в меню?"
	dialog.confirmed.connect(func(): get_tree().change_scene_to_file("res://scenes/main_menu.tscn"))
	dialog.confirmed.connect(dialog.queue_free)
	dialog.canceled.connect(dialog.queue_free)
	add_child(dialog)
	dialog.popup_centered()


func _export_replay() -> void:
	var payload: String = ship.replay_log()
	if typeof(JSON.parse_string(payload)) != TYPE_DICTIONARY:
		replay_label.text = "Экспорт: некорректный журнал"
		return
	var dialog := FileDialog.new()
	dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	dialog.access = FileDialog.ACCESS_FILESYSTEM
	dialog.add_filter("*.json", "Replay JSON")
	dialog.current_file = "shipyard-replay.json"
	dialog.file_selected.connect(func(path: String):
		var file := FileAccess.open(path, FileAccess.WRITE)
		if file == null:
			replay_label.text = "Экспорт: " + error_string(FileAccess.get_open_error())
		else:
			file.store_string(payload)
			var result := file.get_error()
			file.close()
			replay_label.text = "Replay сохранён" if result == OK else error_string(result)
		dialog.queue_free())
	dialog.canceled.connect(dialog.queue_free)
	add_child(dialog)
	dialog.popup_centered_ratio(0.7)
