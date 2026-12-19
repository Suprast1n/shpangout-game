//! Учебный порт: короткая последовательность действий и упругие кранцы.
use super::RigidBody6;
use crate::geometry::Hull;
use crate::hydrostatics::Vec3;

pub const NEED_DOCK_SECONDS: f64 = 2.5;
pub const DOCK_SPEED: f64 = 0.35;
const DOCK_COS: f64 = 0.99255; // около семи градусов к стенке
pub const FENDER_DEPTH: f64 = 0.45;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum PortStage {
    Departure,
    Turn,
    Return,
    Complete,
}

#[derive(Debug, Clone, Copy)]
pub struct PortSample {
    pub along: f64,
    pub gap: f64,
    pub speed: f64,
    pub lateral: f64,
    pub heading_cos: f64,
    pub yaw_speed: f64,
    pub boundary_gap: f64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct PortTrial {
    pub berth_x: f64,
    pub x_min: f64,
    pub x_max: f64,
    pub y_min: f64,
    pub quay_y: f64,
    pub length: f64,
    pub breadth: f64,
    pub dock_gap: f64,
    pub turn_gap: f64,
    pub stage: PortStage,
    pub dock_time: f64,
    pub elapsed: f64,
    pub contacts: u32,
    pub touching: bool,
    /// Заданное течение в средней части бассейна, в мировых осях X/Y.
    pub(crate) flow: Vec3,
    center_x: f64,
    outline: Vec<Vec3>,
}

impl PortTrial {
    pub fn new(hull: &Hull, body: &RigidBody6, origin: Vec3) -> Self {
        let length = hull.length().max(3.0);
        let breadth = hull.breadth().max(0.5);
        let center_x = hull.frames.first().map_or(0.0, |f| f.station) + 0.5 * hull.length();
        // Два края на станцию дают сужение оконечностей. На обычных
        // курсах это точнее прямоугольника, но не полный меш контакта.
        let mut outline = Vec::new();
        let stride = hull.frames.len().div_ceil(40).max(1);
        for (i, f) in hull.frames.iter().enumerate() {
            if i % stride != 0 && i + 1 != hull.frames.len() { continue; }
            let mut positive = 0.0_f64;
            let mut negative = 0.0_f64;
            for p in &f.section {
                positive = positive.max(p.x);
                negative = negative.min(p.x);
            }
            outline.extend([Vec3::new(f.station, positive, 0.),Vec3::new(f.station, negative, 0.)]);
        }
        let berth_x = (origin + body.orientation.transform_vector(&Vec3::new(center_x,0.,0.))).x;
        let edge = outline.iter().fold(origin.y, |a, p| a.max((origin + body.orientation.transform_vector(p)).y));
        let dock_gap = (0.012 * length).clamp(0.75, 4.0);
        let quay_y = edge + 0.78*dock_gap;
        Self {
            berth_x,
            x_min: berth_x - (1.45*length+10.),
            x_max: berth_x + (2.40*length+14.),
            y_min: quay_y - (2.35*length+2.0*breadth+10.),
            quay_y, length, breadth, dock_gap,
            turn_gap: (0.27*length).max(3.0),
            stage: PortStage::Departure, dock_time: 0., elapsed: 0., contacts: 0, touching: false,
            flow: Vec3::zeros(), center_x, outline,
        }
    }

    /// Горизонтальная скорость воды. Нормальная к стенке компонента
    /// плавно исчезает у берега; касательная сохраняется.
    pub fn current_at(&self, position: Vec3) -> Vec3 {
        if self.flow == Vec3::zeros() {
            return self.flow;
        }
        let edge = |gap: f64, width: f64| {
            let t = (gap / width).clamp(0., 1.);
            t * t * (3. - 2. * t)
        };
        Vec3::new(
            self.flow.x * edge((position.x - self.x_min).min(self.x_max - position.x), self.breadth.max(2.)),
            self.flow.y * edge((position.y - self.y_min).min(self.quay_y - position.y), 0.65 * self.breadth.max(1.)),
            0.,
        )
    }

    pub fn configured_current(&self) -> Vec3 {
        self.flow
    }

    fn edges(&self, body: &RigidBody6, origin: Vec3) -> [Vec3; 4] {
        let mut edges = [origin; 4];
        if let Some(first) = self.outline.first() {
            edges.fill(origin + body.orientation.transform_vector(first));
        }
        for mark in &self.outline {
            let at = origin + body.orientation.transform_vector(mark);
            if at.x < edges[0].x { edges[0] = at; }
            if at.x > edges[1].x { edges[1] = at; }
            if at.y < edges[2].y { edges[2] = at; }
            if at.y > edges[3].y { edges[3] = at; }
        }
        edges
    }

    pub fn sample(&self, body: &RigidBody6, origin: Vec3) -> PortSample {
        let edges = self.edges(body,origin);
        let gap = self.quay_y - edges[3].y;
        let along = (origin + body.orientation.transform_vector(&Vec3::new(self.center_x,0.,0.))).x - self.berth_x;
        let bow = body.orientation.transform_vector(&Vec3::x());
        let heading_cos = bow.x / bow.x.hypot(bow.y).max(1e-8);
        let boundary_gap = gap.min(edges[0].x-self.x_min).min(self.x_max-edges[1].x).min(edges[2].y-self.y_min);
        PortSample {
            along, gap, boundary_gap, heading_cos: heading_cos.clamp(-1.,1.),
            speed: body.velocity.x.hypot(body.velocity.y),
            lateral: body.velocity.y,
            yaw_speed: body.angular_velocity.z.abs(),
        }
    }

    pub fn contact(&self, body: &RigidBody6, origin: Vec3) -> (Vec3, f64) {
        let edges = self.edges(body,origin);
        let mut force = Vec3::zeros();
        let mut yaw = 0.0;
        for (p,gap,inward) in [
            (edges[0],edges[0].x-self.x_min,Vec3::x()),
            (edges[1],self.x_max-edges[1].x,-Vec3::x()),
            (edges[2],edges[2].y-self.y_min,Vec3::y()),
            (edges[3],self.quay_y-edges[3].y,-Vec3::y()),
        ] {
            if gap >= FENDER_DEPTH { continue; }
            // При касании параллельно борту нельзя прикладывать всю
            // реакцию к произвольно первой станции (например, к корме).
            let mut center = Vec3::zeros();
            let mut count = 0.0;
            for local in &self.outline {
                let candidate = origin + body.orientation.transform_vector(local);
                if (candidate-p).dot(&inward).abs() <= 0.02 {
                    center += candidate;
                    count += 1.0;
                }
            }
            let point = if count > 0.0 { center/count } else { p };
            let arm = point-body.position;
            let moving = body.velocity + body.angular_velocity.cross(&arm);
            let compression = FENDER_DEPTH - gap;
            let inward_speed = moving.dot(&inward);
            // Упругий кранц и поглощение энергии только при сжатии.
            // Это опора в учебном порту, а не модель повреждений корпуса.
            let f = inward * (7.5*compression + 3.8*(-inward_speed).max(0.0)).min(200.0) * body.mass;
            force += f;
            yaw += arm.cross(&f).z;
        }
        (force,yaw)
    }

    /// Момент поперечного сопротивления полос на развороте. Из вклада
    /// вычитается прямой снос, уже учтённый глобальной силой корпуса.
    pub fn crossflow_yaw(&self, body: &RigidBody6, cg_x: f64, draft: f64, rho: f64) -> f64 {
        let current = self.current_at(body.position);
        let velocity = if current == Vec3::zeros() { body.velocity } else { body.velocity - current };
        let local = body.orientation.inverse_transform_vector(&velocity);
        let speed = local.y;
        let rate = body.angular_velocity.z;
        let dx = self.length / 16.0;
        let signed_square = |v: f64| v.abs() * v;
        let baseline = signed_square(speed);
        let mut moment = 0.0;
        for i in 0..16 {
            let arm = self.center_x - cg_x - self.length * 0.5 + (f64::from(i)+0.5)*dx;
            let at = speed + rate * arm;
            moment -= 0.5 * rho * draft.max(0.0) * dx * arm * (signed_square(at) - baseline);
        }
        moment
    }

    pub fn step(&mut self, s: PortSample, dt: f64) {
        if self.stage == PortStage::Complete { return; }
        self.elapsed += dt;
        let touching = s.boundary_gap < FENDER_DEPTH;
        if touching && !self.touching {
            self.contacts = self.contacts.saturating_add(1);
        }
        self.touching = touching;
        self.stage = match self.stage {
            PortStage::Departure if s.along.abs() > 0.60*self.length || s.gap >= self.turn_gap =>
                PortStage::Turn,
            PortStage::Turn if s.gap >= self.turn_gap && s.heading_cos < -0.5 =>
                PortStage::Return,
            PortStage::Return => {
                let ready = s.along.abs() <= 0.22*self.length && s.gap >= -0.02
                    && s.gap <= self.dock_gap && s.heading_cos.abs() >= DOCK_COS
                    && s.speed <= DOCK_SPEED && s.lateral.abs() <= 0.18 && s.yaw_speed <= 0.02;
                self.dock_time = if ready { self.dock_time+dt } else { 0. };
                if self.dock_time >= NEED_DOCK_SECONDS {PortStage::Complete} else {PortStage::Return}
            },
            stage => stage,
        };
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use nalgebra::UnitQuaternion;

    fn start() -> (PortTrial,RigidBody6) {
        let body = RigidBody6::new(120_000.,Vec3::repeat(100_000.));
        let hull = Hull::barge("Баржа",20.,6.,3.,5);
        (PortTrial::new(&hull,&body,Vec3::zeros()),body)
    }

    #[test]
    fn actual_positions_and_speed_control_the_phases() {
        let (mut p,mut b)=start();
        let dt=1./120.;
        let start=p.sample(&b,b.position);
        p.step(start,dt);
        assert_eq!(p.stage,PortStage::Departure);
        b.position.x=0.7*p.length;
        b.position.y=-1.1*p.turn_gap;
        p.step(p.sample(&b,b.position),dt);
        assert_eq!(p.stage,PortStage::Turn);
        b.orientation=UnitQuaternion::from_axis_angle(&Vec3::z_axis(),std::f64::consts::PI);
        p.step(p.sample(&b,b.position),dt);
        assert_eq!(p.stage,PortStage::Return);
        b.position=Vec3::zeros();
        b.velocity.x=0.6;
        p.step(p.sample(&b,b.position),3.);
        assert_eq!(p.stage,PortStage::Return);
        b.velocity.x=0.0;
        for _ in 0..330 {p.step(p.sample(&b,b.position),dt);}
        assert_eq!(p.stage,PortStage::Complete);
        let done = p.elapsed;
        p.step(p.sample(&b,b.position),dt);
        assert_eq!(p.elapsed,done);
    }

    #[test]
    fn fender_pushes_inward_and_counts_once() {
        let (mut p,mut b)=start();
        b.position.y=0.78*p.dock_gap-0.1;
        b.velocity.y=0.2;
        let (f, yaw) = p.contact(&b,b.position);
        assert!(yaw.abs() < 1e-7, "параллельное касание не разворачивает симметричный корпус");
        assert_eq!(f.x,0.0);
        assert!(f.y < -100.);
        for _ in 0..3 {p.step(p.sample(&b,b.position),1./120.);}
        assert_eq!(p.contacts,1);
    }
    #[test]
    fn strip_moment_always_opposes_yaw() {
        let (p,mut b)=start();
        b.velocity.y = 0.4;
        assert_eq!(p.crossflow_yaw(&b, 0., 1., 1025.),0.);
        for rate in [-0.06,0.06] {
            b.angular_velocity.z = rate;
            assert!(rate*p.crossflow_yaw(&b,0.,1.,1025.)<0.);
        }
    }

}
