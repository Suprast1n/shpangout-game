//! Упрощённое перо руля: нагрузка от локальной скорости воды, не от тяги двигателя.
use crate::geometry::Hull;
use crate::hydrostatics::{Vec3, WaterPlane};

const MAX_ANGLE: f64 = 35.0_f64.to_radians();
const RATE: f64 = 8.0_f64.to_radians();
const NORMAL_SLOPE: f64 = 2.3;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Rudder {
    pub center: Vec3,
    pub span: f64,
    pub area: f64,
    pub angle: f64,
}

impl Rudder {
    pub fn from_hull(hull: &Hull, initial_draft: f64) -> Self {
        let draft = initial_draft.max(0.0);
        let length = hull.length();
        let aft = hull.frames.first().map_or(0.0, |f| f.station);
        Self {
            center: Vec3::new(aft + 0.07 * length, 0.0, hull.min_y() + 0.48 * draft),
            span: 0.72 * draft,
            area: 0.018 * length * draft,
            angle: 0.0,
        }
    }

    pub fn advance(&mut self, command: f64, dt: f64) {
        let target = command.clamp(-MAX_ANGLE, MAX_ANGLE);
        let change = (target - self.angle).clamp(-RATE * dt, RATE * dt);
        self.angle += change;
        if (target - self.angle).abs() < 1e-12 {
            self.angle = target;
        }
    }

    /// Относительная скорость пера в воде, в осях корпуса. Положительный
    /// руль отклоняет корму к левому борту на переднем ходу.
    pub fn force(&self, flow: Vec3, rho: f64, plane: &WaterPlane) -> Vec3 {
        let speed = flow.x.hypot(flow.y);
        if speed < 1e-6 || self.span <= 0.0 {
            return Vec3::zeros();
        }
        let cross = 0.5 * self.span * plane.normal.z.abs();
        let clearance = plane.offset - plane.normal.dot(&self.center);
        let wet = if cross > 1e-9 {
            (0.5 + clearance / (2.0 * cross)).clamp(0.0, 1.0)
        } else if clearance >= 0.0 {
            1.0
        } else {
            0.0
        };
        let (sin, cos) = self.angle.sin_cos();
        let normal = Vec3::new(sin, cos, 0.0);
        let incidence = flow.dot(&normal) / speed;
        // На больших углах не экстраполируем линейный подъём пера.
        let cn = NORMAL_SLOPE * incidence / (1.0 + incidence * incidence / 0.55);
        normal * (-0.5 * rho * speed * speed * self.area * wet * cn)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::f64::consts::PI;

    #[test]
    fn signs_speed_square_and_immersion() {
        let mut rudder = Rudder { center: Vec3::new(-8., 0., 0.5), span: 1., area: 2., angle: PI / 6. };
        let wet = WaterPlane::upright(2.);
        let stopped = rudder.force(Vec3::zeros(), 1025., &wet);
        assert_eq!(stopped, Vec3::zeros());
        let ahead = rudder.force(Vec3::new(2., 0., 0.), 1025., &wet);
        let reverse = rudder.force(Vec3::new(-2., 0., 0.), 1025., &wet);
        assert!(ahead.x < 0. && ahead.y < 0. && rudder.center.cross(&ahead).z > 0.);
        assert_eq!(ahead, -reverse);
        assert!((rudder.force(Vec3::new(4., 0., 0.), 1025., &wet) - ahead * 4.).norm() < 1e-10);
        assert_eq!(rudder.force(Vec3::x(), 1025., &WaterPlane::upright(-1.)), Vec3::zeros());
        assert_eq!(rudder.force(Vec3::new(2., 0., 0.), 1025., &WaterPlane::upright(0.5)), ahead * 0.5);
        rudder.angle = 0.;
        assert_eq!(rudder.force(Vec3::new(2., 0., 0.), 1025., &wet), Vec3::zeros());
    }

    #[test]
    fn actuator_slews_and_recenters() {
        let hull = Hull::barge("Баржа", 20., 6., 3., 11);
        let mut rudder = Rudder::from_hull(&hull, 1.);
        rudder.advance(1.0, 1.0);
        assert!((rudder.angle.to_degrees() - 8.0).abs() < 1e-12);
        rudder.advance(1.0, 8.0);
        assert!((rudder.angle.to_degrees() - 35.0).abs() < 1e-12);
        rudder.advance(0.0, 5.0);
        assert_eq!(rudder.angle, 0.);
    }
}
