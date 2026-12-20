//! Один проход портового парохода по фиксированному маршруту.
//! Возмущение распространяется от уже пройденных участков пути.
use crate::hydrostatics::Vec3;
use serde::{Deserialize, Serialize};
use std::f64::consts::TAU;

pub const LATERAL_SPEED: f64 = 3.0;
pub const WAVELENGTH: f64 = 10.5;
pub const PACKET_HALF: f64 = 19.0;
pub const WAKE_HALF: f64 = 125.0;
pub const SOURCE_HEIGHT: f64 = 0.53;
const REST_TIME: f64 = 58.0;

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct TrafficWake {
    pub start: [f64; 2],
    pub direction: [f64; 2],
    pub length: f64,
    pub speed: f64,
}

fn smooth(t: f64) -> f64 {
    let v = t.clamp(0.0, 1.0);
    v * v * (3.0 - 2.0 * v)
}

impl TrafficWake {
    pub fn valid(self) -> bool {
        self.start
            .iter()
            .all(|v| v.is_finite() && v.abs() < 250_000.)
            && (self.direction[0].hypot(self.direction[1]) - 1.).abs() <= 1e-5
            && (60.0..=2400.0).contains(&self.length)
            && (2.0..=10.0).contains(&self.speed)
    }

    pub fn local_time(self, seconds: f64) -> f64 {
        seconds.rem_euclid(self.length / self.speed + REST_TIME)
    }

    pub fn vessel_position(self, seconds: f64) -> Option<[f64; 2]> {
        let run = self.local_time(seconds) * self.speed;
        (run <= self.length).then_some([
            self.start[0] + self.direction[0] * run,
            self.start[1] + self.direction[1] * run,
        ])
    }

    fn coordinates(self, x: f64, y: f64) -> (f64, f64) {
        let dx = x - self.start[0];
        let dy = y - self.start[1];
        (
            dx * self.direction[0] + dy * self.direction[1],
            (dy * self.direction[0] - dx * self.direction[1]).abs(),
        )
    }

    pub fn height(self, x: f64, y: f64, seconds: f64) -> f64 {
        let (along, off) = self.coordinates(x, y);
        if along <= 0.0 || along >= self.length || off >= WAKE_HALF {
            return 0.0;
        }
        let age = self.local_time(seconds) - along / self.speed;
        if age <= 0.0 {
            return 0.0;
        }
        let phase = off - LATERAL_SPEED * age;
        if phase.abs() >= PACKET_HALF {
            return 0.0;
        }
        let envelope = 1.0 - (phase / PACKET_HALF).powi(2);
        let source = smooth(along / 14.0) * smooth((self.length - along) / 18.0);
        let sides = smooth((off - 3.0) / 6.0) * smooth((WAKE_HALF - off) / 25.0);
        let damping = (12.0 / (12.0 + off)).sqrt();
        SOURCE_HEIGHT
            * source
            * sides
            * damping
            * smooth(age / 3.0)
            * envelope
            * envelope
            * (TAU * phase / WAVELENGTH).cos()
    }

    pub fn may_reach(self, origin: Vec3, radius: f64, seconds: f64) -> bool {
        let (along, off) = self.coordinates(origin.x, origin.y);
        let progress = self.local_time(seconds) * self.speed;
        along > -radius
            && along < self.length + radius
            && along - radius < progress
            && along + radius > progress - self.speed * (WAKE_HALF + PACKET_HALF) / LATERAL_SPEED
            && off < WAKE_HALF + radius
    }

    pub(super) fn hash_into(self, mut add: impl FnMut(u64)) {
        add(0x74726166666963);
        for v in self
            .start
            .into_iter()
            .chain(self.direction)
            .chain([self.length, self.speed])
        {
            add(v.to_bits());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::Hull;
    use crate::hydrostatics::{IntegrationRule, MassProperties};
    use crate::simulation::{record, replay, Damping, ReplayInput, ScheduledInput, ShipWorld};

    const ROUTE: TrafficWake = TrafficWake {
        start: [88., 62.],
        direction: [-1., 0.],
        length: 610.,
        speed: 5.8,
    };

    fn barge() -> ShipWorld {
        let hull = Hull::barge("Малая баржа", 18., 5., 2.4, 17);
        let mass = MassProperties::new(crate::RHO_SEAWATER * 18. * 5. * 1.15, 1.0);
        let mut w = ShipWorld::at_equilibrium(
            hull,
            mass,
            crate::RHO_SEAWATER,
            1. / 120.,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        w.damping.linear.z = Damping::heave_fraction(mass.mass, w.rho, 90., 0.6);
        w.damping.angular = Vec3::repeat(mass.mass * 8.);
        w
    }

    #[test]
    fn causal_packet_peaks_at_the_analytic_arrival_and_outlives_the_boat() {
        let arrival = 88. / 5.8 + 62. / 3.;
        assert_eq!(ROUTE.height(0., 0., arrival - 8.), 0.);
        let expected = 0.53 * (12. / 74.0_f64).sqrt();
        assert!((ROUTE.height(0., 0., arrival) - expected).abs() < 1e-12);
        assert!(ROUTE.height(0., 0., arrival + WAVELENGTH / 2. / LATERAL_SPEED) < -0.10);
        let downstream = ROUTE.start[0] - ROUTE.length + 28.;
        let t = (ROUTE.start[0] - downstream) / ROUTE.speed + 62. / 3.;
        assert!(ROUTE.vessel_position(t).is_none());
        assert!(ROUTE.height(downstream, 0., t) > 0.20);
    }

    #[test]
    fn passing_packet_rolls_idle_ship_and_has_deterministic_replay() {
        let mut affected = barge();
        let mut calm = affected.clone();
        let initial_z = affected.origin_world().z;
        assert!(affected.set_traffic_wake(ROUTE));
        let mut peak: f64 = 0.0;
        let mut heave: f64 = 0.0;
        let mut quiet_peak: f64 = 0.0;
        for _ in 0..(60 * 120) {
            affected.step();
            calm.step();
            peak = peak.max(affected.attitude().0.to_degrees().abs());
            quiet_peak = quiet_peak.max(calm.attitude().0.to_degrees().abs());
            heave = heave.max((affected.origin_world().z - initial_z).abs());
        }
        println!("Passing wave: peak roll {peak:.3}°, heave {heave:.3} m, calm {quiet_peak:.6}°");
        assert!(peak > 0.5 && peak < 15.0 && heave > 0.004 && quiet_peak < 0.001);
        assert_eq!(affected.controls.thrust_n, 0.0);
        let log = record(
            &mut barge(),
            5400,
            &[ScheduledInput {
                tick: 0,
                input: ReplayInput::TrafficWake(ROUTE),
            }],
        );
        assert!(replay(barge, &log).ok);
    }
}
