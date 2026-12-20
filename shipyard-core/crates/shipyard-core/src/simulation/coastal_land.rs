//! Конечные выпуклые участки суши нового прибрежного района.
use super::{FreeQuay, QuayContact, RigidBody6, FENDER_DEPTH};
use crate::geometry::Hull;
use crate::hydrostatics::Vec3;

#[derive(Debug, Clone, PartialEq)]
struct Shore {
    vertices: Vec<[f64; 2]>,
    edges: Vec<(Vec3, Vec3)>,
    min: Vec3,
    max: Vec3,
}

impl Shore {
    fn new(vertices: &[[f64; 2]]) -> Option<Self> {
        if !(3..=24).contains(&vertices.len())
            || vertices.iter().flatten().any(|v| !v.is_finite() || v.abs() > 100_000.)
        {
            return None;
        }
        let points: Vec<_> = vertices.iter().map(|p| Vec3::new(p[0],p[1],0.)).collect();
        let pairs = points.iter().zip(points.iter().cycle().skip(1));
        let area: f64 = pairs.clone().map(|(a,b)| a.cross(b).z).sum();
        if area.abs() < 1. {
            return None;
        }
        let mut edges = Vec::new();
        for (a,b) in pairs {
            let d = b-a;
            if d.norm_squared()<0.25 {
                return None;
            }
            let n = Vec3::new(d.y,-d.x,0.).normalize()*area.signum();
            if points.iter().any(|v| (v-a).dot(&n)>1e-7) {
                return None;
            }
            edges.push((*a,n));
        }
        let min=points.iter().fold(points[0],|a,p| a.zip_map(p, f64::min));
        let max=points.iter().fold(points[0],|a,p| a.zip_map(p, f64::max));
        Some(Self { vertices: vertices.to_vec(), edges, min, max })
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct CoastalLand {
    shores: Vec<Shore>,
    outline: Vec<Vec3>,
    radius: f64,
}

impl CoastalLand {
    pub fn new(hull: &Hull, shapes: &[Vec<[f64; 2]>]) -> Option<Self> {
        if !(1..=4).contains(&shapes.len()) {
            return None;
        }
        let shores = shapes.iter().map(|p| Shore::new(p)).collect::<Option<Vec<_>>>()?;
        let outline=FreeQuay::hull_outline(hull);
        let radius=outline.iter().map(Vec3::norm).fold(0.,f64::max)+FENDER_DEPTH;
        Some(Self { shores, outline, radius })
    }

    pub fn contact(&self, body: &RigidBody6, origin: Vec3) -> QuayContact {
        let mut result = QuayContact { gap: f64::INFINITY, force: Vec3::zeros(), yaw: 0. };
        for coast in &self.shores {
            if origin.x+self.radius<coast.min.x || origin.x-self.radius>coast.max.x
                || origin.y+self.radius<coast.min.y || origin.y-self.radius>coast.max.y {
                continue;
            }
            let edge_at = |local: &Vec3| {
                let p=origin+body.orientation.transform_vector(local);
                let mut gap=f64::NEG_INFINITY;
                let mut outward=Vec3::zeros();
                for (a,n) in &coast.edges {
                    let dist=(p-a).dot(n);
                    if dist>gap { gap=dist; outward=*n; }
                }
                (p,gap,outward)
            };
            let nearest=self.outline.iter().map(edge_at).min_by(|a,b| a.1.total_cmp(&b.1));
            let Some((_,gap,normal))=nearest else { continue; };
            result.gap=result.gap.min(gap);
            if gap>=FENDER_DEPTH { continue; }
            let mut force=Vec3::zeros();
            let mut yaw=0.0;
            let mut count=0.0;
            for (p,g,n) in self.outline.iter().map(edge_at) {
                if g>gap+0.025 || g>=FENDER_DEPTH || normal.dot(&n)<0.90 { continue; }
                let arm=p-body.position;
                let speed=(body.velocity+body.angular_velocity.cross(&arm)).dot(&n);
                let f=n*(7.5*(FENDER_DEPTH-g)+3.8*(-speed).max(0.)).min(200.)*body.mass;
                force+=f;
                yaw+=arm.cross(&f).z;
                count+=1.0;
            }
            if count>0. {
                result.force+=force/count;
                result.yaw+=yaw/count;
            }
        }
        result
    }

    pub(crate) fn hash_into(&self, mut add: impl FnMut(u64)) {
        add(0x63_6f_61_73_74);
        add(self.shores.len() as u64);
        for shore in &self.shores {
            add(shore.vertices.len() as u64);
            for v in shore.vertices.iter().flatten() { add(v.to_bits()); }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hydrostatics::{IntegrationRule, MassProperties};
    use crate::simulation::{record,replay,ReplayInput,ScheduledInput,ShipWorld};

    fn world() -> ShipWorld {
        ShipWorld::at_equilibrium(
            Hull::barge("Баржа",20.,6.,3.,11),MassProperties::new(123_000.,1.5),
            1025.,1./120.,IntegrationRule::Trapezoid,
        ).unwrap()
    }

    #[test]
    fn both_sides_are_solid_and_offshore_has_no_walls() {
        let mut w=world();
        let shape=vec![[10.25,-8.],[20.25,-8.],[20.25,8.],[10.25,8.]];
        assert!(!w.set_coastal_land(&[vec![[0.,0.],[8.,8.],[0.,8.],[8.,0.]]]));
        w.body.velocity.x=0.4;
        let coast=CoastalLand::new(&w.hull,&[shape.clone()]).unwrap();
        let near=w.origin_world();
        let contact=coast.contact(&w.body,near);
        assert!((contact.force.x/w.body.mass+3.02).abs()<1e-9);
        let east=near+Vec3::x()*30.50;
        assert!(coast.contact(&w.body,east).force.x>0.);
        assert_eq!(coast.contact(&w.body,near+Vec3::y()*30.).force,Vec3::zeros());
        let replay_input=ScheduledInput {tick:0,input:ReplayInput::CoastalLand(vec![shape])};
        let log=record(&mut w,240,&[replay_input]);
        assert!(replay(|| { let mut w=world(); w.body.velocity.x=0.4; w },&log).ok);
    }
}
