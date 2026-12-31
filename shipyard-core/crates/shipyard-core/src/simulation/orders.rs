//! Борьба за живучесть: приказы с задержкой (ПАКЕТ 007, CONTEXT §4.8).
//!
//! Игрок/ИИ отдаёт приказ (закрыть/открыть дверь/клапан/люк, включить/выключить насос),
//! который исполняется в модельном времени через задержку («закрыть дверь ~5 с, насос
//! ~10 с»). Приказы детерминированы и воспроизводятся через replay. Это core-механизм для
//! Damage Control Console (UI — Godot-сторона). Пластырь и контрзатопление как отдельные
//! типы — следующий пакет (контрзатопление покрывается `SetOpening` на клапане).

use crate::flooding::FloodingNetwork;
use serde::{Deserialize, Serialize};

/// Приказ damage-control. Адресуется индексом в графе затопления (индексы стабильны:
/// отверстия только добавляются, насосы неизменны).
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub enum Order {
    /// Открыть/закрыть отверстие (дверь, клапан, люк, вентиль, контрзатопление).
    SetOpening { index: usize, open: bool },
    /// Включить/выключить насос.
    SetPump { index: usize, on: bool },
    /// Запорный клапан ветви распределительной коробки.
    SetIntake {
        index: usize,
        branch: usize,
        open: bool,
    },
    /// Разгерметизация муфты или установка хомута на перекрытой линии.
    Coupling {
        index: usize,
        branch: usize,
        damaged: bool,
    },
    /// Пластырь на пробоину (ПАКЕТ 008): множитель остающейся площади `factor` ∈ [0, 1]
    /// (0 = полностью заделано, 1 = без пластыря). Задержка по умолчанию ~60 с.
    PatchBreach { index: usize, factor: f64 },
    /// Аварийные работы на листе. patch=false — распорка, true — пластырь.
    PanelWork {
        index: usize,
        patch: bool,
        install: bool,
    },
}

impl Order {
    /// Задержка исполнения по умолчанию (CONTEXT §4.8): дверь/клапан ~5 с, насос ~10 с.
    pub fn default_delay_s(&self) -> f64 {
        match self {
            Order::SetOpening { .. } | Order::SetIntake { .. } => 5.0,
            Order::Coupling { damaged, .. } => {
                if *damaged {
                    0.
                } else {
                    30.
                }
            }
            Order::SetPump { .. } => 10.0,
            Order::PatchBreach { .. } => 60.0,
            Order::PanelWork { install: false, .. } => 5.,
            Order::PanelWork { patch: true, .. } => 10.,
            Order::PanelWork { .. } => 15.,
        }
    }

    /// Исполнить приказ на графе. Возвращает человекочитаемое сообщение для ленты
    /// «чёрного ящика»/журнала, либо `None`, если индекс вне диапазона (защита от паники).
    pub fn apply(&self, net: &mut FloodingNetwork) -> Option<String> {
        match self {
            Order::PanelWork {
                index,
                patch,
                install,
            } => net.panel_work(*index, *patch, *install),
            Order::SetOpening { index, open } => {
                if net.panel_blocks_order(*index, *open) {
                    return Some(format!(
                        "«{}» заблокировано деформацией переборки",
                        net.openings.get(*index)?.name
                    ));
                }
                let o = net.openings.get_mut(*index)?;
                if o.shattered {
                    return None;
                }
                o.open = *open;
                let name = o.name.clone();
                let component = o.component_id;
                let profile = o.profile_hatch;
                if component.is_some() || profile.is_some() {
                    for slice in &mut net.openings {
                        if (component.is_some() && slice.component_id == component)
                            || (profile.is_some() && slice.profile_hatch == profile)
                        {
                            slice.open = *open;
                        }
                    }
                }
                Some(format!(
                    "{}: «{}»",
                    if *open {
                        "Открыто"
                    } else {
                        "Закрыто"
                    },
                    name
                ))
            }
            Order::SetIntake {
                index,
                branch,
                open,
            } => {
                let p = net.pumps.get_mut(*index)?;
                let t = p.intakes.get_mut(*branch)?;
                t.open = *open;
                Some(format!(
                    "{} · приёмник {} {}",
                    p.name,
                    branch + 1,
                    if *open {
                        "открыт"
                    } else {
                        "закрыт"
                    }
                ))
            }
            Order::Coupling {
                index,
                branch,
                damaged,
            } => {
                let p = net.pumps.get_mut(*index)?;
                let t = p.intakes.get_mut(*branch)?;
                if !damaged && t.open {
                    return None;
                }
                t.damaged = *damaged;
                Some(format!(
                    "{} · ветвь {} · {}",
                    p.name,
                    branch + 1,
                    if *damaged {
                        "трещина муфты"
                    } else {
                        "установлен хомут"
                    }
                ))
            }
            Order::SetPump { index, on } => {
                let p = net.pumps.get_mut(*index)?;
                p.on = *on;
                Some(format!(
                    "{}: «{}»",
                    if *on {
                        "Насос включён"
                    } else {
                        "Насос выключен"
                    },
                    p.name
                ))
            }
            Order::PatchBreach { index, factor } => {
                let o = net.openings.get_mut(*index)?;
                o.patch_factor = *factor;
                if *factor >= 1.0 {
                    Some(format!("Пластырь снят: «{}»", o.name))
                } else {
                    Some(format!("Пластырь: «{}» (площадь ×{:.2})", o.name, factor))
                }
            }
        }
    }

    /// Компактный код для `state_hash` (вариант + индекс + флаг).
    pub fn hash_code(&self) -> u64 {
        match self {
            Order::PanelWork {
                index,
                patch,
                install,
            } => 0x10 | ((*index as u64) << 8) | ((*patch as u64) << 1) | (*install as u64),
            Order::SetOpening { index, open } => 0x01 ^ ((*index as u64) << 8) ^ (*open as u64),
            Order::SetIntake {
                index,
                branch,
                open,
            } => 0x04 ^ ((*index as u64) << 16) ^ ((*branch as u64) << 8) ^ (*open as u64),
            Order::Coupling {
                index,
                branch,
                damaged,
            } => 0x06 ^ ((*index as u64) << 16) ^ ((*branch as u64) << 8) ^ (*damaged as u64),
            Order::SetPump { index, on } => 0x02 ^ ((*index as u64) << 8) ^ (*on as u64),
            Order::PatchBreach { index, factor } => {
                0x03 ^ ((*index as u64) << 8) ^ factor.to_bits()
            }
        }
    }
}

/// Приказ, поставленный на исполнение в модельном времени `time_s`.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct ScheduledOrder {
    pub time_s: f64,
    pub order: Order,
}

/// Запись об исполненном приказе (журнал + лента причин).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct OrderRecord {
    pub time_s: f64,
    pub order: Order,
    pub message: String,
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::{Compartment, ImpactMaterials, Opening, OpeningKind, Port, Pump};
    use crate::geometry::Hull;
    use crate::hydrostatics::{IntegrationRule, MassProperties};
    use crate::simulation::ShipWorld;
    use crate::RHO_SEAWATER;

    /// Баржа с пробоиной в среднем отсеке, дверью средний→нос и насосом среднего отсека.
    fn dc_world() -> ShipWorld {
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
        // Пробоина море→средний (отверстие 0), дверь средний→нос (отверстие 1, открыта).
        net.add_opening(Opening::new(
            "Пробоина",
            Port::Sea,
            Port::Compartment(1),
            0.5,
            0.0,
            OpeningKind::Breach,
        ));
        net.add_opening(Opening::new(
            "Дверь в нос",
            Port::Compartment(1),
            Port::Compartment(2),
            1.0,
            0.0,
            OpeningKind::Door,
        ));
        // Насос средний→море (насос 0, выключен).
        net.add_pump(Pump::new("Насос среднего", 1, Port::Sea, 0.5, 5000.0));
        w.with_flooding(net, ImpactMaterials::default())
    }

    /// Отсек с водой и насосом, без пробоины — насос откачивает начисто.
    fn pump_world() -> ShipWorld {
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
        net.add_compartment(
            Compartment::new("Отсек", 20.0, 6.0, 0.0, 3.0)
                .at_x(-10.0)
                .with_water(30.0),
        );
        net.add_pump(Pump::new("Насос", 0, Port::Sea, 1.0, 5000.0));
        w.with_flooding(net, ImpactMaterials::default())
    }

    /// Приказ исполняется ровно через задержку: дверь закрывается на тике ceil(delay/dt).
    #[test]
    fn order_executes_after_delay() {
        let mut w = dc_world();
        let exec = w
            .queue_order(
                Order::SetOpening {
                    index: 1,
                    open: false,
                },
                5.0,
            )
            .unwrap();
        assert!((exec - 5.0).abs() < 1e-12);
        // До 5 с дверь открыта.
        w.run(4.0);
        assert!(w.flooding.as_ref().unwrap().openings[1].open);
        assert!(w.order_log.is_empty());
        // После 5 с закрыта, запись в журнале есть.
        w.run(2.0);
        assert!(!w.flooding.as_ref().unwrap().openings[1].open);
        assert_eq!(w.order_log.len(), 1);
        assert!((w.order_log[0].time_s - 5.0).abs() < 1.0 / 120.0 + 1e-9);
    }

    /// Закрытая дверь останавливает переток воды в носовой отсек.
    #[test]
    fn closing_door_stops_crossflow() {
        let mut w = dc_world();
        w.queue_order(
            Order::SetOpening {
                index: 1,
                open: false,
            },
            5.0,
        )
        .unwrap();
        w.run(4.0);
        let bow_4 = w.flooding.as_ref().unwrap().compartments[2].water;
        w.run(2.0); // дверь закрылась на 5 с
        let bow_6 = w.flooding.as_ref().unwrap().compartments[2].water;
        w.run(3.0); // после закрытия перетока нет
        let bow_9 = w.flooding.as_ref().unwrap().compartments[2].water;
        assert!(bow_4 > 0.0, "переток должен идти до закрытия");
        assert!(bow_6 > bow_4, "до закрытия вода прибывает");
        assert!(
            (bow_9 - bow_6).abs() < 1e-6,
            "после закрытия носовой отсек изолирован"
        );
    }

    /// Насос откачивает воду из отсека после включения.
    #[test]
    fn pump_drains_compartment() {
        let mut w = pump_world();
        w.queue_order(Order::SetPump { index: 0, on: true }, 2.0)
            .unwrap();
        w.run(1.0); // насос ещё выключен
        let water_1 = w.flooding.as_ref().unwrap().compartments[0].water;
        assert!((water_1 - 30.0).abs() < 1e-9, "без насоса вода не меняется");
        w.run(5.0); // насос включён на 2 с
        let water_6 = w.flooding.as_ref().unwrap().compartments[0].water;
        assert!(water_6 < water_1 - 1.0, "насос должен откачать воду");
    }

    /// Задержки по умолчанию: дверь 5 с, насос 10 с.
    #[test]
    fn default_delays() {
        assert_eq!(
            Order::SetOpening {
                index: 0,
                open: false
            }
            .default_delay_s(),
            5.0
        );
        assert_eq!(
            Order::SetPump { index: 0, on: true }.default_delay_s(),
            10.0
        );
    }

    /// Невалидный индекс → CoreError (не паника).
    #[test]
    fn invalid_index_is_error() {
        let mut w = dc_world();
        assert!(w
            .queue_order(
                Order::SetOpening {
                    index: 99,
                    open: false
                },
                5.0
            )
            .is_err());
        assert!(w
            .queue_order(
                Order::SetPump {
                    index: 99,
                    on: true
                },
                10.0
            )
            .is_err());
    }

    /// Нет графа затопления → CoreError.
    #[test]
    fn no_flooding_is_error() {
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
        assert!(w
            .queue_order(Order::SetPump { index: 0, on: true }, 10.0)
            .is_err());
    }

    /// Отрицательная задержка → CoreError.
    #[test]
    fn negative_delay_is_error() {
        let mut w = dc_world();
        assert!(w
            .queue_order(
                Order::SetOpening {
                    index: 1,
                    open: false
                },
                -1.0
            )
            .is_err());
    }

    /// Детерминизм: два прогона с одинаковыми приказами → идентичный хеш покадрово.
    #[test]
    fn orders_are_deterministic() {
        let run = || {
            let mut w = dc_world();
            w.queue_order(
                Order::SetOpening {
                    index: 1,
                    open: false,
                },
                5.0,
            )
            .unwrap();
            w.queue_order(Order::SetPump { index: 0, on: true }, 10.0)
                .unwrap();
            let mut hashes = Vec::new();
            for _ in 0..1800 {
                w.step();
                hashes.push(w.state_hash());
            }
            hashes
        };
        assert_eq!(run(), run());
    }

    /// Replay с приказами — 0 покадровых расхождений.
    #[test]
    fn replay_with_orders() {
        use crate::simulation::{record, replay, ReplayInput, ScheduledInput};
        let inputs = vec![
            ScheduledInput {
                tick: 0,
                input: ReplayInput::Order {
                    order: Order::SetOpening {
                        index: 1,
                        open: false,
                    },
                    delay_s: 5.0,
                },
            },
            ScheduledInput {
                tick: 120,
                input: ReplayInput::Order {
                    order: Order::SetPump { index: 0, on: true },
                    delay_s: 10.0,
                },
            },
        ];
        let mut w = dc_world();
        let log = record(&mut w, 1800, &inputs);
        let v = replay(dc_world, &log);
        assert!(v.ok, "расхождение на тике {:?}", v.first_mismatch);
        assert_eq!(v.ticks_compared, 1800);

        // Изменённый приказ ловится: меняем вход, хеши остаются от исходной записи.
        let mut tampered = log.clone();
        tampered.inputs[0].input = ReplayInput::Order {
            order: Order::SetOpening {
                index: 1,
                open: true, // вместо false — дверь не закрывается
            },
            delay_s: 5.0,
        };
        let bad = replay(dc_world, &tampered);
        assert!(!bad.ok, "изменённый приказ должен быть пойман");
        assert!(bad.first_mismatch.is_some());
    }

    /// DTO несёт приказы; без приказов поля не сериализуются.
    #[test]
    fn dto_carries_orders() {
        let mut w = dc_world();
        w.queue_order(
            Order::SetOpening {
                index: 1,
                open: false,
            },
            5.0,
        )
        .unwrap();
        w.run(6.0);
        let dto = crate::export::ship_state(&w);
        assert!(!dto.order_log.is_empty());
        let json = crate::export::to_json(&dto);
        assert!(json.contains("order_log"));
        // Без приказов поля не сериализуются.
        let clean = dc_world();
        let dto2 = crate::export::ship_state(&clean);
        assert!(dto2.pending_orders.is_empty() && dto2.order_log.is_empty());
        assert!(!crate::export::to_json(&dto2).contains("order_log"));
    }

    // ---------- ПЛАСТЫРЬ (ПАКЕТ 008) ----------

    /// Приток снижается пропорционально фактору (аналитика Торричелли при том же напоре).
    #[test]
    fn patch_reduces_inflow_proportionally() {
        let mut w = dc_world();
        let net = w.flooding.as_ref().unwrap();
        let q_open = net.opening_flow(&net.openings[0]);
        assert!(q_open > 0.0, "пробоина должна давать приток");
        let net = w.flooding.as_mut().unwrap();
        Order::PatchBreach {
            index: 0,
            factor: 0.3,
        }
        .apply(net);
        let q_patched = net.opening_flow(&net.openings[0]);
        assert!(
            (q_patched / q_open - 0.3).abs() < 1e-9,
            "Q_patched/Q_open = {} != 0.3",
            q_patched / q_open
        );
    }

    /// Задержка пластыря по умолчанию — 60 с (CONTEXT §4.8).
    #[test]
    fn patch_default_delay_60() {
        let patch = Order::PatchBreach {
            index: 0,
            factor: 0.3,
        };
        assert_eq!(patch.default_delay_s(), 60.0);
        let mut w = dc_world();
        assert_eq!(w.queue_order(patch, patch.default_delay_s()).unwrap(), 60.0);
    }

    /// Пластырь исполняется ровно через задержку ceil(delay/dt).
    #[test]
    fn patch_executes_after_delay() {
        let mut w = dc_world();
        w.queue_order(
            Order::PatchBreach {
                index: 0,
                factor: 0.25,
            },
            2.0,
        )
        .unwrap();
        w.run(1.9);
        assert_eq!(w.flooding.as_ref().unwrap().openings[0].patch_factor, 1.0);
        w.run(0.2);
        assert_eq!(w.flooding.as_ref().unwrap().openings[0].patch_factor, 0.25);
        assert_eq!(w.order_log.len(), 1);
    }

    /// factor = 0 полностью прекращает приток через пробоину.
    #[test]
    fn patch_full_seal_stops_inflow() {
        let mut w = dc_world();
        let net = w.flooding.as_mut().unwrap();
        Order::PatchBreach {
            index: 0,
            factor: 0.0,
        }
        .apply(net);
        assert_eq!(net.opening_flow(&net.openings[0]), 0.0);
        assert_eq!(net.breach_inflow(), 0.0);
    }

    /// factor = 1.0 снимает пластырь и восстанавливает исходный приток.
    #[test]
    fn patch_remove_restores_flow() {
        let mut w = dc_world();
        let net = w.flooding.as_mut().unwrap();
        let q0 = net.opening_flow(&net.openings[0]);
        Order::PatchBreach {
            index: 0,
            factor: 0.3,
        }
        .apply(net);
        Order::PatchBreach {
            index: 0,
            factor: 1.0,
        }
        .apply(net);
        assert_eq!(net.opening_flow(&net.openings[0]), q0);
        assert_eq!(net.openings[0].patch_factor, 1.0);
    }

    /// Фактор вне [0, 1] (вкл. NaN) → CoreError, не паника.
    #[test]
    fn patch_invalid_factor_is_error() {
        let mut w = dc_world();
        assert!(w
            .queue_order(
                Order::PatchBreach {
                    index: 0,
                    factor: 1.5
                },
                60.0
            )
            .is_err());
        assert!(w
            .queue_order(
                Order::PatchBreach {
                    index: 0,
                    factor: -0.1
                },
                60.0
            )
            .is_err());
        assert!(w
            .queue_order(
                Order::PatchBreach {
                    index: 0,
                    factor: f64::NAN
                },
                60.0
            )
            .is_err());
    }

    /// Пластырь на не-пробоину (дверь) → CoreError.
    #[test]
    fn patch_on_non_breach_is_error() {
        let mut w = dc_world();
        assert!(w
            .queue_order(
                Order::PatchBreach {
                    index: 1,
                    factor: 0.3
                },
                60.0
            )
            .is_err());
    }

    /// Невалидный индекс пробоины → CoreError.
    #[test]
    fn patch_invalid_index_is_error() {
        let mut w = dc_world();
        assert!(w
            .queue_order(
                Order::PatchBreach {
                    index: 99,
                    factor: 0.3
                },
                60.0
            )
            .is_err());
    }

    /// Идемпотентность: повторный пластырь с тем же фактором не компаундится (это set, не multiply).
    #[test]
    fn patch_idempotent() {
        let mut w = dc_world();
        let net = w.flooding.as_mut().unwrap();
        Order::PatchBreach {
            index: 0,
            factor: 0.3,
        }
        .apply(net);
        let q1 = net.opening_flow(&net.openings[0]);
        Order::PatchBreach {
            index: 0,
            factor: 0.3,
        }
        .apply(net);
        let q2 = net.opening_flow(&net.openings[0]);
        assert_eq!(q1, q2);
        assert_eq!(net.openings[0].patch_factor, 0.3);
    }

    /// Детерминизм: два прогона с пластырем → идентичный state_hash покадрово.
    #[test]
    fn patch_deterministic() {
        let run = || {
            let mut w = dc_world();
            w.queue_order(
                Order::PatchBreach {
                    index: 0,
                    factor: 0.3,
                },
                5.0,
            )
            .unwrap();
            let mut hashes = Vec::new();
            for _ in 0..1200 {
                w.step();
                hashes.push(w.state_hash());
            }
            hashes
        };
        assert_eq!(run(), run());
    }

    /// Replay с пластырем — 0 расхождений; изменённый фактор ловится.
    #[test]
    fn patch_replay() {
        use crate::simulation::{record, replay, ReplayInput, ScheduledInput};
        let inputs = vec![ScheduledInput {
            tick: 0,
            input: ReplayInput::Order {
                order: Order::PatchBreach {
                    index: 0,
                    factor: 0.3,
                },
                delay_s: 5.0,
            },
        }];
        let mut w = dc_world();
        let log = record(&mut w, 1200, &inputs);
        let v = replay(dc_world, &log);
        assert!(v.ok, "расхождение на тике {:?}", v.first_mismatch);
        assert_eq!(v.ticks_compared, 1200);
        let mut tampered = log.clone();
        tampered.inputs[0].input = ReplayInput::Order {
            order: Order::PatchBreach {
                index: 0,
                factor: 0.6,
            },
            delay_s: 5.0,
        };
        assert!(
            !replay(dc_world, &tampered).ok,
            "изменённый фактор должен быть пойман"
        );
    }

    /// DTO отражает сниженный приток через пробоину после пластыря.
    #[test]
    fn patch_dto_reflects_reduced_inflow() {
        let mut w = dc_world();
        let before = crate::export::ship_state(&w)
            .flooding
            .unwrap()
            .breach_inflow_m3s;
        assert!(before > 0.0);
        let net = w.flooding.as_mut().unwrap();
        Order::PatchBreach {
            index: 0,
            factor: 0.3,
        }
        .apply(net);
        let after = crate::export::ship_state(&w)
            .flooding
            .unwrap()
            .breach_inflow_m3s;
        assert!(
            (after / before - 0.3).abs() < 1e-9,
            "DTO приток должен снизиться до 0.3"
        );
    }
}

#[cfg(test)]
mod repair_tests {
    use super::*;
    #[test]
    fn work_codes_separate_patch_shore_and_removal() {
        let mut codes = std::collections::BTreeSet::new();
        for index in 0..2 {
            for patch in [true, false] {
                for install in [true, false] {
                    let order = Order::PanelWork {
                        index,
                        patch,
                        install,
                    };
                    assert!(codes.insert(order.hash_code()));
                    let seconds = if !install {
                        5.
                    } else if patch {
                        10.
                    } else {
                        15.
                    };
                    assert_eq!(order.default_delay_s(), seconds);
                }
            }
        }
    }
}
