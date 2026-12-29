//! Первая мода свободной поверхности по каждой оси прямоугольной ячейки.
//! Координаты — горизонтальные компоненты нормали при фиксированной n.z = up.z.
//! Это позволяет сравнивать напоры на одном проёме в метрах мировой вертикали.
use super::{FloodingNetwork, OpeningKind, Port, Vec3};
use crate::GRAVITY;

const DAMPING: f64 = 0.12;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
struct Mode {
    q: f64,
    rate: f64,
}

impl Mode {
    // Точный шаг затухающего осциллятора при постоянном возбуждении.
    fn advance(&mut self, dt: f64, span: f64, depth: f64, target: f64) {
        let k = std::f64::consts::PI / span;
        let omega = (GRAVITY * k * (k * depth).tanh()).sqrt();
        let decay = DAMPING * omega;
        let wd = (omega * omega - decay * decay).sqrt();
        let (s, c) = (wd * dt).sin_cos();
        let sinc = if wd > 1e-12 { s / wd } else { dt };
        let e = (-decay * dt).exp();
        let d = self.q - target;
        self.q = target + e * (d * c + (self.rate + decay * d) * sinc);
        self.rate = e * (self.rate * c - (omega * omega * d + decay * self.rate) * sinc);
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Slosh {
    modes: Vec<Option<[Mode; 2]>>,
    linear: Vec3,
    angular: Vec3,
    spin: Vec3,
    pivot: Vec3,
}

impl Slosh {
    pub(super) fn relative_acceleration(&self, point: Vec3, velocity: Vec3) -> Vec3 {
        -self.acceleration(point) - 2. * self.spin.cross(&velocity)
    }

    pub(super) fn acceleration(&self, point: Vec3) -> Vec3 {
        let arm = point - self.pivot;
        self.linear + self.angular.cross(&arm) + self.spin.cross(&self.spin.cross(&arm))
    }
    // Ускорения опорной точки за последний завершённый тик, в осях корпуса.
    pub(crate) fn drive(&mut self, linear: Vec3, angular: Vec3, spin: Vec3, pivot: Vec3) {
        self.linear = linear;
        self.angular = angular;
        self.spin = spin;
        self.pivot = pivot;
    }

    pub(crate) fn hash_into(&self, mut mix: impl FnMut(u64)) {
        for v in [self.linear, self.angular, self.spin, self.pivot] {
            for x in v.iter() {
                mix(x.to_bits());
            }
        }
        for (i, pair) in self.modes.iter().enumerate() {
            if let Some(pair) = pair {
                mix(i as u64);
                for m in pair {
                    mix(m.q.to_bits());
                    mix(m.rate.to_bits());
                }
            }
        }
    }
}

impl FloodingNetwork {
    pub(super) fn advance_slosh(&mut self, dt: f64) {
        if !self.inertial || !self.spatial {
            return;
        }
        let state = &mut self.slosh;
        state.modes.resize(self.compartments.len(), None);
        for (i, (c, slot)) in self.compartments.iter().zip(&mut state.modes).enumerate() {
            if self.turning.normal(i).is_some() {
                *slot = None;
                continue;
            }
            // В перевёрнутом корпусе теория малых колебаний у днища неприменима.
            if c.water <= 1e-10 || c.free_volume() <= 1e-10 || self.up.z <= 0.35 {
                *slot = None;
                continue;
            }
            let depth = c.water / c.plan_area();
            let mut arm = c.center() - state.pivot;
            arm.z += 0.5 * (depth - c.height);
            let acceleration = state.linear
                + state.angular.cross(&arm)
                + state.spin.cross(&state.spin.cross(&arm));
            let modes = slot.get_or_insert_with(|| {
                [0, 1].map(|i| Mode {
                    q: self.up[i],
                    rate: 0.,
                })
            });
            for (i, span) in [c.length, c.breadth].into_iter().enumerate() {
                let target = self.up[i] + (acceleration[i] / GRAVITY).clamp(-1., 1.);
                modes[i].advance(dt, span, depth, target);
            }
        }
    }

    // Проекция притока через кромку на первую моду. При полном
    // смачивании дна dM = -A L² dq/(12 up.z). На мелководье это
    // линейное приближение, объём и ЦТ затем пересчитывает клиппинг.
    pub(super) fn edge_slosh(&mut self, dt: f64) {
        if !self.inertial || !self.edge_inertia || !self.spatial || self.up.z <= 0.35 {
            return;
        }
        for k in 0..self.openings.len() {
            let o = &self.openings[k];
            if o.moved == 0.
                || !matches!(o.kind, OpeningKind::Gunwale | OpeningKind::Passage)
                || o.span <= 0.
            {
                continue;
            }
            let Some(xy) = o.xy else { continue };
            let sill = o.z - o.span * 0.5;
            for (p, dv) in [(o.a, -o.moved * dt), (o.b, o.moved * dt)] {
                let Port::Compartment(i) = p else { continue };
                if self.turning.normal(i).is_some() {
                    continue;
                }
                let c = &self.compartments[i];
                // В проходе без порога перенос уже дан разностью объёмов
                // соседних участков. Здесь учитываем падение с высоты.
                if sill <= c.base_z + 1e-8 || c.water <= 1e-10 || c.free_volume() <= 1e-10 {
                    continue;
                }
                let modes = self.slosh.modes[i].get_or_insert_with(|| {
                    [0, 1].map(|k| Mode {
                        q: self.up[k],
                        rate: 0.,
                    })
                });
                for (k, span) in [c.length, c.breadth].into_iter().enumerate() {
                    let arm = (xy[k] - c.center()[k]).clamp(-span * 0.5, span * 0.5);
                    modes[k].q -= 12. * self.up.z * dv * arm / (c.plan_area() * span * span);
                }
                self.refresh_surface(i);
            }
        }
    }

    /// Нормаль к плоскости уровня в СК корпуса. Длина не обязана равняться 1.
    pub fn surface_normal(&self, i: usize) -> Vec3 {
        if !self.spatial {
            return Vec3::z();
        }
        if let Some(n) = self.turning.normal(i) {
            return n;
        }
        if self.inertial {
            if let Some(Some(m)) = self.slosh.modes.get(i) {
                // Плавно снимаем поправку перед переходом к сильным наклонениям.
                let weight = ((self.up.z - 0.35) / 0.25).clamp(0., 1.);
                return self.up + (Vec3::new(m[0].q, m[1].q, self.up.z) - self.up) * weight;
            }
        }
        self.up
    }

    /// Добавка к моменту веса из-за плескания при том же распределении
    /// объёмов. Только для индикации, в интеграторе уже учтена через ЦТ.
    /// Положительный знак соответствует крену на правый борт.
    pub fn slosh_roll_nm(&self) -> f64 {
        if !self.inertial || !self.spatial {
            return 0.;
        }
        self.compartments
            .iter()
            .enumerate()
            .filter(|(_, c)| c.water > 0. && c.free_volume() > 0.)
            .map(|(i, c)| {
                let delta = self.surface(i).centroid - c.water_surface(self.up).centroid;
                delta.cross(&self.up).x * c.water * self.rho * GRAVITY
            })
            .sum()
    }

    /// Переход от общей высоты к координате параллельной поверхности,
    /// проходящей через точку проёма с заданными X и Y.
    pub(super) fn plane_offset(&self, i: usize, p: Vec3) -> f64 {
        (self.surface_normal(i) - self.up).dot(&p)
    }

    pub(crate) fn level_at(&self, i: usize, p: Vec3) -> f64 {
        self.deck_flow
            .level(i, p, self.up)
            .unwrap_or_else(|| self.surface(i).elevation - self.plane_offset(i, p))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::{Compartment, Opening, OpeningKind, Port};
    fn tank() -> FloodingNetwork {
        let mut n = FloodingNetwork::new(0.);
        n.spatial = true;
        n.inertial = true;
        n.add_compartment(
            Compartment::new("Трюм", 4., 4., 0., 3.)
                .at_x(-2.)
                .with_water(16.),
        );
        n.step(1. / 120.);
        n
    }

    #[test]
    fn legacy_recording_keeps_the_old_rim_response() {
        let mut net = tank();
        let mut edge = Opening::new(
            "Кромка",
            Port::Sea,
            Port::Compartment(0),
            4.,
            3.5,
            OpeningKind::Gunwale,
        );
        edge.span = 1.;
        edge.xy = Some([0., 2.]);
        net.add_opening(edge);
        net.sea_level = 3.1;
        let mut old = serde_json::to_value(&net).unwrap();
        old.as_object_mut().unwrap().remove("edge_inertia");
        let mut legacy: FloodingNetwork = serde_json::from_value(old).unwrap();
        net.step(1. / 120.);
        legacy.step(1. / 120.);
        assert_eq!(net.total_water(), legacy.total_water());
        assert_eq!(legacy.surface(0).centroid.y, 0.);
        assert!(net.surface(0).centroid.y > 0.);
    }

    #[test]
    fn tilt_overshoots_sill_on_one_side_only() {
        let mut n = tank();
        for sign in [1., -1.] {
            let mut receiver = Compartment::new("Карман", 4., 1., 0., 3.).at_x(-2.);
            receiver.y_center = 2.5 * sign;
            let j = n.add_compartment(receiver);
            let mut o = Opening::new(
                "Порог",
                Port::Compartment(0),
                Port::Compartment(j),
                0.2,
                1.26,
                OpeningKind::Passage,
            );
            o.xy = Some([0., 2. * sign]);
            n.add_opening(o);
        }
        let mut fixed = n.clone();
        fixed.inertial = false;
        for run in [&mut n, &mut fixed] {
            run.sample_sea(Vec3::new(0., -0.1, 1.).normalize(), |_| 0.);
            run.run(2., 1. / 120.);
            assert!((run.total_water() - 16.).abs() < 1e-10);
            assert_eq!(run.compartments[2].water, 0.);
        }
        assert_eq!(fixed.compartments[1].water, 0.);
        assert!(n.compartments[1].water > 0.01);
    }

    #[test]
    fn acceleration_and_release_leave_damped_motion_then_reset() {
        let mut n = tank();
        n.slosh.drive(
            Vec3::new(0.1 * GRAVITY, 0., 0.),
            Vec3::zeros(),
            Vec3::zeros(),
            Vec3::zeros(),
        );
        n.run(1., 1. / 120.);
        assert!(n.water_center().unwrap().x < -0.1);
        assert!(n.water_center().unwrap().y.abs() < 1e-12);
        n.slosh
            .drive(Vec3::zeros(), Vec3::zeros(), Vec3::zeros(), Vec3::zeros());
        n.run(1.6, 1. / 120.);
        assert!(n.water_center().unwrap().x > 0.04);
        n.run(40., 1. / 120.);
        assert!(n.water_center().unwrap().norm().is_finite());
        assert!(n.water_center().unwrap().x.abs() < 1e-5);
        for volume in [0., 48.] {
            n.compartments[0].water = volume;
            n.step(0.01);
            assert!(n.slosh.modes[0].is_none());
        }
    }

    #[test]
    fn inclined_mesh_keeps_water_volume_under_dynamic_tilt() {
        let mut n = tank();
        n.sample_sea(Vec3::new(0.15, -0.23, 1.).normalize(), |_| 0.);
        n.run(1., 1. / 120.);
        let normal = n.surface_normal(0);
        assert!((normal - n.up).norm() > 0.03);
        let mesh = n.water_triangles();
        let mut total = 0.;
        let mut caps = 0;
        for t in mesh.chunks_exact(3) {
            total += t[0].position.dot(&t[1].position.cross(&t[2].position)) / 6.;
            if t[0].uv[1] == 1. {
                caps += 1;
                assert!((t[0].normal - normal.normalize()).norm() < 1e-10);
            }
        }
        assert!(caps > 0 && (total - 16.).abs() < 1e-8);
        n.sample_sea(-Vec3::z(), |_| 0.);
        n.step(0.01);
        assert_eq!(n.surface_normal(0), -Vec3::z());
    }

    #[test]
    fn old_recipe_uses_static_water() {
        let mut json = serde_json::to_value(tank()).unwrap();
        json.as_object_mut().unwrap().remove("inertial");
        let mut old: FloodingNetwork = serde_json::from_value(json).unwrap();
        old.sample_sea(Vec3::new(0., 0.2, 1.).normalize(), |_| 0.);
        old.step(0.1);
        assert!(!old.inertial && old.slosh.modes.is_empty());
        assert_eq!(old.surface_normal(0), old.up);
    }
}
