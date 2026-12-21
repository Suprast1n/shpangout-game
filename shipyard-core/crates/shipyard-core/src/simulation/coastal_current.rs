//! Местная струя на подходе к Мысовому причалу. Метры и м/с в мировых осях X/Y.
use super::RigidBody6;
use crate::{geometry::Hull, hydrostatics::Vec3};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct CurrentChart {
    pub center: [f64; 2],
    pub reach: [f64; 2],
    pub peak: [f64; 2],
}

fn bell(v: f64) -> f64 {
    let edge = (1. - v * v).max(0.);
    edge * edge
}

impl CurrentChart {
    pub fn valid(self) -> bool {
        self.center
            .iter()
            .all(|v| v.is_finite() && v.abs() < 250_000.)
            && self.reach.into_iter().all(|v| (20. ..=5000.).contains(&v))
            && self.peak[0].hypot(self.peak[1]) <= 1.5
    }

    pub fn at(self, point: Vec3) -> Vec3 {
        let d = bell((point.x - self.center[0]) / self.reach[0])
            * bell((point.y - self.center[1]) / self.reach[1]);
        if d > 0. {
            Vec3::new(self.peak[0] * d, self.peak[1] * d, 0.)
        } else {
            Vec3::zeros()
        }
    }

    pub(super) fn hash_into(&self, mut add: impl FnMut(u64)) {
        add(0x63757272656e74);
        for v in self.center.into_iter().chain(self.reach).chain(self.peak) {
            add(v.to_bits());
        }
    }

    /// Разница обтекания носа и кормы. Глобальный снос учитывается штатным
    /// сопротивлением, поэтому равномерная часть из момента вычитается.
    pub(super) fn yaw_load(
        &self,
        hull: &Hull,
        body: &RigidBody6,
        cg_x: f64,
        draft: f64,
        rho: f64,
    ) -> f64 {
        let radius = hull.length();
        if (body.position.x - self.center[0]).abs() > self.reach[0] + radius
            || (body.position.y - self.center[1]).abs() > self.reach[1] + radius
            || draft <= 0.
        {
            return 0.;
        }
        let Some(aft) = hull.frames.first() else {
            return 0.;
        };
        let signed_square = |v: f64| v.abs() * v;
        let side = body.orientation.transform_vector(&Vec3::y());
        let base = signed_square((body.velocity - self.at(body.position)).dot(&side));
        let dx = radius / 12.;
        let mut moment = 0.;
        for i in 0..12 {
            let arm = aft.station - cg_x + (f64::from(i) + 0.5) * dx;
            let position =
                body.position + body.orientation.transform_vector(&Vec3::new(arm, 0., 0.));
            let local = signed_square((body.velocity - self.at(position)).dot(&side));
            moment -= 0.5 * rho * draft * dx * arm * (local - base);
        }
        moment
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hydrostatics::{design_float, IntegrationRule};
    use crate::simulation::{record, replay, ReplayInput, ScheduledInput, ShipWorld};
    use nalgebra::UnitQuaternion;

    const CAPE: CurrentChart = CurrentChart {
        center: [-2250., -110.],
        reach: [540., 130.],
        peak: [0.74, 0.18],
    };

    #[test]
    fn current_fades_and_terminal_shelter_is_weaker() {
        let center = Vec3::new(CAPE.center[0], CAPE.center[1], 0.);
        let mid = center + Vec3::y() * 65.;
        let full = CAPE.at(center);
        // Половина поперечного радиуса: (1 - 1/4)^2 = 9/16.
        assert!((CAPE.at(mid) - full * (9. / 16.)).norm() < 1e-12);
        assert_eq!(CAPE.at(center + Vec3::y() * 130.), Vec3::zeros());
        let basin = CAPE.at(Vec3::new(-2300., -191., 0.)).norm();
        assert!((0.18..0.35).contains(&basin));
        assert_eq!(CAPE.at(Vec3::zeros()), Vec3::zeros());
    }

    fn freighter() -> ShipWorld {
        let hull = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/cargo_steamer.json"
        ))
        .unwrap();
        let (_, mass) = design_float(&hull).unwrap();
        let rule = IntegrationRule::for_stations(&hull.stations());
        let mut w =
            ShipWorld::at_equilibrium(hull, mass, crate::RHO_SEAWATER, 1. / 120., rule).unwrap();
        w.body.orientation =
            UnitQuaternion::from_axis_angle(&Vec3::z_axis(), std::f64::consts::FRAC_PI_2)
                * w.body.orientation;
        w.body.position.x = CAPE.center[0];
        w.body.position.y = CAPE.center[1];
        w.enable_hull_resistance().unwrap();
        w
    }

    #[test]
    fn cargo_steamer_drifts_with_throttle_at_stop() {
        let mut calm = freighter();
        let mut flowing = calm.clone();
        let start = calm.origin_world();
        assert!(flowing.set_coastal_current(CAPE));
        assert!((flowing.velocity_through_water() + CAPE.at(flowing.body.position)).norm() < 1e-12);
        let resistance = flowing.hull_resistance_force(flowing.last_hydro.volume);
        assert!(resistance.dot(&CAPE.at(start)) > 0.);
        assert_eq!(
            calm.hull_resistance_force(calm.last_hydro.volume),
            Vec3::zeros()
        );
        calm.run(24.);
        flowing.run(24.);
        let drift = flowing.origin_world().x - calm.origin_world().x;
        println!("Cape 24 s drift {drift:.3} m");
        assert!(drift > 2.0 && drift < 18.0, "{drift}");
        assert!((calm.origin_world().x - start.x).abs() < 1e-8);
    }

    #[test]
    fn current_comes_back_on_replay() {
        let inputs = [ScheduledInput {
            tick: 0,
            input: ReplayInput::CoastalCurrent(CAPE),
        }];
        let mut w = freighter();
        let log = record(&mut w, 240, &inputs);
        assert!(w.body.velocity.x > 0.001);
        assert!(replay(freighter, &log).ok);
    }
}
