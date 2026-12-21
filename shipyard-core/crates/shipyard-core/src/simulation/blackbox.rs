//! «Чёрный ящик» (ПАКЕТ 004): покадровая запись состояния + лента событий,
//! из которой собирается цепочка причин катастрофы («Почему это произошло?»).
//!
//! Ядро не рисует графики — оно отдаёт числа (эпюры, уровни, GM) и события с
//! модельным временем. UI строит графики по этим данным; `causal_chain` даёт
//! человекочитаемую последовательность для отчёта.

use super::ShipWorld;
use crate::hydrostatics::free_surface_correction;
use crate::structure::DamageKind;
use serde::{Deserialize, Serialize};

/// Кадр состояния (один тик или выборка). Числа — в привычных UI единицах.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BlackBoxFrame {
    pub tick: u64,
    pub time_s: f64,
    pub draft_m: f64,
    pub gm_m: f64,
    /// GM с поправкой на свободные поверхности, м.
    pub gm_fluid_m: f64,
    pub total_water_m3: f64,
    /// Максимальное использование прочности балки (1.0 = предел текучести).
    pub max_utilization: f64,
    pub hull_status: String,
    /// Число плавающих тел: 1 — целый корпус, N — обломки (ПАКЕТ 005).
    #[serde(default)]
    pub fragments: usize,
}

/// Событие в ленте причин.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BlackBoxEvent {
    pub time_s: f64,
    /// impact | crack | rupture | breakup | order.
    pub kind: String,
    pub message: String,
}

/// Бортовой самописец: кадры + события. `record` вызываетcя каждый тик (или выборкой).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BlackBox {
    pub frames: Vec<BlackBoxFrame>,
    pub events: Vec<BlackBoxEvent>,
    #[serde(skip)]
    seen_impacts: usize,
    #[serde(skip)]
    seen_flood: usize,
    #[serde(skip)]
    seen_struct: usize,
    #[serde(skip)]
    seen_breakup: bool,
    #[serde(skip)]
    seen_orders: usize,
}

impl Default for BlackBox {
    fn default() -> Self {
        Self::new()
    }
}

impl BlackBox {
    pub fn new() -> Self {
        Self {
            frames: Vec::new(),
            events: Vec::new(),
            seen_impacts: 0,
            seen_flood: 0,
            seen_struct: 0,
            seen_breakup: false,
            seen_orders: 0,
        }
    }

    /// Записать кадр и новые события (удары, трещины, разрывы) из мира.
    pub fn record(&mut self, world: &ShipWorld) {
        let gm = world.last_hydro.gm(world.loaded_mass().kg);
        let (fs, water) = match &world.flooding {
            Some(net) => (
                free_surface_correction(net.free_surface_moment_sum(), world.last_hydro.volume),
                net.total_water(),
            ),
            None => (0.0, 0.0),
        };
        let max_u = world
            .structure
            .as_ref()
            .and_then(|s| s.last_report.as_ref())
            .map(|r| r.max_utilization)
            .unwrap_or(0.0);
        self.frames.push(BlackBoxFrame {
            tick: world.clock.tick,
            time_s: world.clock.time(),
            draft_m: world.draft(),
            gm_m: gm,
            gm_fluid_m: gm - fs,
            total_water_m3: water,
            max_utilization: max_u,
            hull_status: world.hull_status.as_str().to_string(),
            fragments: world
                .debris
                .as_ref()
                .map(|f| f.fragments.len())
                .unwrap_or(1),
        });
        if let Some(field) = &world.debris {
            if !self.seen_breakup {
                self.events.push(BlackBoxEvent {
                    time_s: field.broken_at_s,
                    kind: "breakup".into(),
                    message: format!(
                        "Корпус разделился на {} обломков (каждый тонет самостоятельно)",
                        field.fragments.len()
                    ),
                });
                self.seen_breakup = true;
            }
        }
        if let Some(net) = &world.flooding {
            for (time, message) in net.history.iter().skip(self.seen_flood) {
                self.events.push(BlackBoxEvent {
                    time_s: *time,
                    kind: "flood".into(),
                    message: message.clone(),
                });
            }
            self.seen_flood = net.history.len();
            for r in net.impact_log.iter().skip(self.seen_impacts) {
                self.events.push(BlackBoxEvent {
                    time_s: r.time_s,
                    kind: "impact".into(),
                    message: format!(
                        "{} пробой отсека «{}» (r = {:.3} м, A = {:.3} м²)",
                        if r.primary {
                            "Главный"
                        } else {
                            "Осколочный"
                        },
                        r.compartment_name,
                        r.radius_m,
                        r.area_m2
                    ),
                });
            }
            self.seen_impacts = net.impact_log.len();
        }
        if let Some(st) = &world.structure {
            for e in st.log.iter().skip(self.seen_struct) {
                let (kind, what) = match e.kind {
                    DamageKind::Crack => ("crack", "Трещина"),
                    DamageKind::Rupture => ("rupture", "Разрыв корпуса"),
                };
                self.events.push(BlackBoxEvent {
                    time_s: e.time_s,
                    kind: kind.into(),
                    message: format!(
                        "{} на станции x = {:.2} м: σ = {:.1} МПа > предела {:.1} МПа",
                        what,
                        e.x,
                        e.sigma / 1e6,
                        e.limit / 1e6
                    ),
                });
            }
            self.seen_struct = st.log.len();
        }
        for r in world.order_log.iter().skip(self.seen_orders) {
            self.events.push(BlackBoxEvent {
                time_s: r.time_s,
                kind: "order".into(),
                message: format!("Приказ исполнен: {}", r.message),
            });
        }
        self.seen_orders = world.order_log.len();
    }

    /// Человекочитаемая цепочка причин (события в модельном времени + итог).
    pub fn causal_chain(&self) -> String {
        let mut events: Vec<&BlackBoxEvent> = self.events.iter().collect();
        events.sort_by(|a, b| a.time_s.total_cmp(&b.time_s));
        let mut out = String::from("Цепочка причин:\n");
        if events.is_empty() {
            out.push_str("  событий не зафиксировано.\n");
        }
        for (i, e) in events.iter().enumerate() {
            out.push_str(&format!(
                "  {}. t = {:.2} с [{}] {}\n",
                i + 1,
                e.time_s,
                e.kind,
                e.message
            ));
        }
        if let Some(last) = self.frames.last() {
            out.push_str(&format!(
                "Итог (t = {:.2} с): осадка {:.2} м, GM {:.2} м (своб. поверхности {:.2} м), \
                 вода {:.1} м³, использование прочности {:.0}%, корпус — {}.\n",
                last.time_s,
                last.draft_m,
                last.gm_m,
                last.gm_fluid_m,
                last.total_water_m3,
                last.max_utilization * 100.0,
                last.hull_status
            ));
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::{
        Compartment, FloodingNetwork, ImpactEvent, ImpactMaterials, ImpactShape,
    };
    use crate::geometry::Hull;
    use crate::hydrostatics::{IntegrationRule, MassProperties, Vec3};
    use crate::RHO_SEAWATER;

    fn damaged_world() -> ShipWorld {
        let hull = Hull::barge("Баржа", 20.0, 6.0, 3.0, 11);
        let mp = MassProperties::new(RHO_SEAWATER * 20.0 * 6.0 * 1.0, 1.5);
        let w = ShipWorld::at_equilibrium(
            hull,
            mp,
            RHO_SEAWATER,
            1.0 / 120.0,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        let mut net = FloodingNetwork::new(1.0);
        let l = 20.0 / 3.0;
        net.add_compartment(Compartment::new("Корма", l, 6.0, 0.0, 3.0).at_x(-10.0));
        net.add_compartment(Compartment::new("Средний", l, 6.0, 0.0, 3.0).at_x(-10.0 + l));
        net.add_compartment(Compartment::new("Нос", l, 6.0, 0.0, 3.0).at_x(-10.0 + 2.0 * l));
        w.with_flooding(net, ImpactMaterials::default())
    }

    /// Самописец собирает кадры и события; цепочка причин читаема и упорядочена.
    #[test]
    fn black_box_records_frames_and_causal_chain() {
        let mut w = damaged_world();
        w.queue_impact(ImpactEvent {
            position: Vec3::new(0.0, 3.0, 0.5),
            normal: Vec3::new(0.0, 1.0, 0.0),
            velocity_ms: Vec3::new(0.0, -300.0, 0.0),
            mass_kg: 20.0,
            shape: ImpactShape::Shell,
            timestamp_s: 0.0,
        });
        let mut bb = BlackBox::new();
        for _ in 0..600 {
            w.step();
            bb.record(&w);
        }
        assert_eq!(bb.frames.len(), 600);
        assert!(!bb.events.is_empty());
        assert!(bb.events.iter().any(|e| e.kind == "impact"));
        // Кадры монотонны по времени, вода прибывает.
        assert!(bb.frames.last().unwrap().total_water_m3 > bb.frames[0].total_water_m3);
        let chain = bb.causal_chain();
        assert!(chain.contains("Цепочка причин") && chain.contains("Итог"));
        assert!(chain.contains("пробой"));
        // JSON-контракт для отчёта.
        let json = crate::export::to_json(&bb);
        assert!(json.contains("frames") && json.contains("events"));
    }

    /// Без повреждений самописец пуст, но кадры есть.
    #[test]
    fn black_box_intact_ship_has_no_events() {
        let hull = Hull::barge("Баржа", 20.0, 6.0, 3.0, 11);
        let mp = MassProperties::new(RHO_SEAWATER * 20.0 * 6.0 * 1.0, 1.5);
        let mut w = ShipWorld::at_equilibrium(
            hull,
            mp,
            RHO_SEAWATER,
            1.0 / 120.0,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        let mut bb = BlackBox::new();
        for _ in 0..10 {
            w.step();
            bb.record(&w);
        }
        assert_eq!(bb.frames.len(), 10);
        assert!(bb.events.is_empty());
        assert!(bb.causal_chain().contains("событий не зафиксировано"));
    }
}
