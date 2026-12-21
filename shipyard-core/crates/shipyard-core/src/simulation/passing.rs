//! Учебный проход судна заданным курсом. Вода действует на судно игрока,
//! проходящее судно держит внешний курс; это не двухсторонний CFD.
use crate::hydrostatics::Vec3;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub enum PassingMode {
    Stop,
    NearDeep,
    FarDeep,
    NearShallow,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PassingVessel {
    pub start: Vec3,
    pub forward: Vec3,
    pub speed: f64,
    pub length: f64,
    pub beam: f64,
    pub draft: f64,
    pub depth: f64,
    pub start_tick: u64,
    pub target_size: [f64; 3],
    /// 0 — идёт, 1 — завершён, 2 — прекращён у борта.
    pub end: u8,
}

#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct PassingLoad {
    pub force: Vec3,
    pub yaw: f64,
    pub gap: f64,
    pub separation: f64,
}

#[derive(Debug, Clone, Copy)]
pub struct PassingTarget {
    pub position: Vec3,
    pub forward: Vec3,
    pub length: f64,
    pub beam: f64,
    pub draft: f64,
    pub height: f64,
}

impl PassingVessel {
    pub fn new(mode: PassingMode, target: PassingTarget, tick: u64) -> Self {
        let length = (1.3 * target.length).clamp(38.0, 270.0);
        let beam = length * 28.0 / 270.0;
        let draft = length * 6.9 / 270.0;
        let near_gap = (0.32 * beam).max(2.4);
        let gap = if mode == PassingMode::FarDeep { near_gap + 1.35 * beam } else { near_gap };
        let side = Vec3::z().cross(&target.forward);
        let depth = draft.max(target.draft)
            * if mode == PassingMode::NearShallow { 1.45 } else { 6.0 };
        Self {
            start: target.position + side * (0.5 * (target.beam + beam) + gap)
                - target.forward * (0.70 * length + 0.43 * target.length),
            forward: target.forward,
            speed: (3.0 + 0.011 * length).min(6.0),
            length,
            beam,
            draft,
            depth,
            start_tick: tick,
            target_size: [target.length, target.beam, target.height],
            end: 0,
        }
    }

    pub fn position(&self, tick: u64, dt: f64) -> Vec3 {
        self.start + self.forward * (tick.saturating_sub(self.start_tick) as f64 * dt * self.speed)
    }

    pub fn sample(&self, tick: u64, dt: f64, target: PassingTarget, rho: f64) -> PassingLoad {
        let source = self.position(tick, dt);
        let delta = source - target.position;
        let lane = Vec3::z().cross(&self.forward);
        let align = self.forward.dot(&target.forward);
        let across = delta.dot(&lane);
        let along = delta.dot(&self.forward);
        // Проекция габаритов используется только для остановки демонстрации
        // и оценки зазора, а не для расчёта столкновения.
        let half_target = 0.5 * (target.beam * align.abs()
            + target.length * target.forward.dot(&lane).abs());
        let gap = across.abs() - 0.5 * self.beam - half_target;
        let mut out = PassingLoad { gap, separation: along, ..Default::default() };
        if self.end != 0 || target.draft <= 0.0 || along.abs() > self.length + target.length
            || gap > 4.0 * self.beam || self.speed.abs() < 1e-6
        {
            return out;
        }
        let falloff = (-1.6 * gap.max(0.0) / self.beam).exp();
        let blockage = (self.draft.max(target.draft) / self.depth).clamp(0.0, 0.85);
        let confinement = 1.0 + 2.2 * blockage.powi(2);
        // Коэффициент учебной модели; форма продольной эпюры важнее
        // выдачи непроверенной абсолютной силы за натурный прогноз.
        let q = 0.5 * rho * self.speed.powi(2) * 0.12 * falloff * confinement * align.powi(2);
        let side = lane * across.signum();
        // 5 участков борта с утонением на оконечностях. Каждый участок
        // может в тот же момент испытывать давление иного знака.
        let mut lateral = 0.0;
        for (f, area_fraction) in [(-0.4, 0.12), (-0.2, 0.23), (0., 0.30), (0.2, 0.23), (0.4, 0.12)] {
            let arm = target.forward * (target.length * f);
            let xi = ((target.position + arm - source).dot(&self.forward)) / self.length;
            let coefficient = pressure_shape(xi);
            let force = q * target.length * target.draft * area_fraction * coefficient;
            lateral += force;
            out.yaw += arm.cross(&(side * force)).z;
        }
        out.force = side * lateral;
        out
    }
}

/// Положительное значение — внутрь зазора, отрицательное — от соседнего судна.
fn pressure_shape(x: f64) -> f64 {
    let lobe = |center: f64, width: f64| (-((x - center) / width).powi(2)).exp();
    lobe(0.0, 0.38) - 0.76 * lobe(0.58, 0.23) - 0.48 * lobe(-0.59, 0.24)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn target() -> PassingTarget {
        PassingTarget {
            position: Vec3::zeros(), forward: Vec3::x(), length: 40., beam: 6.,
            draft: 1.4, height: 3.,
        }
    }

    #[test]
    fn moving_neighbor_pushes_then_draws_a_stationary_target() {
        let t = target();
        let mut s = PassingVessel::new(PassingMode::NearDeep, t, 0);
        s.start.x = -0.65 * s.length;
        let approach = s.sample(0, 1. / 120., t, 1025.);
        s.start.x = 0.;
        let alongside = s.sample(0, 1. / 120., t, 1025.);
        assert!(approach.force.y < 0. && alongside.force.y > 0.);
        assert!(approach.yaw.abs() > 0.);
        s.start.x = 0.65 * s.length;
        let departure = s.sample(0, 1. / 120., t, 1025.);
        assert!(departure.force.y < 0. && departure.yaw * approach.yaw < 0.);
    }

    #[test]
    fn lateral_force_depends_on_gap_depth_and_source_speed() {
        let t = target();
        let get = |mode: PassingMode, speed: f64| {
            let mut s = PassingVessel::new(mode, t, 0);
            s.start.x = 0.;
            s.speed = speed;
            s.sample(0, 1. / 120., t, 1025.).force.y
        };
        let near = get(PassingMode::NearDeep, 2.);
        assert!(near > get(PassingMode::FarDeep, 2.));
        assert!(near < get(PassingMode::NearShallow, 2.));
        assert_eq!(get(PassingMode::NearDeep, 0.), 0.);
        assert!((get(PassingMode::NearDeep, 4.) / near - 4.).abs() < 1e-10);
    }

    #[test]
    fn symmetry_between_both_sides() {
        let t = target();
        let mut s = PassingVessel::new(PassingMode::NearDeep, t, 0);
        s.start.x *= 0.4;
        let one = s.sample(0, 1. / 120., t, 1025.);
        s.start.y *= -1.;
        let two = s.sample(0, 1. / 120., t, 1025.);
        assert_eq!(one.force, -two.force);
        assert_eq!(one.yaw, -two.yaw);
    }
}
