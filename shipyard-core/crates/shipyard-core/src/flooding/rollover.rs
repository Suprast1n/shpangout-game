//! Плескание после касания подволока и при больших углах крена.
//! Нормаль к свободной поверхности движется на единичной сфере.
//! Переменная движения — относительный импульс воды в осях корпуса.
mod contact;
pub use contact::Contact;
mod geometry;
use super::{deck_flow::Floor, Compartment, FloodingNetwork, Vec3};
use crate::GRAVITY;
type Mat = nalgebra::Matrix3<f64>;

#[derive(Debug, Clone, Default, PartialEq)]
pub(crate) struct Turning(Vec<Option<Pool>>);

#[derive(Debug, Clone, PartialEq)]
struct Pool {
    n: Vec3,
    // Обе величины без плотности. Момент взят относительно начала судовой СК.
    p: Vec3,
    l: Vec3,
    volume: f64,
}

impl Turning {
    pub(super) fn take_over(net: &FloodingNetwork, floor: &Floor) -> Self {
        Self(
            net.compartments
                .iter()
                .enumerate()
                .map(|(i, c)| {
                    let (centroid, p, l) = floor.departing(i)?;
                    let mut n = net.up;
                    // При старте уже на борту исходные равные столбы не являются
                    // историей движения. Берём состояние покоя в мировой вертикали.
                    if net.time > 0. && c.water > 1e-9 && c.free_volume() > 1e-9 {
                        n = fit(c, n, centroid);
                    }
                    Some(Pool {
                        n,
                        p,
                        l,
                        volume: c.water,
                    })
                })
                .collect(),
        )
    }

    pub(super) fn active(&self) -> bool {
        !self.0.is_empty()
    }

    pub(super) fn normal(&self, i: usize) -> Option<Vec3> {
        Some(self.0.get(i)?.as_ref()?.n)
    }

    pub(super) fn momentum(&self, i: usize) -> Option<(Vec3, Vec3)> {
        let x = self.0.get(i)?.as_ref()?;
        Some((x.p, x.l))
    }

    pub(crate) fn hash_into(&self, mut mix: impl FnMut(u64)) {
        for (i, pool) in self.0.iter().enumerate() {
            let Some(x) = pool else { continue };
            mix(i as u64);
            for v in [x.n, x.p, x.l] {
                for q in v.iter() {
                    mix(q.to_bits());
                }
            }
            mix(x.volume.to_bits());
        }
    }
}

// Разыскиваем ориентацию клина по фактическому первому моменту
// столбов. Одна плоскость может воспроизвести только две компоненты.
fn fit(c: &Compartment, mut n: Vec3, target: Vec3) -> Vec3 {
    let mut surface = c.water_surface(n);
    for _ in 0..8 {
        let b = c.mobility(n, surface.elevation);
        let error = surface.centroid - target;
        let Some(delta) = tangent_solve(n, b, error, 1e-7) else {
            break;
        };
        if delta.norm_squared() < 1e-18 {
            break;
        }
        let next = (n + delta / delta.norm().max(1.)).normalize();
        let trial = c.water_surface(next);
        if (trial.centroid - target).norm_squared() >= error.norm_squared() {
            break;
        }
        n = next;
        surface = trial;
    }
    n
}

// На касательной плоскости B положительно определена. По нормали
// добавляем единичное собственное значение и убираем нормальную часть.
fn tangent_solve(n: Vec3, b: Mat, rhs: Vec3, regular: f64) -> Option<Vec3> {
    let m = b + n * n.transpose() + Mat::identity() * regular;
    let x = m.try_inverse()? * (rhs - n * n.dot(&rhs));
    Some(x - n * n.dot(&x))
}

impl Pool {
    fn advance(&mut self, c: &Compartment, up: Vec3, drive: &super::slosh::Slosh, dt: f64) {
        let v = c.water;
        let old_v = self.volume;
        self.volume = v;
        if v <= 1e-9 || c.free_volume() <= 1e-9 || old_v <= 1e-9 {
            self.n = up;
            self.p = Vec3::zeros();
            self.l = Vec3::zeros();
            return;
        }
        let s = c.water_surface(self.n);
        let b = c.mobility(self.n, s.elevation);
        let scale = (v / old_v).min(1.);
        let p = self.p * scale;
        let velocity = p / v;
        let g = -up * GRAVITY + drive.relative_acceleration(s.centroid, velocity);
        let span = c.length.max(c.breadth).max(c.height);
        let omega = (GRAVITY / span).sqrt();
        let decay = (-0.48 * omega * dt).exp();
        let rhs = (velocity + g * dt) * (-dt * decay);
        // Линеаризованная неявная поправка стабилизирует тонкий клин.
        let Some(dn) = tangent_solve(self.n, b, rhs, GRAVITY * dt * dt) else {
            return;
        };
        let next = (self.n + dn / (dn.norm() / 0.2).max(1.)).normalize();
        let center = c.water_surface(next).centroid;
        // Приток меняет массу через граф. Здесь оба центра посчитаны
        // при одном объёме, поэтому сам приток не изображает разгон.
        let carried = self.l * scale - s.centroid.cross(&p);
        let relax = (-4. * omega * dt).exp();
        let residual = self.n * self.n.dot(&p);
        self.p = (center - s.centroid) * (v / dt) + residual * relax;
        self.l = center.cross(&self.p) + carried * relax;
        self.n = next;
    }
}

impl FloodingNetwork {
    /// Движение при больших углах. Импульс и момент в осях корпуса,
    /// кг·м/с и кг·м²/с. None — помещение не перешло в эту модель.
    pub fn turning_momentum(&self, i: usize) -> Option<(Vec3, Vec3)> {
        self.turning
            .momentum(i)
            .map(|(p, l)| (p * self.rho, l * self.rho))
    }

    pub(super) fn advance_turning(&mut self, dt: f64) {
        self.contacts.clear();
        for (i, (c, pool)) in self
            .compartments
            .iter()
            .zip(&mut self.turning.0)
            .enumerate()
        {
            let Some(x) = pool else { continue };
            let (p, l) = (x.p, x.l);
            if self.wall_contact {
                let openings = if c.water > 1e-9 && c.free_volume() > 1e-9 {
                    self.openings.as_slice()
                } else {
                    &[]
                };
                let mut walls = contact::Walls::new(i, c, openings);
                x.advance_with_contact(c, self.up, &self.slosh, dt, &mut walls);
                walls.report(self.rho, dt, &mut self.contacts);
            } else {
                x.advance(c, self.up, &self.slosh, dt);
            }
            if self.current_feedback {
                self.current_load.0 += (p - x.p) * (self.rho / dt);
                self.current_load.1 += (l - x.l) * (self.rho / dt);
            }
        }
    }
}

#[cfg(test)]
mod tests;
