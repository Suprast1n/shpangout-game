//! Replay (ПАКЕТ 004): запись входов + детерминированное воспроизведение.
//!
//! Идея: симуляция уже детерминирована (фиксированный шаг, никакого `rand` без seed).
//! Replay фиксирует **входы** (удары, тяга/руль) по тикам и **хеш состояния** после
//! каждого тика. Воспроизведение строит мир заново тем же конструктором, подаёт те же
//! входы в те же тики и сверяет `state_hash` покадрово. Расхождение = первый тик,
//! где физика diverged (недетерминизм или другой вход).

use super::{Controls, Order, PassingMode, ShipWorld};
use crate::flooding::ImpactEvent;
use crate::hydrostatics::SeaSurface;
use crate::wave::Spectrum;
use serde::{Deserialize, Serialize};

/// Вход симуляции, подаваемый в конкретный тик.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub enum ReplayInput {
    /// Поставить удар в очередь (`ShipWorld::queue_impact`).
    Impact(ImpactEvent),
    /// Задать тягу/руль (`world.controls`).
    Controls(Controls),
    /// Поставить приказ damage-control (`ShipWorld::queue_order`, ПАКЕТ 007).
    Order {
        order: Order,
        delay_s: f64,
    },
    /// Сдвинуть груз (`MassProperties::shift_cargo_transverse`, ПАКЕТ 010).
    ShiftCargo {
        weight_kg: f64,
        dy_m: f64,
    },
    /// Пробоина напрямую (`FloodingNetwork::breach`, сценарии/отладка, ПАКЕТ 010).
    MakeBreach {
        compartment: usize,
        area_m2: f64,
        z_m: f64,
    },
    /// Новый ввод сохраняет борт и габарит. Старые MakeBreach оставляем точечными.
    SideBreach {
        cell: usize,
        area: f64,
        z: f64,
        span: f64,
        port: bool,
    },
    SmokeTest {
        cell: usize,
    },
    /// Задать упрощённую поверхность моря (`world.sea`, ПАКЕТ 010).
    Sea(SeaSurface),
    /// Задать волновое поле из спектра (`world.set_wave_field`, ПАКЕТ 010).
    WaveSpectrum(Spectrum),
    /// Период в секундах, амплитуда в метрах.
    BeamWave { period: f64, amplitude: f64 },
    /// Отключить волновое поле (`world.clear_wave_field`, ПАКЕТ 010).
    ClearWaveField,
    Passing(PassingMode),
    Telegraph(Option<[f64; 3]>),
    Stoke { mode: u8 },
    Header { engine: u32, open: bool },
    Pipe { boiler: u32, engine: u32, action: u8 },
    WindOnly { speed: f64, radians: f64 },
    PortCurrent { vx: f64, vy: f64 },
    PortMooring { end: usize, secure: bool },
    FreeQuay(Vec<[f64; 2]>),
    CoastalLand(Vec<Vec<[f64; 2]>>),
    CoastalAtlas(Vec<Vec<[f64; 2]>>),
    WorkingHold(super::HoldOrder),
    CoastalDepth(super::DepthChart),
    CoastalCurrent(super::CurrentChart),
    CoupledWater(bool),
    DetailedWater(bool),
    WakeRun { depth: f64, speed: f64 },
    TrafficWake(super::TrafficWake),
    Strait(super::StraitSpec),
    StraitOrder(super::StraitOrder),
    CapeBerth([f64; 2]),
    CapeMooring { end: usize, secure: bool },
    CoalMooring { end: usize, secure: bool },
}

/// Вход, привязанный к тику (подаётся ДО шага с этим номером, 0-based).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ScheduledInput {
    pub tick: u64,
    pub input: ReplayInput,
}

/// Запись прогона: входы по тикам + хеш состояния после каждого тика.
/// `hashes[i]` = `state_hash` после шага с номером `i` (0-based).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ReplayLog {
    pub inputs: Vec<ScheduledInput>,
    pub hashes: Vec<u64>,
}

/// Результат сверки воспроизведения.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ReplayVerification {
    pub ok: bool,
    /// Первый тик расхождения хеша (если есть).
    pub first_mismatch: Option<usize>,
    pub ticks_compared: usize,
}

impl ReplayInput {
    pub(super) fn apply(&self, world: &mut ShipWorld) -> bool {
        match self {
            ReplayInput::Impact(e) => {
                return world.queue_impact(*e).is_some();
            }
            ReplayInput::Controls(c) => world.controls = *c,
            ReplayInput::Order { order, delay_s } => {
                return world.queue_order(*order, *delay_s).is_ok();
            }
            ReplayInput::ShiftCargo { weight_kg, dy_m } => {
                if world.working_hold.manifest.is_some() {
                    return false;
                }
                world.mass = world.mass.shift_cargo_transverse(*weight_kg, *dy_m);
            }
            ReplayInput::SmokeTest { cell } => {
                return world
                    .flooding
                    .as_mut()
                    .is_some_and(|net| net.smoke_test(*cell))
            }
            ReplayInput::SideBreach { cell, area, z, span, port } => {
                return world.flooding.as_mut()
                    .and_then(|n| n.side_breach(*cell, *area, *z, *span, *port)).is_some();
            }
            ReplayInput::MakeBreach {
                compartment,
                area_m2,
                z_m,
            } => {
                // Индекс проверяется как в мосте: битый вход не должен паниковать.
                if let Some(net) = world.flooding.as_mut() {
                    if *compartment < net.compartments.len() {
                        net.breach(*compartment, *area_m2, *z_m);
                        return true;
                    }
                }
                return false;
            }
            ReplayInput::Sea(s) => world.sea = *s,
            ReplayInput::WaveSpectrum(spec) => world.set_spectrum(spec),
            ReplayInput::BeamWave { period, amplitude } => {
                return world.set_beam_wave(*period, *amplitude)
            }
            ReplayInput::ClearWaveField => world.clear_wave_field(),
            ReplayInput::Passing(mode) => return world.set_passing(*mode),
            ReplayInput::Pipe { boiler, engine, action } => return world.pipe_order(*boiler,*engine,*action),
            ReplayInput::Header { engine, open } => return world.header_order(*engine, *open),
            ReplayInput::Stoke { mode } => return world.stoke(*mode),
            ReplayInput::Telegraph(orders) => return world.set_telegraph(*orders),
            ReplayInput::WindOnly { speed, radians } => return world.set_wind_only(*speed, *radians),
            ReplayInput::PortCurrent { vx, vy } => return world.set_port_current(*vx, *vy),
            ReplayInput::PortMooring { end, secure } => return world.set_port_mooring(*end, *secure),
            ReplayInput::FreeQuay(edge) => return world.set_free_quay(edge),
            ReplayInput::CoastalLand(shores) => return world.set_coastal_land(shores),
            ReplayInput::CoastalAtlas(shores) => return world.set_coastal_atlas(shores),
            ReplayInput::WorkingHold(order) => return world.order_working_hold(*order),
            ReplayInput::CoastalDepth(chart) => return world.set_coastal_depth(*chart),
            ReplayInput::CoastalCurrent(chart) => return world.set_coastal_current(*chart),
            ReplayInput::CoupledWater(on) => world.switch_water(*on),
            ReplayInput::DetailedWater(on) => world.switch_detailed_water(*on),
            ReplayInput::WakeRun { depth, speed } => return world.start_wake_run(*depth,*speed),
            ReplayInput::TrafficWake(route) => return world.set_traffic_wake(*route),
            ReplayInput::Strait(spec) => return world.set_strait(spec.clone()),
            ReplayInput::StraitOrder(order) => return world.order_strait(*order),
            ReplayInput::CapeBerth(center) => return world.set_cape_berth(*center),
            ReplayInput::CapeMooring { end, secure } => return world.set_cape_mooring(*end, *secure),
            ReplayInput::CoalMooring { end, secure } => return world.set_coal_mooring(*end, *secure),
        }
        true
    }
}

/// Записать прогон: прогнать `ticks` шагов, подавая входы в их тики,
/// фиксируя `state_hash` после каждого шага.
pub fn record(world: &mut ShipWorld, ticks: usize, inputs: &[ScheduledInput]) -> ReplayLog {
    let mut hashes = Vec::with_capacity(ticks);
    for i in 0..ticks {
        for si in inputs.iter().filter(|s| s.tick == i as u64) {
            si.input.apply(world);
        }
        world.step();
        hashes.push(world.state_hash());
    }
    ReplayLog {
        inputs: inputs.to_vec(),
        hashes,
    }
}

/// Воспроизвести записанный прогон на свежем мире (тот же конструктор) и сверить
/// `state_hash` покадрово. Останавливается на первом расхождении.
pub fn replay<F>(build: F, log: &ReplayLog) -> ReplayVerification
where
    F: FnOnce() -> ShipWorld,
{
    let mut world = build();
    for (i, expected) in log.hashes.iter().enumerate() {
        for si in log.inputs.iter().filter(|s| s.tick == i as u64) {
            si.input.apply(&mut world);
        }
        world.step();
        if world.state_hash() != *expected {
            return ReplayVerification {
                ok: false,
                first_mismatch: Some(i),
                ticks_compared: i,
            };
        }
    }
    ReplayVerification {
        ok: true,
        first_mismatch: None,
        ticks_compared: log.hashes.len(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::{Compartment, FloodingNetwork, ImpactMaterials, ImpactShape};
    use crate::geometry::Hull;
    use crate::hydrostatics::{IntegrationRule, MassProperties, Vec3};
    use crate::RHO_SEAWATER;

    fn build() -> ShipWorld {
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

    #[test]
    fn resume_preserves_last_unstepped_commands_and_recorder() {
        let mut live = build();
        let mut log = record(&mut live, 24, &[]);
        let spec = Spectrum {
            mean_direction: 1.25,
            ..Spectrum::default()
        };
        for input in [
            ReplayInput::WaveSpectrum(spec),
            ReplayInput::MakeBreach {
                compartment: 1,
                area_m2: 0.06,
                z_m: 0.0,
            },
            ReplayInput::Order {
                order: Order::SetOpening {
                    index: 0,
                    open: false,
                },
                delay_s: 0.25,
            },
        ] {
            assert!(input.apply(&mut live));
            log.inputs.push(ScheduledInput { tick: 24, input });
        }
        let json = serde_json::to_string(&log).unwrap();
        let decoded: ReplayLog = serde_json::from_str(&json).unwrap();
        let mut restored = build();
        let recorder = decoded.resume(&mut restored, 12).unwrap();
        assert_eq!(recorder.frames.len(), 2);
        assert_eq!(restored.clock.tick, 24);
        for _ in 0..120 {
            assert_eq!(restored.state_hash(), live.state_hash());
            live.step();
            restored.step();
        }
    }

    #[test]
    fn resume_rejects_bad_hash_and_unsorted_inputs() {
        let mut log = record(&mut build(), 4, &[]);
        log.hashes[1] ^= 1;
        assert!(log.resume(&mut build(), 1).unwrap_err().contains("шаге 2"));
        log.hashes[1] ^= 1;
        for tick in [3, 1] {
            log.inputs.push(ScheduledInput {
                tick,
                input: ReplayInput::ClearWaveField,
            });
        }
        assert!(log.resume(&mut build(), 1).is_err());
    }

    fn hit(t: f64) -> ImpactEvent {
        ImpactEvent {
            position: Vec3::new(0.0, 3.0, 0.5),
            normal: Vec3::new(0.0, 1.0, 0.0),
            velocity_ms: Vec3::new(0.0, -300.0, 0.0),
            mass_kg: 20.0,
            shape: ImpactShape::Shell,
            timestamp_s: t,
        }
    }

    /// Два прогона с одинаковыми входами → идентичный хеш на каждом тике.
    #[test]
    fn replay_matches_every_tick() {
        let inputs = vec![
            ScheduledInput {
                tick: 0,
                input: ReplayInput::Impact(hit(0.0)),
            },
            ScheduledInput {
                tick: 120,
                input: ReplayInput::Controls(Controls {
                    thrust_n: 1e4,
                    rudder_rad: 0.1,
                }),
            },
        ];
        let mut w = build();
        let log = record(&mut w, 360, &inputs);
        let v = replay(build, &log);
        assert!(v.ok, "расхождение на тике {:?}", v.first_mismatch);
        assert_eq!(v.ticks_compared, 360);
    }

    /// Изменённый вход ловится на первом же расхождении.
    #[test]
    fn replay_detects_changed_input() {
        let inputs = vec![ScheduledInput {
            tick: 0,
            input: ReplayInput::Impact(hit(0.0)),
        }];
        let mut w = build();
        let mut log = record(&mut w, 240, &inputs);
        // Портим запись: другой удар (тяжелее) на том же тике.
        let mut heavier = hit(0.0);
        heavier.mass_kg = 40.0;
        log.inputs[0].input = ReplayInput::Impact(heavier);
        let v = replay(build, &log);
        assert!(!v.ok);
        assert_eq!(v.first_mismatch, Some(0));
    }

    /// Пустой прогон (без входов) тоже воспроизводится.
    #[test]
    fn replay_empty_inputs() {
        let mut w = build();
        let log = record(&mut w, 120, &[]);
        let v = replay(build, &log);
        assert!(v.ok);
        assert_eq!(v.ticks_compared, 120);
    }

    /// ПАКЕТ 010: replay покрывает все входы моста — груз, пробоину, море/спектр,
    /// приказы и тягу. Одинаковые входы → идентичный хеш на каждом тике.
    #[test]
    fn replay_covers_bridge_inputs() {
        use crate::wave::SpectrumModel;
        let inputs = vec![
            ScheduledInput {
                tick: 0,
                input: ReplayInput::MakeBreach {
                    compartment: 1,
                    area_m2: 0.06,
                    z_m: 0.0,
                },
            },
            ScheduledInput {
                tick: 60,
                input: ReplayInput::ShiftCargo {
                    weight_kg: 5_000.0,
                    dy_m: 1.0,
                },
            },
            ScheduledInput {
                tick: 120,
                input: ReplayInput::Sea(SeaSurface::Sine {
                    amplitude: 0.2,
                    length: 20.0,
                    phase: 0.0,
                }),
            },
            ScheduledInput {
                tick: 180,
                input: ReplayInput::Order {
                    order: Order::SetPump { index: 0, on: true },
                    delay_s: 10.0,
                },
            },
            ScheduledInput {
                tick: 240,
                input: ReplayInput::WaveSpectrum(Spectrum::new(
                    SpectrumModel::PiersonMoskowitz,
                    8.0,
                    100_000.0,
                    42,
                )),
            },
            ScheduledInput {
                tick: 360,
                input: ReplayInput::ClearWaveField,
            },
            ScheduledInput {
                tick: 420,
                input: ReplayInput::Controls(Controls {
                    thrust_n: 5_000.0,
                    rudder_rad: -0.2,
                }),
            },
        ];
        let mut w = build();
        let log = record(&mut w, 480, &inputs);
        let v = replay(build, &log);
        assert!(v.ok, "расхождение на тике {:?}", v.first_mismatch);
        assert_eq!(v.ticks_compared, 480);
    }

    /// ПАКЕТ 010: изменённый сдвугруза ловится покадровой хеш-сверкой.
    #[test]
    fn replay_detects_changed_cargo_shift() {
        let inputs = vec![ScheduledInput {
            tick: 30,
            input: ReplayInput::ShiftCargo {
                weight_kg: 5_000.0,
                dy_m: 1.0,
            },
        }];
        let mut w = build();
        let mut log = record(&mut w, 120, &inputs);
        log.inputs[0].input = ReplayInput::ShiftCargo {
            weight_kg: 5_000.0,
            dy_m: 2.0,
        };
        let v = replay(build, &log);
        assert!(!v.ok);
        assert_eq!(v.first_mismatch, Some(30));
    }

    /// ПАКЕТ 010: старые записи replay (до новых вариантов) читаются как прежде.
    #[test]
    fn replay_log_backward_compatible() {
        let mut w = build();
        let log = record(
            &mut w,
            60,
            &[ScheduledInput {
                tick: 0,
                input: ReplayInput::Impact(hit(0.0)),
            }],
        );
        let json = crate::export::to_json(&log);
        let back: ReplayLog = serde_json::from_str(&json).unwrap();
        assert_eq!(back, log);
        let v = replay(build, &back);
        assert!(v.ok);
    }
}
