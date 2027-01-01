//! Конечная кромка причала: упругий контакт без границ бассейна и оценки.
use super::{RigidBody6, FENDER_DEPTH};
use crate::geometry::Hull;
use crate::hydrostatics::Vec3;

#[derive(Debug, Clone, PartialEq)]
pub struct FreeQuay {
    edge: Vec<[f64; 2]>,
    outline: Vec<Vec3>,
    radius: f64,
}

#[derive(Debug, Clone, Copy)]
pub struct QuayContact {
    pub gap: f64,
    pub force: Vec3,
    pub yaw: f64,
}

impl FreeQuay {
    pub fn new(hull: &Hull, edge: &[[f64; 2]]) -> Option<Self> {
        if !(2..=25).contains(&edge.len())
            || edge.iter().flatten().any(|v| !v.is_finite() || v.abs() > 100_000.)
        {
            return None;
        }
        let mut edge = edge.to_vec();
        if edge[0][1] > edge.last()?[1] {
            edge.reverse();
        }
        if !edge.windows(2).all(|p| {
            let span = p[1][1] - p[0][1];
            span >= 0.25 && (p[1][0] - p[0][0]).abs() <= span
        }) {
            return None;
        }
        let outline = Self::hull_outline(hull);
        let radius = outline.iter().map(Vec3::norm).fold(0., f64::max);
        Some(Self { edge, outline, radius })
    }

    pub(super) fn hull_outline(hull: &Hull) -> Vec<Vec3> {
        let mut outline = Vec::new();
        let stride = hull.frames.len().div_ceil(48).max(1);
        let mut previous: Option<[Vec3; 2]> = None;
        for (i, frame) in hull.frames.iter().enumerate() {
            if i % stride != 0 && i + 1 != hull.frames.len() {
                continue;
            }
            let sides = frame.section.iter().fold([0.0_f64; 2], |acc, p| {
                [acc[0].min(p.x), acc[1].max(p.x)]
            });
            let section = sides.map(|side| Vec3::new(frame.station, side, 0.));
            if let Some(last) = previous {
                outline.extend(std::array::from_fn::<_, 2, _>(|j| {
                    (section[j] + last[j]) * 0.5
                }));
            }
            outline.extend(section);
            previous = Some(section);
        }
        outline
    }

    pub fn contact(&self, body: &RigidBody6, origin: Vec3) -> QuayContact {
        self.contact_detail(body, origin).0
    }

    pub(super) fn contact_detail(&self, body: &RigidBody6, origin: Vec3) -> (QuayContact, Option<(Vec3, f64, f64)>) {
        let none = QuayContact {
            gap: f64::INFINITY,
            force: Vec3::zeros(),
            yaw: 0.,
        };
        let lo = self.edge[0][1];
        let hi = self.edge[self.edge.len() - 1][1];
        if origin.y + self.radius < lo || origin.y - self.radius > hi {
            return (none, None);
        }
        let min_x = self.edge.iter().map(|p| p[0]).fold(f64::INFINITY, f64::min);
        if min_x - (origin.x + self.radius) > 24. {
            return (none, None);
        }
        let on_wall = |local: &Vec3| {
            let p = origin + body.orientation.transform_vector(local);
            let edge = self.edge.windows(2).find(|e| (e[0][1]..=e[1][1]).contains(&p.y))?;
            let slope = (edge[1][0] - edge[0][0]) / (edge[1][1] - edge[0][1]);
            let normal = Vec3::new(-1., slope, 0.).normalize();
            let x = edge[0][0] + (p.y - edge[0][1]) * slope;
            Some((p, (p.x - x) * normal.x, normal))
        };
        let gap = self.outline.iter().filter_map(on_wall).map(|p| p.1)
            .fold(f64::INFINITY, f64::min);
        if gap >= FENDER_DEPTH {
            return (QuayContact { gap, ..none }, None);
        }
        let mut result = QuayContact { gap, ..none };
        let mut count = 0.0;
        let mut fastest = (Vec3::zeros(), 0.);
        // Один итоговый контакт, даже если борт параллелен и кранцев много.
        for (p, distance, inward) in self.outline.iter().filter_map(on_wall) {
            if distance > gap + 0.025 || distance >= FENDER_DEPTH {
                continue;
            }
            let arm = p - body.position;
            let velocity = body.velocity + body.angular_velocity.cross(&arm);
            let speed = -velocity.dot(&inward);
            if speed > fastest.1 {
                fastest = (body.orientation.inverse_transform_vector(&(p-origin)), speed);
            }
            let compression = FENDER_DEPTH - distance;
            let deceleration = (7.5 * compression + 3.8 * (-velocity.dot(&inward)).max(0.0)).min(200.);
            let force = inward * deceleration * body.mass;
            result.force += force;
            result.yaw += arm.cross(&force).z;
            count += 1.0;
        }
        if count > 0. {
            result.force /= count;
            result.yaw /= count;
        }
        (result, (count > 0.).then_some((fastest.0, fastest.1, count)))
    }

    pub(crate) fn hash_into(&self, mut add: impl FnMut(u64)) {
        add(0x71_75_61_79);
        add(self.edge.len() as u64);
        for value in self.edge.iter().flatten() {
            add(value.to_bits());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hydrostatics::{IntegrationRule, MassProperties};
    use crate::simulation::{record, replay, ReplayInput, ScheduledInput, ShipWorld};

    fn world() -> ShipWorld {
        ShipWorld::at_equilibrium(
            Hull::barge("Баржа", 20., 6., 3., 11),
            MassProperties::new(123_000., 1.5),
            1025.,
            1. / 120.,
            IntegrationRule::Trapezoid,
        ).unwrap()
    }

    #[test]
    fn fender_pushes_only_along_the_finite_wall() {
        let mut w = world();
        let edge = [[10.25, -5.], [10.25, 5.]];
        assert!(!w.set_free_quay(&[[10., 0.], [10., 0.]]));
        assert!(w.set_free_quay(&edge));
        assert!(!w.set_free_quay(&edge));
        w.body.velocity.x = 0.4;
        let q = w.free_quay.as_ref().unwrap();
        let origin = w.origin_world();
        let c = q.contact(&w.body, origin);
        assert!((c.gap - 0.25).abs() < 1e-10);
        assert!((c.force.x / w.body.mass + 3.02).abs() < 1e-10);
        assert!(c.yaw.abs() < 1e-7);
        w.body.velocity.x = -0.4;
        let c = q.contact(&w.body, origin);
        assert!((c.force.x / w.body.mass + 1.5).abs() < 1e-10);
        assert_eq!(q.contact(&w.body, origin + Vec3::y() * 12.).force, Vec3::zeros());
        assert_eq!(q.contact(&w.body, origin - Vec3::x()).force, Vec3::zeros());
    }

    #[test]
    fn approach_rebounds_and_replay_repeats() {
        let mut w = world();
        w.body.velocity.x = 0.85;
        let inputs = [ScheduledInput {
            tick: 0,
            input: ReplayInput::FreeQuay(vec![[10.75, -10.], [10.75, 10.]]),
        }];
        let log = record(&mut w, 360, &inputs);
        assert!(w.body.velocity.x < 0.);
        assert!(w.origin_world().x < 0.75);
        assert!(replay(|| {
            let mut w = world();
            w.body.velocity.x = 0.85;
            w
        }, &log).ok);
    }
}
