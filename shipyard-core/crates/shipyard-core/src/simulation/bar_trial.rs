//! A procedural sandbar and a fixed-step under-keel clearance trial.
use super::RigidBody6;
use crate::{
    geometry::{Frame, Hull},
    hydrostatics::Vec3,
    GRAVITY,
};

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct BarSample {
    pub gap: f64,
    pub point: Vec3,
    pub bow_x: f64,
    pub stern_x: f64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct BarTrial {
    pub length: f64,
    pub entry: f64,
    pub crest: f64,
    pub exit: f64,
    pub center_y: f64,
    pub half_channel: f64,
    pub water_level: f64,
    pub deep: f64,
    pub fairway: f64,
    pub fringe: f64,
    pub sample: BarSample,
    pub minimum: f64,
    pub minimum_point: Vec3,
    pub contacts: u32,
    pub elapsed: f64,
    pub stage: u8,
    touching: bool,
    probes: Vec<Vec3>,
}

fn ease(t: f64) -> f64 {
    let t = t.clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

/// Sample the lower hull at the center and on each side so heel counts.
pub(super) fn bottom(frame: &Frame, side: f64) -> [f64; 2] {
    let (lo, hi) = frame
        .section
        .iter()
        .fold((f64::INFINITY, f64::NEG_INFINITY), |(lo, hi), p| {
            (lo.min(p.x), hi.max(p.x))
        });
    let y = if side < 0.0 { -side * lo } else { side * hi };
    let mut bottom = f64::INFINITY;
    for (a, b) in frame
        .section
        .iter()
        .zip(frame.section.iter().cycle().skip(1))
    {
        if y >= a.x.min(b.x) && y <= a.x.max(b.x) {
            let z = if a.x == b.x {
                a.y.min(b.y)
            } else {
                a.y + (y - a.x) / (b.x - a.x) * (b.y - a.y)
            };
            bottom = bottom.min(z);
        }
    }
    if bottom.is_finite() {
        [y, bottom]
    } else {
        frame
            .section
            .iter()
            .min_by(|a, b| a.y.total_cmp(&b.y))
            .map_or([0.0, 0.0], |p| [p.x, p.y])
    }
}

impl BarTrial {
    pub fn new(hull: &Hull, body: &RigidBody6, origin: Vec3, water_level: f64) -> Self {
        let length = hull.length().max(8.0);
        let x_aft = hull.frames[0].station;
        let x_bow = hull.frames.last().unwrap().station;
        let entry = origin.x + x_bow + length * 0.18;
        let crest = entry + length * 0.56;
        // The global hull minimum is conservative for an upright design.
        let draft = (water_level - origin.z - hull.min_y()).max(0.12);
        let reserve = (0.25 * draft).max(0.24);
        let deep = (2.6 * draft).max(draft + 2.5);
        let fairway = draft + reserve;
        let fringe = (draft - (0.28 * draft).max(0.12)).max(0.09);
        let mut probes = Vec::with_capacity(63);
        for i in 0..=20 {
            let x = x_aft + (x_bow - x_aft) * f64::from(i) / 20.0;
            let idx = hull
                .frames
                .partition_point(|f| f.station < x)
                .clamp(1, hull.frames.len() - 1);
            let (a, b) = (&hull.frames[idx - 1], &hull.frames[idx]);
            let t = ((x - a.station) / (b.station - a.station)).clamp(0.0, 1.0);
            for s in [-0.66, 0.0, 0.66] {
                let [ya, za] = bottom(a, s);
                let [yb, zb] = bottom(b, s);
                probes.push(Vec3::new(x, ya + t * (yb - ya), za + t * (zb - za)));
            }
        }
        let mut trial = Self {
            length,
            entry,
            crest,
            exit: crest + length * 0.56,
            center_y: origin.y,
            half_channel: (1.2 * hull.breadth()).max(3.0),
            water_level,
            deep,
            fairway,
            fringe,
            sample: BarSample {
                gap: deep,
                point: origin,
                bow_x: origin.x,
                stern_x: origin.x,
            },
            minimum: deep,
            minimum_point: origin,
            elapsed: 0.0,
            contacts: 0,
            stage: 0,
            touching: false,
            probes,
        };
        trial.sample = trial.measure(body, origin);
        trial.minimum = trial.sample.gap;
        trial.minimum_point = trial.sample.point;
        trial
    }

    pub fn bed(&self, x: f64, y: f64) -> f64 {
        let rise = ease(1.0 - (x - self.crest).abs() / (self.crest - self.entry));
        let lateral = ((y - self.center_y).abs() / self.half_channel - 0.63) / 0.75;
        let shallow = self.fairway + (self.fringe - self.fairway) * ease(lateral);
        self.water_level - (self.deep + rise * (shallow - self.deep))
    }

    pub fn measure(&self, body: &RigidBody6, origin: Vec3) -> BarSample {
        let mut sample = BarSample {
            gap: f64::INFINITY,
            point: origin,
            bow_x: f64::NEG_INFINITY,
            stern_x: f64::INFINITY,
        };
        for local in &self.probes {
            let p = origin + body.orientation.transform_vector(local);
            let gap = p.z - self.bed(p.x, p.y);
            if gap < sample.gap {
                sample.gap = gap;
                sample.point = p;
            }
            sample.bow_x = sample.bow_x.max(p.x);
            sample.stern_x = sample.stern_x.min(p.x);
        }
        sample
    }

    pub fn contact(&self, body: &RigidBody6, origin: Vec3) -> (Vec3, Vec3) {
        let mut force = Vec3::zeros();
        let mut torque = Vec3::zeros();
        let share = body.mass / self.probes.len() as f64;
        for local in &self.probes {
            let p = origin + body.orientation.transform_vector(local);
            let penetration = self.bed(p.x, p.y) - p.z;
            if penetration <= 0.0 {
                continue;
            }
            let arm = p - body.position;
            let v = body.velocity + body.angular_velocity.cross(&arm);
            let normal = share * (120.0 * penetration - 15.0 * v.z).clamp(0.0, 2.2 * GRAVITY);
            let tangential = Vec3::new(v.x, v.y, 0.0);
            let f = Vec3::new(0.0, 0.0, normal)
                - 0.48 * normal * tangential / (tangential.norm() + 0.08);
            force += f;
            torque += arm.cross(&f);
        }
        (force, torque)
    }

    /// Events for the recorder: new contact, and finish once the aftmost
    /// sampled section has left the bank. Stats freeze on completion.
    pub fn step(&mut self, sample: BarSample, dt: f64) -> (bool, bool) {
        self.sample = sample;
        if self.stage == 2 {
            return (false, false);
        }
        self.elapsed += dt;
        if sample.gap < self.minimum {
            self.minimum = sample.gap;
            self.minimum_point = sample.point;
        }
        let new_contact = sample.gap <= 0.0 && !self.touching;
        if new_contact {
            self.contacts += 1;
            self.touching = true;
        } else if sample.gap > 0.035 {
            self.touching = false;
        }
        if sample.bow_x >= self.entry {
            self.stage = 1;
        }
        let finished = sample.stern_x >= self.exit;
        if finished {
            self.stage = 2;
        }
        (new_contact, finished)
    }

    pub(super) fn hash_into(&self, mut mix: impl FnMut(u64)) {
        for v in [
            u64::from(self.stage),
            u64::from(self.contacts),
            u64::from(self.touching),
            self.minimum.to_bits(),
            self.elapsed.to_bits(),
            self.minimum_point.x.to_bits(),
            self.minimum_point.y.to_bits(),
        ] {
            mix(v);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        geometry::Hull,
        hydrostatics::{IntegrationRule, MassProperties},
        simulation::ShipWorld,
    };

    #[test]
    fn centerline_clears_the_bar_and_shoal_gives_physical_contact() {
        let h = Hull::barge("test", 20.0, 6.0, 3.0, 11);
        let w = ShipWorld::at_equilibrium(
            h,
            MassProperties::new(crate::RHO_SEAWATER * 120.0, 1.5),
            crate::RHO_SEAWATER,
            1.0 / 120.0,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        let mut b = BarTrial::new(&w.hull, &w.body, w.origin_world(), w.water_level);
        let shift = Vec3::new(b.crest - w.origin_world().x, 0.0, 0.0);
        let mut body = w.body;
        body.position += shift;
        let dry = b.measure(&body, w.origin_world() + shift);
        assert!(dry.gap > 0.2 && dry.gap < 0.35);
        assert_eq!(b.contact(&body, w.origin_world() + shift).0, Vec3::zeros());
        let off = shift + Vec3::new(0.0, 2.0 * b.half_channel, 0.0);
        body.position = w.body.position + off;
        body.velocity.x = 2.0;
        let wet = b.measure(&body, w.origin_world() + off);
        let f = b.contact(&body, w.origin_world() + off).0;
        assert!(wet.gap < 0.0 && f.z > 0.0 && f.x < 0.0);
        assert_eq!(b.step(wet, 0.1), (true, false));
        assert_eq!(b.step(wet, 0.1), (false, false));
        let finish = Vec3::new(b.exit + 25.0, 0.0, 0.0);
        let passed = b.measure(&body, w.origin_world() + finish);
        assert_eq!(b.step(passed, 0.1), (false, true));
        assert_eq!(b.stage, 2);
        assert_eq!(b.contacts, 1);
        assert_eq!(b.minimum, wet.gap);
    }
}
