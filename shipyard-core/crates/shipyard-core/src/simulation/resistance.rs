//! Сопротивление целого водоизмещающего корпуса в плоскости горизонта.
use crate::error::Result;
use crate::geometry::{loft, Hull};
use crate::hydrostatics::{Vec3, WaterPlane};

const NU: f64 = 1.19e-6; // м²/с, ориентир для морской воды.
const FORM_CD: f64 = 0.24; // игровое приближение, не коэффициент ITTC.
const CROSS_CD: f64 = 1.0;

/// Характеристики подводной формы в начальном равновесии. Суммируются
/// один раз; отрисовка не участвует в расчёте и физика не зависит от LOD.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct HullResistance {
    pub waterline_length: f64,
    pub wetted_area: f64,
    pub ahead_area: f64,
    pub astern_area: f64,
    pub starboard_area: f64,
    pub port_area: f64,
}

impl HullResistance {
    pub fn from_hull(hull: &Hull, plane: WaterPlane) -> Result<Self> {
        // У блочного корпуса ядро хранит эквивалентные теоретические сечения.
        let mesh = loft(hull, 48)?;
        let mut model = Self {
            waterline_length: 0.0,
            wetted_area: 0.0,
            ahead_area: 0.0,
            astern_area: 0.0,
            starboard_area: 0.0,
            port_area: 0.0,
        };
        let mut range = [f64::INFINITY, f64::NEG_INFINITY];
        for tri in mesh.indices.chunks_exact(3) {
            let face = [
                Vec3::from(mesh.vertices[tri[0] as usize]),
                Vec3::from(mesh.vertices[tri[1] as usize]),
                Vec3::from(mesh.vertices[tri[2] as usize]),
            ];
            let (poly, count) = clip_triangle(face, plane);
            if count < 3 {
                continue;
            }
            // Ориентированный вектор площади: наружная нормаль × площадь.
            let mut a = Vec3::zeros();
            for i in 1..count - 1 {
                a += (poly[i] - poly[0]).cross(&(poly[i + 1] - poly[0])) * 0.5;
            }
            let area = a.norm();
            if area <= 1e-12 {
                continue;
            }
            for p in &poly[..count] {
                range[0] = range[0].min(p.x);
                range[1] = range[1].max(p.x);
            }
            let n = a / area;
            model.wetted_area += area;
            // Напор зависит от квадрата нормальной скорости; ещё одна
            // проекция даёт силу вдоль движения: вклад A·(n·dir)³.
            model.ahead_area += area * n.x.max(0.0).powi(3);
            model.astern_area += area * (-n.x).max(0.0).powi(3);
            model.starboard_area += area * n.y.max(0.0).powi(3);
            model.port_area += area * (-n.y).max(0.0).powi(3);
        }
        model.waterline_length = (range[1] - range[0]).max(0.0);
        Ok(model)
    }

    /// Сила в осях курса (X вперёд, Y на правый борт), Н.
    /// Воздействие по осям разделено приближённо; Z оставлен модели качки.
    pub fn force(&self, u: f64, v: f64, rho: f64) -> [f64; 2] {
        let re = (u.abs() * self.waterline_length / NU).max(1.0e5);
        let cf = 0.075 / (re.log10() - 2.0).powi(2);
        let form = if u >= 0.0 { self.ahead_area } else { self.astern_area };
        let cross = if v >= 0.0 { self.starboard_area } else { self.port_area };
        [
            -0.5 * rho * (cf * self.wetted_area + FORM_CD * form) * u.abs() * u,
            -0.5 * rho * CROSS_CD * cross * v.abs() * v,
        ]
    }
}

/// Отсечение треугольника ватерлинией без аллокаций. Новая грань на
/// свободной поверхности не добавляется: она не является обшивкой.
fn clip_triangle(face: [Vec3; 3], plane: WaterPlane) -> ([Vec3; 4], usize) {
    let mut out = [Vec3::zeros(); 4];
    let mut count = 0;
    let mut a = face[2];
    let mut da = plane.normal.dot(&a) - plane.offset;
    for b in face {
        let db = plane.normal.dot(&b) - plane.offset;
        if (da <= 0.0) != (db <= 0.0) {
            out[count] = a + (b - a) * (da / (da - db));
            count += 1;
        }
        if db <= 0.0 {
            out[count] = b;
            count += 1;
        }
        a = b;
        da = db;
    }
    (out, count)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::{Frame, Point2D};
    use crate::RHO_SEAWATER;

    #[test]
    fn box_metrics_and_opposing_load_are_analytic() {
        let hull = Hull::barge("Коробка", 20., 6., 3., 11);
        let r = HullResistance::from_hull(&hull, WaterPlane::upright(1.)).unwrap();
        assert!((r.wetted_area - 172.).abs() < 1e-9, "{r:?}");
        assert!((r.ahead_area - 6.).abs() < 1e-9);
        assert!((r.astern_area - 6.).abs() < 1e-9);
        assert!((r.starboard_area - 20.).abs() < 1e-9);
        assert!((r.port_area - 20.).abs() < 1e-9);
        assert_eq!(r.waterline_length, 20.);
        assert_eq!(r.force(0., 0., RHO_SEAWATER), [0., 0.]);
        let [fx, fy] = r.force(2., -2., RHO_SEAWATER);
        assert!(fx < 0. && fy > 0.);
        assert_eq!(r.force(-2., 2., RHO_SEAWATER), [-fx, -fy]);
    }

    #[test]
    fn tapered_ends_reduce_pressure_and_keep_bow_stern_distinct() {
        let hull = Hull::barge("Коробка", 20., 6., 3., 11);
        let boxy = HullResistance::from_hull(&hull, WaterPlane::upright(1.)).unwrap();
        let mut fine = hull.clone();
        let bow = fine.frames.last_mut().unwrap();
        *bow = Frame::new(10., [
            Point2D::new(-0.2, 0.), Point2D::new(0.2, 0.),
            Point2D::new(0.2, 3.), Point2D::new(-0.2, 3.),
        ].into());
        let r = HullResistance::from_hull(&fine, WaterPlane::upright(1.)).unwrap();
        assert!(r.ahead_area < boxy.ahead_area * 0.85, "{r:?}");
        assert!(r.ahead_area < r.astern_area);
        assert!(r.force(3., 0., RHO_SEAWATER)[0] > boxy.force(3., 0., RHO_SEAWATER)[0]);
    }

    #[test]
    fn horizontal_resistance_rotates_with_the_heading() {
        use crate::hydrostatics::{IntegrationRule, MassProperties};
        use crate::simulation::ShipWorld;
        use nalgebra::UnitQuaternion;
        let mut world = ShipWorld::at_equilibrium(
            Hull::barge("Коробка", 20., 6., 3., 11),
            MassProperties::new(123_000., 1.5),
            RHO_SEAWATER,
            1. / 120.,
            IntegrationRule::Trapezoid,
        ).unwrap();
        world.enable_hull_resistance().unwrap();
        let displacement = world.last_hydro.volume;
        world.body.velocity = Vec3::new(2., -1., 0.);
        let first = world.hull_resistance_force(displacement);
        assert!(first.dot(&world.body.velocity) < 0.);
        assert_eq!(world.hull_resistance_force(0.), Vec3::zeros());
        let yaw = UnitQuaternion::from_axis_angle(&Vec3::z_axis(), 0.9);
        world.body.orientation = yaw * world.body.orientation;
        world.body.velocity = yaw * world.body.velocity;
        let rotated = world.hull_resistance_force(displacement);
        assert!((rotated - yaw * first).norm() < 1e-9);
    }

    #[test]
    fn dry_hull_has_no_resistance() {
        let hull = Hull::barge("Коробка", 20., 6., 3., 11);
        let dry = HullResistance::from_hull(&hull, WaterPlane::upright(-1.)).unwrap();
        assert_eq!(dry.wetted_area, 0.);
        assert_eq!(dry.force(5., -4., RHO_SEAWATER), [0., 0.]);
    }
}
