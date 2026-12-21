//! Швартовы Мысового причала в свободном рейсе. Причал не перемещается вместе с судном.
use super::port_trial::{deck_fairleads, line_tension, Mooring, MooringSample, DOCK_SPEED};
use super::RigidBody6;
use crate::geometry::Hull;
use crate::hydrostatics::Vec3;

const HALF: f64 = 160.0;
const POSTS: usize = 12;
const QUAY_TOP: f64 = 4.36;

#[derive(Debug, Clone, PartialEq)]
pub struct CapeMoorings {
    center: [f64; 2],
    hull_center: f64,
    fairleads: [[Vec3; 2]; 2],
    // Точки ватерлинии контактного контура. Узкий нос не считается широким бортом.
    outline: Vec<Vec3>,
    lines: [Option<Mooring>; 2],
}

impl CapeMoorings {
    pub fn new(hull: &Hull, center: [f64; 2]) -> Option<Self> {
        if !center.iter().all(|v| v.is_finite() && v.abs() < 1e6) {
            return None;
        }
        let hull_center = hull.frames.first()?.station + hull.length() * 0.5;
        let outline = hull.frames.iter().flat_map(|frame| {
            let (l, r) = frame.section.iter().fold((0.0_f64, 0.0_f64), |(l,r), p| {
                (l.min(p.x), r.max(p.x))
            });
            [Vec3::new(frame.station,l,0.0), Vec3::new(frame.station,r,0.0)]
        }).collect();
        Some(Self { center, hull_center, fairleads: deck_fairleads(hull,hull_center),
            outline, lines: [None; 2] })
    }

    fn post(&self, index: usize) -> Vec3 {
        Vec3::new(self.center[0] - HALF + (index as f64 + 0.5) * 2.0 * HALF / POSTS as f64,
            self.center[1] - 1.8, QUAY_TOP)
    }

    pub fn nearby(&self, origin: Vec3) -> bool {
        (origin.x - self.center[0]).abs() < HALF + self.hull_center.abs() + 150.0
            && (origin.y - self.center[1]).abs() < 90.0
    }

    pub fn attached(&self) -> bool { self.lines.iter().any(Option::is_some) }

    fn candidate(&self, fairlead: Vec3, ahead: f64) -> Option<usize> {
        (0..POSTS).filter(|&i| {
            let lead = (self.post(i).x - fairlead.x) * ahead;
            (5.0..=45.0).contains(&lead)
        }).min_by(|&a,&b| (self.post(a).x-fairlead.x).abs()
            .total_cmp(&(self.post(b).x-fairlead.x).abs()))
    }

    pub fn samples(&self, body: &RigidBody6, origin: Vec3) -> [MooringSample; 2] {
        let fwd = body.orientation.transform_vector(&Vec3::x());
        let side = usize::from(body.orientation.transform_vector(&Vec3::y()).y > 0.0);
        let near = self.nearby(origin);
        let can_secure = near && fwd.x.abs() >= 0.99255
            && body.velocity.x.hypot(body.velocity.y) <= DOCK_SPEED
            && body.angular_velocity.z.abs() <= 0.025 && {
                let mut gap = f64::INFINITY;
                let mut length_fits = true;
                for mark in &self.outline {
                    let p = origin + body.orientation.transform_vector(mark);
                    gap = gap.min(p.y - self.center[1]);
                    length_fits &= (p.x - self.center[0]).abs() < HALF - 1.0;
                }
                length_fits && (-0.15..=4.0).contains(&gap)
            };
        std::array::from_fn(|end| {
            let line = self.lines[end];
            let ship_side = line.map_or(side, |l| l.ship_side);
            let fairlead = origin + body.orientation.transform_vector(&self.fairleads[end][ship_side]);
            let ahead = if end == 0 { fwd.x.signum() } else { -fwd.x.signum() };
            let post = line.map(|l| l.berth_end).or_else(||
                can_secure.then(|| self.candidate(fairlead,ahead)).flatten());
            let bollard = post.map_or(fairlead, |i| self.post(i));
            let dir = bollard-fairlead;
            let dist = dir.norm();
            let rest_length = line.map(|l| l.rest_length);
            MooringSample {
                fairlead, bollard, rest_length,
                tension: rest_length.map_or(0.0, |rest| line_tension(body,fairlead,dir,dist,rest)),
                available: line.is_some() || (post.is_some() && (0.15..=50.0).contains(&dist)),
            }
        })
    }

    pub fn set_line(&mut self, end: usize, secure: bool, body: &RigidBody6, origin: Vec3) -> bool {
        if end >= 2 || self.lines[end].is_some() == secure { return false; }
        if !secure {
            self.lines[end] = None;
            return true;
        }
        let line = self.samples(body,origin)[end];
        if !line.available { return false; }
        let fwd = body.orientation.transform_vector(&Vec3::x()).x.signum();
        let Some(post) = self.candidate(line.fairlead, if end == 0 { fwd } else { -fwd }) else {
            return false;
        };
        self.lines[end] = Some(Mooring {
            rest_length: (line.bollard-line.fairlead).norm() + 0.13,
            berth_end: post,
            ship_side: usize::from(body.orientation.transform_vector(&Vec3::y()).y > 0.0),
        });
        true
    }

    pub fn load(&self, body: &RigidBody6, origin: Vec3) -> (Vec3,Vec3) {
        let mut force = Vec3::zeros();
        let mut torque = Vec3::zeros();
        if self.attached() {
            for line in self.samples(body,origin) {
                if line.tension > 0.0 {
                    let f = (line.bollard-line.fairlead).normalize() * line.tension;
                    force += f;
                    torque += (line.fairlead - body.position).cross(&f);
                }
            }
        }
        (force, torque)
    }

    pub fn hash_into(&self, mut add: impl FnMut(u64)) {
        for v in [0x43415045424f4c4c, self.center[0].to_bits(), self.center[1].to_bits()] {
            add(v);
        }
        for (end, line) in self.lines.iter().enumerate() {
            if let Some(line) = line {
                for v in [end as u64, line.rest_length.to_bits(), line.berth_end as u64, line.ship_side as u64] {
                    add(v);
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use nalgebra::UnitQuaternion;

    #[test]
    fn fixed_posts_and_tension_with_either_side_to_quay() {
        let hull = Hull::barge("Баржа",20.0,6.0,3.0,5);
        let mut dock = CapeMoorings::new(&hull,[0.0,0.0]).unwrap();
        let mut b = RigidBody6::new(120_000.0,Vec3::repeat(100_000.0));
        b.position.y = 4.0;
        b.velocity.x = 0.36;
        assert!(!dock.set_line(0,true,&b,b.position));
        b.velocity.x = 0.0;
        assert!(!dock.set_line(0,true,&b,b.position+Vec3::y()*6.0));
        for reverse in [false,true] {
            if reverse { b.orientation = UnitQuaternion::from_axis_angle(&Vec3::z_axis(),std::f64::consts::PI); }
            assert!(dock.set_line(0,true,&b,b.position));
            assert!(dock.set_line(1,true,&b,b.position));
            let [bow,stern] = dock.samples(&b,b.position);
            assert_eq!(bow.bollard.x>stern.bollard.x,!reverse);
            assert!(bow.fairlead.y < b.position.y);
            assert_eq!(dock.load(&b,b.position).0,Vec3::zeros());
            b.position.x += 0.5;
            let [ahead,behind] = if reverse { [1,0] } else { [0,1] };
            let samples = dock.samples(&b,b.position);
            let taut = samples[behind];
            let expected = 1.8*b.mass*((taut.bollard-taut.fairlead).norm()-taut.rest_length.unwrap());
            assert!((taut.tension-expected.min(0.45*b.mass)).abs()<1e-8);
            assert_eq!(samples[ahead].tension,0.0);
            let (f,m) = dock.load(&b,b.position);
            assert!(f.x<0.0 && f.y<0.0);
            assert!((m-(taut.fairlead-b.position).cross(&f)).norm()<1e-8);
            assert!(dock.set_line(0,false,&b,b.position));
            assert!(dock.set_line(1,false,&b,b.position));
            b.position.x -= 0.5;
        }
    }
}
