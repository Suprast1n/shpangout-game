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
    stability_warnings, FloatState, Hydrostatics, MassProperties, Warning, WarningLevel,
};
use crate::simulation::ShipWorld;
use crate::structure::{AnalysisReport, SectionDamage};
use serde::{de::DeserializeOwned, Deserialize, Serialize};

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
    pub kb_m: f64,
    pub bm_t_m: f64,
    pub km_t_m: f64,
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

/// Схема отсеков для Damage Control Console.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FloodingSnapshot {
    pub time_s: f64,
    pub sea_level_m: f64,
    pub total_water_m3: f64,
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
    pub index: usize,
    pub name: String,
    pub level_m: f64,
    /// 0..1 — доля заполненного объёма.
    pub fill: f64,
    pub water_m3: f64,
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
        kb_m: h.kb,
        bm_t_m: h.bm_t,
        km_t_m: h.km_t,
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

/// `submerged_volume` — погружённый объём корпуса, м³ (нужен, чтобы перевести
/// сумму моментов свободных поверхностей в потерю GM).
pub fn flooding_snapshot(net: &FloodingNetwork, submerged_volume: f64) -> FloodingSnapshot {
    let status = net.status();
    let fs_loss = crate::hydrostatics::free_surface_correction(
        net.free_surface_moment_sum(),
        submerged_volume,
    );
    FloodingSnapshot {
        time_s: net.time,
        sea_level_m: net.sea_level,
        total_water_m3: net.total_water(),
        // Потеря GM требует объёма погружения судна — движок передаёт его отдельно,
        // здесь даём только сумму моментов инерции, приведённую к воде.
        free_surface_loss_gm_m: fs_loss,
        compartments: status
            .iter()
            .map(|c| CompartmentDto {
                index: c.index,
                name: c.name.clone(),
                level_m: c.level,
                fill: c.fill,
                water_m3: c.water,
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
        events: Vec::new(),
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
        debris: world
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
                            total_water_m3: f
                                .flooding
                                .as_ref()
                                .map(|n| n.total_water())
                                .unwrap_or(0.0),
                            hull_status: f.hull_status.as_str().to_string(),
                        }
                    })
                    .collect()
            })
            .unwrap_or_default(),
        pending_orders: world.pending_orders.clone(),
        order_log: world.order_log.clone(),
    }
}

/// Универсальная сериализация DTO в JSON (контракт с GDScript).
pub fn to_json<T: Serialize>(value: &T) -> String {
    serde_json::to_string(value).unwrap_or_else(|_| "{}".into())
}

/// Десериализация из JSON — пара к [`to_json`] (ПАКЕТ 009). Ошибка serde возвращается
/// как `String` (для `last_error` gdext-моста). Ядро не знает про Godot: это общий
/// контракт обмена, используемый мостом для загрузки графа затопления и DTO.
pub fn from_json<T: DeserializeOwned>(json: &str) -> std::result::Result<T, String> {
    serde_json::from_str(json).map_err(|e| e.to_string())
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

    /// from_json — пара к to_json: round-trip графа затопления (ПАКЕТ 009).
    #[test]
    fn from_json_round_trips_flooding_network() {
        use crate::flooding::{Bulkhead, Compartment, Opening, OpeningKind, Port, Pump};
        let mut net = FloodingNetwork::new(1.5);
        let a = net.add_compartment(Compartment::new("Нос", 4.0, 6.0, 0.0, 3.0));
        let b = net.add_compartment(Compartment::new("Корма", 6.0, 6.0, 0.0, 3.0).with_water(20.0));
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
        net.breach(a, 0.05, 0.0);
        let json = to_json(&net);
        let back: FloodingNetwork = from_json(&json).unwrap();
        assert_eq!(back, net);
        // Невалидный JSON → Err (не паника).
        assert!(from_json::<FloodingNetwork>("{ это не json").is_err());
    }
}
