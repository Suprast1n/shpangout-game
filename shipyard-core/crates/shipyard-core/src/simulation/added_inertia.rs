//! Добавленная инерция при поперечном ходе и рыскании.
//! Слой воды не добавляется к весу, остойчивости или массе конструкции.
use super::RigidBody6;
use crate::geometry::Hull;
use crate::hydrostatics::{Vec3, WaterPlane};
use std::f64::consts::PI;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct AddedInertia {
    pub sway_kg: f64,
    pub center_x: f64,
    pub yaw_center_kg_m2: f64,
}

impl AddedInertia {
    pub fn from_hull(hull: &Hull, plane: &WaterPlane, rho: f64) -> Self {
        let first = hull.frames.first().map_or(0.0, |f| f.station);
        let reference = first + 0.5 * hull.length();
        let strips = hull.frames.iter().map(|f| {
            let (lo, hi) = f.section.iter().fold(
                (f64::INFINITY, f64::NEG_INFINITY),
                |(lo, hi), p| {
                    let h = plane.normal.x * f.station + plane.normal.y * p.x + plane.normal.z * p.y;
                    (lo.min(h), hi.max(h))
                },
            );
            let t = (hi.min(plane.offset) - lo).max(0.0);
            let mu = 0.20 * PI * rho * t * t;
            (f.station - reference, mu)
        }).collect::<Vec<_>>();
        let mut a = 0.0;
        let mut c = 0.0;
        let mut j = 0.0;
        // Плотность полосы линейна между станциями. Два узла Гаусса
        // интегрируют её первые три момента без ошибки квадратуры.
        let half_inv_sqrt3 = 0.5 / 3.0_f64.sqrt();
        for pair in strips.windows(2) {
            let ((x0, m0), (x1, m1)) = (pair[0], pair[1]);
            for t in [0.5 - half_inv_sqrt3, 0.5 + half_inv_sqrt3] {
                let x = x0 + t * (x1 - x0);
                let mass = 0.5 * (x1 - x0) * (m0 + t * (m1 - m0));
                a += mass;
                c += mass * x;
                j += mass * x * x;
            }
        }
        let offset = if a > 0.0 { c / a } else { 0.0 };
        Self {
            sway_kg: a,
            center_x: reference + offset,
            yaw_center_kg_m2: (j - a * offset * offset).max(0.0),
        }
    }

    /// Эквивалентная пара сил для прежнего интегратора. В плоскости
    /// горизонта решается связанная система сноса и рыскания в общем ЦТ.
    /// При опрокидывании линейная модель постепенно отключается.
    pub fn equivalent_wrench(
        &self, body: &RigidBody6, cg_x: f64, force: Vec3, torque: Vec3,
    ) -> (Vec3, Vec3) {
        let upright = body.up_in_body().z.clamp(0.0, 1.0);
        let scale = upright * upright;
        let a = scale * self.sway_kg;
        if a <= 1e-9 {
            return (force, torque);
        }
        let bow = body.orientation.transform_vector(&Vec3::x());
        let Some(course) = Vec3::new(bow.x, bow.y, 0.0).try_normalize(1e-6) else {
            return (force, torque);
        };
        let side = Vec3::z().cross(&course);
        let arm = self.center_x - cg_x;
        let c = a * arm;
        let central_yaw = scale * self.yaw_center_kg_m2;
        let j = central_yaw + a * arm * arm;

        let inv_i = body.inv_inertia_world();
        let iz = 1.0 / inv_i[(2, 2)];
        let alpha_dry = (inv_i * torque).z;
        let u = body.velocity.dot(&course);
        let v = body.velocity.dot(&side);
        let r = body.angular_velocity.z;
        let p_y = a * v + c * r;
        // Вращение осей переносит линейный импульс воды и даёт момент.
        // Подстановка v̇ = a_y − r u в уравнения на связанных осях.
        let rhs_v = force.dot(&side) + a * r * u;
        let rhs_r = iz * alpha_dry + c * r * u - u * p_y;
        let m_plus_a = body.mass + a;
        let i_plus_j = iz + j;
        // Эквивалентная положительная запись, без вычитания больших чисел.
        let det = m_plus_a * (iz + central_yaw) + body.mass * a * arm * arm;
        let ay = (i_plus_j * rhs_v - c * rhs_r) / det;
        let alpha = (m_plus_a * rhs_r - c * rhs_v) / det;
        (
            force + course * (r * p_y) + side * (body.mass * ay - force.dot(&side)),
            torque + Vec3::z() * (iz * (alpha - alpha_dry)),
        )
    }

    /// Два одинаковых опыта с нулевой начальной скоростью: поперечная
    /// сила в ЦТ и отдельно разворачивающий момент. Живой мир не меняется.
    pub fn compare(&self, body: &RigidBody6, cg_x: f64) -> [f64; 4] {
        let rest = RigidBody6::new(body.mass, body.inertia_body);
        let f = Vec3::y() * (rest.mass * 0.1);
        let t = Vec3::z() * (rest.inertia_body.z * 0.05);
        let (wet_force, _) = self.equivalent_wrench(&rest, cg_x, f, Vec3::zeros());
        let (_, wet_torque) = self.equivalent_wrench(&rest, cg_x, Vec3::zeros(), t);
        [f.y / rest.mass, wet_force.y / rest.mass,
            t.z / rest.inertia_body.z, wet_torque.z / rest.inertia_body.z]
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use nalgebra::UnitQuaternion;

    #[test]
    fn rectangular_barge_matches_analytic_strip_inertia() {
        let h = Hull::barge("Баржа", 20., 6., 3., 11);
        let a = AddedInertia::from_hull(&h, &WaterPlane::upright(1.), 1025.);
        let mass = 4.0 * PI * 1025.;
        assert!((a.sway_kg - mass).abs() < 1e-8);
        assert!(a.center_x.abs() < 1e-12);
        assert!((a.yaw_center_kg_m2 - mass * 400. / 12.).abs() < 1e-7);
        let dry = AddedInertia::from_hull(&h, &WaterPlane::upright(-1.), 1025.);
        assert_eq!(dry.sway_kg, 0.);
    }

    #[test]
    fn coupled_sway_yaw_solve_in_world_axes() {
        let model = AddedInertia { sway_kg: 50., center_x: 2., yaw_center_kg_m2: 100. };
        let b = RigidBody6::new(100.,Vec3::new(60.,80.,200.));
        let (f, t) = model.equivalent_wrench(&b, 0., Vec3::new(15.,10.,25.), Vec3::zeros());
        // ((150,100),(100,500)) · (ay,ṙ) = (10,0).
        assert!((f.y / b.mass - 1. / 13.).abs() < 1e-12);
        assert!((t.z / b.inertia_body.z + 1. / 65.).abs() < 1e-12);
        assert_eq!(f.x, 15.);
        assert_eq!(f.z, 25.);
        let mut turned = b;
        turned.orientation = UnitQuaternion::from_axis_angle(&Vec3::z_axis(), 0.61);
        let direction = turned.orientation;
        let (f2,t2) = model.equivalent_wrench(&turned, 0., direction*Vec3::new(15.,10.,25.),Vec3::zeros());
        assert!((f2-direction*f).norm() < 1e-10 && (t2-t).norm() < 1e-10);
    }

    #[test]
    fn actual_world_drifts_more_slowly_under_the_same_wind() {
        use crate::hydrostatics::{IntegrationRule, MassProperties};
        use crate::simulation::ShipWorld;
        use crate::RHO_SEAWATER;
        let mut dry = ShipWorld::at_equilibrium(
            Hull::barge("Баржа", 20., 6., 3., 11),
            MassProperties::new(123_000., 1.5),
            RHO_SEAWATER,
            1. / 120.,
            IntegrationRule::Trapezoid,
        ).unwrap();
        dry.enable_maneuvering();
        assert!(dry.set_wind_only(14., std::f64::consts::FRAC_PI_2));
        let mut wet = dry.clone();
        wet.enable_added_inertia();
        assert_eq!(dry.loaded_mass(), wet.loaded_mass());
        assert_eq!(dry.draft(), wet.draft());
        for _ in 0..360 {
            dry.step();
            wet.step();
        }
        assert!(wet.body.velocity.y > 0. && wet.body.velocity.y < dry.body.velocity.y * 0.94);
        assert!(wet.origin_world().y < dry.origin_world().y);
    }

    #[test]
    fn rotating_added_momentum_does_not_create_instant_work() {
        let model = AddedInertia { sway_kg: 50., center_x: 2., yaw_center_kg_m2: 100. };
        let mut b = RigidBody6::new(100.,Vec3::new(60.,80.,200.));
        b.velocity=Vec3::new(4.,1.5,0.);
        b.angular_velocity.z=0.3;
        let (force, torque) = model.equivalent_wrench(&b, 0., Vec3::zeros(), Vec3::zeros());
        let v = b.velocity.y;
        let r = b.angular_velocity.z;
        let v_rate = force.y/b.mass - r*b.velocity.x;
        let r_rate = torque.z/b.inertia_body.z;
        let water_power = (50.*v+100.*r)*v_rate + (100.*v+300.*r)*r_rate;
        let hull_power = b.velocity.dot(&force)+b.angular_velocity.dot(&torque);
        assert!((water_power+hull_power).abs()<1e-10);
    }
}
