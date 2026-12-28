//! Малая вертикальная, бортовая и килевая качка. Ось Z мировая,
//! моменты крена и дифферента считаются в связанных осях X и Y.
use super::{RigidBody6, ShipWorld};
use crate::error::Result;
use crate::hydrostatics::{submerged_sections, SeaSurface, Vec3};
use crate::GRAVITY;
use nalgebra::Matrix3;
use std::f64::consts::{PI, TAU};

/// Доли критического демпфирования для вертикальной, бортовой и
/// килевой качки. Пока это параметры модели, а не натурные измерения.
const ZETA: [f64; 3] = [0.22, 0.08, 0.15];

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Seakeeping {
    reference_cg: Vec3,
    reference_volume: f64,
    added: Matrix3<f64>,
    stiffness: Vec3,
    periods: Vec3,
}

impl ShipWorld {
    /// Включаем на исходной посадке до приложения волн и внешних нагрузок.
    pub fn enable_seakeeping(&mut self) -> Result<()> {
        let sections = submerged_sections(&self.hull, &self.plane_now(), &SeaSurface::Calm)?;
        let cg = self.mass.cg();
        let h = self.last_hydro;
        // На каждой станции суммируем хорды отдельно, без воды в зазоре
        // между раздельными участками ватерлинии.
        let strips: Vec<_> = sections
            .iter()
            .map(|section| {
                let mut strip = Matrix3::zeros();
                for &(a, b) in &section.chords {
                    let width = (b - a).length();
                    let mu = self.rho * PI * width * width / 8.;
                    let arm = Vec3::new(1., (a.x + b.x) * 0.5 - cg.y, 0.);
                    strip += mu * arm * arm.transpose();
                    strip[(1, 1)] += mu * width * width / 48.;
                }
                (section.station - cg.x, strip)
            })
            .collect();
        let mut added = Matrix3::zeros();
        // Линейная интерполяция плотности. С учётом плеча по длине
        // подынтегральный полином имеет степень не выше трёх.
        for pair in strips.windows(2) {
            let ((x0, a), (x1, b)) = (pair[0], pair[1]);
            let dx = x1 - x0;
            let q = 0.5 / 3.0_f64.sqrt();
            for t in [0.5 - q, 0.5 + q] {
                let mut shift = Matrix3::identity();
                shift[(0, 2)] = -(x0 + t * dx);
                added += shift.transpose() * (a * (1. - t) + b * t) * shift * (dx * 0.5);
            }
        }
        let weight = h.displacement_n(self.rho);
        let stiffness = Vec3::new(
            self.rho * GRAVITY * h.awp,
            weight * h.gm(cg.z),
            weight * h.gm_longitudinal(cg.z),
        );
        let mass = dry_inertia(&self.body) + added.diagonal();
        let periods = Vec3::from_fn(|i, _| {
            if stiffness[i] > 0. {
                TAU * (mass[i] / stiffness[i]).sqrt()
            } else {
                0.
            }
        });
        self.seakeeping = Some(Seakeeping {
            reference_cg: cg,
            reference_volume: h.volume,
            added,
            stiffness,
            periods,
        });
        Ok(())
    }
}

fn dry_inertia(body: &RigidBody6) -> Vec3 {
    Vec3::new(body.mass, body.inertia_body.x, body.inertia_body.y)
}

impl Seakeeping {
    /// Диагональные оценки собственных периодов при спуске. Ноль означает
    /// отсутствие положительной жёсткости в соответствующей моде.
    pub fn periods(&self) -> Vec3 {
        self.periods
    }

    /// Матрица присоединённой инерции относительно фактического ЦТ.
    pub fn at_cg(&self, cg: Vec3) -> Matrix3<f64> {
        let delta = cg - self.reference_cg;
        let mut shift = Matrix3::identity();
        shift[(0, 1)] = -delta.y;
        shift[(0, 2)] = delta.x;
        shift.transpose() * self.added * shift
    }

    pub(super) fn hash_into(&self, mut add: impl FnMut(u64)) {
        for value in self
            .added
            .iter()
            .chain(self.stiffness.iter())
            .chain(self.reference_cg.iter())
        {
            add(value.to_bits());
        }
        add(self.reference_volume.to_bits());
    }

    /// Восстанавливающие силы уже даёт гидростатика. Жёсткость нужна
    /// только для оценки потерь. Демпфирование берём на конце шага.
    pub(super) fn equivalent_wrench(
        &self,
        body: &RigidBody6,
        cg: Vec3,
        displaced: f64,
        dt: f64,
        mut force: Vec3,
        torque: Vec3,
    ) -> (Vec3, Vec3) {
        let scale = (displaced / self.reference_volume.max(1e-8)).clamp(0., 1.)
            * body.up_in_body().z.clamp(0., 1.).powi(2);
        if scale <= 1e-9 {
            return (force, torque);
        }
        let dry = dry_inertia(body);
        let mut mass = Matrix3::from_diagonal(&dry) + self.at_cg(cg) * scale;
        let omega = body
            .orientation
            .inverse_transform_vector(&body.angular_velocity);
        let speed = Vec3::new(body.velocity.z, omega.x, omega.y);
        let mut moment = body.orientation.inverse_transform_vector(&torque);
        let mut load = Vec3::new(force.z, moment.x, moment.y);
        for i in 0..3 {
            let b = scale * 2. * ZETA[i] * (mass[(i, i)] * self.stiffness[i].max(0.)).sqrt();
            mass[(i, i)] += dt * b;
            load[i] -= b * speed[i];
        }
        let Some(factor) = mass.cholesky() else {
            return (force, torque);
        };
        let equivalent = dry.component_mul(&factor.solve(&load));
        force.z = equivalent.x;
        moment.x = equivalent.y;
        moment.y = equivalent.z;
        (force, body.orientation.transform_vector(&moment))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::Hull;
    use crate::hydrostatics::{IntegrationRule, MassProperties};
    use crate::RHO_SEAWATER;

    const DT: f64 = 1. / 120.;

    fn barge() -> ShipWorld {
        let mut world = ShipWorld::at_equilibrium(
            Hull::barge("Качка", 20., 6., 3., 11),
            MassProperties::new(RHO_SEAWATER * 120., 1.5),
            RHO_SEAWATER,
            DT,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        world.enable_seakeeping().unwrap();
        world
    }

    #[test]
    fn free_decay_matches_period_and_logarithmic_decrement() {
        for (i, zeta) in ZETA.into_iter().enumerate() {
            let mut w = barge();
            // При двойном учёте старых потерь колебания исчезнут.
            w.damping.linear.z = 1e7;
            w.damping.angular.x = 1e8;
            w.damping.angular.y = 1e8;
            let root = (1. - zeta * zeta).sqrt();
            let period = w.seakeeping.unwrap().periods()[i] / root;
            let z0 = w.body.position.z;
            if i == 0 {
                w.body.velocity.z = 0.002;
            } else {
                w.body.angular_velocity[i - 1] = 0.002;
            }
            let mut peaks = Vec::new();
            let (mut prev, mut last) = (0., 0.);
            for tick in 1..(2. * period / DT) as usize {
                w.step();
                let x = if i == 0 {
                    w.body.position.z - z0
                } else {
                    w.body.orientation.scaled_axis()[i - 1]
                };
                if last > prev && last >= x && last > 0. {
                    peaks.push(((tick - 1) as f64 * DT, last));
                }
                (prev, last) = (last, x);
            }
            assert_eq!(peaks.len(), 2, "ось {i}: {peaks:?}");
            let measured = peaks[1].0 - peaks[0].0;
            let ratio = peaks[1].1 / peaks[0].1;
            assert!(
                (measured / period - 1.).abs() < 0.02,
                "ось {i}: {measured} / {period}"
            );
            assert!(
                (ratio / (-TAU * zeta / root).exp() - 1.).abs() < 0.05,
                "ось {i}: {ratio}"
            );
        }
    }

    #[test]
    fn heave_resonance_under_uniform_harmonic_excitation() {
        // Пространственно почти однородное изменение уровня. Частоту
        // задаём независимо от дисперсии волн открытого моря.
        for r in [0.6, 1., 1.8] {
            let mut w = barge();
            let period = w.seakeeping.unwrap().periods().x / r;
            let z0 = w.body.position.z;
            let mut gain: f64 = 0.;
            for tick in 0..(12. * period / DT) as usize {
                let t = tick as f64 * DT;
                w.sea = SeaSurface::Sine {
                    amplitude: 0.001,
                    length: 1e6,
                    phase: TAU * t / period,
                };
                w.step();
                if t > 9. * period {
                    gain = gain.max((w.body.position.z - z0).abs() / 0.001);
                }
            }
            let expected = 1. / ((1. - r * r).powi(2) + (0.44 * r).powi(2)).sqrt();
            assert!((gain - expected).abs() < 0.04, "r={r}: {gain} / {expected}");
        }
    }

    #[test]
    fn no_water_no_added_inertia_or_damping() {
        let mut w = barge();
        w.body.velocity.z = 1.;
        let f = Vec3::new(0., 0., -w.body.mass * GRAVITY);
        let t = Vec3::new(0., 1., 0.);
        assert_eq!(
            w.seakeeping
                .unwrap()
                .equivalent_wrench(&w.body, w.mass.cg(), 0., DT, f, t),
            (f, t)
        );
    }
}
