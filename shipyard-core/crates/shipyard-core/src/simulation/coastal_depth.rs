//! Фиксированный профиль дна у берегового подхода в свободном рейсе.
use super::{bar_trial::bottom, RigidBody6};
use crate::{geometry::Hull, hydrostatics::Vec3, GRAVITY};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct DepthChart {
    /// Центр банки в мировых осях X/Y.
    pub center: [f64; 2],
    pub half: [f64; 2],
    pub apron: [f64; 2],
    /// Центр фарватера относительно центра банки по Y, полуширина, откосы.
    pub channel: [f64; 3],
    /// Глубины: подход, банка, фарватер.
    pub depths: [f64; 3],
}

fn ease(t: f64) -> f64 {
    let v = t.clamp(0., 1.);
    v * v * (3. - 2. * v)
}

impl DepthChart {
    pub fn valid(self) -> bool {
        self.center
            .iter()
            .all(|v| v.is_finite() && v.abs() < 250_000.)
            && self
                .half
                .into_iter()
                .chain(self.apron)
                .all(|v| (4. ..=8000.).contains(&v))
            && self.channel[0].is_finite()
            && (4. ..=500.).contains(&self.channel[1])
            && (1. ..=500.).contains(&self.channel[2])
            && self.channel[0].abs() + self.channel[1] + self.channel[2] <= self.half[1]
            && self.depths.into_iter().all(|v| (0.25..=2000.).contains(&v))
            && self.depths[1] < self.depths[2]
            && self.depths[2] <= self.depths[0]
    }

    pub fn depth(self, x: f64, y: f64) -> f64 {
        let x = x - self.center[0];
        let y = y - self.center[1];
        let fade_x = ease(1. - (x.abs() - self.half[0]) / self.apron[0]);
        let fade_y = ease(1. - (y.abs() - self.half[1]) / self.apron[1]);
        let [offset, half, edge] = self.channel;
        let dredged = 1. - ease(((y - offset).abs() - half) / edge);
        let [deep, shoal, fairway] = self.depths;
        let plateau = shoal + (fairway - shoal) * dredged;
        deep + (plateau - deep) * fade_x * fade_y
    }

    pub fn nearby(self, point: Vec3, extra: f64) -> bool {
        (point.x - self.center[0]).abs() <= self.half[0] + self.apron[0] + extra
            && (point.y - self.center[1]).abs() <= self.half[1] + self.apron[1] + extra
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct DepthSample {
    pub depth: f64,
    pub clearance: f64,
    pub touching: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct CoastalDepth {
    pub chart: DepthChart,
    probes: Vec<Vec3>,
    radius: f64,
    pub contacts: u32,
    pub touching: bool,
}

impl CoastalDepth {
    pub fn new(chart: DepthChart, hull: &Hull) -> Option<Self> {
        if !chart.valid() || hull.frames.len() < 2 {
            return None;
        }
        let stride = hull.frames.len().div_ceil(48);
        let mut probes = Vec::new();
        for (i, f) in hull.frames.iter().enumerate() {
            if i % stride != 0 && i + 1 != hull.frames.len() {
                continue;
            }
            if let Some(keel) = f.section.iter().min_by(|a, b| a.y.total_cmp(&b.y)) {
                let left = bottom(f, -0.75);
                let right = bottom(f, 0.75);
                for [y, z] in [left, [keel.x, keel.y], right] {
                    probes.push(Vec3::new(f.station, y, z));
                }
            }
        }
        if probes.is_empty() {
            return None;
        }
        let radius = probes.iter().map(Vec3::norm).fold(0., f64::max);
        Some(Self {
            chart,
            probes,
            radius,
            contacts: 0,
            touching: false,
        })
    }

    pub fn measure(
        &self,
        body: &RigidBody6,
        origin: Vec3,
        water_level: f64,
    ) -> Option<DepthSample> {
        if !self.chart.nearby(origin, self.radius + 135.) {
            return None;
        }
        self.probes
            .iter()
            .map(|local| {
                let p = origin + body.orientation.transform_vector(local);
                let depth = self.chart.depth(p.x, p.y);
                let clearance = p.z + depth - water_level;
                DepthSample {
                    depth,
                    clearance,
                    touching: self.touching,
                }
            })
            .min_by(|a, b| a.clearance.total_cmp(&b.clearance))
    }

    pub fn step(&mut self, body: &RigidBody6, origin: Vec3, water_level: f64) -> (Vec3, Vec3) {
        let mut f = Vec3::zeros();
        let mut m = Vec3::zeros();
        if !self.chart.nearby(origin, self.radius) {
            self.touching = false;
            return (f, m);
        }
        let share = body.mass / self.probes.len() as f64;
        let mut min_gap = f64::INFINITY;
        for local in &self.probes {
            let p = origin + body.orientation.transform_vector(local);
            let gap = p.z + self.chart.depth(p.x, p.y) - water_level;
            min_gap = min_gap.min(gap);
            if gap >= 0. {
                continue;
            }
            let arm = p - body.position;
            let v = body.velocity + body.angular_velocity.cross(&arm);
            let normal = share * (-120. * gap - 15. * v.z).clamp(0., 2.2 * GRAVITY);
            let slide = Vec3::new(v.x, v.y, 0.);
            let push = Vec3::new(0., 0., normal) - 0.48 * normal * slide / (slide.norm() + 0.08);
            f += push;
            m += arm.cross(&push);
        }
        if min_gap < 0. && !self.touching {
            self.contacts = self.contacts.saturating_add(1);
            self.touching = true;
        } else if min_gap > 0.035 {
            self.touching = false;
        }
        (f, m)
    }

    pub(super) fn hash_into(&self, mut add: impl FnMut(u64)) {
        add(0x6465707468);
        for v in self
            .chart
            .center
            .into_iter()
            .chain(self.chart.half)
            .chain(self.chart.apron)
            .chain(self.chart.channel)
            .chain(self.chart.depths)
        {
            add(v.to_bits());
        }
        add(u64::from(self.contacts));
        add(u64::from(self.touching));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hydrostatics::{design_float, IntegrationRule};
    use crate::simulation::ShipWorld;
    use crate::simulation::{
        record, replay, HoldKind, HoldLayout, HoldOrder, ReplayInput, ScheduledInput,
    };

    const CHART: DepthChart = DepthChart {
        center: [-2040., -40.],
        half: [95., 146.],
        apron: [65., 55.],
        channel: [54., 29., 22.],
        depths: [38., 4.91, 9.0],
    };

    #[test]
    fn exact_sounding_on_bank_channel_and_approach() {
        let [x, y] = CHART.center;
        assert!(CHART.valid());
        assert!((CHART.depth(x, y) - 4.91).abs() < 1e-12);
        assert!((CHART.depth(x, y + 54.) - 9.).abs() < 1e-12);
        // Половина откоса: smoothstep(0.5)=0.5.
        assert!((CHART.depth(x + 127.5, y) - (38. + 4.91) * 0.5).abs() < 1e-12);
        assert_eq!(CHART.depth(x + 161., y), 38.);
    }

    fn freighter(loaded: bool) -> ShipWorld {
        let hull = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/cargo_steamer.json"
        ))
        .unwrap();
        let (_, mass) = design_float(&hull).unwrap();
        let rule = IntegrationRule::for_stations(&hull.stations());
        let mut w = ShipWorld::at_equilibrium(hull, mass, crate::RHO_SEAWATER, 1. / 120., rule)
            .unwrap()
            .with_structure(vec![])
            .unwrap();
        if loaded {
            assert!(w.order_working_hold(HoldOrder::Load {
                kind: HoldKind::Steel,
                layout: HoldLayout::Balanced
            }));
            w.damping.linear.z = 3_800_000.;
            w.damping.angular = Vec3::repeat(w.mass.mass * 55.);
            w.run(35.);
        }
        let offset = Vec3::new(
            CHART.center[0] - w.origin_world().x,
            CHART.center[1] - w.origin_world().y,
            0.,
        );
        w.body.position += offset;
        w.body.velocity = Vec3::x() * 2.;
        w
    }

    #[test]
    fn same_freighter_clears_shoal_empty_but_grounds_with_steel() {
        let empty = freighter(false);
        let full = freighter(true);
        let mut bottom = CoastalDepth::new(CHART, &empty.hull).unwrap();
        let light = bottom
            .measure(&empty.body, empty.origin_world(), 0.)
            .unwrap()
            .clearance;
        let heavy = bottom
            .measure(&full.body, full.origin_world(), 0.)
            .unwrap()
            .clearance;
        let channel = Vec3::y() * CHART.channel[0];
        let center = bottom
            .measure(&full.body, full.origin_world() + channel, 0.)
            .unwrap()
            .clearance;
        println!(
            "Cape: empty {light:.3} m, loaded shoal {heavy:.3} m, loaded fairway {center:.3} m"
        );
        assert!(light > 0.015 && heavy < -0.015 && center > 3.5);
        assert_eq!(
            bottom.step(&empty.body, empty.origin_world(), 0.).0,
            Vec3::zeros()
        );
        let (f, _) = bottom.step(&full.body, full.origin_world(), 0.);
        assert!(f.x < 0. && f.z > 0.);
        assert_eq!(bottom.contacts, 1);
        let _ = bottom.step(&full.body, full.origin_world(), 0.);
        assert_eq!(bottom.contacts, 1);
    }

    #[test]
    fn coastal_profile_replays_the_same_ground_contact() {
        let mut w = freighter(true);
        let input = ScheduledInput {
            tick: 0,
            input: ReplayInput::CoastalDepth(CHART),
        };
        let log = record(&mut w, 240, &[input]);
        assert!(w.coastal_depth.as_ref().unwrap().contacts >= 1);
        assert!(replay(|| freighter(true), &log).ok);
    }
}
