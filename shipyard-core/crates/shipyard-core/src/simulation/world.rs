//! Мир «судно + вода»: плавучесть по сечениям → силы и моменты → 6DOF.
//!
//! Уровень 1 (MVP): гидростатическая плавучесть в мгновенном положении +
//! линейное/квадратичное демпфирование + тяга/руль. Добавленная масса и
//! Фруд–Крылов — уровень 2, панельные методы — уровень 3 (не в MVP).

use super::debris::DebrisField;
use super::resistance::{DragSkin, Resistance};
use super::orders::{Order, OrderRecord, ScheduledOrder};
use super::{
    box_inertia, AddedInertia, FixedClock, HullResistance, InstalledDrive, PassingLoad, PassingMode, PassingTarget, PassingVessel,
    PortTrial, Propeller, PropellerSample, RigidBody6, Rudder, WaveDrag, Windage,
};
use crate::error::{CoreError, Result};
use crate::flooding::{
    compute_impacts, FloodingNetwork, HullStatus, ImpactEvent, ImpactField, ImpactMaterials,
    ImpactRecord, Opening, OpeningKind, Port, ScheduledBreach,
};
use crate::geometry::Hull;
use crate::hydrostatics::{
    solve_float, FloatState, Hydrostatics, IntegrationRule,
    MassProperties, SeaSurface, Vec3, WaterPlane,
};
use crate::structure::{AnalysisReport, BeamModel, DamageKind, PointLoad};
use crate::wave::{Spectrum, WaveField};
use crate::GRAVITY;
use nalgebra::UnitQuaternion;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Damping {
    /// Линейное демпфирование поступательное, Н·с/м (по осям мира).
    pub linear: Vec3,
    /// Квадратичное демпфирование поступательное, Н·с²/м².
    pub quadratic: Vec3,
    /// Линейное демпфирование угловое, Н·м·с/рад (в связанных осях).
    pub angular: Vec3,
}

impl Default for Damping {
    fn default() -> Self {
        Self {
            linear: Vec3::zeros(),
            quadratic: Vec3::zeros(),
            angular: Vec3::zeros(),
        }
    }
}

impl Damping {
    /// Демпфирование по доле от критического для качки (heave), удобно для тестов.
    pub fn heave_fraction(mass: f64, rho: f64, awp: f64, zeta: f64) -> f64 {
        let k = rho * GRAVITY * awp;
        2.0 * zeta * (k * mass).sqrt()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Default, Serialize, Deserialize)]
pub struct Controls {
    /// Тяга, Н. Для винта — задание статической тяги, прежде — фактическая сила.
    pub thrust_n: f64,
    /// Угол руля, рад (+ вправо).
    pub rudder_rad: f64,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct StepReport {
    pub tick: u64,
    pub time: f64,
    pub hydro: Hydrostatics,
    /// Крен, рад (+ правый борт вниз).
    pub heel: f64,
    /// Дифферент, рад (+ нос вниз).
    pub trim: f64,
    /// Осадка на миделе, м.
    pub draft: f64,
    /// Вертикальная сила, Н.
    pub force_z: f64,
}

/// Событие прочности с модельным временем (лента «чёрного ящика», ПАКЕТ 004).
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct StructuralEvent {
    pub time_s: f64,
    pub station_index: usize,
    pub x: f64,
    pub kind: DamageKind,
    /// Достигнутое напряжение, Па.
    pub sigma: f64,
    /// Предел, который был превышен, Па.
    pub limit: f64,
}

/// Состояние корпусной балки, связанной с шагом симуляции (ПАКЕТ 004).
/// Повреждения только нарастают и переживают пересборку нагрузки каждый тик.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct StructureState {
    pub beam: BeamModel,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub joints: Vec<crate::geometry::Joint>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub bare: Vec<crate::structure::StructuralProperties>,
    /// Постоянный план груза (точечные грузы), Н.
    pub cargo: Vec<PointLoad>,
    /// Сухой погонный вес (конструкция + груз), Н/м — масса обломков (ПАКЕТ 005).
    pub dry_weight_per_m: Vec<f64>,
    /// Лента событий прочности (трещины/разрывы) с модельным временем.
    pub log: Vec<StructuralEvent>,
    /// Последний отчёт по прочности (эпюры, напряжения, использование).
    pub last_report: Option<AnalysisReport>,
}

/// Сегмент корпуса после разрыва (ПАКЕТ 004). Кинематическое наследование
/// скорости; полная динамика двух тел — v9 (L2/Rapier).
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct HullSegment {
    pub x_min: f64,
    pub x_max: f64,
    pub mass_kg: f64,
    /// ЦТ сегмента в корабельной СК, м.
    pub cg_ship: [f64; 3],
    /// Унаследованная скорость ЦТ сегмента в мире, м/с.
    pub velocity: [f64; 3],
    /// Унаследованная угловая скорость (та же, что у тела), рад/с.
    pub angular_velocity: [f64; 3],
}

#[derive(Debug, Clone, PartialEq)]
pub struct ShipWorld {
    pub hull: Hull,
    pub mass: MassProperties,
    pub body: RigidBody6,
    pub rho: f64,
    /// Уровень спокойной воды в мире, м.
    pub water_level: f64,
    pub sea: SeaSurface,
    /// Полное волновое поле (Герстнер). Если задано — имеет приоритет над `sea`:
    /// физика берёт η на станциях через `profile_along_hull` в текущий момент времени.
    /// `sea` остаётся упрощением (Calm/Sine) для обратной совместимости.
    pub wave_field: Option<WaveField>,
    pub local_water: Option<crate::wave::local::LocalWater>,
    pub wake_run: Option<Box<super::WakeRun>>,
    pub water_traffic: Option<Box<ShipWorld>>,
    pub damping: Damping,
    hull_resistance: Option<Resistance>,
    pub wave_drag: Option<WaveDrag>,
    pub wave_side: Option<super::WaveSideLoad>,
    pub rudder: Option<Rudder>,
    pub propeller: Option<Propeller>,
    pub installed_drives: Option<Vec<InstalledDrive>>,
    pub steam: Option<super::steam::SteamPlant>,
    pub telegraph: Option<[f64; 3]>,
    pub port_trial: Option<PortTrial>,
    pub cape_moorings: Option<super::CapeMoorings>,
    pub free_quay: Option<super::FreeQuay>,
    pub working_hold: super::WorkingHold,
    pub coastal_land: Option<super::CoastalLand>,
    pub coastal_atlas: Option<super::CoastalLand>,
    pub coastal_depth: Option<super::CoastalDepth>,
    pub strait: Option<super::Strait>,
    pub coastal_current: Option<super::CurrentChart>,
    pub traffic_wake: Option<super::TrafficWake>,
    traffic_radius: f64,
    pub bar_trial: Option<super::BarTrial>,
    pub slam_monitor: Option<super::SlamMonitor>,
    pub slam_loads: Option<super::SlamLoads>,
    pub stern_monitor: Option<super::SlamMonitor>,
    pub stern_loads: Option<super::SlamLoads>,
    pub added_inertia: Option<AddedInertia>,
    pub seakeeping: Option<super::Seakeeping>,
    pub wind_world: Vec3,
    pub windage: Option<Windage>,
    pub passing: Option<PassingVessel>,
    pub controls: Controls,
    pub rule: IntegrationRule,
    pub clock: FixedClock,
    pub last_hydro: Hydrostatics,
    /// Граф затопления (ПАКЕТ 003). `None` — судно без отсеков/повреждений
    /// (обратная совместимость: Фаза 2 не использует затопление).
    pub flooding: Option<FloodingNetwork>,
    /// В старых повторах широкие удары сразу передавались в расчёт пробоя.
    pub plastic_skin: bool,
    /// В старых повторах вмятины не меняли плавучесть и пролёты листов.
    pub coupled_skin: bool,
    /// Влияние деформации обшивки на вместимость трюма в новых рейсах.
    pub skin_storage: bool,
    /// Работа против запертой воды и передача давления на конструкцию.
    pub water_lock: bool,
    pub shell_damage: super::ShellDamage,
    /// Параметры поля осколков для попаданий.
    pub impact_field: ImpactField,
    /// Материалы обшивки/переборок для расчёта пробоя.
    pub impact_materials: ImpactMaterials,
    /// Очередь отложенных пробоев (осколки летят до переборок конечное время).
    pub pending_impacts: Vec<ScheduledBreach>,
    /// Текущее состояние корпуса после повреждений.
    pub hull_status: HullStatus,
    /// Корпусная балка, связанная с шагом (ПАКЕТ 004). `None` — без расчёта
    /// прочности (обратная совместимость: Фаза 2 не считает прочность).
    pub structure: Option<StructureState>,
    /// Обломки после разлома (ПАКЕТ 005). `Some` — корпус разделился, `step()`
    /// шагает только фрагменты; целый корпус заморожен.
    pub debris: Option<DebrisField>,
    /// Разрешить разделение на обломки при разрыве (ПАКЕТ 005). По умолчанию выкл.
    pub breakup_enabled: bool,
    /// Очередь отложенных приказов damage-control (ПАКЕТ 007).
    pub pending_orders: Vec<ScheduledOrder>,
    /// Журнал исполненных приказов damage-control (ПАКЕТ 007).
    pub order_log: Vec<OrderRecord>,
}

impl ShipWorld {
    /// Мир с судном, поставленным в равновесие (осадка/крен/дифферент по физике).
    pub fn at_equilibrium(
        hull: Hull,
        mass: MassProperties,
        rho: f64,
        dt: f64,
        rule: IntegrationRule,
    ) -> Result<Self> {
        let st = solve_float(&hull, &mass, rho, rule)?;
        Ok(Self::from_float_state(hull, mass, rho, dt, rule, st))
    }

    pub fn from_float_state(
        hull: Hull,
        mass: MassProperties,
        rho: f64,
        dt: f64,
        rule: IntegrationRule,
        st: FloatState,
    ) -> Self {
        let mut inertia = box_inertia(mass.mass, hull.length(), hull.breadth(), hull.depth());
        if let Some(w) = &hull.workbench {
            let parallel =
                |r: Vec3, m: f64| (Vec3::repeat(r.norm_squared()) - r.component_mul(&r)) * m;
            let mut base_mass = mass.mass;
            let mut base_moment = mass.cg() * mass.mass;
            let beams = hull.deck_beams().unwrap_or_default();
            for b in &w.blocks {
                if let Some(q) = beams.get(&b.id) {
                    let center = Vec3::from(q.center);
                    base_mass -= q.mass;
                    base_moment -= center * q.mass;
                    inertia += Vec3::from(q.inertia) + parallel(center - mass.cg(), q.mass)
                        - box_inertia(q.mass, hull.length(), hull.breadth(), hull.depth());
                    continue;
                }
                let [x, y, z] = b.dimensions();
                let m = b.mass();
                let center = Vec3::from(b.load_center());
                base_mass -= m;
                base_moment -= center * m;
                let local = match b.profile() {
                    Ok(Some(p)) if b.tip != [0; 2] => {
                        let dx = f64::from(b.tip[0]) * 0.01;
                        let dy = f64::from(b.tip[1]) * 0.01;
                        let mut local = Vec3::from(p.inertia(m));
                        local.x -= m * dx * dx / 12.;
                        local.y -= m * dy * dy / 12.;
                        local.z += m * (dx * dx + dy * dy) / 12.;
                        local
                    }
                    Ok(Some(p)) => Vec3::from(p.inertia(m)),
                    _ => b.plant_load().map_or_else(|| box_inertia(m, x, y, z), |p| p.inertia),
                };
                inertia += local + parallel(center - mass.cg(), m)
                    - box_inertia(m, hull.length(), hull.breadth(), hull.depth());
            }
            for span in w.span_boxes().unwrap_or_default() {
                let center = Vec3::from(span.center);
                base_mass -= span.mass;
                base_moment -= center * span.mass;
                inertia += Vec3::from(span.inertia()) + parallel(center - mass.cg(), span.mass)
                    - box_inertia(span.mass, hull.length(), hull.breadth(), hull.depth());
            }
            if base_mass > 0. && !hull.block_hull {
                inertia += parallel(base_moment / base_mass - mass.cg(), base_mass);
            }
        }
        let mut body = RigidBody6::new(mass.mass, inertia);
        // R = Rx(−крен)·Ry(дифферент) — конвенция ADR-0001.
        let qx = UnitQuaternion::from_axis_angle(&Vec3::x_axis(), -st.heel);
        let qy = UnitQuaternion::from_axis_angle(&Vec3::y_axis(), st.trim);
        body.orientation = qx * qy;
        // Начало корабельной СК ставим так, чтобы ватерлиния была на water_level = 0.
        let origin = Vec3::new(0.0, 0.0, -st.sinkage);
        body.position = origin + body.orientation.transform_vector(&mass.cg());
        let mut w = Self {
            hull,
            mass,
            body,
            rho,
            water_level: 0.0,
            sea: SeaSurface::Calm,
            wave_field: None,
            local_water: None,
            wake_run: None,
            water_traffic: None,
            damping: Damping::default(),
            hull_resistance: None,
            wave_drag: None,
            wave_side: None,
            rudder: None,
            propeller: None,
            installed_drives: None,
            steam: None,
            telegraph: None,
            port_trial: None,
            cape_moorings: None,
            free_quay: None,
            working_hold: super::WorkingHold::default(),
            coastal_land: None,
            coastal_atlas: None,
            coastal_depth: None,
            strait: None,
            coastal_current: None,
            traffic_wake: None,
            traffic_radius: 0.0,
            bar_trial: None,
            slam_monitor: None,
            slam_loads: None,
            stern_monitor: None,
            stern_loads: None,
            added_inertia: None,
            seakeeping: None,
            wind_world: Vec3::zeros(),
            windage: None,
            passing: None,
            controls: Controls::default(),
            rule,
            clock: FixedClock::new(dt),
            last_hydro: st.hydro,
            flooding: None,
            plastic_skin: true,
            coupled_skin: true,
            skin_storage: true,
            water_lock: true,
            shell_damage: super::ShellDamage::default(),
            impact_field: ImpactField::default(),
            impact_materials: ImpactMaterials::default(),
            pending_impacts: Vec::new(),
            hull_status: HullStatus::Intact,
            structure: None,
            debris: None,
            breakup_enabled: false,
            pending_orders: Vec::new(),
            order_log: Vec::new(),
        };
        w.last_hydro = w.hydrostatics_now();
        w
    }

    /// Подключить граф затопления и материалы повреждений (ПАКЕТ 003).
    /// Уровень моря в графе синхронизируется с текущей осадкой.
    pub fn with_flooding(mut self, mut net: FloodingNetwork, materials: ImpactMaterials) -> Self {
        net.sea_level = self.draft();
        self.flooding = Some(net);
        self.impact_materials = materials;
        self
    }

    /// Подключить корпусную балку (ПАКЕТ 004). `cargo` — план точечных грузов, Н.
    /// Эпюры обновляются каждый тик по ватерлинии и весу; сухой набор
    /// неизменен в пределах рейса, повреждения накапливаются.
    pub fn with_structure(mut self, cargo: Vec<PointLoad>) -> Result<Self> {
        if self.working_hold.manifest.is_some() {
            return Err(CoreError::Invalid("сначала разгрузите трюм"));
        }
        let plane = self.plane_now();
        let xs = self.hull.stations();
        let elevations = self
            .sea_profile_now()
            .unwrap_or_else(|| xs.iter().map(|&x| self.sea.elevation(x)).collect());
        let beam = BeamModel::from_hull_profile(
            &self.hull,
            &plane,
            &elevations,
            &cargo,
            self.rho,
            self.rule,
        )?;
        let dry_weight_per_m = beam.stations.iter().map(|s| s.weight_per_m).collect();
        let mut joints = self.hull.rivet_layout()?;
        for joint in &mut joints {
            joint.prepare_grips(&self.hull);
        }
        let bare = if joints.is_empty() {
            Vec::new()
        } else {
            let mut hull = self.hull.clone();
            hull.rivets.clear();
            BeamModel::from_hull_profile(&hull, &plane, &elevations, &cargo, self.rho, self.rule)?
                .stations
                .into_iter()
                .map(|s| s.structural)
                .collect()
        };
        self.structure = Some(StructureState {
            joints,
            bare,
            beam,
            cargo,
            dry_weight_per_m,
            log: Vec::new(),
            last_report: None,
        });
        Ok(self)
    }

    /// Разрешить разделение корпуса на обломки при разрыве сечения (ПАКЕТ 005).
    pub fn with_breakup(mut self) -> Self {
        self.breakup_enabled = true;
        self
    }

    /// Мир с заданным состоянием тела (без перерешения равновесия) — для обломков
    /// (ПАКЕТ 005): позиция/ориентация/скорости наследуются от родителя.
    pub fn from_body_state(
        hull: Hull,
        mass: MassProperties,
        rho: f64,
        dt: f64,
        rule: IntegrationRule,
        body: RigidBody6,
    ) -> Self {
        let mut w = Self {
            hull,
            mass,
            body,
            rho,
            water_level: 0.0,
            sea: SeaSurface::Calm,
            wave_field: None,
            local_water: None,
            wake_run: None,
            water_traffic: None,
            damping: Damping::default(),
            hull_resistance: None,
            wave_drag: None,
            wave_side: None,
            rudder: None,
            propeller: None,
            installed_drives: None,
            steam: None,
            telegraph: None,
            port_trial: None,
            cape_moorings: None,
            free_quay: None,
            working_hold: super::WorkingHold::default(),
            coastal_land: None,
            coastal_atlas: None,
            coastal_depth: None,
            strait: None,
            coastal_current: None,
            traffic_wake: None,
            traffic_radius: 0.0,
            bar_trial: None,
            slam_monitor: None,
            slam_loads: None,
            stern_monitor: None,
            stern_loads: None,
            added_inertia: None,
            seakeeping: None,
            wind_world: Vec3::zeros(),
            windage: None,
            passing: None,
            controls: Controls::default(),
            rule,
            clock: FixedClock::new(dt),
            last_hydro: Hydrostatics::default(),
            flooding: None,
            plastic_skin: true,
            coupled_skin: true,
            skin_storage: true,
            water_lock: true,
            shell_damage: super::ShellDamage::default(),
            impact_field: ImpactField::default(),
            impact_materials: ImpactMaterials::default(),
            pending_impacts: Vec::new(),
            hull_status: HullStatus::Intact,
            structure: None,
            debris: None,
            breakup_enabled: false,
            pending_orders: Vec::new(),
            order_log: Vec::new(),
        };
        w.last_hydro = w.hydrostatics_now();
        w
    }

    /// Шаг прочности (ПАКЕТ 004): пересобрать нагрузку балки по текущему состоянию,
    /// посчитать эпюры/напряжения, накопить повреждения, записать события.
    /// Разрыв сечения открывает пробоину по линии разрыва (если есть граф затопления).
    /// Вызывается из `step()` после `tick_damage`.
    pub fn tick_structure(&mut self) {
        if self.structure.is_none() {
            return;
        }
        let Ok(sections) = self.current_sections() else {
            return;
        };
        // Груз = постоянный план + вес затопленной воды в отсеках.
        let mut loads = self.structure.as_ref().unwrap().cargo.clone();
        if let Some(net) = &self.flooding {
            for (i, c) in net.compartments.iter().enumerate() {
                if c.water > 0.0 {
                    loads.push(PointLoad::from_mass(
                        net.surface(i).centroid.x,
                        c.water * net.rho,
                    ));
                }
            }
        }
        let state = self.structure.as_ref().unwrap();
        let mut beam = if loads.len() == state.cargo.len() {
            // На сухом судне сечения набора и его вес не меняются. Пересчёт
            // связей сотен деталей на каждом тике нужен только при загрузке,
            // а не при смене ватерлинии. После откачки возвращаем сухие веса.
            let mut beam = state.beam.clone();
            let buoyancy = crate::hydrostatics::buoyancy_per_meter(&sections, self.rho);
            for ((station, weight), buoy) in beam
                .stations
                .iter_mut()
                .zip(&state.dry_weight_per_m)
                .zip(buoyancy)
            {
                station.weight_per_m = *weight;
                station.buoyancy_per_m = buoy;
            }
            beam
        } else {
            // С водой сохраняем прежний расчёт, включая порядок сложения.
            match BeamModel::with_joints(
                &self.hull, &sections, &loads, self.rho, self.rule, &state.joints,
            ) {
                Ok(beam) => beam,
                Err(_) => return,
            }
        };
        let t = self.clock.time();
        self.reduce_beam(&mut beam.stations);
        self.shell_damage.weaken(&self.hull, &mut beam.stations);
        let mut new_ruptures: Vec<f64> = Vec::new();
        let mut holes = Vec::new();
        {
            let st = self.structure.as_mut().unwrap();
            // Повреждения переживают пересборку нагрузки.
            for (new, old) in beam.stations.iter_mut().zip(&st.beam.stations) {
                new.damage = old.damage;
            }
            let report =
                match beam.analyze_joints(self.rule, &st.bare, &mut st.joints, t, self.clock.dt, &mut holes) {
                    Ok(r) => r,
                    Err(_) => return,
                };
            beam.apply_damage(&report);
            for e in &report.events {
                st.log.push(StructuralEvent {
                    time_s: t,
                    station_index: e.station_index,
                    x: e.x,
                    kind: e.kind,
                    sigma: e.sigma,
                    limit: e.limit,
                });
                if e.kind == DamageKind::Rupture {
                    new_ruptures.push(e.x);
                }
            }
            st.beam = beam;
            st.last_report = Some(report);
        }
        if let Some(net) = self.flooding.as_mut() {
            for (p, area) in holes {
                if let Some(cell) = super::joints::nearest(net, p) {
                    let k = net.breach(cell, area, p[2]);
                    net.openings[k].xy = Some([p[0], p[1]]);
                    net.openings[k].name = format!("Срез заклёпки x={:.2}", p[0]);
                }
            }
        }
        if let (Some(st), Some(net)) = (&mut self.structure, &mut self.flooding) {
            super::slits::release(&mut st.joints, net);
        }
        // Разрыв → обломки (ПАКЕТ 005, если разрешено) или пробоина по линии разрыва (004).
        if !new_ruptures.is_empty() && self.debris.is_none() {
            if self.breakup_enabled {
                if let Ok(field) = DebrisField::from_world(self, &new_ruptures) {
                    self.debris = Some(field);
                    self.hull_status = HullStatus::Broken;
                }
            } else if let Some(net) = self.flooding.as_mut() {
                for x in &new_ruptures {
                    if let Some(ci) = net.compartments.iter().position(|c| c.contains_x(*x)) {
                        let c = &net.compartments[ci];
                        let submerged_h = (net.sea_level - c.base_z).clamp(0.0, c.height);
                        let area = c.breadth * submerged_h;
                        if area > 1e-9 {
                            net.add_opening(
                                Opening::new(
                                    format!("Разрыв корпуса x={:.1}", x),
                                    Port::Sea,
                                    Port::Compartment(ci),
                                    area,
                                    c.base_z,
                                    OpeningKind::Breach,
                                )
                                .with_cd(0.7),
                            );
                        }
                    }
                }
                self.update_hull_status();
            }
        }
    }

    /// Кинематический отчёт о разделении корпуса (ПАКЕТ 004). При разрыве сечения
    /// корпус делится на сегменты; каждый наследует скорость тела в своём ЦТ:
    /// `v_seg = v + ω × (r_seg − r_ЦТ)`. Полная двухтельная динамика — v9 (L2/Rapier).
    pub fn breakup_segments(&self) -> Vec<HullSegment> {
        let st = match &self.structure {
            Some(s) => s,
            None => return Vec::new(),
        };
        let mut cuts = st.beam.rupture_stations();
        if cuts.is_empty() {
            return Vec::new();
        }
        cuts.sort_by(|a, b| a.total_cmp(b));
        cuts.dedup();
        let xs: Vec<f64> = st.beam.stations.iter().map(|s| s.x).collect();
        let w: Vec<f64> = st.beam.stations.iter().map(|s| s.weight_per_m).collect();
        let x_min = xs[0];
        let x_max = xs[xs.len() - 1];
        let mut bounds = vec![x_min];
        bounds.extend(cuts.iter().copied());
        bounds.push(x_max);
        let mut segments = Vec::new();
        for win in bounds.windows(2) {
            let (a, b) = (win[0], win[1]);
            if b - a < 1e-9 {
                continue;
            }
            // Масса и продольный ЦТ сегмента по погонному весу (трапеции на станциях).
            let mut mass = 0.0;
            let mut mx = 0.0;
            for i in 0..xs.len() - 1 {
                let (x0, x1) = (xs[i], xs[i + 1]);
                let lo = x0.max(a);
                let hi = x1.min(b);
                if hi <= lo {
                    continue;
                }
                // Линейная интерполяция погонного веса на подрезанном интервале.
                let f0 = (lo - x0) / (x1 - x0);
                let f1 = (hi - x0) / (x1 - x0);
                let w0 = w[i] + (w[i + 1] - w[i]) * f0;
                let w1 = w[i] + (w[i + 1] - w[i]) * f1;
                let dm = 0.5 * (w0 + w1) * (hi - lo) / GRAVITY;
                let cx = 0.5 * (lo + hi);
                mass += dm;
                mx += dm * cx;
            }
            if mass <= 1e-9 {
                continue;
            }
            let cx = mx / mass;
            let cg_ship = Vec3::new(cx, 0.0, self.mass.kg);
            let cg_world = self.origin_world() + self.body.orientation.transform_vector(&cg_ship);
            let r = cg_world - self.body.position;
            let velocity = self.body.velocity + self.body.angular_velocity.cross(&r);
            segments.push(HullSegment {
                x_min: a,
                x_max: b,
                mass_kg: mass,
                cg_ship: [cx, 0.0, self.mass.kg],
                velocity: [velocity.x, velocity.y, velocity.z],
                angular_velocity: [
                    self.body.angular_velocity.x,
                    self.body.angular_velocity.y,
                    self.body.angular_velocity.z,
                ],
            });
        }
        segments
    }

    /// Поставить событие удара в очередь: пробоины появятся в своём модельном времени.
    /// Возвращает рассчитанные последствия (последовательность пробоев, статус, предупреждения).
    pub fn queue_impact(&mut self, event: ImpactEvent) -> Option<crate::flooding::ImpactOutcome> {
        // После разлома удары по обломкам не поддерживаются (ADR-0009, будущее).
        if self.debris.is_some() {
            return None;
        }
        let net = self.flooding.as_ref()?;
        let mut event = event;
        let mut materials = self.impact_materials.clone();
        let on_joint = self
            .structure
            .as_mut()
            .and_then(|st| super::joints::shield(&mut st.joints, &mut event, &mut materials));
        let plate = self.plastic_skin && self.shell_damage.absorb(
            &self.hull, &mut event, &mut materials, self.impact_materials.hull_thickness_m,
            (self.water_lock && self.skin_storage && self.coupled_skin).then_some((net,self.clock.dt)),
        );
        let outcome = if on_joint.is_some() || plate {
            crate::flooding::compute_local_impact(
                net,
                &event,
                &self.impact_field,
                &materials,
                super::joints::nearest(net, event.position.into()),
            )
        } else {
            compute_impacts(net, &event, &self.impact_field, &materials)
        };
        // Область повреждения ограничена радиусом основной пробоины.
        // У отложенного попадания муфта разрушается только в момент удара.
        if let Some(hit) = outcome.breaches.iter().find(|b| b.primary) {
            if let Some(grips) = on_joint.and_then(|i| self.structure.as_mut()?.joints[i].grips.as_mut()) {
                grips.holes.push((event.position.into(), hit.radius_m, hit.time_s));
            }
            for (index, pump) in net.pumps.iter().enumerate() {
                for (branch, intake) in pump.intakes.iter().enumerate() {
                    if (Vec3::from(intake.joint) - event.position).norm() <= hit.radius_m {
                        self.pending_orders.push(ScheduledOrder {
                            time_s: hit.time_s,
                            order: Order::Coupling { index, branch, damaged: true },
                        });
                    }
                }
            }
            self.pending_orders.sort_by(|a,b| a.time_s.total_cmp(&b.time_s));
        }
        // Главная пробоина (t = timestamp) и осколки попадают в очередь.
        self.pending_impacts
            .extend(outcome.breaches.iter().copied());
        self.pending_impacts
            .sort_by(|a, b| a.time_s.total_cmp(&b.time_s));
        self.hull_status = outcome.hull_status;
        Some(outcome)
    }

    /// Поставить приказ damage-control на исполнение через `delay_s` секунд модельного
    /// времени (ПАКЕТ 007). Возвращает время исполнения. Ошибки: нет графа затопления,
    /// индекс вне диапазона, задержка < 0, корпус разломлен.
    pub fn queue_order(&mut self, order: Order, delay_s: f64) -> Result<f64> {
        if self.debris.is_some() {
            return Err(CoreError::Invalid(
                "корпус разломлен: приказы не принимаются",
            ));
        }
        let net = self
            .flooding
            .as_ref()
            .ok_or(CoreError::Invalid("нет графа затопления для приказов"))?;
        if !(delay_s >= 0.0) {
            return Err(CoreError::Invalid("задержка приказа должна быть >= 0"));
        }
        match order {
            Order::SetOpening { index, .. } => {
                if net.openings.get(index).is_some_and(|o| {
                    matches!(o.kind, OpeningKind::Gunwale | OpeningKind::Passage)
                        || (o.kind == OpeningKind::Window && (!o.operable || o.shattered))
                }) {
                    return Err(CoreError::Invalid("у проёма нет управляемой створки"));
                }
                if index >= net.openings.len() {
                    return Err(CoreError::Invalid("индекс приказа вне диапазона графа"));
                }
            }
            Order::SetIntake { index, branch, .. } | Order::Coupling { index, branch, .. } => {
                let t = net.pumps.get(index).and_then(|p| p.intakes.get(branch))
                    .ok_or(CoreError::Invalid("нет такого приёмника осушения"))?;
                let repairing = self.pending_orders.iter().any(|o| matches!(o.order,
                    Order::Coupling { index:i, branch:j, damaged:false } if (i,j)==(index,branch)));
                if repairing {
                    return Err(CoreError::Invalid("экипаж устанавливает хомут на этой ветви"));
                }
                if let Order::Coupling { damaged, .. } = order {
                    if damaged == t.damaged {
                        return Err(CoreError::Invalid("муфта уже в этом состоянии"));
                    }
                    if !damaged && (t.open || self.pending_orders.iter().any(|o| matches!(o.order,
                        Order::SetIntake { index:i, branch:j, open:true } if (i,j)==(index,branch)))) {
                        return Err(CoreError::Invalid("для ремонта перекройте клапан ветви"));
                    }
                }
            }
            Order::SetPump { index, .. } => {
                if index >= net.pumps.len() {
                    return Err(CoreError::Invalid("индекс приказа вне диапазона графа"));
                }
            }
            Order::PanelWork {
                index,
                patch,
                install,
            } => {
                net.check_work(index, patch, install)?;
                if self.pending_orders.iter().any(|o| {
                    matches!(o.order,
                    Order::PanelWork { index: i, patch: p, .. } if (i, p) == (index, patch))
                }) {
                    return Err(CoreError::Invalid("работы на шве уже назначены"));
                }
            }
            Order::PatchBreach { index, factor } => {
                let o = net
                    .openings
                    .get(index)
                    .ok_or(CoreError::Invalid("индекс приказа вне диапазона графа"))?;
                if o.kind != OpeningKind::Breach {
                    return Err(CoreError::Invalid("пластырь ставится только на пробоину"));
                }
                // contains использует те же >=/<=, поэтому NaN тоже отвергается.
                if !(0.0..=1.0).contains(&factor) {
                    return Err(CoreError::Invalid("фактор пластыря должен быть в [0, 1]"));
                }
            }
        }
        let time_s = self.clock.time() + delay_s;
        self.pending_orders.push(ScheduledOrder { time_s, order });
        self.pending_orders
            .sort_by(|a, b| a.time_s.total_cmp(&b.time_s));
        Ok(time_s)
    }

    /// Исполнить приказы, чьё время пришло (ПАКЕТ 007). Вызывается из `step()` до
    /// `tick_damage`, чтобы закрытая дверь/включённый насос влияли на шаг затопления
    /// того же тика. Порядок детерминирован (очередь отсортирована по времени).
    fn tick_orders(&mut self) {
        if self.pending_orders.is_empty() {
            return;
        }
        let t = self.clock.time();
        let mut due: Vec<ScheduledOrder> = Vec::new();
        self.pending_orders.retain(|o| {
            if o.time_s <= t + 1e-12 {
                due.push(*o);
                false
            } else {
                true
            }
        });
        if let Some(net) = self.flooding.as_mut() {
            for o in &due {
                if let Some(message) = o.order.apply(net) {
                    self.order_log.push(OrderRecord {
                        time_s: t,
                        order: o.order,
                        message,
                    });
                }
            }
        }
    }

    /// Сила и момент от веса затопленной воды (ПАКЕТ 003). Вода — добавленный вес
    /// в отсеках: тянет судно вниз и создаёт момент относительно ЦТ.
    fn flood_water_force_torque(&self) -> (Vec3, Vec3) {
        let net = match &self.flooding {
            Some(n) => n,
            None => return (Vec3::zeros(), Vec3::zeros()),
        };
        let mut mass = 0.0;
        let mut moment = Vec3::zeros();
        for (i, c) in net.compartments.iter().enumerate() {
            let wm = c.water * net.rho;
            if wm <= 0.0 {
                continue;
            }
            let centroid = net.surface(i).centroid;
            mass += wm;
            moment += centroid * wm;
        }
        for (p, volume) in net.falling_water() {
            let wm = volume * net.rho;
            mass += wm;
            moment += p * wm;
        }
        if mass <= 1e-9 {
            return (Vec3::zeros(), Vec3::zeros());
        }
        let centroid_ship = moment / mass;
        let centroid_world =
            self.origin_world() + self.body.orientation.transform_vector(&centroid_ship);
        let force = Vec3::new(0.0, 0.0, -mass * GRAVITY);
        let torque = (centroid_world - self.body.position).cross(&force);
        (force, torque)
    }

    /// Мгновенная масса корпуса с водой для отчётов об остойчивости.
    pub fn loaded_mass(&self) -> MassProperties {
        let Some(n) = self.flooding.as_ref().filter(|n| n.spatial) else {
            return self.mass;
        };
        let Some(center) = n.water_center() else {
            return self.mass;
        };
        let water = n.rho * n.total_water();
        let mass = self.mass.mass + water;
        let cg = (self.mass.cg() * self.mass.mass + center * water) / mass;
        MassProperties {
            mass,
            lcg: cg.x,
            tcg: cg.y,
            kg: cg.z,
        }
    }

    /// На один шаг фиксируем воду в найденных центрах и переносим уравнения
    /// к общему ЦТ. Положение сухого корпуса остаётся опорой между шагами.
    fn integrate_loaded(&mut self, dt: f64, force: Vec3, torque: Vec3, displaced: f64) {
        let added = self.added_inertia.filter(|_| displaced > 1e-8);
        let Some(net) = self
            .flooding
            .as_ref()
            .filter(|n| n.spatial && n.total_water() > 0.)
        else {
            let (f, m) = added.map_or((force, torque), |a| {
                a.equivalent_wrench(&self.body, self.mass.cg().x, force, torque)
            });
            let (f, m) = self.seakeeping.map_or((f, m), |water| {
                water.equivalent_wrench(&self.body, self.mass.cg(), displaced, dt, f, m)
            });
            self.body.integrate(dt, f, m);
            return;
        };
        let dry = self.mass.cg();
        let total = self.body.mass + net.total_water() * net.rho;
        let mut offset = Vec3::zeros();
        for (i, c) in net.compartments.iter().enumerate() {
            offset += (net.surface(i).centroid - dry) * (c.water * net.rho / total);
        }
        for (p, volume) in net.falling_water() {
            offset += (p - dry) * (volume * net.rho / total);
        }
        let parallel = |r: Vec3, m: f64| (Vec3::repeat(r.norm_squared()) - r.component_mul(&r)) * m;
        let mut loaded = self.body;
        loaded.mass = total;
        loaded.inertia_body += parallel(offset, self.body.mass);
        for (i, c) in net.compartments.iter().enumerate() {
            if c.water > 0. {
                if net.distributed_inertia {
                    if let Some(inertia) = net.floor_inertia_at(i, dry + offset) {
                        loaded.inertia_body += inertia;
                        continue;
                    }
                }
                let m = c.water * net.rho;
                loaded.inertia_body += parallel(net.surface(i).centroid - dry - offset, m)
                    + box_inertia(m, c.length, c.breadth, c.water / c.plan_area());
            }
        }
        for (p, volume) in net.falling_water() {
            loaded.inertia_body += parallel(p - dry - offset, volume * net.rho);
        }
        let arm = loaded.orientation.transform_vector(&offset);
        loaded.position += arm;
        loaded.velocity += loaded.angular_velocity.cross(&arm);
        let total_torque = torque - arm.cross(&force);
        let (f, m) = added.map_or((force, total_torque), |a| {
            a.equivalent_wrench(&loaded, dry.x + offset.x, force, total_torque)
        });
        let (f, m) = self.seakeeping.map_or((f, m), |water| {
            water.equivalent_wrench(&loaded, dry + offset, displaced, dt, f, m)
        });
        loaded.integrate(dt, f, m);
        let arm = loaded.orientation.transform_vector(&offset);
        self.body.position = loaded.position - arm;
        self.body.velocity = loaded.velocity - loaded.angular_velocity.cross(&arm);
        self.body.orientation = loaded.orientation;
        self.body.angular_velocity = loaded.angular_velocity;
    }

    /// Шаг повреждений (ПАКЕТ 003): обработка очереди пробоев в модельном времени,
    /// шаг графа затопления, обновление состояния корпуса. Вызывается из `step()`.
    pub fn tick_damage(&mut self, dt: f64) {
        // После разлома граф целого корпуса заморожен — вода живёт во фрагментах.
        if self.debris.is_some() {
            return;
        }
        let t = self.clock.time();
        if self.flooding.is_none() {
            return;
        }
        if let Some(net) = &mut self.flooding {
            if self.shell_damage.apply(t, net) && self.coupled_skin {
                self.shell_damage.swept = super::dent_volume::Swept::build(&self.hull, &self.shell_damage);
                self.shell_damage.rebuild_supports(&self.hull, net);
                if self.skin_storage {
                    net.displace_shell(self.shell_damage.swept.strips());
                }
            }
        }
        // 1. Отложенные пробоины, чьё время пришло.
        let mut opened: Vec<ScheduledBreach> = Vec::new();
        self.pending_impacts.retain(|b| {
            if b.time_s <= t + 1e-12 {
                opened.push(*b);
                false
            } else {
                true
            }
        });
        // Уровень моря в корабельной СК = текущая осадка (судно тонет — ватерлиния растёт).
        let draft = self.draft();
        let origin = self.origin_world();
        let traffic = self.near_traffic_wake();
        if let Some(net) = self.flooding.as_mut() {
            for b in &opened {
                // Повторный удар в тот же центр расширяет существующую
                // пробоину. Старые записи сохраняют прежнее число проёмов.
                let repeated = if b.primary && b.xy.is_some() && (!self.shell_damage.dents.is_empty()
                    || self.structure.as_ref().is_some_and(|st| st.joints.iter().any(|j| j.grips.is_some()))) {
                    net.openings.iter_mut().find(|o| o.kind == OpeningKind::Breach
                        && o.slit_length == 0. && o.area > 0. && o.xy == b.xy
                        && (o.z-b.z).abs() < 1e-6 && o.b == Port::Compartment(b.compartment))
                } else {
                    None
                };
                if let Some(o) = repeated {
                    o.area = o.area.max(b.area_m2);
                    o.patch_factor = 1.;
                } else {
                    let opening = net.add_opening(
                        Opening::new(
                            format!("Пробоина (удар t={:.2})", b.time_s),
                            Port::Sea,
                            Port::Compartment(b.compartment),
                            b.area_m2,
                            b.z,
                            OpeningKind::Breach,
                        )
                        .with_cd(0.7),
                    );
                    net.openings[opening].xy = b.xy;
                }
                net.impact_log.push(ImpactRecord {
                    time_s: b.time_s,
                    compartment: b.compartment,
                    compartment_name: net.compartments[b.compartment].name.clone(),
                    radius_m: b.radius_m,
                    area_m2: b.area_m2,
                    primary: b.primary,
                });
            }
            if opened.iter().any(|b| b.xy.is_some()) {
                if let Some(st) = &mut self.structure {
                    super::slits::retrim(&mut st.joints, net);
                }
            }
            // 2. Синхронизация уровня моря с осадкой.
            net.sea_level = draft;
            let wave = |p: Vec3| {
                let pos = origin + self.body.orientation.transform_vector(&p);
                // В старых повторах статический профиль задан в координатах корпуса.
                let x = if self.local_water.is_none() && self.wave_field.is_none() { p.x } else { pos.x };
                let base = super::water::surface(&self.sea, self.wave_field.as_ref(),
                    self.local_water.as_ref(), x, pos.y, t);
                if let Some(route) = traffic {
                    base + route.height(pos.x, pos.y, t)
                } else {
                    base
                }
            };
            if net.spatial {
                net.sample_sea(self.body.up_in_body(), wave);
            }
            if self.water_lock {
                net.prepare_lock(dt);
            }
            let torn = self.shell_damage.load_plates(net, dt, wave);
            if let Some(st) = &mut self.structure {
                if torn {
                    super::slits::retrim(&mut st.joints, net);
                }
                super::slits::pressure(&mut st.joints, net);
                if self.water_lock && net.lock_report().1 > 0. {
                    super::slits::lock_load(&mut st.joints, net);
                }
            }
            // 3. Резерв пара по текущему давлению. Списываем только фактическую откачку.
            if let Some(plant) = &mut self.steam {
                plant.supply_bilges(net, dt);
            }
            net.step(dt);
            if let Some(plant) = &mut self.steam {
                plant.charge_bilges(net, dt);
            }
        }
        // 4. Состояние корпуса: число пробитых отсеков + запас плавучести.
        self.update_hull_status();
    }

    /// Обновить `hull_status` по числу пробитых отсеков и запасу плавучести.
    fn update_hull_status(&mut self) {
        let net = match &self.flooding {
            Some(n) => n,
            None => {
                self.hull_status = HullStatus::Intact;
                return;
            }
        };
        let n_breached = net
            .openings
            .iter()
            .filter(|o| o.kind == OpeningKind::Breach && o.open)
            .map(|o| match o.b {
                Port::Compartment(i) => i,
                _ => match o.a {
                    Port::Compartment(i) => i,
                    _ => usize::MAX,
                },
            })
            .filter(|i| *i != usize::MAX)
            .collect::<std::collections::BTreeSet<_>>()
            .len();
        let total = self.hull.enclosed_volume();
        let reserve = if total > 1e-9 {
            (total - self.last_hydro.volume) / total
        } else {
            1.0
        };
        self.hull_status = if reserve < crate::flooding::CRITICAL_RESERVE_FRACTION {
            HullStatus::Critical
        } else if n_breached >= 2
            || (net.spatial
                && net
                    .openings
                    .iter()
                    .any(|o| o.cracked || o.kind == OpeningKind::Breach))
        {
            HullStatus::Compromised
        } else {
            HullStatus::Intact
        };
    }

    /// Начало корабельной СК в мировых координатах.
    #[inline]
    pub fn origin_world(&self) -> Vec3 {
        self.body.position - self.body.orientation.transform_vector(&self.mass.cg())
    }

    /// Ватерлиния в корабельной СК для текущего положения тела.
    pub fn plane_now(&self) -> WaterPlane {
        WaterPlane::from_body(
            self.body.up_in_body(),
            self.water_level - self.origin_world().z,
        )
    }

    pub(super) fn current_sections(&self) -> Result<Vec<crate::hydrostatics::SubmergedSection>> {
        let (offsets, slopes) = self.station_surface();
        crate::hydrostatics::sections_with_slopes(
            &self.hull, &self.plane_now(), &offsets, slopes.as_deref(),
        )
    }

    pub(super) fn station_surface(&self) -> (Vec<f64>, Option<Vec<f64>>) {
        let wake = self.near_traffic_wake();
        let field = self.wave_field.as_ref().filter(|_| {
            self.local_water.is_some() || wake.is_some() || self.flooding.as_ref().is_some_and(|n| n.spatial)
        });
        if self.local_water.is_some() || field.is_some() || wake.is_some() {
            let origin = self.origin_world();
            let z = self.draft().clamp(self.hull.min_y(), self.hull.depth());
            let mut offsets = Vec::with_capacity(self.hull.frames.len());
            let mut slopes = Vec::with_capacity(self.hull.frames.len());
            for frame in &self.hull.frames {
                let b = crate::geometry::bounds(&frame.section);
                let eta = |y| {
                    let p = origin
                        + self
                            .body
                            .orientation
                            .transform_vector(&Vec3::new(frame.station, y, z));
                    let t = self.clock.time();
                    if self.local_water.is_some() {return self.surface_at(p.x,p.y,t);}
                    let base = field.map_or_else(
                        || self.sea.elevation(frame.station),
                        |f| f.elevation(p.x, p.y, t),
                    );
                    if let Some(route) = wake { base + route.height(p.x, p.y, t) } else { base }
                };
                let left = eta(b.min.x);
                let slope = (eta(b.max.x) - left) / b.width().max(1e-9);
                offsets.push(left - slope * b.min.x);
                slopes.push(slope);
            }
            return (offsets, Some(slopes));
        }
        let heights = self.sea_profile_now().unwrap_or_else(|| {
            self.hull
                .frames
                .iter()
                .map(|f| self.sea.elevation(f.station))
                .collect()
        });
        (heights, None)
    }

    pub fn hydrostatics_now(&self) -> Hydrostatics {
        let (levels, slopes) = self.station_surface();
        self.hydrostatics_on(&levels, slopes.as_deref())
    }

    fn hydrostatics_on(&self, levels: &[f64], slopes: Option<&[f64]>) -> Hydrostatics {
        let plane = self.plane_now();
        let hydro = crate::hydrostatics::sections_with_slopes(&self.hull, &plane, levels, slopes)
            .and_then(|sections| crate::hydrostatics::compute_from_sections(
                &self.hull, &plane, sections, self.rule,
            ))
            .unwrap_or_default();
        self.reduce_hydro(hydro, levels, slopes)
    }

    /// Курс (yaw вокруг мировой Z), рад: направление корабельной оси +X в горизонтальной
    /// плоскости мира. Нужен для выборки волнового профиля вдоль корпуса.
    pub fn heading(&self) -> f64 {
        let fwd = self
            .body
            .orientation
            .transform_vector(&Vec3::new(1.0, 0.0, 0.0));
        fwd.y.atan2(fwd.x)
    }

    /// Волновой профиль η на станциях в текущий момент (если задано `wave_field`).
    /// Это единая точка связи физики с `WaveField` (тот же набор компонент, что и в шейдере).
    pub fn sea_profile_now(&self) -> Option<Vec<f64>> {
        if self.local_water.is_some() {
            let o=self.origin_world();
            let axis=self.body.orientation.transform_vector(&Vec3::x());
            return Some(self.hull.frames.iter().map(|f|{
                let p=o+axis*f.station;
                self.surface_at(p.x,p.y,self.clock.time())
            }).collect());
        }
        self.wave_field.as_ref().map(|f| {
            let o = self.origin_world();
            f.profile_along_hull(
                &self.hull.stations(),
                self.heading(),
                [o.x, o.y, o.z],
                self.clock.time(),
            )
        })
    }

    /// Задать полное волновое поле (имеет приоритет над `sea`).
    pub fn set_spectrum(&mut self, spectrum: &Spectrum) {
        self.set_wave_field(spectrum.generate());
        let (sin, cos) = spectrum.mean_direction.sin_cos();
        self.wind_world = Vec3::new(cos, sin, 0.) * spectrum.wind_speed.clamp(0., 60.);
    }

    pub fn set_wind_only(&mut self, speed: f64, radians: f64) -> bool {
        if self.windage.is_none() || !speed.is_finite() || !(0.0..=60.0).contains(&speed)
            || !radians.is_finite()
        {
            return false;
        }
        self.clear_wave_field();
        self.sea = SeaSurface::Calm;
        let (sin, cos) = radians.sin_cos();
        self.wind_world = Vec3::new(cos, sin, 0.) * speed;
        true
    }

    pub fn set_wave_field(&mut self, field: WaveField) {
        for monitor in self.slam_monitor.iter_mut().chain(&mut self.stern_monitor) {
            monitor.reset_contact();
        }
        self.wind_world = Vec3::zeros();
        self.wave_field = Some(if let Some(grid)=&mut self.local_water {
            grid.original=Some(field.clone());
            super::water::offshore(field)
        } else {field});
        self.last_hydro = self.hydrostatics_now();
    }

    /// Регулярная поперечная волна для частотных испытаний.
    /// Фаза задана от начала симуляции, часы при смене волны не сбрасываются.
    pub fn set_beam_wave(&mut self, period: f64, amplitude: f64) -> bool {
        if !(period.is_finite() && period > 0. && amplitude.is_finite() && amplitude >= 0.) {
            return false;
        }
        let length = GRAVITY * period * period / std::f64::consts::TAU;
        let k = std::f64::consts::TAU / length;
        if !length.is_finite() || !(GRAVITY * k).is_finite() || k * amplitude > 1. {
            return false;
        }
        self.set_wave_field(WaveField::monochromatic(
            length,
            std::f64::consts::FRAC_PI_2,
            amplitude,
            0.,
            0.,
        ));
        true
    }

    /// Вернуться к упрощённой поверхности `sea` (Calm/Sine).
    pub fn clear_wave_field(&mut self) {
        for monitor in self.slam_monitor.iter_mut().chain(&mut self.stern_monitor) {
            monitor.reset_contact();
        }
        self.wind_world = Vec3::zeros();
        if let Some(grid)=&mut self.local_water {grid.original=None;}
        self.wave_field = None;
        self.last_hydro = self.hydrostatics_now();
    }

    /// Крен и дифферент из ориентации (конвенция ADR-0001).
    pub fn attitude(&self) -> (f64, f64) {
        let n = self.body.up_in_body();
        // atan2, а не asin: судно может перевернуться (|крен| > 90°), и это
        // должно быть видно в отчёте, а не «схлопываться» в диапазон ±90°.
        let heel = (-n.y).atan2(n.z);
        let trim = (-n.x).atan2((n.y * n.y + n.z * n.z).sqrt());
        (heel, trim)
    }

    /// Осадка на миделе, м.
    pub fn draft(&self) -> f64 {
        self.water_level - self.origin_world().z
    }

    pub fn enable_hull_resistance(&mut self) -> Result<()> {
        self.hull_resistance = Some(Resistance::Fixed(HullResistance::from_hull(&self.hull, self.plane_now())?));
        Ok(())
    }

    pub fn enable_dynamic_resistance(&mut self) -> Result<()> {
        self.hull_resistance = Some(Resistance::Live(DragSkin::new(&self.hull)?.into()));
        Ok(())
    }

    pub fn enable_distributed_resistance(&mut self) -> Result<()> {
        self.hull_resistance = Some(Resistance::Distributed(DragSkin::new(&self.hull)?.into()));
        Ok(())
    }

    pub fn distributed_resistance(&self) -> bool {
        matches!(self.hull_resistance, Some(Resistance::Distributed(_)))
    }

    pub fn enable_maneuvering(&mut self) {
        self.rudder = Some(Rudder::from_hull(&self.hull, self.draft() - self.hull.min_y()));
        self.windage = Some(Windage::from_hull(&self.hull, self.plane_now()));
    }

    pub fn nominal_trial_thrust(&self) -> f64 {
        if self.hull_resistance.is_some() {
            (0.03 * self.mass.mass).clamp(750.0, 1_800_000.0)
        } else {
            20_000.0
        }
    }

    pub fn enable_added_inertia(&mut self) {
        self.added_inertia = Some(AddedInertia::from_hull(&self.hull, &self.plane_now(), self.rho));
    }

    pub fn enable_propeller(&mut self) {
        self.propeller = Some(Propeller::from_hull(
            &self.hull, self.draft() - self.hull.min_y(), self.rho, self.nominal_trial_thrust(),
        ));
    }

    pub fn enable_installed_drives(&mut self) {
        self.installed_drives = InstalledDrive::from_hull(&self.hull, self.rho, self.nominal_trial_thrust());
        if self.installed_drives.is_some() {
            self.propeller = None;
        }
    }

    /// Команды левого борта, середины и правого борта, от полного
    /// заднего (−1) до полного переднего (+1). None возвращает общий ход.
    pub fn set_telegraph(&mut self, orders: Option<[f64; 3]>) -> bool {
        if let Some(orders) = orders {
            let powered = self.installed_drives.as_ref()
                .is_some_and(|drives| drives.iter().any(|d| d.shaft_id.is_some()));
            if self.debris.is_some() || !powered
                || orders.into_iter().any(|x| !x.is_finite() || !(-1.0..=1.0).contains(&x))
            {
                return false;
            }
        }
        self.telegraph = orders;
        true
    }

    /// Задать течение только для учебного порта. Предел защищает
    /// задаваемый игроком сценарий и входы сохранённых повторов.
    pub fn set_port_current(&mut self, vx: f64, vy: f64) -> bool {
        if self.debris.is_some() || self.hull_resistance.is_none()
            || !vx.is_finite() || !vy.is_finite() || vx.hypot(vy) > 1.5
        {
            return false;
        }
        let Some(port) = self.port_trial.as_mut() else { return false; };
        port.flow = Vec3::new(vx, vy, 0.);
        true
    }

    pub fn set_port_mooring(&mut self, end: usize, secure: bool) -> bool {
        if self.debris.is_some() { return false; }
        let origin = self.origin_world();
        self.port_trial.as_mut().is_some_and(|p|
            p.set_mooring(end, secure, &self.body, origin, self.water_level))
    }

    pub fn velocity_through_water(&self) -> Vec3 {
        self.velocity_relative_to_water_at(self.body.velocity, self.body.position)
    }

    pub fn current_at(&self, position: Vec3) -> Vec3 {
        if let Some(port) = &self.port_trial {
            return port.current_at(position);
        }
        self.coastal_current.map_or_else(Vec3::zeros, |flow| flow.at(position))
    }

    pub fn set_traffic_wake(&mut self, route: super::TrafficWake) -> bool {
        if self.traffic_wake.is_some() || self.bar_trial.is_some() || self.port_trial.is_some()
            || !route.valid()
        {
            return false;
        }
        // Геометрия неизменна в рейсе: не сканируем шпангоуты каждый тик.
        self.traffic_radius = self.hull.frames.iter().map(|f| f.station.abs())
            .fold(0., f64::max) + self.hull.breadth() + self.hull.depth();
        self.traffic_wake = Some(route);
        true
    }

    fn near_traffic_wake(&self) -> Option<super::TrafficWake> {
        if self.local_water.is_some() {return None;}
        self.traffic_wake.filter(|route| route.may_reach(
            self.origin_world(),
            self.traffic_radius,
            self.clock.time(),
        ))
    }

    pub fn set_coastal_current(&mut self, current: super::CurrentChart) -> bool {
        if self.coastal_current.is_some() || self.port_trial.is_some()
            || self.bar_trial.is_some() || self.hull_resistance.is_none() || !current.valid()
        {
            return false;
        }
        self.coastal_current = Some(current);
        true
    }

    fn velocity_relative_to_water_at(&self, world_velocity: Vec3, position: Vec3) -> Vec3 {
        let current = self.current_at(position);
        if current == Vec3::zeros() {
            world_velocity // Не меняем операции старых повторов в стоячей воде.
        } else {
            world_velocity - current
        }
    }

    pub fn drive_sample(&self, drive: &InstalledDrive, volume: f64) -> PropellerSample {
        if volume <= 1e-8 || self.debris.is_some() {
            return PropellerSample::default();
        }
        let arm = self.body.orientation.transform_vector(&(drive.propeller.center - self.mass.cg()));
        let velocity = self.velocity_relative_to_water_at(
            self.body.velocity + self.body.angular_velocity.cross(&arm),
            self.body.position + arm,
        );
        let advance = self.body.orientation.inverse_transform_vector(&velocity).dot(&drive.axis);
        drive.sample(advance, self.rho, &self.plane_now())
    }

    pub fn propeller_sample(&self, volume: f64) -> PropellerSample {
        let Some(p) = self.propeller.filter(|_| volume > 1e-8 && self.debris.is_none()) else {
            return PropellerSample::default();
        };
        let arm = self.body.orientation.transform_vector(&(p.center - self.mass.cg()));
        let velocity = self.velocity_relative_to_water_at(
            self.body.velocity + self.body.angular_velocity.cross(&arm),
            self.body.position + arm,
        );
        let advance = self.body.orientation.inverse_transform_vector(&velocity).x;
        p.sample(advance, self.rho, &self.plane_now())
    }

    pub fn rudder_load(&self, volume: f64) -> (Vec3, Vec3) {
        let Some(rudder) = self.rudder.filter(|_| volume > 1e-8 && self.debris.is_none()) else {
            return (Vec3::zeros(), Vec3::zeros());
        };
        let arm = self.body.orientation.transform_vector(&(rudder.center - self.mass.cg()));
        let velocity = self.velocity_relative_to_water_at(
            self.body.velocity + self.body.angular_velocity.cross(&arm),
            self.body.position + arm,
        );
        let mut local = self.body.orientation.inverse_transform_vector(&velocity);
        if let Some(propeller) = &self.propeller {
            let jet = self.propeller_sample(volume).jet_delta;
            local.x = propeller.rudder_inflow(local.x, rudder.span, jet);
        }
        if let Some(drives) = &self.installed_drives {
            let base = local.x;
            for d in drives.iter().filter(|d| d.axis.x > 0.85) {
                let separation = d.propeller.center - rudder.center;
                let down = separation.dot(&d.axis);
                let lateral = (separation - d.axis * down).norm();
                if down > 0.0 && lateral < 0.60 * d.propeller.diameter + 0.10 * down {
                    let jet = self.drive_sample(d,volume).jet_delta;
                    local.x = local.x.max(d.propeller.rudder_inflow(base,rudder.span,jet));
                }
            }
        }
        let force = self.body.orientation.transform_vector(&rudder.force(local, self.rho, &self.plane_now()));
        (force, arm.cross(&force))
    }

    pub(super) fn wind_at_ship(&self) -> Vec3 {
        self.strait.as_ref().map_or(self.wind_world, |s| s.sheltered_wind(self.body.position,self.wind_world))
    }

    pub fn windage_load(&self) -> (Vec3, Vec3) {
        let Some(model) = self.windage.filter(|_| self.debris.is_none()) else {
            return (Vec3::zeros(), Vec3::zeros());
        };
        if self.plane_now().offset > model.top + 0.25 {
            return (Vec3::zeros(), Vec3::zeros());
        }
        let wind = self.wind_at_ship();
        let v = wind - Vec3::new(self.body.velocity.x, self.body.velocity.y, 0.);
        let local = self.body.orientation.inverse_transform_vector(&v);
        let (mut air_force, mut air_moment) = (Vec3::zeros(), Vec3::zeros());
        // Проецируем каждую компоненту отдельно, чтобы момент точно
        // соответствовал приложенной горизонтальной силе.
        for axis in 0..2 {
            let mut component = Vec3::zeros();
            component[axis] = local[axis];
            let (f, _) = model.load(component, self.mass.cg());
            let mut world = self.body.orientation.transform_vector(&f);
            world.z = 0.0;
            let arm = self.body.orientation.transform_vector(&(model.center[axis] - self.mass.cg()));
            air_force += world;
            air_moment += arm.cross(&world);
        }
        (air_force, air_moment)
    }

    pub fn enable_wave_drag(&mut self) -> Result<()> {
        self.wave_drag = Some(WaveDrag::from_hull(&self.hull, &self.plane_now())?);
        Ok(())
    }

    fn forward_on_water(&self) -> Option<Vec3> {
        let bow = self.body.orientation.transform_vector(&Vec3::x());
        Vec3::new(bow.x, bow.y, 0.0).try_normalize(1e-6)
    }

    pub fn wave_drag_force(&self, volume: f64) -> Vec3 {
        if volume <= 1e-8 || self.debris.is_some() {
            return Vec3::zeros();
        }
        let (Some(model), Some(field), Some(bow)) =
            (&self.wave_drag, &self.wave_field, self.forward_on_water())
        else {
            return Vec3::zeros();
        };
        let speed = self.velocity_through_water().dot(&bow);
        // Для очень больших волн сила сама по себе не обращает знак хода.
        let force = model.force(field, bow, speed, self.rho)
            .min(0.25 * self.mass.mass * speed.max(0.0) / self.clock.dt);
        -bow * force
    }

    fn passing_target(&self) -> Option<PassingTarget> {
        let forward = self.forward_on_water()?;
        let [length, beam, height] = self.passing.map_or_else(
            || [self.hull.length(), self.hull.breadth(), self.hull.depth()], |p| p.target_size,
        );
        let station = self.hull.frames.first()?.station + 0.5 * length;
        let center = self.origin_world() + self.body.orientation.transform_vector(&Vec3::new(station, 0., 0.));
        Some(PassingTarget {
            position: Vec3::new(center.x, center.y, 0.),
            forward, length, beam, height,
            draft: self.draft().clamp(0.0, height.max(0.0)),
        })
    }

    pub fn set_coastal_depth(&mut self, chart: super::DepthChart) -> bool {
        if self.coastal_depth.is_some() || self.bar_trial.is_some() || self.port_trial.is_some() {
            return false;
        }
        self.coastal_depth = super::CoastalDepth::new(chart, &self.hull);
        self.coastal_depth.is_some()
    }

    pub fn set_coastal_atlas(&mut self, shores: &[Vec<[f64; 2]>]) -> bool {
        if self.coastal_atlas.is_some() || self.port_trial.is_some() {
            return false;
        }
        self.coastal_atlas = super::CoastalLand::new_atlas(&self.hull, shores);
        self.coastal_atlas.is_some()
    }

    pub fn set_coastal_land(&mut self, shores: &[Vec<[f64; 2]>]) -> bool {
        if self.coastal_land.is_some() || self.port_trial.is_some() {
            return false;
        }
        self.coastal_land = super::CoastalLand::new(&self.hull, shores);
        self.coastal_land.is_some()
    }

    pub fn set_cape_berth(&mut self, center: [f64; 2]) -> bool {
        if self.cape_moorings.is_some() || self.port_trial.is_some() || self.free_quay.is_none() {
            return false;
        }
        self.cape_moorings = super::CapeMoorings::new(&self.hull, center);
        self.cape_moorings.is_some()
    }

    pub fn set_cape_mooring(&mut self, end: usize, secure: bool) -> bool {
        if self.debris.is_some() || (secure && self.strait.as_ref().is_some_and(|s| s.coal_moorings.attached())) {
            return false;
        }
        let origin = self.origin_world();
        self.cape_moorings.as_mut().is_some_and(|dock| dock.set_line(end, secure, &self.body, origin))
    }

    pub fn set_free_quay(&mut self, edge: &[[f64; 2]]) -> bool {
        if self.free_quay.is_some() || self.port_trial.is_some() {
            return false;
        }
        self.free_quay = super::FreeQuay::new(&self.hull, edge);
        self.free_quay.is_some()
    }

    pub fn enable_port_trial(&mut self) {
        self.port_trial = Some(PortTrial::new(&self.hull, &self.body, self.origin_world()));
    }

    pub fn set_passing(&mut self, mode: PassingMode) -> bool {
        if mode == PassingMode::Stop {
            self.passing = None;
            return true;
        }
        if self.hull_resistance.is_none() || self.debris.is_some() {
            return false;
        }
        if let Some(target) = self.passing_target().filter(|t| t.draft > 0.05 && t.length > 1.) {
            self.passing = Some(PassingVessel::new(mode, target, self.clock.tick));
            return true;
        }
        false
    }

    pub fn passing_load(&self) -> PassingLoad {
        let (Some(p), Some(t)) = (&self.passing, self.passing_target()) else {
            return PassingLoad::default();
        };
        p.sample(self.clock.tick, self.clock.dt, t, self.rho)
    }

    fn update_passing(&mut self, volume: f64) -> (Vec3, f64) {
        let Some(p) = self.passing else {
            return (Vec3::zeros(), 0.0);
        };
        if p.end != 0 { return (Vec3::zeros(), 0.0); }
        let Some(target) = self.passing_target() else {
            return (Vec3::zeros(), 0.0);
        };
        let load = p.sample(self.clock.tick, self.clock.dt, target, self.rho);
        let near_contact = load.gap < 0.35 && load.separation.abs() < (p.length + target.length) * 0.5;
        let timeout = self.clock.tick.saturating_sub(p.start_tick) as f64 * self.clock.dt
            > (p.length + target.length) * 3.0 / p.speed;
        if near_contact || volume <= 1e-8 || timeout || load.separation > 0.9 * (p.length + target.length) {
            if let Some(passing) = self.passing.as_mut() {
                passing.end = if near_contact { 2 } else { 1 };
            }
            return (Vec3::zeros(), 0.0);
        }
        let y = load.yaw + (target.position - self.body.position).cross(&load.force).z;
        (load.force, y)
    }

    /// Сопротивление в мировых осях. Действует против вектора
    /// скорости по курсу и поперёк курса, независимо от ориентации карты.
    pub fn hull_resistance_force(&self, displaced_volume: f64) -> Vec3 {
        self.resistance_load(displaced_volume).map_or_else(Vec3::zeros, |(_, f, _)| f)
    }

    /// Площади, сила и момент обшивки в мировых осях относительно опорного ЦТ.
    pub fn resistance_load(&self, volume: f64) -> Option<(HullResistance, Vec3, Vec3)> {
        if self.debris.is_some() {
            return None;
        }
        let (levels, slopes) = self.station_surface();
        self.resistance_on(&levels, slopes.as_deref(), volume)
    }

    fn resistance_on(
        &self, levels: &[f64], slopes: Option<&[f64]>, volume: f64,
    ) -> Option<(HullResistance, Vec3, Vec3)> {
        let model = match self.hull_resistance.as_ref()? {
            Resistance::Fixed(r) => *r,
            Resistance::Distributed(skin) if volume > 1e-8 => {
                return Some(skin.distributed(self, levels, slopes));
            }
            Resistance::Live(skin) | Resistance::Distributed(skin) => {
                skin.sample(self.plane_now(), levels, slopes)
            }
        };
        Some((model, self.drag_force(model, volume), Vec3::zeros()))
    }

    pub fn resistance_now(&self) -> Option<HullResistance> {
        self.resistance_load(self.last_hydro.volume).map(|(model, _, _)| model)
    }

    /// Сила в Н и смоченная площадь в м² для приборов.
    pub fn resistance_reading(&self) -> Option<(f64, f64)> {
        let (model, force, _) = self.resistance_load(self.last_hydro.volume)?;
        Some((force.norm(), model.wetted_area))
    }

    fn drag_force(&self, model: HullResistance, displaced_volume: f64) -> Vec3 {
        if displaced_volume <= 1e-8 || self.debris.is_some() {
            return Vec3::zeros();
        }
        let bow = self.body.orientation.transform_vector(&Vec3::x());
        let Some(forward) = Vec3::new(bow.x, bow.y, 0.0).try_normalize(1e-6) else {
            return Vec3::zeros();
        };
        let side = Vec3::z().cross(&forward);
        let velocity = self.velocity_through_water();
        let u = velocity.dot(&forward);
        let v = velocity.dot(&side);
        let [fx, fy] = model.force(u, v, self.rho);
        // Только для экстремальных скоростей: сопротивление не должно
        // само менять знак скорости за явный фиксированный шаг.
        let limit = 0.5 * self.mass.mass / self.clock.dt;
        let x_cap = limit * u.abs();
        let y_cap = limit * v.abs();
        forward * fx.clamp(-x_cap, x_cap) + side * fy.clamp(-y_cap, y_cap)
    }

    /// Силы и моменты от воды (для отладочных графиков и «чёрного ящика»).
    pub fn buoyancy_force_torque(&self) -> (Vec3, Vec3, Hydrostatics) {
        self.buoyancy_from(self.hydrostatics_now())
    }

    fn buoyancy_from(&self, h: Hydrostatics) -> (Vec3, Vec3, Hydrostatics) {
        let f = Vec3::new(0.0, 0.0, self.rho * GRAVITY * h.volume);
        let cb_world = self.origin_world() + self.body.orientation.transform_vector(&h.cb);
        let torque = (cb_world - self.body.position).cross(&f);
        (f, torque, h)
    }

    /// Один фиксированный тик.
    pub fn step(&mut self) -> StepReport {
        if self.debris.is_none(){self.prepare_water();}
        self.step_body()
    }

    pub(super) fn step_body(&mut self) -> StepReport {
        let dt = self.clock.dt;
        // После разлома (ПАКЕТ 005) шагаем только обломки.
        if self.debris.is_some() {
            return self.step_debris();
        }
        // Приказы damage-control (ПАКЕТ 007): исполнение до шага затопления того же тика.
        self.tick_orders();
        // Повреждения и затопление (ПАКЕТ 003): очередь пробоев + шаг графа.
        self.tick_damage(dt);
        self.tick_steam(dt);
        // Прочность корпусной балки (ПАКЕТ 004): эпюры, трещины/разрывы, разлом→пробоина.
        self.tick_structure();
        // Разлом мог только что родить обломки — этот тик уже за них.
        if self.debris.is_some() {
            return self.step_debris();
        }
        // Один и тот же срез волн для плавучести и сопротивления на этом тике.
        let (levels, slopes) = self.station_surface();
        let h = self.hydrostatics_on(&levels, slopes.as_deref());
        let resistance = self.resistance_on(&levels, slopes.as_deref(), h.volume);
        let distributed = self.distributed_resistance();
        let (mut force, mut torque, h) = self.buoyancy_from(h);

        // Вес.
        force += Vec3::new(0.0, 0.0, -self.mass.mass * GRAVITY);

        // Вес затопленной воды (добавленный вес в отсеках) — судно тонет по мере затопления.
        let (flood_f, flood_t) = self.flood_water_force_torque();
        force += flood_f;
        torque += flood_t;

        // integrate_loaded сам переносит момент от сухого ЦТ к общему.
        if let Some(net) = self.flooding.as_ref().filter(|n| n.current_feedback) {
            let (f, m) = net.current_load_at(self.mass.cg());
            force += self.body.orientation.transform_vector(&f);
            torque += self.body.orientation.transform_vector(&m);
        }

        // Новая модель демпфирует три моды в общем ЦТ после учёта
        // принятой воды. Старые коэффициенты сохраняются для обломков.
        let mut damping = self.damping;
        if self.seakeeping.is_some() {
            damping.linear.z = 0.;
            damping.angular.x = 0.;
            damping.angular.y = 0.;
        }
        let v = self.body.velocity;
        if let Some((_, drag, moment)) = resistance {
            force += drag;
            if distributed {
                torque += moment;
            }
            if self.wave_drag.is_some() {
                force += self.wave_drag_force(h.volume);
            }
            force.z -= damping.linear.z * v.z + damping.quadratic.z * v.z.abs() * v.z;
        } else {
            // Старый рецепт: не переставляем операции, чтобы старые повторы совпадали.
            force -= Vec3::new(
                damping.linear.x * v.x + damping.quadratic.x * v.x.abs() * v.x,
                damping.linear.y * v.y + damping.quadratic.y * v.y.abs() * v.y,
                damping.linear.z * v.z + damping.quadratic.z * v.z.abs() * v.z,
            );
        }
        if self.wave_side.is_some() {
            let origin = self.origin_world();
            let time = self.clock.time();
            if let Some(side) = &mut self.wave_side {
                if let Some(waves) = &self.wave_field {
                    let (f, m) = side.loads(waves, &self.body, origin, self.water_level, time, self.rho);
                    force += f;
                    torque += m;
                } else {
                    side.last_side_n = 0.0;
                }
            }
        }
        let w_body = self
            .body
            .orientation
            .inverse_transform_vector(&self.body.angular_velocity);
        let damp_body = Vec3::new(
            -damping.angular.x * w_body.x,
            -damping.angular.y * w_body.y,
            if distributed {
                // Торможение рыскания возникает из разности скоростей на обшивке.
                0.
            } else if self.port_trial.is_some() {
                -0.08 * damping.angular.z * w_body.z
            } else {
                -damping.angular.z * w_body.z
            },
        );
        torque += self.body.orientation.transform_vector(&damp_body);

        // Новая тяга приложена в валу. Старый рецепт сохранён побитово.
        if let Some(drives) = self.installed_drives.as_mut() {
            let nominal = (0.03 * self.mass.mass).clamp(750.0, 1_800_000.0);
            let order = (self.controls.thrust_n / nominal).clamp(-0.5, 1.0);
            for (i, drive) in drives.iter_mut().enumerate().filter(|(_, d)| d.shaft_id.is_some()) {
                let setting = if let Some(orders) = self.telegraph {
                    let lever = orders[drive.channel];
                    if lever < 0.0 { lever * 0.5 } else { lever }
                } else {
                    order
                };
                let setting = self.steam.as_ref().map_or(setting, |p| p.lever(i));
                drive.advance(setting, dt);
            }
            if let Some(drives) = &self.installed_drives {
                for drive in drives.iter().filter(|d| d.shaft_id.is_some()) {
                    let load = self.drive_sample(drive, h.volume);
                    let f = self.body.orientation.transform_vector(&(drive.axis * load.thrust));
                    let arm = self.body.orientation.transform_vector(&(drive.propeller.center - self.mass.cg()));
                    force += f;
                    torque += arm.cross(&f);
                }
            }
        } else if let Some(propeller) = self.propeller.as_mut() {
            propeller.advance(self.controls.thrust_n, dt);
            let center = propeller.center;
            let load = self.propeller_sample(h.volume);
            let f = self.body.orientation.transform_vector(&Vec3::new(load.thrust, 0., 0.));
            let arm = self.body.orientation.transform_vector(&(center - self.mass.cg()));
            force += f;
            torque += arm.cross(&f);
        } else if self.controls.thrust_n != 0.0 {
            let dir = self
                .body
                .orientation
                .transform_vector(&Vec3::new(1.0, 0.0, 0.0));
            force += dir * self.controls.thrust_n;
            if self.rudder.is_none() {
                let rudder_arm = 0.25 * self.hull.length();
                let yaw = -self.controls.thrust_n * self.controls.rudder_rad.sin() * rudder_arm;
                torque += self.body.orientation.transform_vector(&Vec3::new(0.0, 0.0, yaw));
            }
        }
        if let Some(rudder) = self.rudder.as_mut() {
            rudder.advance(self.controls.rudder_rad, dt);
            let (f, m) = self.rudder_load(h.volume);
            force += f;
            torque += m;
        }
        if self.windage.is_some() {
            let (f, m) = self.windage_load();
            force += f;
            torque += m;
        }
        if self.passing.is_some() {
            let (lateral, yaw) = self.update_passing(h.volume);
            force += lateral;
            torque.z += yaw;
        }
        if let Some(port) = &self.port_trial {
            let (f, m) = port.contact(&self.body, self.origin_world());
            force += f;
            torque.z += if distributed {
                m
            } else {
                m + port.crossflow_yaw(&self.body, self.mass.cg().x, self.draft(), self.rho)
            };
            let (f, m) = port.mooring_load(&self.body, self.origin_world(), self.water_level);
            force += f;
            torque += m;
        }
        if let Some(current) = self.coastal_current.as_ref().filter(|_| !distributed) {
            torque.z += current.yaw_load(&self.hull, &self.body, self.mass.cg().x, self.draft(), self.rho);
        }
        if let Some(land) = &self.coastal_atlas {
            let c = land.contact(&self.body, self.origin_world());
            force += c.force;
            torque.z += c.yaw;
        }
        if let Some(land) = &self.coastal_land {
            let c = land.contact(&self.body, self.origin_world());
            force += c.force;
            torque.z += c.yaw;
        }
        if self.strait.is_some() {
            let origin = self.origin_world();
            if let Some(strait) = self.strait.as_mut() {
                let c = strait.land.contact(&self.body, origin);
                force += c.force;
                torque.z += c.yaw;
                let (f, m) = strait.depth.step(&self.body, origin, self.water_level);
                force += f;
                torque += m;
                if strait.coal_moorings.attached() {
                    let (f, m) = strait.coal_moorings.load(&self.body, origin);
                    force += f;
                    torque += m;
                }
            }
        }
        if self.coastal_depth.is_some() {
            let origin = self.origin_world();
            if let Some(depth) = self.coastal_depth.as_mut() {
                let (f, m) = depth.step(&self.body, origin, self.water_level);
                force += f;
                torque += m;
            }
        }
        if let Some(dock) = &self.cape_moorings {
            let (f, m) = dock.load(&self.body, self.origin_world());
            force += f;
            torque += m;
        }
        if let Some(quay) = &self.free_quay {
            let (c, strike) = quay.contact_detail(&self.body, self.origin_world());
            self.quay_crush(strike);
            force += c.force;
            torque.z += c.yaw;
        }
        if let Some(bar) = &self.bar_trial {
            let (f, m) = bar.contact(&self.body, self.origin_world());
            force += f;
            torque += m;
        }
        for loads in self.slam_loads.iter_mut().chain(&mut self.stern_loads) {
            let (point, vertical) = loads.advance_pulse(dt);
            if vertical > 0.0 {
                let f = Vec3::new(0.0, 0.0, vertical);
                force += f;
                torque += self
                    .body
                    .orientation
                    .transform_vector(&(point - self.mass.cg()))
                    .cross(&f);
            }
        }
        let before = self.body;
        self.integrate_loaded(dt, force, torque, h.volume);
        if let Some(net) = self.flooding.as_mut().filter(|n| n.inertial && n.spatial) {
            let local = |v: Vec3| self.body.orientation.inverse_transform_vector(&v);
            net.slosh.drive(
                local((self.body.velocity - before.velocity) / dt),
                local((self.body.angular_velocity - before.angular_velocity) / dt),
                local(self.body.angular_velocity),
                self.mass.cg(),
            );
        }
        if self.port_trial.is_some() {
            let origin = self.origin_world();
            if let Some(port) = self.port_trial.as_mut() {
                port.step(port.sample(&self.body, origin), dt);
            }
        }
        if self.bar_trial.is_some() {
            let origin = self.origin_world();
            let time = self.clock.time() + dt;
            if let Some(bar) = &mut self.bar_trial {
                let (contact, finish) = bar.step(bar.measure(&self.body, origin), dt);
                if let Some(net) = &mut self.flooding {
                    if contact {
                        net.history.push((
                            time,
                            format!("Касание дна на баре: X {:.1} м", bar.sample.point.x),
                        ));
                    }
                    if finish {
                        net.history.push((
                            time,
                            format!(
                                "Бар пройден: минимум под килем {:.2} м, касаний {}",
                                bar.minimum, bar.contacts
                            ),
                        ));
                    }
                }
            }
        }
        self.finish_water_tick();
        if self.slam_monitor.is_some() && (self.wave_field.is_some() || self.local_water.is_some()) {
            let origin = self.origin_world();
            let time = self.clock.time() + dt;
            let orientation = self.body.orientation;
            let grid=&self.local_water;
            let surface = |p: Vec3, t: f64| super::water::surface(
                &self.sea, self.wave_field.as_ref(), grid.as_ref(), p.x, p.y, t);
            let shape = self.stern_monitor.is_some().then_some(&self.hull);
            // Каждый конец имеет свою группу ударов и свою огибающую силы.
            for (monitor, loads) in [
                (&mut self.slam_monitor, &mut self.slam_loads),
                (&mut self.stern_monitor, &mut self.stern_loads),
            ] {
                let Some(monitor) = monitor else { continue };
                let groups = monitor.count;
                let hit = monitor.sample(time, dt, self.rho, |p| {
                    let p = origin + orientation.transform_vector(&p);
                    p.z - surface(p,time)
                });
                if let Some(hit) = hit {
                    if monitor.count != groups {
                        let p = origin + orientation.transform_vector(&hit.point);
                        let sea_z = surface(p,hit.time_s);
                        monitor.note_visual(
                            hit,
                            Vec3::new(p.x, p.y, sea_z),
                            orientation.transform_vector(&Vec3::x()),
                        );
                    }
                    if let Some(loads) = loads {
                        loads.receive(hit, monitor.count, self.mass.mass, self.flooding.as_mut(), shape);
                    }
                }
            }
        }
        self.clock.tick += 1;
        self.record_exhaust();
        self.last_hydro = h;
        let (heel, trim) = self.attitude();
        StepReport {
            tick: self.clock.tick,
            time: self.clock.time(),
            hydro: h,
            heel,
            trim,
            draft: self.draft(),
            force_z: force.z,
        }
    }

    /// Шаг обломков (ПАКЕТ 005): каждый фрагмент — самостоятельный мир L1.
    /// Отчёт — по самому тяжёлому фрагменту; часы родителя синхронизированы.
    fn step_debris(&mut self) -> StepReport {
        let field = self.debris.as_mut().expect("обломки есть");
        let mut report = field.step();
        self.clock.tick += 1;
        report.tick = self.clock.tick;
        report.time = self.clock.time();
        if let Some(big) = field.largest() {
            self.last_hydro = big.last_hydro;
        }
        report
    }

    /// Прогон `seconds` модельного времени фиксированными шагами.
    pub fn run(&mut self, seconds: f64) -> StepReport {
        let steps = (seconds / self.clock.dt).round() as usize;
        let mut last = None;
        for _ in 0..steps {
            last = Some(self.step());
        }
        last.unwrap_or_else(|| {
            let (heel, trim) = self.attitude();
            StepReport {
                tick: self.clock.tick,
                time: self.clock.time(),
                hydro: self.last_hydro,
                heel,
                trim,
                draft: self.draft(),
                force_z: 0.0,
            }
        })
    }

    /// Хеш полного состояния — для тестов детерминизма и replay.
    pub fn state_hash(&self) -> u64 {
        let mut h = self.body.state_hash();
        self.shell_damage.hash_into(|v| {
            h ^= v;
            h = h.wrapping_mul(0x100000001b3);
        });
        if let Some(plant) = &self.steam {
            plant.hash_into(|v| { h ^= v; h = h.wrapping_mul(0x100000001b3); });
        }
        if let Some(grid)=&self.local_water {
            h^=grid.fingerprint^0x5741544552;
            if let Some(fine)=&grid.detail { h ^= fine.fingerprint.rotate_left(31)^0x46494e45; }
        }
        if let Some(traffic)=&self.water_traffic {h^=traffic.body.state_hash().rotate_left(21);}
        if let Some(run)=&self.wake_run {h^=run.receiver.body.state_hash().rotate_left(7)^run.depth.to_bits()^run.speed.to_bits();}
        for b in self.clock.tick.to_le_bytes() {
            h ^= b as u64;
            h = h.wrapping_mul(0x100000001b3);
        }
        if let Some(water) = self.seakeeping {
            water.hash_into(|v| {
                h ^= v;
                h = h.wrapping_mul(0x100000001b3);
            });
        }
        if let Some(a) = self.added_inertia {
            for v in [a.sway_kg, a.center_x, a.yaw_center_kg_m2] {
                h ^= v.to_bits();
                h = h.wrapping_mul(0x100000001b3);
            }
        }
        if let Some(bar) = &self.bar_trial {
            bar.hash_into(|v| {
                h ^= v;
                h = h.wrapping_mul(0x100000001b3);
            });
        }
        if self.stern_monitor.is_some() {
            h ^= 0x656e645f77617665;
            h = h.wrapping_mul(0x100000001b3);
        }
        for loads in self.slam_loads.iter().chain(&self.stern_loads) {
            loads.hash_into(|v| {
                h ^= v;
                h = h.wrapping_mul(0x100000001b3);
            });
        }
        if let Some(land) = &self.coastal_atlas {
            h ^= 0x61_74_6c_61_73;
            h = h.wrapping_mul(0x100000001b3);
            land.hash_into(|v| {
                h ^= v;
                h = h.wrapping_mul(0x100000001b3);
            });
        }
        if let Some(land) = &self.coastal_land {
            land.hash_into(|v| {
                h ^= v;
                h = h.wrapping_mul(0x100000001b3);
            });
        }
        if let Some(route) = self.traffic_wake {
            route.hash_into(|v| {
                h ^= v;
                h = h.wrapping_mul(0x100000001b3);
            });
        }
        if let Some(current) = &self.coastal_current {
            current.hash_into(|v| {
                h ^= v;
                h = h.wrapping_mul(0x100000001b3);
            });
        }
        if let Some(depth) = &self.coastal_depth {
            depth.hash_into(|v| {
                h ^= v;
                h = h.wrapping_mul(0x100000001b3);
            });
        }
        if let Some(strait) = &self.strait {
            strait.hash_into(|v| {
                h ^= v;
                h = h.wrapping_mul(0x100000001b3);
            });
        }
        self.working_hold.hash_into(|v| {
            h ^= v;
            h = h.wrapping_mul(0x100000001b3);
        });
        if let Some(dock) = &self.cape_moorings {
            dock.hash_into(|v| {
                h ^= v;
                h = h.wrapping_mul(0x100000001b3);
            });
        }
        if let Some(quay) = &self.free_quay {
            quay.hash_into(|v| {
                h ^= v;
                h = h.wrapping_mul(0x100000001b3);
            });
        }
        if let Some(port) = &self.port_trial {
            for v in [port.stage as u64, port.dock_time.to_bits(), port.elapsed.to_bits(), u64::from(port.contacts),
                u64::from(port.touching)] {
                h ^= v;
                h = h.wrapping_mul(0x100000001b3);
            }
            if port.flow != Vec3::zeros() {
                for v in [port.flow.x, port.flow.y] {
                    h ^= v.to_bits();
                    h = h.wrapping_mul(0x100000001b3);
                }
            }
        }
        if let Some(port) = &self.port_trial {
            for (end, line) in port.moorings.iter().enumerate() {
                if let Some(line) = line {
                    for v in [0x6d6f6f72 + end as u64, line.rest_length.to_bits(),
                        line.berth_end as u64, line.ship_side as u64]
                    {
                        h ^= v;
                        h = h.wrapping_mul(0x100000001b3);
                    }
                }
            }
        }
        if let Some(orders) = self.telegraph {
            for order in orders {
                h ^= order.to_bits();
                h = h.wrapping_mul(0x100000001b3);
            }
        }
        if let Some(drives) = &self.installed_drives {
            h ^= drives.len() as u64;
            h = h.wrapping_mul(0x100000001b3);
            for d in drives {
                for v in [u64::from(d.id), d.shaft_id.map_or(0,u64::from), d.propeller.rps.to_bits()] {
                    h ^= v;
                    h = h.wrapping_mul(0x100000001b3);
                }
            }
        }
        if let Some(p) = self.propeller {
            h ^= p.rps.to_bits();
            h = h.wrapping_mul(0x100000001b3);
        }
        if let Some(rudder) = self.rudder {
            h ^= rudder.angle.to_bits();
            h = h.wrapping_mul(0x100000001b3);
        }
        if self.windage.is_some() {
            for v in [self.wind_world.x, self.wind_world.y] {
                h ^= v.to_bits();
                h = h.wrapping_mul(0x100000001b3);
            }
        }
        if let Some(p) = &self.passing {
            for v in [p.start.x, p.start.y, p.forward.x, p.forward.y, p.speed, p.length,
                p.beam, p.draft, p.depth, p.target_size[0], p.target_size[1], p.target_size[2]] {
                h ^= v.to_bits();
                h = h.wrapping_mul(0x100000001b3);
            }
            for v in [p.start_tick, u64::from(p.end)] {
                h ^= v;
                h = h.wrapping_mul(0x100000001b3);
            }
        }
        // Затопление учитываем только когда оно подключено: без него хеш остаётся
        // прежним (регрессия Фазы 2, эталон b17deaa8baf4ec81).
        if let Some(net) = &self.flooding {
            let mut mix = |v: u64| {
                h ^= v;
                h = h.wrapping_mul(0x100000001b3);
            };
            for p in &net.pumps {
                if let Some(b) = &p.bilge {
                    mix(p.on as u64);
                    mix(b.total.to_bits());
                    mix(b.consumed.to_bits());
                    for t in &p.intakes {
                        mix(t.open as u64);
                        mix(t.total.to_bits());
                        if t.damaged {
                            mix(0xC0FF);
                            mix(t.air_rate.to_bits());
                            mix(t.leak_rate.to_bits());
                        }
                    }
                }
            }
            for c in &net.compartments {
                mix(c.water.to_bits());
                if c.smoke_kg > 0. {
                    mix(c.smoke_kg.to_bits());
                }
            }
            if net.inertial && net.spatial {
                net.slosh.hash_into(&mut mix);
            }
            if net.weather_flow {
                mix(0x6465636b666c6f77);
            }
            if net.weather_front {
                mix(0x66726f6e743031);
            }
            if net.floor_reflection {
                mix(0x77616c6c3031);
            }
            if net.floor_meeting {
                mix(0x6d6565743031);
            }
            if net.distributed_inertia {
                mix(0x646973743031);
            }
            if net.local_heads {
                mix(0x706f72743031);
            }
            if net.large_angles {
                mix(0x7475726e3031);
                if net.wall_contact {
                    mix(0x77616c6c3031);
                }
                net.turning.hash_into(&mut mix);
            }
            net.hash_panels(&mut mix);
            net.hash_intrusion(&mut mix);
            net.deck_flow.hash_into(&mut mix);
            for q in &net.momentum {
                mix(q[0].to_bits());
                mix(q[1].to_bits());
            }
            mix(net.time.to_bits());
            mix(net.openings.len() as u64);
            for o in &net.openings {
                mix(o.area.to_bits());
                if net.spatial {
                    mix(o.open as u64);
                    mix(o.cracked as u64);
                    if let Some(seal) = o.door_seal.filter(|s| s.jam_m > 0.) {
                        mix(seal.jam_m.to_bits());
                    }
                }
            }
            mix(self.pending_impacts.len() as u64);
            mix(self.hull_status as u64);
        }
        // Прочность учитываем только когда она подключена (регрессия Фазы 2).
        if let Some(st) = &self.structure {
            let mut mix = |v: u64| {
                h ^= v;
                h = h.wrapping_mul(0x100000001b3);
            };
            for s in &st.beam.stations {
                mix(s.damage as u64);
            }
            for j in &st.joints {
                mix(j.key as u64);
                mix(j.limit_n.to_bits());
                mix(j.force_n.to_bits());
                mix(j.failed_at.unwrap_or(-1.).to_bits());
                mix(j.impact_at.unwrap_or(-1.).to_bits());
                if let Some(g) = &j.grips {
                    g.hash_into(&mut mix);
                }
            }
            mix(st.log.len() as u64);
        }
        // Обломки учитываем только когда они есть (ПАКЕТ 005).
        if let Some(field) = &self.debris {
            h ^= field.state_hash();
            h = h.wrapping_mul(0x100000001b3);
        }
        // Приказы учитываем только когда они есть (ПАКЕТ 007): без них хеш не меняется.
        if !self.pending_orders.is_empty() || !self.order_log.is_empty() {
            let mut mix = |v: u64| {
                h ^= v;
                h = h.wrapping_mul(0x100000001b3);
            };
            mix(self.pending_orders.len() as u64);
            for o in &self.pending_orders {
                mix(o.time_s.to_bits());
                mix(o.order.hash_code());
            }
            mix(self.order_log.len() as u64);
            for r in &self.order_log {
                mix(r.time_s.to_bits());
                mix(r.order.hash_code());
            }
            // Состояние дверей/насосов меняется только приказами.
            if let Some(net) = &self.flooding {
                for (i, o) in net.openings.iter().enumerate() {
                    mix(o.open as u64);
                    // Пластырь (ПАКЕТ 008): мешаем только нестандартный фактор,
                    // чтобы сценарии без пластырей (003–007) остались байт-идентичны.
                    if o.patch_factor != 1.0 {
                        mix(i as u64);
                        mix(o.patch_factor.to_bits());
                    }
                }
                for p in &net.pumps {
                    mix(p.on as u64);
                }
            }
        }
        h
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cargo_steamer_dry_structure_matches_full_rebuild_after_flooding() {
        let hull = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/cargo_steamer.json"
        ))
        .unwrap();
        let (_, mass) = crate::hydrostatics::design_float(&hull).unwrap();
        let cargo = vec![PointLoad::from_mass(21.3, 10_000.)];
        let rule = IntegrationRule::for_stations(&hull.stations());
        let mut w = ShipWorld::at_equilibrium(hull, mass, crate::RHO_SEAWATER, 1. / 120., rule)
            .unwrap()
            .with_structure(cargo.clone())
            .unwrap();

        // Имитируем мокрый предыдущий тик: сухой шаг обязан восстановить веса.
        for station in &mut w.structure.as_mut().unwrap().beam.stations {
            station.weight_per_m += 1000.0;
        }
        for i in 0..24 {
            w.body.position.z += 0.0007;
            w.body.orientation *= UnitQuaternion::from_axis_angle(&Vec3::x_axis(), 0.0002);
            let sections = w.current_sections().unwrap();
            let mut expected =
                BeamModel::from_sections(&w.hull, &sections, &cargo, w.rho, rule).unwrap();
            let previous = &w.structure.as_ref().unwrap().beam.stations;
            for (s, old) in expected.stations.iter_mut().zip(previous) {
                s.damage = old.damage;
            }
            let report = expected.analyze(rule).unwrap();
            expected.apply_damage(&report);
            w.tick_structure();
            let actual = w.structure.as_ref().unwrap();
            assert_eq!(actual.beam, expected, "station values at sample {i}");
            assert_eq!(actual.last_report.as_ref(), Some(&report), "report at sample {i}");
        }
    }

    use crate::wave::{Spectrum, SpectrumModel};
    use crate::RHO_SEAWATER;

    const L: f64 = 20.0;
    const B: f64 = 6.0;
    const D: f64 = 3.0;
    const T: f64 = 1.0;

    #[test]
    fn slam_pulse_pushes_the_bow_up_in_the_fixed_step() {
        let mut trial = world(0.25);
        let mut reference = trial.clone();
        let mut loads = super::super::SlamLoads::new(&trial.hull);
        let hit = super::super::slamming::Slam {
            time_s: 0.0,
            station_m: 4.0,
            closing_m_s: 2.5,
            velocity_head_kpa: 3.2,
            point: Vec3::new(4.0, 0.0, 0.0),
            probe: 0,
        };
        loads.receive(hit, 1, trial.mass.mass, None, None);
        trial.slam_loads = Some(loads);
        assert!(trial.step().force_z > reference.step().force_z);
        assert!(trial.body.velocity.z > reference.body.velocity.z);
        assert!(trial.body.angular_velocity.y < reference.body.angular_velocity.y);
    }

    fn world(damping_zeta: f64) -> ShipWorld {
        let hull = Hull::barge("Баржа", L, B, D, 11);
        let mass = RHO_SEAWATER * L * B * T;
        let mp = MassProperties::new(mass, 1.5);
        let mut w = ShipWorld::at_equilibrium(
            hull,
            mp,
            RHO_SEAWATER,
            1.0 / 240.0,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        let c = Damping::heave_fraction(mass, RHO_SEAWATER, L * B, damping_zeta);
        w.damping.linear.z = c;
        w
    }

    #[test]
    fn flow_below_cg_changes_roll_and_reverses_with_direction() {
        use crate::flooding::Compartment;
        let run = |enabled, dir: f64| {
            let mut n = FloodingNetwork::new(1.);
            n.spatial = true;
            n.shallow_water = true;
            n.current_feedback = enabled;
            for sign in [-1., 1.] {
                let mut c = Compartment::new("Проход", 2., 1., 0., 2.)
                    .at_x(-1.)
                    .with_water(1. - 0.5 * sign * dir);
                c.y_center = sign * 0.5;
                n.add_compartment(c);
            }
            let mut o = Opening::new(
                "Проход",
                Port::Compartment(0),
                Port::Compartment(1),
                4.,
                1.,
                OpeningKind::Passage,
            );
            o.xy = Some([0., 0.]);
            o.span = 2.;
            n.add_opening(o);
            let mut w = world(0.).with_flooding(n, ImpactMaterials::default());
            w.step();
            w
        };
        let a = run(true, 1.);
        let b = run(false, 1.);
        let c = run(true, -1.);
        assert!(a.body.velocity.y < b.body.velocity.y);
        assert!(a.body.angular_velocity.x < b.body.angular_velocity.x);
        assert!((a.body.angular_velocity.x + c.body.angular_velocity.x).abs() < 1e-11);
        assert_eq!(a.loaded_mass().mass, b.loaded_mass().mass);
        assert_eq!(run(true, 0.).body, run(false, 0.).body);
    }

    #[test]
    fn slosh_alters_roll_and_matches_the_weight_moment() {
        let run = |enabled| {
            let mut n = FloodingNetwork::new(1.);
            n.spatial = true;
            n.inertial = enabled;
            n.add_compartment(
                crate::flooding::Compartment::new("Трюм", 6., 5.6, 0.1, 2.7)
                    .at_x(-3.)
                    .with_water(23.52),
            );
            let mut w = world(0.25).with_flooding(n, ImpactMaterials::default());
            w.damping.angular = Vec3::new(3075000., 3075000., 1230000.);
            w.set_wave_field(WaveField::monochromatic(
                25.,
                std::f64::consts::FRAC_PI_2,
                0.3,
                0.,
                0.,
            ));
            w
        };
        let mut a = run(true);
        let mut b = run(false);
        let mut max_difference = 0.0_f64;
        let mut max_moment = 0.0_f64;
        for _ in 0..2400 {
            a.step();
            b.step();
            let n = a.flooding.as_ref().unwrap();
            assert_eq!(n.total_water(), 23.52);
            let d = n.surface(0).centroid - n.compartments[0].water_surface(n.up).centroid;
            let expected = (d.y * n.up.z - d.z * n.up.y) * 23.52 * RHO_SEAWATER * GRAVITY;
            assert!((n.slosh_roll_nm() - expected).abs() < 1e-7);
            max_moment = max_moment.max(expected.abs());
            max_difference = max_difference.max((a.attitude().0 - b.attitude().0).abs());
        }
        assert!(max_difference > 0.005 && max_moment > 10000.);
    }

    #[test]
    fn transverse_wave_gives_analytic_roll_moment() {
        let mut net = FloodingNetwork::new(1.);
        net.spatial = true;
        let mut w = world(0.25).with_flooding(net, ImpactMaterials::default());
        for sign in [-1., 1.] {
            w.set_wave_field(WaveField::monochromatic(
                12.,
                sign * std::f64::consts::FRAC_PI_2,
                0.2,
                0.,
                -std::f64::consts::FRAC_PI_2,
            ));
            let (_, torque, h) = w.buoyancy_force_torque();
            let expected = sign * RHO_SEAWATER * GRAVITY * L * B.powi(3) / 12. * 0.4 / B;
            assert!((torque.x - expected).abs() < 1e-6);
            assert!((h.volume - L * B * T).abs() < 1e-8);
        }
    }

    #[test]
    fn equal_water_mass_port_center_starboard() {
        use crate::flooding::Compartment;
        let heel = |y| {
            let mut net = FloodingNetwork::new(1.);
            net.spatial = true;
            let mut c = Compartment::new("проход", 16., 1., 0., 3.)
                .at_x(-8.)
                .with_water(6.);
            c.y_center = y;
            net.add_compartment(c);
            let mut w = world(0.25).with_flooding(net, ImpactMaterials::default());
            assert!((w.loaded_mass().mass - w.mass.mass - 6150.).abs() < 1e-9);
            let (f, t) = w.flood_water_force_torque();
            assert!((t.x - y * f.z).abs() < 1e-8);
            w.damping.angular.x = 3e6;
            w.run(15.);
            w.attitude().0.to_degrees()
        };
        let (port, center, starboard) = (heel(-2.), heel(0.), heel(2.));
        println!("Крен при 6 м³: {port:.5}°, {center:.5}°, {starboard:.5}°");
        assert!(port < -0.5 && starboard > 0.5);
        assert!(center.abs() < 1e-8 && (starboard + port).abs() < 1e-8);
    }

    /// Эталон: судно в равновесии стоит на аналитической осадке T = m/(ρLB).
    #[test]
    fn equilibrium_draft_matches_analytics() {
        let w = world(0.0);
        assert!((w.draft() - T).abs() < 1e-8, "draft={}", w.draft());
        let (f, t, _) = w.buoyancy_force_torque();
        assert!((f.z - w.mass.mass * GRAVITY).abs() < 1e-3);
        assert!(t.norm() < 1e-3);
    }

    /// Эталон: период вертикальной качки T_z = 2π·√(m/(ρ·g·A_wp)).
    #[test]
    fn heave_period_matches_analytics() {
        let mut w = world(0.0);
        let mass = w.mass.mass;
        let awp = L * B;
        let t_exp = std::f64::consts::TAU * (mass / (RHO_SEAWATER * GRAVITY * awp)).sqrt();
        // Поднимаем на 0.15 м и отпускаем.
        w.body.position.z += 0.15;
        let z_eq = -T + w.mass.kg; // ЦТ в мире при равновесии
        let dt = w.clock.dt;
        let mut prev = w.body.position.z - z_eq;
        let mut crossings: Vec<f64> = Vec::new();
        for i in 0..(30.0 / dt) as usize {
            w.step();
            let z = w.body.position.z - z_eq;
            if prev < 0.0 && z >= 0.0 {
                // Линейная интерполяция момента перехода через ноль.
                let frac = -prev / (z - prev);
                crossings.push((i as f64 + frac) * dt);
            }
            prev = z;
        }
        assert!(crossings.len() >= 5, "мало периодов: {}", crossings.len());
        let periods: Vec<f64> = crossings.windows(2).map(|w| w[1] - w[0]).collect();
        let mean = periods.iter().sum::<f64>() / periods.len() as f64;
        assert!(
            (mean - t_exp).abs() / t_exp < 0.02,
            "T_num={mean:.4} T_exp={t_exp:.4}"
        );
    }

    /// Демпфированная баржа возвращается на аналитическую осадку.
    #[test]
    fn damped_barge_settles_at_analytic_draft() {
        let mut w = world(0.4);
        w.body.position.z += 0.3;
        w.run(60.0);
        assert!((w.draft() - T).abs() < 1e-3, "draft={}", w.draft());
        assert!(w.body.velocity.z.abs() < 1e-3);
    }

    /// Эталон: остойчивая баржа возвращается в прямое положение.
    #[test]
    fn stable_barge_rights_itself() {
        let mut w = world(0.2);
        w.damping.angular.x = 3e6;
        // Накреняем на 5° вокруг продольной оси через ЦТ.
        let q = UnitQuaternion::from_axis_angle(&Vec3::x_axis(), -5.0_f64.to_radians());
        let cg = w.mass.cg();
        let origin = w.origin_world();
        w.body.orientation = q;
        w.body.position = origin + q.transform_vector(&cg);
        w.run(60.0);
        let (heel, _) = w.attitude();
        assert!(heel.abs() < 1e-3, "heel={heel}");
    }

    /// Незаскриптованное опрокидывание: GM < 0 → судно уходит от вертикали.
    #[test]
    fn negative_gm_causes_capsize_without_script() {
        let hull = Hull::barge("Неваляшка", L, B, D, 11);
        let mass = RHO_SEAWATER * L * B * T;
        let mp = MassProperties::new(mass, 4.5); // KG > KM
        let mut w = ShipWorld::at_equilibrium(
            hull,
            mp,
            RHO_SEAWATER,
            1.0 / 240.0,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        assert!(w.last_hydro.gm(mp.kg) < 0.0);
        w.damping.angular.x = 1e5;
        // Малейшее возмущение — 0.2°.
        let q = UnitQuaternion::from_axis_angle(&Vec3::x_axis(), -0.2_f64.to_radians());
        let origin = w.origin_world();
        w.body.orientation = q;
        w.body.position = origin + q.transform_vector(&mp.cg());
        w.run(20.0);
        let (heel, _) = w.attitude();
        assert!(
            heel.abs() > 10.0_f64.to_radians(),
            "heel={heel} — должно опрокинуться"
        );
    }

    /// Тяга разгоняет судно вперёд, руль поворачивает.
    #[test]
    fn thrust_and_rudder_move_the_ship() {
        let mut w = world(0.2);
        w.damping.linear.x = 2e4;
        w.controls.thrust_n = 2e4;
        w.run(30.0);
        assert!(w.body.velocity.x > 0.1, "v={}", w.body.velocity.x);
        let x0 = w.body.position.x;
        w.controls.rudder_rad = 0.3;
        w.run(30.0);
        assert!(w.body.angular_velocity.z.abs() > 1e-4);
        assert!(w.body.position.x > x0);
    }

    /// Детерминизм: одинаковые входы → одинаковое состояние бит-в-бит.
    #[test]
    fn simulation_is_deterministic() {
        let mut a = world(0.1);
        let mut b = world(0.1);
        a.body.position.z += 0.2;
        b.body.position.z += 0.2;
        a.controls.thrust_n = 1e4;
        b.controls.thrust_n = 1e4;
        a.run(20.0);
        b.run(20.0);
        assert_eq!(a.state_hash(), b.state_hash());
        assert_eq!(a.body.position.z.to_bits(), b.body.position.z.to_bits());
    }

    /// Смещённый груз даёт крен и в динамике (согласованность со статикой).
    #[test]
    fn shifted_cargo_produces_heel_in_dynamics() {
        let hull = Hull::barge("Баржа", L, B, D, 11);
        let mass = RHO_SEAWATER * L * B * T;
        let mp = MassProperties::new(mass, 1.5).shift_cargo_transverse(10_000.0, 3.0);
        let mut w = ShipWorld::at_equilibrium(
            hull,
            mp,
            RHO_SEAWATER,
            1.0 / 240.0,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        w.damping.angular.x = 3e6;
        w.damping.linear.z = 3e5;
        let static_heel = w.attitude().0;
        w.run(60.0);
        let (heel, _) = w.attitude();
        assert!(heel > 0.0);
        assert!(
            (heel - static_heel).abs() < 1e-3,
            "heel={heel} static={static_heel}"
        );
    }

    /// Волновое поле имеет приоритет над `sea`: профиль на станциях = `profile_along_hull`.
    #[test]
    fn wave_field_overrides_sea() {
        let mut w = world(0.1);
        let field = Spectrum::new(SpectrumModel::JonswapLite, 10.0, 30_000.0, 77).generate();
        w.set_wave_field(field.clone());
        let prof = w.sea_profile_now().expect("поле задано");
        let o = w.origin_world();
        let expect = field.profile_along_hull(
            &w.hull.stations(),
            w.heading(),
            [o.x, o.y, o.z],
            w.clock.time(),
        );
        assert_eq!(prof, expect, "профиль физики обязан совпадать с полем");
        w.clear_wave_field();
        assert!(
            w.sea_profile_now().is_none(),
            "после clear — снова упрощённый sea"
        );
    }

    /// Детерминизм с волновым полем: одинаковый seed → одинаковый хеш состояния после прогона.
    #[test]
    fn wave_field_simulation_is_deterministic() {
        let spec = Spectrum::new(SpectrumModel::PiersonMoskowitz, 9.0, 0.0, 5);
        let mut a = world(0.2);
        let mut b = world(0.2);
        a.set_wave_field(spec.generate());
        b.set_wave_field(spec.generate());
        a.run(10.0);
        b.run(10.0);
        assert_eq!(a.state_hash(), b.state_hash());
    }

    // ---------- ПАКЕТ 003: регрессия Фазы 2 и интеграция повреждений ----------

    /// Регрессия Фазы 2: без затопления золотой хеш приёмки не изменился
    /// (dt=1/120, Simpson, демпфирование greybox-сцены, 60 с → tick 7200).
    #[test]
    fn harbor_current_advects_stationary_hull_and_vanishes_normal_to_wall() {
        let hull = Hull::barge("Проба течения", 20., 6., 3., 11);
        let mass = MassProperties::new(123_000., 1.5);
        let mut w = ShipWorld::at_equilibrium(
            hull, mass, 1025., 1. / 120., IntegrationRule::Trapezoid,
        ).unwrap();
        w.enable_hull_resistance().unwrap();
        assert!(!w.set_port_current(0., 0.6));
        w.enable_port_trial();
        assert!(!w.set_port_current(f64::NAN, 0.) && !w.set_port_current(2., 0.));
        let p = w.port_trial.as_ref().unwrap();
        let probe = Vec3::new(p.berth_x, (p.quay_y + p.y_min) / 2., w.body.position.z);
        let shore = p.quay_y;
        w.body.position = probe;
        let mut still = w.clone();
        assert!(w.set_port_current(0.35, 0.6));
        let p = w.port_trial.as_ref().unwrap();
        assert_eq!(p.current_at(probe), Vec3::new(0.35, 0.6, 0.));
        assert_eq!(p.current_at(Vec3::new(probe.x, shore, 0.)), Vec3::new(0.35, 0., 0.));
        let f = w.hull_resistance_force(w.last_hydro.volume);
        let expected = 0.5 * 1025. * 20. * 0.6 * 0.6;
        assert!((f.y - expected).abs() < 1e-8 && f.x > 0.);
        w.body.velocity = Vec3::new(0.35, 0.6, 0.);
        assert_eq!(w.hull_resistance_force(w.last_hydro.volume), Vec3::zeros());
        w.body.velocity = Vec3::zeros();
        for _ in 0..600 {
            w.step();
            still.step();
        }
        assert!(w.body.position.y - still.body.position.y > 0.25);
        assert!(w.body.velocity.y > 0.10 && w.body.velocity.y < 0.61);
    }

    #[test]
    fn phase2_golden_hash_unchanged_without_flooding() {
        let hull = Hull::barge("Баржа", L, B, D, 11);
        let mp = MassProperties::new(123_000.0, 1.5);
        let mut w = ShipWorld::at_equilibrium(
            hull,
            mp,
            RHO_SEAWATER,
            1.0 / 120.0,
            IntegrationRule::Simpson,
        )
        .unwrap();
        let mass = w.mass.mass;
        let awp = L * B;
        w.damping.linear.z = Damping::heave_fraction(mass, RHO_SEAWATER, awp, 0.25);
        w.damping.linear.x = mass * 0.15;
        w.damping.linear.y = mass * 0.5;
        w.damping.angular = Vec3::new(mass * 25.0, mass * 25.0, mass * 10.0);
        w.run(60.0);
        assert_eq!(w.clock.tick, 7200);
        assert_eq!(
            w.state_hash(),
            0xb17d_eaa8_baf4_ec81,
            "хеш Фазы 2 изменился!"
        );
        assert!((w.draft() - 1.0).abs() < 0.01);
    }

    /// Баржа с графом затопления (3 отсека) для тестов повреждений.
    fn damaged_world() -> ShipWorld {
        use crate::flooding::{Bulkhead, Compartment, FloodingNetwork};
        let hull = Hull::barge("Баржа", L, B, D, 11);
        let mp = MassProperties::new(RHO_SEAWATER * L * B * T, 1.5);
        let mut w = ShipWorld::at_equilibrium(
            hull,
            mp,
            RHO_SEAWATER,
            1.0 / 120.0,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        w.damping.linear.z = Damping::heave_fraction(mp.mass, RHO_SEAWATER, L * B, 0.5);
        w.damping.angular.x = 3e6;
        let mut net = FloodingNetwork::new(T);
        let l = L / 3.0;
        net.add_compartment(Compartment::new("Корма", l, B, 0.0, D).at_x(-L / 2.0));
        net.add_compartment(Compartment::new("Средний", l, B, 0.0, D).at_x(-L / 2.0 + l));
        net.add_compartment(Compartment::new("Нос", l, B, 0.0, D).at_x(-L / 2.0 + 2.0 * l));
        net.add_bulkhead(Bulkhead::new("ПБ-1", 0, 1, 1.5, 0.0));
        net.add_bulkhead(Bulkhead::new("ПБ-2", 1, 2, 1.5, 0.0));
        w.with_flooding(net, ImpactMaterials::default())
    }

    #[test]
    fn falling_water_unloads_then_strikes_at_the_correct_beam_arm() {
        use crate::flooding::{Compartment, FlowLevel};
        let run = |side: f64, feedback: bool| {
            let mut w = damaged_world();
            let mut n = FloodingNetwork::new(0.);
            n.spatial = true;
            n.flow_floor = Some(0.);
            n.flow_levels.push(FlowLevel { z: 0.18, posts: vec![] });
            n.floor_posts = Some(vec![]);
            n.falling_streams = true;
            n.current_feedback = feedback;
            for (x,z,v) in [(-2.,0.18,0.6),(0.,0.,0.)] {
                let mut c = Compartment::new("Площадка",2.,1.,z,2.18-z).at_x(x).with_water(v);
                c.y_center = side;
                n.add_compartment(c);
            }
            let mut gate = Opening::new("Затвор", Port::Compartment(0),
                Port::Compartment(1),2.,1.18,OpeningKind::Door);
            gate.xy = Some([0.,side]);
            gate.span = 2.;
            n.add_opening(gate);
            let water = 0.6 * n.rho;
            w.flooding = Some(n);
            w.step();
            let start = w.body.velocity.z;
            w.flooding.as_mut().unwrap().openings[0].open = false;
            for tick in 1..=24 {
                let n = w.flooding.as_ref().unwrap();
                assert!((w.loaded_mass().mass - w.mass.mass - water).abs() < 1e-8);
                assert!((w.flood_water_force_torque().0.z + water * GRAVITY).abs() < 1e-8);
                let (force, torque) = n.current_load_at(Vec3::zeros());
                if feedback && tick == 1 {
                    assert!(force.z > 0.);
                    assert!((torque.x - side * force.z).abs() < 1e-8);
                }
                if n.landing_force() > 0. {
                    if feedback {
                        assert!(force.z < 0.);
                        // На свободной барже крен уже дал поперечный поток.
                        // Точный рычаг без качки проверяет отдельный эталон.
                        println!("Борт {side}, сила {force:?}, момент {torque:?}");
                        assert!((torque.x / force.z - side).abs() < 0.01);
                    }
                    return (start, w.body.angular_velocity.x);
                }
                w.step();
            }
            panic!("Удар не зарегистрирован");
        };
        let (start, right) = run(1.5,true);
        let (without, passive) = run(1.5,false);
        let (_, left) = run(-1.5,true);
        assert!(start > without);
        assert!((right + left).abs() < 1e-10);
        assert!((right - passive).abs() > 1e-12);
    }

    fn side_hit_event(t: f64) -> ImpactEvent {
        ImpactEvent {
            position: Vec3::new(0.0, B / 2.0, 0.5),
            normal: Vec3::new(0.0, 1.0, 0.0),
            velocity_ms: Vec3::new(0.0, -300.0, 0.0),
            mass_kg: 20.0,
            shape: crate::flooding::ImpactShape::Shell,
            timestamp_s: t,
        }
    }

    /// Детерминизм с затоплением: одинаковое попадание → идентичный хеш и последовательность.
    #[test]
    fn impact_simulation_is_deterministic() {
        let mut a = damaged_world();
        let mut b = damaged_world();
        let oa = a.queue_impact(side_hit_event(0.0)).unwrap();
        let ob = b.queue_impact(side_hit_event(0.0)).unwrap();
        assert_eq!(oa.breaches, ob.breaches);
        a.run(30.0);
        b.run(30.0);
        assert_eq!(a.state_hash(), b.state_hash());
        let na = a.flooding.as_ref().unwrap();
        let nb = b.flooding.as_ref().unwrap();
        for (x, y) in na.compartments.iter().zip(&nb.compartments) {
            assert_eq!(x.water.to_bits(), y.water.to_bits());
        }
    }

    /// Очередь: главная пробоина сразу, осколки — в своё модельное время.
    #[test]
    fn pending_breaches_open_at_model_time() {
        let mut w = damaged_world();
        let out = w.queue_impact(side_hit_event(0.0)).unwrap();
        assert!(out.breaches.len() >= 2);
        // До первого шага осколки ещё в очереди (их время > 0).
        let n_pending_before = w.pending_impacts.len();
        assert!(n_pending_before >= 1);
        w.step();
        // Главная пробоина (t=0) открылась, осколки могли ещё лететь.
        let net = w.flooding.as_ref().unwrap();
        assert!(net.openings.iter().any(|o| o.kind == OpeningKind::Breach));
        // После достаточного времени все пробоины открыты, очередь пуста.
        w.run(5.0);
        assert!(w.pending_impacts.is_empty());
        let net = w.flooding.as_ref().unwrap();
        assert_eq!(net.impact_log.len(), out.breaches.len());
    }

    /// Судно тонет по мере затопления: осадка растёт, вода прибывает.
    #[test]
    fn flooding_sinks_the_ship() {
        let mut w = damaged_world();
        let d0 = w.draft();
        w.queue_impact(side_hit_event(0.0));
        w.run(120.0);
        let d1 = w.draft();
        assert!(d1 > d0 + 0.05, "осадка должна расти: d0={d0} d1={d1}");
        let net = w.flooding.as_ref().unwrap();
        assert!(net.total_water() > 1.0);
        assert!(w.hull_status >= HullStatus::Compromised);
    }

    /// DTO несёт затопление и ленту попаданий; без затопления поле flooding = None.
    #[test]
    fn ship_state_dto_carries_flooding() {
        let mut w = damaged_world();
        w.queue_impact(side_hit_event(0.0));
        w.run(10.0);
        let dto = crate::export::ship_state(&w);
        let flood = dto.flooding.as_ref().expect("затопление подключено");
        assert!(!flood.impact_log.is_empty());
        assert!(flood.total_water_m3 > 0.0);
        assert_eq!(flood.hull_status, w.hull_status.as_str());
        // JSON-контракт: ключи для HUD.
        let json = crate::export::to_json(&dto);
        assert!(json.contains("impact_log") && json.contains("hull_status"));
        // Без затопления flooding не сериализуется (Фаза 2).
        let clean = world(0.1);
        let dto2 = crate::export::ship_state(&clean);
        assert!(dto2.flooding.is_none());
        assert!(!crate::export::to_json(&dto2).contains("flooding"));
    }

    // ---------- ПАКЕТ 004: связка балки с симуляцией, разлом, replay ----------

    /// Ослабленный корпус: середина (станции 9..=11) — обшивка 1 мм, шов 0.3.
    fn weak_hull() -> Hull {
        let mut hull = Hull::barge("Слабая баржа", L, B, D, 21);
        for f in &mut hull.frames[9..=11] {
            f.plate_thickness = 0.001;
            f.weld_quality = 0.3;
        }
        hull
    }

    fn end_cargo() -> Vec<PointLoad> {
        let mass = RHO_SEAWATER * L * B * T;
        vec![
            PointLoad::from_mass(-L / 2.0, mass * 0.5),
            PointLoad::from_mass(L / 2.0, mass * 0.5),
        ]
    }

    fn weak_structure_world() -> ShipWorld {
        let mp = MassProperties::new(RHO_SEAWATER * L * B * T, 1.5);
        let w = ShipWorld::at_equilibrium(
            weak_hull(),
            mp,
            RHO_SEAWATER,
            1.0 / 120.0,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        w.with_structure(end_cargo()).unwrap()
    }

    /// Разлом не заскриптован: балка в шаге симуляции рвёт только ослабленную зону.
    #[test]
    fn beam_coupling_ruptures_only_in_weak_zone() {
        let mut w = weak_structure_world();
        w.step();
        let st = w.structure.as_ref().unwrap();
        assert!(!st.log.is_empty(), "балка должна зафиксировать повреждения");
        assert!(st.log.iter().any(|e| e.kind == DamageKind::Rupture));
        for e in &st.log {
            assert!(
                (9..=11).contains(&e.station_index),
                "событие вне слабой зоны: {e:?}"
            );
        }
        // Разрыв отражён в состоянии балки.
        assert!(!st.beam.rupture_stations().is_empty());
    }

    /// Разрыв сечения открывает пробоину по линии разрыва → отсек затапливается.
    #[test]
    fn rupture_opens_breach_and_floods() {
        use crate::flooding::Compartment;
        let mp = MassProperties::new(RHO_SEAWATER * L * B * T, 1.5);
        let w = ShipWorld::at_equilibrium(
            weak_hull(),
            mp,
            RHO_SEAWATER,
            1.0 / 120.0,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        let mut net = FloodingNetwork::new(T);
        let l = L / 3.0;
        net.add_compartment(Compartment::new("Корма", l, B, 0.0, D).at_x(-L / 2.0));
        net.add_compartment(Compartment::new("Средний", l, B, 0.0, D).at_x(-L / 2.0 + l));
        net.add_compartment(Compartment::new("Нос", l, B, 0.0, D).at_x(-L / 2.0 + 2.0 * l));
        let mut w = w
            .with_flooding(net, ImpactMaterials::default())
            .with_structure(end_cargo())
            .unwrap();
        w.step();
        assert!(
            w.flooding
                .as_ref()
                .unwrap()
                .openings
                .iter()
                .any(|o| o.kind == OpeningKind::Breach),
            "разрыв должен открыть пробоину"
        );
        w.run(5.0);
        assert!(
            w.flooding.as_ref().unwrap().total_water() > 0.0,
            "отсек должен затопиться"
        );
    }

    /// Детерминизм с прочностью: одинаковый мир → идентичный хеш после прогона.
    #[test]
    fn structure_simulation_is_deterministic() {
        let mut a = weak_structure_world();
        let mut b = weak_structure_world();
        a.run(10.0);
        b.run(10.0);
        assert_eq!(a.state_hash(), b.state_hash());
        let sa = a.structure.as_ref().unwrap();
        let sb = b.structure.as_ref().unwrap();
        assert_eq!(sa.log, sb.log);
    }

    /// Сегменты после разрыва наследуют скорость тела в своём ЦТ: v + ω×r.
    #[test]
    fn breakup_segments_inherit_velocity() {
        let mut w = weak_structure_world();
        w.step();
        w.body.velocity = Vec3::new(1.0, 0.0, -0.5);
        w.body.angular_velocity = Vec3::new(0.0, 0.1, 0.0);
        let segs = w.breakup_segments();
        assert!(segs.len() >= 2, "разрыв делит корпус на сегменты");
        // Масса сегментов ≈ полный вес балки / g.
        let total: f64 = segs.iter().map(|s| s.mass_kg).sum();
        let st = w.structure.as_ref().unwrap();
        let xs: Vec<f64> = st.beam.stations.iter().map(|s| s.x).collect();
        let wpm: Vec<f64> = st.beam.stations.iter().map(|s| s.weight_per_m).collect();
        let full = crate::hydrostatics::integrate(&xs, &wpm, IntegrationRule::Trapezoid).unwrap()
            / GRAVITY;
        assert!((total - full).abs() < 1e-6 * full, "{total} vs {full}");
        // Кинематическое наследование скорости для каждого сегмента.
        for s in &segs {
            let cg_ship = Vec3::new(s.cg_ship[0], s.cg_ship[1], s.cg_ship[2]);
            let cg_world = w.origin_world() + w.body.orientation.transform_vector(&cg_ship);
            let r = cg_world - w.body.position;
            let v_exp = w.body.velocity + w.body.angular_velocity.cross(&r);
            assert!((s.velocity[0] - v_exp.x).abs() < 1e-9);
            assert!((s.velocity[1] - v_exp.y).abs() < 1e-9);
            assert!((s.velocity[2] - v_exp.z).abs() < 1e-9);
        }
    }

    /// DTO несёт прочность и сегменты; без прочности поле structural = None.
    #[test]
    fn ship_state_dto_carries_structural() {
        let mut w = weak_structure_world();
        w.step();
        let dto = crate::export::ship_state(&w);
        assert!(dto.structural.is_some());
        assert!(!dto.breakup_segments.is_empty());
        let json = crate::export::to_json(&dto);
        assert!(json.contains("structural") && json.contains("utilization"));
        assert!(json.contains("breakup_segments"));
        // Без прочности structural не сериализуется (Фаза 2).
        let clean = world(0.1);
        let dto2 = crate::export::ship_state(&clean);
        assert!(dto2.structural.is_none());
        assert!(dto2.breakup_segments.is_empty());
        let j2 = crate::export::to_json(&dto2);
        assert!(!j2.contains("structural") && !j2.contains("breakup_segments"));
    }

    /// ПАКЕТ 010: сценарий приёмки Фазы 5 в конвенциях моста (Simpson, граф как
    /// blueprints/barge_flooding.json): ослабленная баржа 21 станция + концевой
    /// груз → разлом только в слабой зоне на первом шаге → обломки принимают
    /// воду через срезы; детерминизм хеша. Защищает числа GDScript-приёмки
    /// `tests/acceptance_phase5_scene.gd` (часть A) на уровне ядра.
    #[test]
    fn phase5_breakup_scenario_simpson() {
        use crate::flooding::{Compartment, FloodingNetwork, ImpactMaterials};
        let build = || {
            let mut hull = Hull::barge("Слабая баржа", L, B, D, 21);
            for f in &mut hull.frames[9..=11] {
                f.plate_thickness = 0.001;
                f.weld_quality = 0.3;
            }
            let mp = MassProperties::new(RHO_SEAWATER * L * B * T, 1.5);
            let w = ShipWorld::at_equilibrium(
                hull,
                mp,
                RHO_SEAWATER,
                1.0 / 120.0,
                IntegrationRule::Simpson,
            )
            .unwrap();
            let mut net = FloodingNetwork::new(T);
            let l = L / 3.0;
            net.add_compartment(Compartment::new("Корма", l, B, 0.0, D).at_x(-L / 2.0));
            net.add_compartment(Compartment::new("Средний", l, B, 0.0, D).at_x(-L / 2.0 + l));
            net.add_compartment(Compartment::new("Нос", l, B, 0.0, D).at_x(-L / 2.0 + 2.0 * l));
            let m = w.mass.mass;
            // Концевой груз 2×0.7·m (86.1 т): на Simpson момент меньше, чем на
            // трапециях (вес концов h/3 против h/2) — 0.5 даёт лишь трещины.
            // 0.7 → max_u ≈ 1.84 > 1.6 (ultimate/yield) с запасом.
            let cargo = vec![
                PointLoad::from_mass(-L / 2.0, m * 0.7),
                PointLoad::from_mass(L / 2.0, m * 0.7),
            ];
            w.with_flooding(net, ImpactMaterials::default())
                .with_structure(cargo)
                .unwrap()
                .with_breakup()
        };
        let mut w = build();
        w.step();
        assert!(
            w.debris.is_some(),
            "разлом должен произойти на первом шаге (Simpson)"
        );
        let st = w.structure.as_ref().unwrap();
        assert!(st.log.iter().any(|e| e.kind == DamageKind::Rupture));
        for e in &st.log {
            assert!(
                (9..=11).contains(&e.station_index),
                "событие вне слабой зоны: {e:?}"
            );
        }
        let n_frag = w.debris.as_ref().unwrap().fragments.len();
        assert!(
            (2..=4).contains(&n_frag),
            "фрагментов 2..4, получено {n_frag}"
        );
        w.run(5.0);
        let field = w.debris.as_ref().unwrap();
        assert!(
            field.total_water() > 0.0,
            "срезы открыты морю — обломки принимают воду"
        );
        assert_eq!(w.clock.tick, 601);
        let mut b = build();
        b.step();
        b.run(5.0);
        assert_eq!(
            w.state_hash(),
            b.state_hash(),
            "детерминизм сценария Фазы 5"
        );
    }

    /// ПАКЕТ 009: таймлайн приёмочного сценария Damage Control Console.
    /// GDScript-приёмка `tests/acceptance_phase4_scene.gd` (часть B) повторяет
    /// этот сценарий через мост; здесь защищены сами числа сценария:
    /// пробоина 0.06 м² в днище среднего → уровень 0.1 м (отметка двери) на
    /// t ≈ 21.5 с → переток в корму; дверь (5 с) замораживает корму; насос
    /// (10 с) снижает дебит на ~0.08 м³/с; клапан контрзатопления (90 с)
    /// снова наполняет корму. Граф — как blueprints/barge_flooding.json.
    #[test]
    fn phase4_dc_console_scenario_timeline() {
        use crate::flooding::{
            Bulkhead, Compartment, FloodingNetwork, ImpactMaterials, Opening, OpeningKind, Port,
            Pump,
        };
        let hull = Hull::barge("Баржа", L, B, D, 11);
        let mp = MassProperties::new(RHO_SEAWATER * L * B * T, 1.5);
        let mut w = ShipWorld::at_equilibrium(
            hull,
            mp,
            RHO_SEAWATER,
            1.0 / 120.0,
            IntegrationRule::Simpson,
        )
        .unwrap();
        let mass = w.mass.mass;
        w.damping.linear.z = Damping::heave_fraction(mass, RHO_SEAWATER, L * B, 0.25);

        let mut net = FloodingNetwork::new(T);
        let l = L / 3.0;
        let aft = net.add_compartment(Compartment::new("Корма", l, B, 0.0, D).at_x(-L / 2.0));
        let mid = net.add_compartment(Compartment::new("Средний", l, B, 0.0, D).at_x(-L / 2.0 + l));
        let nose =
            net.add_compartment(Compartment::new("Нос", l, B, 0.0, D).at_x(-L / 2.0 + 2.0 * l));
        net.add_bulkhead(Bulkhead::new("ПБ-1", aft, mid, 1.5, 0.0));
        net.add_bulkhead(Bulkhead::new("ПБ-2", mid, nose, 1.5, 0.0));
        net.add_opening(Opening::new(
            "Дверь в корму",
            Port::Compartment(mid),
            Port::Compartment(aft),
            0.4,
            0.1,
            OpeningKind::Door,
        ));
        net.add_opening(
            Opening::new(
                "Контрзатопление",
                Port::Sea,
                Port::Compartment(aft),
                0.05,
                0.2,
                OpeningKind::Valve,
            )
            .closed(),
        );
        net.add_pump(Pump::new("Носовой насос", nose, Port::Sea, 0.08, 6_000.0));
        net.add_pump(Pump::new("Средний насос", mid, Port::Sea, 0.08, 6_000.0));
        let mut w = w.with_flooding(net, ImpactMaterials::default());

        let water = |w: &ShipWorld, c: usize| w.flooding.as_ref().unwrap().compartments[c].water;
        let flow = |w: &ShipWorld, c: usize| {
            w.flooding
                .as_ref()
                .unwrap()
                .last_net_flow
                .get(c)
                .copied()
                .unwrap_or(0.0)
        };

        // Контролируемая пробоина в днище среднего (как CLI flood / F6 в сцене).
        let br = w.flooding.as_mut().unwrap().breach(mid, 0.06, 0.0);
        assert_eq!(br, 2);
        w.run(30.0); // t = 30: уровень среднего > 0.1 м, переток через дверь пошёл
        assert!(water(&w, aft) > 0.0, "переток в корму через открытую дверь");
        assert!(water(&w, mid) > 0.1);

        // Дверь: приказ на t=30 (тик 3600), задержка 5 с. Исполнение — в шаге,
        // НАЧИНАЮЩЕМСЯ на тике 4200 (tick_orders до инкремента тика), поэтому
        // после run(5.0) дверь ещё открыта, а после дополнительного step — закрыта.
        w.queue_order(
            Order::SetOpening {
                index: 0,
                open: false,
            },
            5.0,
        )
        .unwrap();
        w.run(5.0);
        assert!(
            w.flooding.as_ref().unwrap().openings[0].open,
            "до шага исполнения"
        );
        w.step(); // тик 4201: приказ исполнен
        assert!(!w.flooding.as_ref().unwrap().openings[0].open);
        w.run(5.0); // t ≈ 40
        let w40 = water(&w, aft);
        assert!(w40 > 0.0);
        w.run(20.0); // t ≈ 60: корма заморожена (дверь закрыта, клапан закрыт)
        assert!((water(&w, aft) - w40).abs() < 1e-9, "корма не меняется");
        assert!(
            w.flooding.as_ref().unwrap().compartments[mid].level() < 1.5,
            "напор на переборку ниже предела"
        );
        let flow60 = flow(&w, mid);

        // Насос среднего: приказ на t≈60, задержка 10 с → включён через 10 с + 1 тик.
        w.queue_order(Order::SetPump { index: 1, on: true }, 10.0)
            .unwrap();
        w.run(10.0);
        w.step();
        assert!(w.flooding.as_ref().unwrap().pumps[1].on);
        w.run(10.0); // t ≈ 80
        let flow80 = flow(&w, mid);
        assert!(
            flow80 < flow60 - 0.05,
            "насос снизил дебит: {flow60:.4} → {flow80:.4}"
        );

        // Контрзатопление: клапан море→корма, приказ на t≈80, задержка 90 с.
        w.queue_order(
            Order::SetOpening {
                index: 1,
                open: true,
            },
            90.0,
        )
        .unwrap();
        w.run(90.0);
        // До шага исполнения клапан закрыт, корма заморожена. Сам шаг исполнения
        // открывает клапан И сразу пропускает воду (tick_orders до tick_damage).
        let aft170 = water(&w, aft);
        assert!((aft170 - w40).abs() < 1e-9, "до клапана корма заморожена");
        assert!(!w.flooding.as_ref().unwrap().openings[1].open);
        w.step();
        assert!(w.flooding.as_ref().unwrap().openings[1].open);
        w.run(10.0); // t ≈ 180
        assert!(
            water(&w, aft) > aft170 + 0.1,
            "контрзатопление наполняет корму"
        );
        assert_eq!(w.clock.tick, 21603);
    }
}
