//! Общая всасывающая коробка. Помпы и ветви имеют обратные клапаны.
//! На одном шаге напоры квазистационарны, доступный объём проверяем на каждом подшаге.
use super::{FloodingNetwork, Port, Vec3};
use crate::GRAVITY;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub(super) type Groups = BTreeMap<[i32; 3], Vec<usize>>;

#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Intake {
    pub from: usize,
    pub at: [f64; 3],
    pub open: bool,
    conductance: f64,
    /// Положение и расчётная площадь разгерметизации муфты за клапаном.
    pub joint: [f64; 3],
    pub joint_cell: usize,
    pub crack_area: f64,
    #[serde(default)]
    pub damaged: bool,
    #[serde(skip_deserializing)]
    pub submerged: bool,
    #[serde(skip_deserializing)]
    pub air_rate: f64,
    #[serde(skip_deserializing)]
    pub leak_rate: f64,
    #[serde(skip)]
    leak_moved: f64,
    #[serde(skip_deserializing)]
    pub wet: bool,
    #[serde(skip_deserializing)]
    pub rate: f64,
    #[serde(skip_deserializing)]
    pub total: f64,
    #[serde(skip)]
    moved: f64,
}

fn conductance(diameter: f64, length: f64, bends: usize, loss: f64) -> f64 {
    let k = loss + 0.03 * length / diameter + 0.75 * bends as f64;
    std::f64::consts::FRAC_PI_4 * diameter.powi(2) * (2. * GRAVITY / k).sqrt()
}

impl Intake {
    pub(super) fn new(from: usize, points: &[Vec3], diameter_mm: u16, open: bool) -> Self {
        let length = points.windows(2).map(|p| (p[1] - p[0]).norm()).sum();
        let bends = points
            .windows(3)
            .filter(|p| (p[1] - p[0]).normalize().dot(&(p[2] - p[1]).normalize()) < 0.99999)
            .count();
        Self {
            from,
            joint_cell: from,
            joint: points[points.len() - 1].into(),
            crack_area: (0.1
                * std::f64::consts::FRAC_PI_4
                * (f64::from(diameter_mm) * 0.001).powi(2))
            .min(0.00015),
            at: points[points.len() - 1].into(),
            open,
            conductance: conductance(f64::from(diameter_mm) * 0.001, length, bends, 4.),
            ..Self::default()
        }
    }

    pub(super) fn valid(&self, n: usize) -> bool {
        self.from < n
            && self.joint_cell < n
            && self.joint.iter().all(|v| v.is_finite())
            && (0.0..=0.00015).contains(&self.crack_area)
            && self.at.iter().all(|v| v.is_finite())
            && self.conductance.is_finite()
            && self.conductance > 0.
    }
}

fn feed((level, c): (f64, f64), h: f64) -> f64 {
    c * (level - h).max(0.).sqrt()
}

fn draw((limit, c, cap): (f64, f64, f64), h: f64) -> f64 {
    (c * (h - limit).max(0.).sqrt()).min(cap)
}

/// Подсос, м³/с при давлении всасывания. Изоэнтропическое сопло
/// с критическим истечением, воздух 20 °C. При глубоком вакууме
/// ограничиваем расширение отношением давлений 10:1.
pub fn air_suction(area: f64, depression_pa: f64) -> f64 {
    if depression_pa <= 0. || area <= 0. {
        return 0.;
    }
    let ratio = (1. - depression_pa / 101325.).max(0.1);
    let throat = ratio.max((5_f64 / 6.).powf(3.5));
    let flux = (7. * 287. * 293.15 * (throat.powf(10. / 7.) - throat.powf(12. / 7.)))
        .max(0.)
        .sqrt();
    0.62 * area * flux / ratio
}

#[derive(Clone, Copy)]
struct AirPort {
    z: f64,
    area: f64,
    rho: f64,
}
impl AirPort {
    fn flow(self, h: f64) -> f64 {
        air_suction(self.area, self.rho * GRAVITY * (self.z - h))
    }
}

/// Пьезометрическая отметка, м. Ветвь задана уровнем и проводимостью,
/// помпа — минимальной отметкой всасывания, проводимостью и пределом подачи.
pub fn suction_head(intakes: &[(f64, f64)], pumps: &[(f64, f64, f64)]) -> Option<f64> {
    mixed_head(intakes, pumps, &[])
}

fn mixed_head(intakes: &[(f64, f64)], pumps: &[(f64, f64, f64)], air: &[AirPort]) -> Option<f64> {
    let mut lo = pumps
        .iter()
        .filter(|p| p.2 > 0.)
        .map(|p| p.0)
        .reduce(f64::min)?;
    let mut hi = intakes
        .iter()
        .map(|t| t.0)
        .chain(air.iter().map(|a| a.z))
        .reduce(f64::max)?;
    if lo >= hi {
        return None;
    }
    for _ in 0..48 {
        let h = (lo + hi) * 0.5;
        let supply = intakes.iter().map(|&t| feed(t, h)).sum::<f64>()
            + air.iter().map(|a| a.flow(h)).sum::<f64>();
        let demand: f64 = pumps.iter().map(|&p| draw(p, h)).sum();
        if supply > demand {
            lo = h;
        } else {
            hi = h;
        }
    }
    Some((lo + hi) * 0.5)
}

impl FloodingNetwork {
    pub(super) fn prepare_manifolds(&mut self) -> Groups {
        let mut groups = Groups::new();
        for (i, p) in self.pumps.iter().enumerate() {
            if let Some(key) = p.bilge.and_then(|b| b.junction_cm) {
                groups.entry(key).or_default().push(i);
            }
        }
        for ids in groups.values() {
            for &i in ids {
                for j in 0..self.pumps[i].intakes.len() {
                    let mut t = self.pumps[i].intakes[j];
                    let at = Vec3::from(t.at);
                    t.wet = self.compartments[t.from].water > 0.
                        && self.level_at(t.from, at) > self.up.dot(&at);
                    let joint = Vec3::from(t.joint);
                    t.submerged = t.damaged
                        && self.compartments[t.joint_cell].water > 0.
                        && self.level_at(t.joint_cell, joint) > self.up.dot(&joint);
                    t.leak_moved = 0.;
                    t.leak_rate = 0.;
                    t.air_rate = 0.;
                    t.rate = 0.;
                    t.moved = 0.;
                    self.pumps[i].intakes[j] = t;
                }
            }
            self.solve_manifold(ids, false);
        }
        groups
    }

    pub(super) fn limit_manifolds(&mut self, groups: &Groups) {
        for ids in groups.values() {
            self.solve_manifold(ids, true);
        }
    }

    fn solve_manifold(&mut self, ids: &[usize], limited: bool) {
        let mut inputs = Vec::new();
        let mut drives = Vec::new();
        let mut air = Vec::new();
        for &i in ids {
            let p = &self.pumps[i];
            for t in &p.intakes {
                if t.open && t.damaged {
                    let at = Vec3::from(t.joint);
                    if t.submerged {
                        inputs.push((
                            self.level_at(t.joint_cell, at),
                            0.62 * t.crack_area * (2. * GRAVITY).sqrt(),
                        ));
                    } else {
                        air.push(AirPort {
                            z: self.up.dot(&at),
                            area: t.crack_area,
                            rho: self.rho,
                        });
                    }
                }
                if t.open && t.wet {
                    inputs.push((self.level_at(t.from, Vec3::from(t.at)), t.conductance));
                }
            }
            if let Some(b) = p.bilge {
                let cap = if !p.on || b.bar <= 0. {
                    0.
                } else if limited {
                    b.rate
                } else {
                    p.capacity_m3s
                };
                let outlet = self.sea_level.max(self.up.dot(&Vec3::from(b.outlet)));
                drives.push((
                    outlet - 12. * (b.bar / 9.).clamp(0., 1.),
                    conductance(b.diameter, b.length, 0, 2.),
                    cap,
                ));
            }
        }
        let head = mixed_head(&inputs, &drives, &air);
        let mut total = 0.;
        for (&i, &drive) in ids.iter().zip(&drives) {
            if let Some(b) = &mut self.pumps[i].bilge {
                b.wet = !inputs.is_empty();
                b.rate = head.map_or(0., |h| draw(drive, h));
                total += b.rate;
            }
        }
        if !limited {
            return;
        }
        let Some(h) = head else { return };
        let sum = inputs.iter().map(|&t| feed(t, h)).sum::<f64>()
            + air.iter().map(|a| a.flow(h)).sum::<f64>();
        if sum <= 0. {
            return;
        }
        let mut inputs = inputs.into_iter();
        let mut air = air.into_iter();
        for &i in ids {
            for t in &mut self.pumps[i].intakes {
                if t.open && t.damaged {
                    if t.submerged {
                        if let Some(input) = inputs.next() {
                            t.leak_rate = total * (feed(input, h) / sum);
                        }
                    } else if let Some(port) = air.next() {
                        t.air_rate = total * (port.flow(h) / sum);
                    }
                }
                if t.open && t.wet {
                    if let Some(input) = inputs.next() {
                        t.rate = total * (feed(input, h) / sum);
                    }
                }
            }
        }
    }

    pub(super) fn draw_intakes(&mut self, i: usize, h: f64) {
        for j in 0..self.pumps[i].intakes.len() {
            let t = self.pumps[i].intakes[j];
            if t.leak_rate > 0. {
                let at = Vec3::from(t.joint);
                let v = self.transfer(
                    Port::Compartment(t.joint_cell),
                    Port::Sea,
                    t.leak_rate * h,
                    self.up.dot(&at),
                    at,
                );
                self.balance.pumped += v;
                let inlet = &mut self.pumps[i].intakes[j];
                inlet.leak_moved += v;
                inlet.moved += v;
                inlet.total += v;
            }
            if t.rate <= 0. {
                continue;
            }
            let at = Vec3::from(t.at);
            let v = self.transfer(
                Port::Compartment(t.from),
                Port::Sea,
                t.rate * h,
                self.up.dot(&at),
                at,
            );
            self.balance.pumped += v;
            let inlet = &mut self.pumps[i].intakes[j];
            inlet.moved += v;
            inlet.total += v;
        }
    }

    // Доли помп определяет решение для коробки. Пар списывается только за
    // фактический отбор, даже если на подшаге одна из корзин уже оголилась.
    pub(super) fn finish_manifolds(&mut self, groups: &Groups, dt: f64) {
        for ids in groups.values() {
            let mut moved = 0.;
            let mut air = 0.;
            let mut rate = 0.;
            for &i in ids {
                let p = &mut self.pumps[i];
                for t in &mut p.intakes {
                    moved += t.moved;
                    air += t.air_rate;
                    t.leak_rate = t.leak_moved / dt;
                    t.rate = t.moved / dt;
                }
                if let Some(b) = p.bilge {
                    rate += b.rate;
                }
            }
            if rate > 0. {
                for &i in ids {
                    if let Some(b) = &mut self.pumps[i].bilge {
                        b.moved = moved * (b.rate / rate);
                        b.air_rate = air * (b.rate / rate);
                        b.total += b.moved;
                    }
                }
            }
        }
    }
}
