//! Контракт обмена ядра с движком (Godot) и с UI.
//!
//! Ядро не знает про Godot: оно отдаёт плоские DTO (числа в привычных UI единицах:
//! градусы, тонны, кН·м, МПа, проценты). gdext-мост только перекладывает их
//! в `Vector3`/`PackedFloat64Array` и обратно — никакой физики на стороне движка.
//!
//! Единицы в DTO — «человеческие», внутри ядра — СИ. Граница перевода — здесь.

use crate::flooding::{FloodEventKind, FloodingNetwork};
use crate::geometry::Hull;
use crate::hydrostatics::{
    stability_warnings, FloatState, Hydrostatics, IntegrationRule, MassProperties, Warning,
    WarningLevel,
};
use crate::simulation::{BlackBox, BlackBoxEvent, BlackBoxFrame, ShipWorld};
use crate::structure::{AnalysisReport, SectionDamage};
use serde::{Deserialize, Serialize};

fn level_str(l: WarningLevel) -> &'static str {
    match l {
        WarningLevel::Info => "info",
        WarningLevel::Green => "green",
        WarningLevel::Yellow => "yellow",
        WarningLevel::Orange => "orange",
        WarningLevel::Red => "red",
    }
}

fn damage_str(d: SectionDamage) -> &'static str {
    match d {
        SectionDamage::Intact => "intact",
        SectionDamage::Cracked => "cracked",
        SectionDamage::Ruptured => "ruptured",
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WarningDto {
    /// green | yellow | orange | red | info — статусная палитра (v7, раздел 9.9).
    pub level: String,
    pub code: String,
    pub message: String,
}

impl From<&Warning> for WarningDto {
    fn from(w: &Warning) -> Self {
        Self {
            level: level_str(w.level).to_string(),
            code: w.code.to_string(),
            message: w.message.clone(),
        }
    }
}

/// Гидростатическая панель (Фаза 3) и отчёт «чёрного ящика».
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct HydroSnapshot {
    pub draft_m: f64,
    pub heel_deg: f64,
    pub trim_deg: f64,
    pub displacement_t: f64,
    pub volume_m3: f64,
    /// Центр величины в корабельной СК (x в нос, y на правый борт, z вверх), м.
    pub cb: [f64; 3],
    #[serde(default)]
    pub cg: [f64; 3],
    pub kb_m: f64,
    pub bm_t_m: f64,
    pub km_t_m: f64,
    #[serde(default)]
    pub kg_m: f64,
    pub gm_m: f64,
    pub gm_fluid_m: f64,
    pub gm_longitudinal_m: f64,
    pub awp_m2: f64,
    pub lcf_m: f64,
    /// Запас плавучести, % от полного объёма корпуса.
    pub reserve_buoyancy_pct: f64,
    pub free_surface_loss_gm_m: f64,
    pub warnings: Vec<WarningDto>,
}

/// Эпюры корпусной балки для графиков и теплокарты напряжений.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BeamSnapshot {
    pub x_m: Vec<f64>,
    pub shear_kn: Vec<f64>,
    pub moment_knm: Vec<f64>,
    pub sigma_deck_mpa: Vec<f64>,
    pub sigma_keel_mpa: Vec<f64>,
    /// 0..1 — доля от предела текучести; >1 = превышение.
    pub utilization: Vec<f64>,
    pub damage: Vec<String>,
    pub critical_x_m: f64,
    pub max_utilization: f64,
    /// Человекочитаемая причина (кнопка «Почему это произошло?»).
    pub explain: String,
}

/// Кривая остойчивости GZ(θ) для графика «почему опрокинулось» (ПАКЕТ 010).
/// Углы — градусы, плечи — метры; дифферент при расчёте нулевой (как в `gz_curve`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct GzCurveDto {
    pub heel_deg: Vec<f64>,
    pub gz_m: Vec<f64>,
    pub max_gz_m: f64,
    pub max_gz_angle_deg: f64,
    /// Угол заката остойчивости (первый GZ ≤ 0 после положительной области), град.
    /// `null` — в пределах диапазона кривая не зашла в минус.
    pub vanishing_angle_deg: Option<f64>,
}

/// Отчёт «чёрного ящика» для панели «Почему это произошло?» (ПАКЕТ 010):
/// кадры + лента событий + человекочитаемая цепочка причин одним JSON.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BlackBoxReportDto {
    pub frames: Vec<BlackBoxFrame>,
    pub events: Vec<BlackBoxEvent>,
    pub causal_chain: String,
}

/// Схема отсеков для Damage Control Console.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FloodingSnapshot {
    /// ЛБ, ПБ. Объёмы разделены плоскостью Y = 0.
    #[serde(default)]
    pub water_by_side_m3: [f64; 2],
    #[serde(default)]
    pub gunwale_clearance_m: [Option<f64>; 2],
    #[serde(default)]
    pub slosh_roll_knm: Option<f64>,
    /// Поперечная реакция на корпус, плюс к правому борту.
    #[serde(default)]
    pub current_sway_kn: Option<f64>,
    pub time_s: f64,
    pub sea_level_m: f64,
    pub total_water_m3: f64,
    #[serde(default)]
    pub water_mass_t: f64,
    #[serde(default)]
    pub water_center_m: Option<[f64; 3]>,
    /// Свободные поверхности: потеря GM, м.
    /// Потеря GM на свободные поверхности, м (ΔGM = Σi/V).
    pub free_surface_loss_gm_m: f64,
    pub compartments: Vec<CompartmentDto>,
    pub bulkheads: Vec<BulkheadDto>,
    pub pumps_on: usize,
    pub power_used_kwh: f64,
    pub breach_inflow_m3s: f64,
    pub events: Vec<EventDto>,
    /// Лента попаданий для HUD (ПАКЕТ 003): время, отсек, радиус пробоины.
    pub impact_log: Vec<ImpactDto>,
    /// Состояние корпуса: intact | compromised | critical.
    pub hull_status: String,
    /// Отверстия графа для Damage Control Console (ПАКЕТ 009): двери/клапаны/
    /// пробоины с состоянием и пластырем. Индексы стабильны — по ним адресуются приказы.
    #[serde(default)]
    pub openings: Vec<OpeningDto>,
    /// Насосы графа для Damage Control Console (ПАКЕТ 009).
    #[serde(default)]
    pub pumps: Vec<PumpDto>,
}

/// Отверстие графа затопления для консоли (ПАКЕТ 009).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct OpeningDto {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub span_index: Option<usize>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub profile_hatch: Option<usize>,
    #[serde(default)]
    pub component_id: Option<u32>,
    pub index: usize,
    pub name: String,
    /// breach | door | hatch | valve | vent | bulkhead_rupture.
    pub kind: String,
    pub open: bool,
    pub area_m2: f64,
    /// Множитель пластыря (ПАКЕТ 008): 1.0 = без пластыря.
    pub patch_factor: f64,
    /// Эффективная площадь = area × patch_factor, м².
    pub effective_area_m2: f64,
    #[serde(default)]
    pub flow_m3s: f64,
    #[serde(default)]
    pub cracked: bool,
    #[serde(default)]
    pub operable: bool,
    #[serde(default)]
    pub shattered: bool,
    #[serde(default)]
    pub door_status: Option<String>,
    #[serde(default)]
    pub door_gap_mm: f64,
    /// Отметка центра отверстия, м (корабельная Z).
    pub z_m: f64,
    /// Порт A: −1 = море, иначе индекс отсека.
    pub a: i64,
    /// Порт B: −1 = море, иначе индекс отсека.
    pub b: i64,
}

/// Насос графа затопления для консоли (ПАКЕТ 009).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PumpDto {
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub intakes: Vec<crate::flooding::Intake>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bilge: Option<crate::flooding::Bilge>,
    pub index: usize,
    pub name: String,
    /// Отсек, из которого качаем.
    pub from: usize,
    /// Куда качаем: −1 = за борт (море), иначе индекс отсека.
    pub to: i64,
    pub capacity_m3s: f64,
    pub power_w: f64,
    pub on: bool,
}

/// Порт → плоский код для GDScript: −1 = море, иначе индекс отсека.
fn port_code(p: crate::flooding::Port) -> i64 {
    match p {
        crate::flooding::Port::Sea => -1,
        crate::flooding::Port::Compartment(i) => i as i64,
    }
}

/// Запись ленты попаданий (ПАКЕТ 003).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ImpactDto {
    pub time_s: f64,
    pub compartment: usize,
    pub compartment_name: String,
    pub radius_m: f64,
    pub area_m2: f64,
    /// Главная пробоина или осколочная.
    pub primary: bool,
}

/// Фрагмент корпуса после разлома (ПАКЕТ 005) — для рендера обломков в движке.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DebrisDto {
    pub index: usize,
    /// Продольные границы фрагмента в исходной корабельной СК, м.
    pub x_min_m: f64,
    pub x_max_m: f64,
    /// Сухая масса фрагмента, т.
    pub mass_t: f64,
    /// ЦТ фрагмента в мировых координатах, м.
    pub position: [f64; 3],
    /// Кватернион «фрагмент → мир» (x, y, z, w).
    pub quaternion_xyzw: [f64; 4],
    pub velocity: [f64; 3],
    pub heel_deg: f64,
    pub trim_deg: f64,
    pub draft_m: f64,
    pub total_water_m3: f64,
    pub hull_status: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CompartmentDto {
    #[serde(default)]
    pub smoke_g: f64,
    /// Границы расчётной ячейки для плана живучести.
    #[serde(default)]
    pub bounds_m: [f64; 6],
    /// Свободная поверхность у торцов ячейки на её средней линии Y.
    #[serde(default)]
    pub surface_z_m: [f64; 2],
    /// Контур открытого канала. Доля длины ячейки и отметка Z в метрах.
    #[serde(default)]
    pub channel_profile: Vec<[f64; 2]>,
    /// Свободная поверхность на миделе ячейки от ЛБ к ПБ, затем
    /// равновесный уровень в тех же двух точках для сравнения.
    #[serde(default)]
    pub transverse_z_m: [f64; 4],
    pub index: usize,
    pub name: String,
    pub level_m: f64,
    /// 0..1 — доля заполненного объёма.
    pub fill: f64,
    pub water_m3: f64,
    pub current_m_s: [f64; 2],
    /// Приток (+) / откачка (−), м³/с.
    pub net_flow_m3s: f64,
    /// Избыточное давление воздуха, кПа.
    pub air_overpressure_kpa: f64,
    /// Напор на переборку / предел (1.0 = срыв).
    pub bulkhead_load: f64,
    /// Прогноз времени до полного заполнения, с (null — не заполняется).
    pub time_to_full_s: Option<f64>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BulkheadDto {
    pub name: String,
    pub state: String,
    pub head_ratio: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct EventDto {
    pub time_s: f64,
    pub kind: String,
    pub message: String,
}

/// Состояние твёрдого тела для движка (позиция ЦТ + кватернион).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ShipStateDto {
    pub tick: u64,
    pub time_s: f64,
    /// ЦТ в мировых координатах, м.
    pub position: [f64; 3],
    /// Кватернион «корабль → мир», порядок (x, y, z, w) — как в Godot.
    pub quaternion_xyzw: [f64; 4],
    pub heel_deg: f64,
    pub trim_deg: f64,
    pub draft_m: f64,
    pub velocity: [f64; 3],
    pub state_hash: u64,
    /// Затопление и повреждения (ПАКЕТ 003). `None` — судно без графа отсеков;
    /// поле не сериализуется, поэтому JSON Фазы 2 остаётся прежним.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub flooding: Option<FloodingSnapshot>,
    /// Прочность корпусной балки (ПАКЕТ 004). `None` — без расчёта прочности;
    /// поле не сериализуется, поэтому JSON Фазы 2 остаётся прежним.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub structural: Option<BeamSnapshot>,
    /// Сегменты корпуса после разрыва (ПАКЕТ 004). Пусто — корпус цел.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub breakup_segments: Vec<crate::simulation::HullSegment>,
    /// Обломки после разлома (ПАКЕТ 005). Пусто — корпус цел; не сериализуется.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub debris: Vec<DebrisDto>,
    /// Очередь отложенных приказов damage-control (ПАКЕТ 007). Не сериализуется, когда пуста.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub pending_orders: Vec<crate::simulation::ScheduledOrder>,
    /// Журнал исполненных приказов (ПАКЕТ 007). Не сериализуется, когда пуст.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub order_log: Vec<crate::simulation::OrderRecord>,
}

pub fn hydro_snapshot(
    hull: &Hull,
    mass: &MassProperties,
    state: &FloatState,
    free_surface_moment_sum: f64,
    rho: f64,
) -> HydroSnapshot {
    let h: &Hydrostatics = &state.hydro;
    let warnings = stability_warnings(hull, h, mass, free_surface_moment_sum);
    let total = hull.enclosed_volume();
    HydroSnapshot {
        draft_m: state.draft_midship(),
        heel_deg: state.heel.to_degrees(),
        trim_deg: state.trim.to_degrees(),
        displacement_t: h.displacement_kg(rho) / 1000.0,
        volume_m3: h.volume,
        cb: [h.cb.x, h.cb.y, h.cb.z],
        cg: [mass.lcg, mass.tcg, mass.kg],
        kb_m: h.kb,
        bm_t_m: h.bm_t,
        km_t_m: h.km_t,
        kg_m: mass.kg,
        gm_m: h.gm(mass.kg),
        gm_fluid_m: crate::hydrostatics::gm_fluid(h.gm(mass.kg), free_surface_moment_sum, h.volume),
        gm_longitudinal_m: h.gm_longitudinal(mass.kg),
        awp_m2: h.awp,
        lcf_m: h.lcf,
        reserve_buoyancy_pct: if total > 1e-9 {
            100.0 * (total - h.volume) / total
        } else {
            0.0
        },
        free_surface_loss_gm_m: crate::hydrostatics::free_surface_correction(
            free_surface_moment_sum,
            h.volume,
        ),
        warnings: warnings.iter().map(WarningDto::from).collect(),
    }
}

pub fn beam_snapshot(report: &AnalysisReport) -> BeamSnapshot {
    let i = report.critical_station;
    BeamSnapshot {
        x_m: report.x.clone(),
        shear_kn: report.shear.iter().map(|v| v / 1e3).collect(),
        moment_knm: report.moment.iter().map(|v| v / 1e3).collect(),
        sigma_deck_mpa: report.sigma_deck.iter().map(|v| v / 1e6).collect(),
        sigma_keel_mpa: report.sigma_keel.iter().map(|v| v / 1e6).collect(),
        utilization: report.utilization.clone(),
        damage: report
            .damage
            .iter()
            .map(|d| damage_str(*d).to_string())
            .collect(),
        critical_x_m: report.x[i],
        max_utilization: report.max_utilization,
        explain: report.explain(),
    }
}

/// Кривая GZ по углам (ПАКЕТ 010). Расчёт — `hydrostatics::gz` (тот же, что в
/// harness); углы без равновесия обрывают кривую (дальше судно не плавает).
/// Пустой список углов → пустая кривая, не паника.
pub fn gz_curve_snapshot(
    hull: &Hull,
    mass: &MassProperties,
    rho: f64,
    angles_rad: &[f64],
    rule: IntegrationRule,
) -> GzCurveDto {
    let mut heel_deg = Vec::new();
    let mut gz_m = Vec::new();
    for &a in angles_rad {
        match crate::hydrostatics::gz(hull, mass, rho, a, 0.0, rule) {
            Ok(g) => {
                heel_deg.push(a.to_degrees());
                gz_m.push(g);
            }
            Err(_) => break,
        }
    }
    let mut max_gz_m = 0.0;
    let mut max_gz_angle_deg = 0.0;
    for (i, &g) in gz_m.iter().enumerate() {
        if g > max_gz_m {
            max_gz_m = g;
            max_gz_angle_deg = heel_deg[i];
        }
    }
    // Закат: первый неположительный GZ после того, как кривая была положительной.
    let mut seen_positive = false;
    let mut vanishing_angle_deg = None;
    for (i, &g) in gz_m.iter().enumerate() {
        if g > 0.0 {
            seen_positive = true;
        } else if seen_positive {
            vanishing_angle_deg = Some(heel_deg[i]);
            break;
        }
    }
    GzCurveDto {
        heel_deg,
        gz_m,
        max_gz_m,
        max_gz_angle_deg,
        vanishing_angle_deg,
    }
}

/// Отчёт «чёрного ящика» одним JSON (ПАКЕТ 010).
pub fn blackbox_report(bb: &BlackBox) -> BlackBoxReportDto {
    BlackBoxReportDto {
        frames: bb.frames.clone(),
        events: bb.events.clone(),
        causal_chain: bb.causal_chain(),
    }
}

/// Обломки для рендера (ПАКЕТ 005/010): тот же DTO, что в `ship_state.debris`.
pub fn debris_dtos(world: &ShipWorld) -> Vec<DebrisDto> {
    world
        .debris
        .as_ref()
        .map(|field| {
            field
                .fragments
                .iter()
                .enumerate()
                .map(|(i, f)| {
                    let q = f.body.orientation.into_inner();
                    let (heel, trim) = f.attitude();
                    let xs = f.hull.stations();
                    DebrisDto {
                        index: i,
                        x_min_m: xs[0],
                        x_max_m: xs[xs.len() - 1],
                        mass_t: f.mass.mass / 1000.0,
                        position: [f.body.position.x, f.body.position.y, f.body.position.z],
                        quaternion_xyzw: [q.i, q.j, q.k, q.w],
                        velocity: [f.body.velocity.x, f.body.velocity.y, f.body.velocity.z],
                        heel_deg: heel.to_degrees(),
                        trim_deg: trim.to_degrees(),
                        draft_m: f.draft(),
                        total_water_m3: f.flooding.as_ref().map(|n| n.total_water()).unwrap_or(0.0),
                        hull_status: f.hull_status.as_str().to_string(),
                    }
                })
                .collect()
        })
        .unwrap_or_default()
}

/// `submerged_volume` — погружённый объём корпуса, м³ (нужен, чтобы перевести
/// сумму моментов свободных поверхностей в потерю GM).
pub fn flooding_snapshot(net: &FloodingNetwork, submerged_volume: f64) -> FloodingSnapshot {
    let status = net.status();
    let sheets = net.sheets();
    let fs_loss = crate::hydrostatics::free_surface_correction(
        net.free_surface_moment_sum(),
        submerged_volume,
    );
    FloodingSnapshot {
        water_by_side_m3: net.water_by_side(),
        gunwale_clearance_m: net.gunwale_clearance(),
        current_sway_kn: net
            .current_feedback
            .then(|| net.current_load_at(Default::default()).0.y * 0.001),
        slosh_roll_knm: (net.inertial && net.spatial).then(|| net.slosh_roll_nm() * 0.001),
        time_s: net.time,
        sea_level_m: net.sea_level,
        total_water_m3: net.total_water(),
        water_mass_t: net.total_water() * net.rho / 1000.,
        water_center_m: net.water_center().map(|v| [v.x, v.y, v.z]),
        // Потеря GM требует объёма погружения судна — движок передаёт его отдельно,
        // здесь даём только сумму моментов инерции, приведённую к воде.
        free_surface_loss_gm_m: fs_loss,
        compartments: status
            .iter()
            .map(|c| CompartmentDto {
                smoke_g: net.compartments[c.index].smoke_kg * 1000.,
                channel_profile: sheets
                    .get(c.index)
                    .filter(|s| s.active() && net.compartments[c.index].water > 0.)
                    .map(|s| s.profile(&net.compartments[c.index]))
                    .unwrap_or_default(),
                transverse_z_m: {
                    let cell = &net.compartments[c.index];
                    if !net.spatial
                        || net.up.z <= 1e-6
                        || cell.water <= 0.
                        || cell.free_volume() <= 0.
                    {
                        [cell.level(); 4]
                    } else {
                        let still = cell.water_surface(net.up);
                        let z = |n: crate::hydrostatics::Vec3, head: f64, sign: f64| {
                            let y = cell.y_center + sign * cell.breadth * 0.5;
                            (head - n.x * cell.center().x - n.y * y) / n.z
                        };
                        let normal = net.surface_normal(c.index);
                        let head = net.surface(c.index).elevation;
                        [
                            z(normal, head, -1.),
                            z(normal, head, 1.),
                            z(net.up, still.elevation, -1.),
                            z(net.up, still.elevation, 1.),
                        ]
                    }
                },
                surface_z_m: {
                    let cell = &net.compartments[c.index];
                    let up = net.surface_normal(c.index);
                    if !net.spatial || up.z <= 1e-6 || cell.water <= 0. || cell.free_volume() <= 0.
                    {
                        [cell.level(); 2]
                    } else {
                        let head = net.surface(c.index).elevation;
                        [cell.x_start, cell.x_end()]
                            .map(|x| (head - up.x * x - up.y * cell.y_center) / up.z)
                    }
                },
                bounds_m: {
                    let cell = &net.compartments[c.index];
                    [
                        cell.x_start,
                        cell.y_center - 0.5 * cell.breadth,
                        cell.base_z,
                        cell.x_end(),
                        cell.y_center + 0.5 * cell.breadth,
                        cell.base_z + cell.height,
                    ]
                },
                index: c.index,
                name: c.name.clone(),
                level_m: c.level,
                fill: c.fill,
                water_m3: c.water,
                current_m_s: net.current(c.index),
                net_flow_m3s: c.net_flow,
                air_overpressure_kpa: (c.air_pressure - crate::P_ATM) / 1e3,
                bulkhead_load: c.bulkhead_head_ratio,
                time_to_full_s: net.time_to_full(c.index),
            })
            .collect(),
        bulkheads: net
            .bulkheads
            .iter()
            .map(|b| BulkheadDto {
                name: b.name.clone(),
                state: match b.state {
                    crate::flooding::BulkheadState::Intact => "intact",
                    crate::flooding::BulkheadState::Deformed => "deformed",
                    crate::flooding::BulkheadState::Ruptured => "ruptured",
                }
                .to_string(),
                head_ratio: net.max_bulkhead_head_ratio(b.a),
            })
            .collect(),
        pumps_on: net.pumps.iter().filter(|p| p.on).count(),
        power_used_kwh: net.energy_j / 3.6e6,
        breach_inflow_m3s: net.breach_inflow(),
        events: net
            .history
            .iter()
            .map(|(time, message)| EventDto {
                time_s: *time,
                kind: "flood".into(),
                message: message.clone(),
            })
            .collect(),
        impact_log: net
            .impact_log
            .iter()
            .map(|r| ImpactDto {
                time_s: r.time_s,
                compartment: r.compartment,
                compartment_name: r.compartment_name.clone(),
                radius_m: r.radius_m,
                area_m2: r.area_m2,
                primary: r.primary,
            })
            .collect(),
        hull_status: flooding_hull_status(net, submerged_volume)
            .as_str()
            .to_string(),
        openings: net
            .openings
            .iter()
            .enumerate()
            .map(|(i, o)| OpeningDto {
                span_index: o.span_index,
                profile_hatch: o.profile_hatch,
                index: i,
                name: o.name.clone(),
                kind: o.kind.as_str().to_string(),
                open: o.open,
                area_m2: o.area,
                patch_factor: o.patch_factor,
                effective_area_m2: o.effective_area(),
                flow_m3s: o.moved,
                cracked: o.cracked,
                operable: o.operable,
                shattered: o.shattered,
                door_status: o.door_seal.map(|s| {
                    (if o.open {
                        "open"
                    } else if s.cabin {
                        "cabin"
                    } else if s.jam_m > 0. {
                        "jammed"
                    } else if s.obstruction_m > 0. {
                        "obstructed"
                    } else {
                        "sealed"
                    })
                    .to_string()
                }),
                door_gap_mm: o
                    .door_seal
                    .filter(|_| !o.open)
                    .map_or(0., |s| s.gap_m() * 1000.),
                component_id: o.component_id,
                z_m: o.z,
                a: port_code(o.a),
                b: port_code(o.b),
            })
            .collect(),
        pumps: net
            .pumps
            .iter()
            .enumerate()
            .map(|(i, p)| PumpDto {
                bilge: p.bilge,
                intakes: p.intakes.clone(),
                index: i,
                name: p.name.clone(),
                from: p.from,
                to: port_code(p.to),
                capacity_m3s: p.capacity_m3s,
                power_w: p.power_w,
                on: p.on,
            })
            .collect(),
    }
}

/// Состояние корпуса по графу затопления (box-аппроксимация запаса плавучести).
/// `ShipWorld` уточняет его реальной гидростатикой корпуса в `ship_state`.
fn flooding_hull_status(
    net: &FloodingNetwork,
    submerged_volume: f64,
) -> crate::flooding::HullStatus {
    use crate::flooding::{HullStatus, CRITICAL_RESERVE_FRACTION};
    let n_breached = net
        .openings
        .iter()
        .filter(|o| o.kind == crate::flooding::OpeningKind::Breach && o.open)
        .filter_map(|o| match o.b {
            crate::flooding::Port::Compartment(i) => Some(i),
            _ => match o.a {
                crate::flooding::Port::Compartment(i) => Some(i),
                _ => None,
            },
        })
        .collect::<std::collections::BTreeSet<_>>()
        .len();
    let total: f64 = net.compartments.iter().map(|c| c.volume()).sum();
    let reserve = if total > 1e-9 {
        (total - submerged_volume) / total
    } else {
        1.0
    };
    if reserve < CRITICAL_RESERVE_FRACTION {
        HullStatus::Critical
    } else if n_breached >= 2 {
        HullStatus::Compromised
    } else {
        HullStatus::Intact
    }
}

pub fn event_dto(time: f64, kind: FloodEventKind, message: String) -> EventDto {
    EventDto {
        time_s: time,
        kind: format!("{kind:?}"),
        message,
    }
}

pub fn ship_state(world: &ShipWorld) -> ShipStateDto {
    let q = world.body.orientation.into_inner();
    let (heel, trim) = world.attitude();
    let flooding = world.flooding.as_ref().map(|net| {
        let mut snap = flooding_snapshot(net, world.last_hydro.volume);
        // Авторитетное состояние корпуса — из реальной гидростатики ShipWorld.
        snap.hull_status = world.hull_status.as_str().to_string();
        snap
    });
    ShipStateDto {
        tick: world.clock.tick,
        time_s: world.clock.time(),
        position: [
            world.body.position.x,
            world.body.position.y,
            world.body.position.z,
        ],
        quaternion_xyzw: [q.i, q.j, q.k, q.w],
        heel_deg: heel.to_degrees(),
        trim_deg: trim.to_degrees(),
        draft_m: world.draft(),
        velocity: [
            world.body.velocity.x,
            world.body.velocity.y,
            world.body.velocity.z,
        ],
        state_hash: world.state_hash(),
        flooding,
        structural: world
            .structure
            .as_ref()
            .and_then(|s| s.last_report.as_ref())
            .map(beam_snapshot),
        breakup_segments: world.breakup_segments(),
        debris: debris_dtos(world),
        pending_orders: world.pending_orders.clone(),
        order_log: world.order_log.clone(),
    }
}

/// Универсальная сериализация DTO в JSON (контракт с GDScript).
pub fn to_json<T: Serialize>(value: &T) -> String {
    serde_json::to_string(value).unwrap_or_else(|_| "{}".into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hydrostatics::{solve_float, IntegrationRule};
    use crate::structure::{BeamModel, PointLoad};
    use crate::RHO_SEAWATER;

    #[test]
    fn hydro_snapshot_carries_human_units_and_explanations() {
        let hull = Hull::barge("Баржа", 20.0, 6.0, 3.0, 11);
        let mass = MassProperties::new(RHO_SEAWATER * 20.0 * 6.0 * 1.0, 1.5);
        let st = solve_float(&hull, &mass, RHO_SEAWATER, IntegrationRule::Simpson).unwrap();
        let snap = hydro_snapshot(&hull, &mass, &st, 0.0, RHO_SEAWATER);
        assert!((snap.draft_m - 1.0).abs() < 1e-6);
        assert!((snap.displacement_t - 123.0).abs() < 1e-6);
        assert!((snap.gm_m - 2.0).abs() < 1e-6);
        assert!((snap.reserve_buoyancy_pct - 100.0 * (1.0 - 1.0 / 3.0)).abs() < 1e-6);
        assert!(snap.warnings.iter().any(|w| w.level == "green"));
        // JSON-контракт стабилен: ключи, которые читает GDScript.
        let json = to_json(&snap);
        for key in ["draft_m", "gm_m", "warnings", "reserve_buoyancy_pct"] {
            assert!(json.contains(key), "в JSON нет {key}");
        }
        let back: HydroSnapshot = serde_json::from_str(&json).unwrap();
        assert_eq!(back, snap);
    }

    #[test]
    fn beam_snapshot_converts_units() {
        let hull = Hull::barge("Баржа", 20.0, 6.0, 3.0, 21);
        let mass = RHO_SEAWATER * 20.0 * 6.0 * 1.0;
        let loads = vec![
            PointLoad::from_mass(-10.0, mass * 0.45),
            PointLoad::from_mass(10.0, mass * 0.45),
        ];
        let model = BeamModel::from_hull(
            &hull,
            &crate::hydrostatics::WaterPlane::upright(1.0),
            &crate::hydrostatics::SeaSurface::Calm,
            &loads,
            RHO_SEAWATER,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        let rep = model.analyze(IntegrationRule::Trapezoid).unwrap();
        let snap = beam_snapshot(&rep);
        let mid = snap.x_m.len() / 2;
        assert!((snap.moment_knm[mid] * 1e3 - rep.moment[mid]).abs() < 1e-6);
        assert!((snap.sigma_deck_mpa[mid] * 1e6 - rep.sigma_deck[mid]).abs() < 1e-6);
        assert!(snap.damage.iter().all(|d| *d == "intact"));
        assert!(snap.explain.contains("перегиб"));
        assert!((snap.critical_x_m).abs() < 1e-9);
    }

    #[test]
    fn ship_state_snapshot_is_reproducible() {
        let hull = Hull::barge("Баржа", 20.0, 6.0, 3.0, 11);
        let mass = MassProperties::new(RHO_SEAWATER * 20.0 * 6.0 * 1.0, 1.5);
        let mut w = ShipWorld::at_equilibrium(
            hull,
            mass,
            RHO_SEAWATER,
            1.0 / 120.0,
            IntegrationRule::Simpson,
        )
        .unwrap();
        w.run(2.0);
        let a = ship_state(&w);
        let b = ship_state(&w);
        assert_eq!(a, b);
        assert_eq!(a.tick, 240);
        assert!((a.draft_m - 1.0).abs() < 1e-6);
        let json = to_json(&a);
        let back: ShipStateDto = serde_json::from_str(&json).unwrap();
        assert_eq!(back.state_hash, a.state_hash);
    }

    #[test]
    fn flooding_snapshot_reports_compartments_and_bulkheads() {
        use crate::flooding::{Bulkhead, Compartment, Opening, OpeningKind, Port, Pump};
        let mut net = FloodingNetwork::new(2.0);
        let a = net.add_compartment(Compartment::new("Нос", 4.0, 6.0, 0.0, 3.0));
        let b = net.add_compartment(Compartment::new("Средний", 6.0, 6.0, 0.0, 3.0).sealed());
        net.add_bulkhead(Bulkhead::new("ПБ-1", a, b, 1.5, 0.0));
        net.add_opening(Opening::new(
            "Дверь",
            Port::Compartment(a),
            Port::Compartment(b),
            0.4,
            0.1,
            OpeningKind::Door,
        ));
        net.add_pump(Pump::new("Насос", a, Port::Sea, 0.05, 4_000.0));
        net.set_pump_on("Насос", true);
        net.breach(a, 0.05, 0.0);
        let events = net.run(60.0, 0.1);
        let mut snap = flooding_snapshot(&net, 120.0);
        snap.events = events
            .iter()
            .map(|e| event_dto(e.time, e.kind, e.detail.clone()))
            .collect();
        assert_eq!(snap.compartments.len(), 2);
        assert!(snap.compartments[a].net_flow_m3s > 0.0);
        assert_eq!(snap.bulkheads[0].name, "ПБ-1");
        assert!(snap.power_used_kwh > 0.0);
        assert!(snap.breach_inflow_m3s > 0.0);
        let json = to_json(&snap);
        assert!(json.contains("\"Нос\"") && json.contains("bulkhead_load"));
    }

    /// ПАКЕТ 009: консоль получает список отверстий (kind/open/пластырь/порты)
    /// и насосов с теми же индексами, по которым адресуются приказы.
    #[test]
    fn flooding_snapshot_lists_openings_and_pumps() {
        use crate::flooding::{Compartment, Opening, OpeningKind, Port, Pump};
        let mut net = FloodingNetwork::new(1.0);
        let a = net.add_compartment(Compartment::new("Нос", 6.0, 6.0, 0.0, 3.0));
        let b = net.add_compartment(Compartment::new("Корма", 6.0, 6.0, 0.0, 3.0));
        let door = net.add_opening(
            Opening::new(
                "Дверь",
                Port::Compartment(a),
                Port::Compartment(b),
                0.4,
                0.1,
                OpeningKind::Door,
            )
            .closed(),
        );
        let valve = net.add_opening(
            Opening::new(
                "Клапан",
                Port::Sea,
                Port::Compartment(b),
                0.05,
                0.2,
                OpeningKind::Valve,
            )
            .closed(),
        );
        let br = net.breach(a, 0.18, 0.5);
        net.openings[br].patch_factor = 0.3;
        let pump = net.add_pump(Pump::new("Насос", a, Port::Sea, 0.08, 6_000.0));
        net.set_pump_on("Насос", true);

        let snap = flooding_snapshot(&net, 120.0);
        assert_eq!(snap.openings.len(), 3);
        assert_eq!(snap.openings[door].kind, "door");
        assert!(!snap.openings[door].open);
        assert_eq!(snap.openings[door].a, a as i64);
        assert_eq!(snap.openings[door].b, b as i64);
        assert_eq!(snap.openings[valve].kind, "valve");
        assert_eq!(snap.openings[valve].a, -1); // море
        assert_eq!(snap.openings[br].kind, "breach");
        assert!((snap.openings[br].patch_factor - 0.3).abs() < 1e-12);
        assert!((snap.openings[br].effective_area_m2 - 0.18 * 0.3).abs() < 1e-12);
        assert_eq!(snap.pumps.len(), 1);
        assert_eq!(snap.pumps[pump].name, "Насос");
        assert_eq!(snap.pumps[pump].from, a);
        assert_eq!(snap.pumps[pump].to, -1);
        assert!(snap.pumps[pump].on);
        assert!((snap.pumps[pump].capacity_m3s - 0.08).abs() < 1e-12);

        // JSON round-trip: контракт с GDScript не теряет новые поля.
        let json = to_json(&snap);
        let back: FloodingSnapshot = serde_json::from_str(&json).unwrap();
        assert_eq!(back.openings, snap.openings);
        assert_eq!(back.pumps, snap.pumps);
    }

    /// ПАКЕТ 010: поправка свободных поверхностей проходит в hydro_snapshot —
    /// gm_fluid = gm − потеря, сырой gm_m не меняется (контракт HUD Фазы 2).
    #[test]
    fn hydro_snapshot_applies_free_surface_correction() {
        let hull = Hull::barge("Баржа", 20.0, 6.0, 3.0, 11);
        let mass = MassProperties::new(RHO_SEAWATER * 20.0 * 6.0 * 1.0, 1.5);
        let st = solve_float(&hull, &mass, RHO_SEAWATER, IntegrationRule::Simpson).unwrap();
        let fs_sum = 24.0; // м⁴, сумма моментов свободных поверхностей
        let snap = hydro_snapshot(&hull, &mass, &st, fs_sum, RHO_SEAWATER);
        let loss = crate::hydrostatics::free_surface_correction(fs_sum, st.hydro.volume);
        assert!(loss > 0.0);
        assert!((snap.gm_m - 2.0).abs() < 1e-6, "сырой GM не меняется");
        assert!((snap.free_surface_loss_gm_m - loss).abs() < 1e-12);
        assert!((snap.gm_fluid_m - (snap.gm_m - loss)).abs() < 1e-12);
        // Без свободных поверхностей — как в Фазе 2.
        let clean = hydro_snapshot(&hull, &mass, &st, 0.0, RHO_SEAWATER);
        assert!((clean.gm_fluid_m - clean.gm_m).abs() < 1e-12);
    }

    /// ПАКЕТ 010: кривая GZ для графика совпадает с hydrostatics::gz покадрово,
    /// максимум и закат находятся по точкам; JSON round-trip стабилен.
    #[test]
    fn gz_curve_snapshot_matches_core_gz() {
        let hull = Hull::barge("Баржа", 20.0, 6.0, 3.0, 11);
        let mass = MassProperties::new(RHO_SEAWATER * 20.0 * 6.0 * 1.0, 1.5);
        let angles: Vec<f64> = (0..=12)
            .map(|i| (i as f64) * 5.0_f64.to_radians())
            .collect();
        let dto = gz_curve_snapshot(
            &hull,
            &mass,
            RHO_SEAWATER,
            &angles,
            IntegrationRule::Simpson,
        );
        assert_eq!(dto.heel_deg.len(), angles.len());
        assert!(dto.gz_m[0].abs() < 1e-9, "GZ(0) = 0");
        for (i, &a) in angles.iter().enumerate() {
            let g = crate::hydrostatics::gz(
                &hull,
                &mass,
                RHO_SEAWATER,
                a,
                0.0,
                IntegrationRule::Simpson,
            )
            .unwrap();
            assert!((dto.gz_m[i] - g).abs() < 1e-12);
            assert!((dto.heel_deg[i] - a.to_degrees()).abs() < 1e-12);
        }
        // Наклон в начале ≈ GM: GZ ≈ GM·sinθ при малых θ.
        let g5 = dto.gz_m[1];
        assert!((g5 / 5.0_f64.to_radians().sin() - 2.0).abs() < 0.05);
        assert!(dto.max_gz_m > 0.0);
        let i_max = dto
            .gz_m
            .iter()
            .enumerate()
            .max_by(|a, b| a.1.total_cmp(b.1))
            .unwrap()
            .0;
        assert!((dto.max_gz_angle_deg - dto.heel_deg[i_max]).abs() < 1e-12);
        let json = to_json(&dto);
        assert!(json.contains("heel_deg") && json.contains("vanishing_angle_deg"));
        let back: GzCurveDto = serde_json::from_str(&json).unwrap();
        assert_eq!(back, dto);
        // Пустой диапазон — пустая кривая, не паника.
        let empty = gz_curve_snapshot(&hull, &mass, RHO_SEAWATER, &[], IntegrationRule::Simpson);
        assert!(empty.heel_deg.is_empty() && empty.vanishing_angle_deg.is_none());
    }

    /// ПАКЕТ 010: отчёт «чёрного ящика» несёт кадры, события и цепочку причин.
    #[test]
    fn blackbox_report_dto_round_trip() {
        use crate::flooding::{Compartment, FloodingNetwork, ImpactMaterials};
        let hull = Hull::barge("Баржа", 20.0, 6.0, 3.0, 11);
        let mass = MassProperties::new(RHO_SEAWATER * 20.0 * 6.0 * 1.0, 1.5);
        let w = ShipWorld::at_equilibrium(
            hull,
            mass,
            RHO_SEAWATER,
            1.0 / 120.0,
            IntegrationRule::Simpson,
        )
        .unwrap();
        let mut net = FloodingNetwork::new(1.0);
        net.add_compartment(Compartment::new("Трюм", 20.0, 6.0, 0.0, 3.0).at_x(-10.0));
        let mut w = w.with_flooding(net, ImpactMaterials::default());
        w.flooding.as_mut().unwrap().breach(0, 0.06, 0.0);
        let mut bb = BlackBox::new();
        for _ in 0..120 {
            w.step();
            bb.record(&w);
        }
        let rep = blackbox_report(&bb);
        assert_eq!(rep.frames.len(), 120);
        assert!(rep.causal_chain.contains("Цепочка причин"));
        let json = to_json(&rep);
        assert!(
            json.contains("frames") && json.contains("events") && json.contains("causal_chain")
        );
        let back: BlackBoxReportDto = serde_json::from_str(&json).unwrap();
        assert_eq!(back, rep);
    }

    /// ПАКЕТ 010: DTO обломков совпадает с полем debris в ship_state;
    /// целый корпус → пустой список. Разлом — ослабленная зона + концевой груз.
    #[test]
    fn debris_dtos_match_ship_state() {
        let mut hull = Hull::barge("Слабая баржа", 20.0, 6.0, 3.0, 21);
        for f in &mut hull.frames[9..=11] {
            f.plate_thickness = 0.001;
            f.weld_quality = 0.3;
        }
        let mass = MassProperties::new(RHO_SEAWATER * 20.0 * 6.0 * 1.0, 1.5);
        let w = ShipWorld::at_equilibrium(
            hull,
            mass,
            RHO_SEAWATER,
            1.0 / 120.0,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        assert!(debris_dtos(&w).is_empty());
        let m = w.mass.mass;
        let cargo = vec![
            crate::structure::PointLoad::from_mass(-10.0, m * 0.5),
            crate::structure::PointLoad::from_mass(10.0, m * 0.5),
        ];
        let mut w = w.with_structure(cargo).unwrap().with_breakup();
        w.step();
        let dtos = debris_dtos(&w);
        assert!(dtos.len() >= 2, "разлом делит корпус");
        assert_eq!(dtos, crate::export::ship_state(&w).debris);
        // Границы фрагментов покрывают исходный корпус без дыр.
        assert!((dtos[0].x_min_m + 10.0).abs() < 1e-9);
        assert!((dtos[dtos.len() - 1].x_max_m - 10.0).abs() < 1e-9);
        for win in dtos.windows(2) {
            assert!((win[0].x_max_m - win[1].x_min_m).abs() < 1e-9);
        }
        let json = to_json(&dtos);
        let back: Vec<DebrisDto> = serde_json::from_str(&json).unwrap();
        assert_eq!(back, dtos);
    }

    /// ПАКЕТ 009: старый JSON снимка (до пакета 009, без openings/pumps)
    /// по-прежнему десериализуется — поля получают пустые значения по умолчанию.
    #[test]
    fn flooding_snapshot_json_backward_compatible() {
        use crate::flooding::Compartment;
        let mut net = FloodingNetwork::new(1.0);
        net.add_compartment(Compartment::new("Нос", 6.0, 6.0, 0.0, 3.0));
        let snap = flooding_snapshot(&net, 120.0);
        let mut v: serde_json::Value = serde_json::from_str(&to_json(&snap)).unwrap();
        let obj = v.as_object_mut().unwrap();
        obj.remove("openings");
        obj.remove("pumps");
        let back: FloodingSnapshot = serde_json::from_value(v).unwrap();
        assert!(back.openings.is_empty());
        assert!(back.pumps.is_empty());
        assert_eq!(back.compartments.len(), 1);
    }
}
