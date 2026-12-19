//! Условный гребной винт для новых ходовых проб (не устанавливаемая деталь).
use crate::geometry::Hull;
use crate::hydrostatics::{Vec3, WaterPlane};
use std::f64::consts::PI;

const K_BOLLARD: f64 = 0.24;
const SPIN_UP_SECONDS: f64 = 4.0;
const BRAKE_SECONDS: f64 = 2.5;
const ASTERN_LIMIT: f64 = 0.5;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Propeller {
    pub center: Vec3,
    pub diameter: f64,
    pub max_thrust: f64,
    pub max_rps: f64,
    pub rps: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct PropellerSample {
    pub thrust: f64,
    pub jet_delta: f64,
    pub wet: f64,
}

impl Propeller {
    pub fn from_hull(hull: &Hull, immersion: f64, rho: f64, nominal_n: f64) -> Self {
        let draft = immersion.max(0.0);
        let diameter = (0.66 * draft).clamp(0.25, 8.0);
        let aft = hull.frames.first().map_or(0.0, |f| f.station);
        Self {
            center: Vec3::new(aft + 0.12 * hull.length(), 0.0, hull.min_y() + 0.46 * draft),
            diameter,
            max_thrust: nominal_n,
            max_rps: (nominal_n / (rho * diameter.powi(4) * K_BOLLARD)).sqrt(),
            rps: 0.0,
        }
    }

    /// Машинный телеграф задаёт требуемую статическую тягу. При смене знака
    /// сначала тормозим вал до нуля, лишь потом раскручиваем назад.
    pub fn advance(&mut self, nominal_thrust: f64, dt: f64) {
        let demand = (nominal_thrust / self.max_thrust).clamp(-ASTERN_LIMIT, 1.0);
        let requested = self.max_rps * demand.abs().sqrt() * demand.signum();
        let reversing = self.rps * requested < 0.0;
        let target = if reversing { 0.0 } else { requested };
        let accel_time = if target.abs() > self.rps.abs() { SPIN_UP_SECONDS } else { BRAKE_SECONDS };
        let limit = self.max_rps * dt / accel_time;
        self.rps += (target - self.rps).clamp(-limit, limit);
        if (target - self.rps).abs() < 1e-12 {
            self.rps = target;
        }
    }

    /// Модель открытой воды: `J = V_A / (n D)`. Знак вращения отделён
    /// от модуля; отрицательный J означает ход против работы винта.
    pub fn sample(&self, advance_ms: f64, rho: f64, plane: &WaterPlane) -> PropellerSample {
        let radius = 0.5 * self.diameter;
        let disk_z = radius * plane.normal.y.hypot(plane.normal.z);
        let clearance = plane.offset - plane.normal.dot(&self.center);
        let wet = if disk_z > 1e-9 {
            (0.5 + clearance / (2.0 * disk_z)).clamp(0.0, 1.0)
        } else if clearance >= 0.0 {
            1.0
        } else {
            0.0
        };
        let n = self.rps.abs();
        if n < 1e-6 || wet <= 0.0 {
            return PropellerSample { wet, ..Default::default() };
        }
        let j = advance_ms * self.rps.signum() / (n * self.diameter);
        let k = K_BOLLARD * (1.0 - 0.60 * j).clamp(0.0, 1.28);
        let thrust = self.rps.signum() * rho * n.powi(2) * self.diameter.powi(4) * k * wet;
        // Прирост скорости в струе относительно набегающего потока.
        // При заднем ходе основная струя идёт вперёд и не подаётся на кормовое перо.
        let u = advance_ms.max(0.0);
        let disk = PI * radius * radius;
        let jet_delta = if thrust > 0.0 {
            ((u * u + 2.0 * thrust / (rho * disk)).sqrt() - u).max(0.0)
        } else {
            0.0
        };
        PropellerSample { thrust, jet_delta, wet }
    }

    /// Усреднение динамического давления на той части руля, которую
    /// обдувает струя. На встречном потоке струя должна сначала его перебить.
    pub fn rudder_inflow(&self, base: f64, rudder_span: f64, jet_delta: f64) -> f64 {
        if rudder_span <= 0.0 || jet_delta <= 0.0 {
            return base;
        }
        let overlap = (0.55 * self.diameter / rudder_span).clamp(0.0, 1.0);
        let in_jet = base + 0.72 * jet_delta;
        let signed_square = |v: f64| v.abs() * v;
        let q = (1.0 - overlap) * signed_square(base) + overlap * signed_square(in_jet);
        q.signum() * q.abs().sqrt()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn model() -> Propeller {
        Propeller { center: Vec3::new(-8., 0., 1.), diameter: 2., max_thrust: 15_744., max_rps: 2., rps: 2. }
    }

    #[test]
    fn bollard_thrust_advance_and_prop_wash() {
        let prop = model();
        let wet = WaterPlane::upright(3.);
        let rest = prop.sample(0., 1025., &wet);
        assert!((rest.thrust - 15_744.).abs() < 1e-9);
        let j_half = prop.sample(2., 1025., &wet);
        assert!((j_half.thrust - 11_020.8).abs() < 1e-9);
        assert!(j_half.jet_delta < rest.jet_delta);
        assert_eq!(prop.sample(0., 1025., &WaterPlane::upright(-1.)).thrust, 0.);
        assert_eq!(prop.sample(0., 1025., &WaterPlane::upright(1.)).thrust, rest.thrust / 2.);
        let inflow = prop.rudder_inflow(0., 2.2, rest.jet_delta);
        assert!((inflow - (0.5_f64).sqrt() * 0.72 * rest.jet_delta).abs() < 1e-9);
        assert_eq!(prop.rudder_inflow(-0.2, 2.2, 0.), -0.2);
    }

    #[test]
    fn shaft_reversal_goes_through_neutral() {
        let mut prop = model();
        let wet = WaterPlane::upright(3.);
        prop.advance(-15_744., 1.0);
        assert!(prop.sample(0., 1025., &wet).thrust > 0.);
        prop.advance(-15_744., 1.5);
        assert_eq!(prop.rps, 0.);
        prop.advance(-15_744., 4.0);
        let reverse = prop.sample(0., 1025., &wet);
        assert!((reverse.thrust + 7_872.).abs() < 1e-9);
        assert_eq!(reverse.jet_delta, 0.);
    }
}
