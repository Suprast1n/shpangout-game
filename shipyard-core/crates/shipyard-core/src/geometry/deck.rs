//! Палубный настил — самостоятельный листовой объект, не крышка обшивки.
use super::{Hull, LoftMesh, Point2D};
use crate::{CoreError, Result};
use serde::{Deserialize, Serialize};

const NX: usize = 32;
const NY: usize = 8;
pub(crate) const FLOOD_NX: usize = 6;
pub(crate) const FLOOD_NY: usize = 4;
pub const MAX_DECKS: usize = 8;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Deck {
    pub name: String,
    /// Продольные границы от кормы к носу, м.
    pub x: [f64; 2],
    /// Ширина настила с центром на ДП, м.
    pub width: f64,
    /// Высоты кромки борта: корма, середина настила, нос.
    pub edge_z: [f64; 3],
    /// Подъём над кромкой по ДП, м.
    pub camber: f64,
    pub thickness: f64,
}

impl Deck {
    pub fn height(&self, x: f64, y: f64) -> f64 {
        let t = ((x - self.x[0]) / (self.x[1] - self.x[0])).clamp(0., 1.) * 2.;
        let (i, u) = if t < 1. { (0, t) } else { (1, t - 1.) };
        let s = u * u * (3. - 2. * u);
        let y = (y * 2. / self.width).clamp(-1., 1.);
        self.edge_z[i] + (self.edge_z[i + 1] - self.edge_z[i]) * s + self.camber * (1. - y * y)
    }

    pub(crate) fn covers(&self, x: f64, y: f64) -> bool {
        x >= self.x[0] && x <= self.x[1] && y.abs() <= self.width * 0.5
    }

    pub(crate) fn cuts(&self, axis: usize) -> impl Iterator<Item = f64> + '_ {
        let (start, end, n) = if axis == 0 {
            let sloped = self
                .edge_z
                .iter()
                .any(|z| (*z - self.edge_z[0]).abs() > 1e-8);
            (self.x[0], self.x[1], if sloped { FLOOD_NX } else { 1 })
        } else {
            (
                -self.width * 0.5,
                self.width * 0.5,
                if self.camber > 1e-8 { FLOOD_NY } else { 1 },
            )
        };
        (0..=n).map(move |i| start + (end - start) * i as f64 / n as f64)
    }

    pub fn mesh(&self) -> LoftMesh {
        let stride = NY + 1;
        let n = (NX + 1) * stride;
        let mut vertices = Vec::with_capacity(n * 2);
        let mut indices = Vec::new();
        for bottom in [false, true] {
            for i in 0..=NX {
                for j in 0..=NY {
                    let x = self.x[0] + (self.x[1] - self.x[0]) * i as f64 / NX as f64;
                    let y = self.width * (j as f64 / NY as f64 - 0.5);
                    let z = self.height(x, y) - if bottom { self.thickness } else { 0. };
                    vertices.push([x, y, z]);
                }
            }
        }
        let mut triangle = |a, b, c| indices.extend([a as u32, b as u32, c as u32]);
        for i in 0..NX {
            for j in 0..NY {
                let a = i * stride + j;
                let b = a + stride;
                triangle(a, b, b + 1);
                triangle(a, b + 1, a + 1);
                triangle(n + a, n + b + 1, n + b);
                triangle(n + a, n + a + 1, n + b + 1);
            }
        }
        let edge = (0..NX)
            .map(|i| (i * stride, (i + 1) * stride))
            .chain((0..NY).map(|j| (NX * stride + j, NX * stride + j + 1)))
            .chain((0..NX).map(|i| ((i + 1) * stride + NY, i * stride + NY)))
            .chain((0..NY).map(|j| (j + 1, j)));
        for (a, b) in edge {
            triangle(a, a + n, b + n);
            triangle(a, b + n, b);
        }
        LoftMesh { vertices, indices }
    }

    pub fn load(&self) -> (f64, [f64; 3]) {
        let mesh = self.mesh();
        let top_vertices = ((NX + 1) * (NY + 1)) as u32;
        let mut mass = 0.;
        let mut moment = [0.; 3];
        for t in mesh
            .indices
            .chunks_exact(3)
            .filter(|t| t.iter().all(|&i| i < top_vertices))
        {
            let [a, b, c] = [t[0], t[1], t[2]]
                .map(|i| crate::hydrostatics::Vec3::from(mesh.vertices[i as usize]));
            let m = (b - a).cross(&(c - a)).norm()
                * 0.5
                * self.thickness
                * crate::materials::Material::STEEL.density;
            mass += m;
            let mut center = (a + b + c) / 3.;
            center.z -= self.thickness * 0.5;
            for (p, value) in moment.iter_mut().zip(center.iter()) {
                *p += m * value;
            }
        }
        (mass, moment)
    }
}

impl Hull {
    pub(super) fn check_decks(&self) -> Result<()> {
        if self.decks.is_empty() {
            return Ok(());
        }
        if self.lofted_shell.is_none() || self.decks.len() > MAX_DECKS {
            return Err(CoreError::Invalid(
                "до восьми отдельных палуб на корпусе по шпангоутам",
            ));
        }
        let first = self.frames[0].station;
        let last = self.frames[self.frames.len() - 1].station;
        let top = self.depth();
        let floor = self.min_y();
        for d in &self.decks {
            if d.x
                .iter()
                .chain(&d.edge_z)
                .chain([&d.width, &d.camber, &d.thickness])
                .any(|v| !v.is_finite())
                || d.x[0] < first
                || d.x[1] > last
                || d.x[1] - d.x[0] < 1.
                || d.width < 0.7
                || d.width > self.breadth()
                || !(0. ..=0.6).contains(&d.camber)
                || d.camber > d.width * 0.20
                || !(0.003..=0.08).contains(&d.thickness)
                || d.edge_z.iter().any(|&z| z - d.thickness < floor || z > top)
                || (d.edge_z[1] - d.edge_z[0])
                    .abs()
                    .max((d.edge_z[2] - d.edge_z[1]).abs())
                    > (d.x[1] - d.x[0]) * 0.35
            {
                return Err(CoreError::Invalid(
                    "проверьте длину, ширину, высоты и наклон палубы",
                ));
            }
            // Проверяем обе кромки настила против действительных сечений.
            // Верхний настил может немного выгибаться над кромкой борта.
            for i in 0..=NX {
                let x = d.x[0] + (d.x[1] - d.x[0]) * i as f64 / NX as f64;
                let y = d.width * 0.5;
                let z = d.height(x, y);
                let bound = self.deck_horizontal_span(x, z - d.thickness * 0.5);
                if bound.map_or(true, |(a, b)| -y < a - 0.01 || y > b + 0.01) {
                    return Err(CoreError::Invalid(
                        "край палубы выходит за борт: уменьшите ширину или длину",
                    ));
                }
            }
        }
        for (i, a) in self.decks.iter().enumerate() {
            for b in &self.decks[i + 1..] {
                let (lo, hi) = (a.x[0].max(b.x[0]), a.x[1].min(b.x[1]));
                if hi <= lo {
                    continue;
                }
                let y = a.width.min(b.width) * 0.5;
                let upper = a.height(lo, 0.) > b.height(lo, 0.);
                for i in 0..=NX {
                    let x = lo + (hi - lo) * i as f64 / NX as f64;
                    for y in [0., y] {
                        let (u, l) = if upper { (a, b) } else { (b, a) };
                        if u.height(x, y) - u.thickness <= l.height(x, y) + 0.01 {
                            return Err(CoreError::Invalid(
                                "настилы пересекаются: разнесите их по высоте",
                            ));
                        }
                    }
                }
            }
        }
        Ok(())
    }

    fn deck_horizontal_span(&self, x: f64, z: f64) -> Option<(f64, f64)> {
        let r = self
            .frames
            .partition_point(|f| f.station < x)
            .clamp(1, self.frames.len() - 1);
        let (a, b) = (&self.frames[r - 1], &self.frames[r]);
        let t = ((x - a.station) / (b.station - a.station)).clamp(0., 1.);
        let mut lo = f64::INFINITY;
        let mut hi = f64::NEG_INFINITY;
        let mut cross = |a: Point2D, b: Point2D| {
            if (a.y < z && b.y >= z) || (b.y < z && a.y >= z) {
                let y = a.x + (b.x - a.x) * (z - a.y) / (b.y - a.y);
                lo = lo.min(y);
                hi = hi.max(y);
            }
        };
        let n = a.section.len();
        for j in 0..n {
            let k = (j + 1) % n;
            let p = a.section[j].lerp(b.section[j], t);
            let d = a.section[j].lerp(b.section[k], t);
            let q = a.section[k].lerp(b.section[k], t);
            cross(p, d);
            cross(d, q);
        }
        (lo < hi).then_some((lo, hi))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{flooding::FloodingNetwork, geometry::is_watertight};

    #[test]
    fn deck_profile_has_independent_sheer_camber_and_mass() {
        let d = Deck {
            name: "Верхняя".into(),
            x: [-5., 5.],
            width: 4.,
            edge_z: [1.2, 1., 1.5],
            camber: 0.15,
            thickness: 0.02,
        };
        assert_eq!(d.height(-5., 2.), 1.2);
        assert_eq!(d.height(5., -2.), 1.5);
        assert_eq!(d.height(0., 0.), 1.15);
        assert_eq!(d.height(0., 1.), 1.1125);
        assert!(is_watertight(&d.mesh()));
        let mut flat = d.clone();
        flat.edge_z = [0.6; 3];
        flat.camber = 0.;
        let (mass, moment) = flat.load();
        assert!((mass - 10. * 4. * 0.02 * 7850.).abs() < 1e-8);
        assert!((moment[2] / mass - 0.59).abs() < 1e-10);
        assert!(d.load().0 > mass);
    }

    #[test]
    fn sloping_floor_keeps_water_on_its_own_side_between_cells() {
        let mut h = Hull::barge("Прямые борта", 10., 4., 3., 5);
        h.lofted_shell = Some(true);
        h.decks.push(Deck {
            name: "Настил".into(),
            x: [-5., 5.],
            width: 4.,
            edge_z: [1.2, 1.0, 1.65],
            camber: 0.12,
            thickness: 0.02,
        });
        let mut n = FloodingNetwork::from_design(&h, 0.).unwrap();
        let lower: Vec<_> = n
            .compartments
            .iter()
            .enumerate()
            .filter(|(_, c)| c.base_z == 0.)
            .map(|(i, _)| i)
            .collect();
        let i = n.compartments.iter().position(|c| c.base_z > 0.9).unwrap();
        assert!(!lower.is_empty());
        n.compartments[i].water = 0.3;
        n.run(1., 1. / 120.);
        for i in lower {
            assert_eq!(n.compartments[i].water, 0.);
        }
        assert!((n.total_water() - 0.3).abs() < 1e-8);
        assert_eq!(
            Hull::from_json(&h.to_json().unwrap()).unwrap().decks,
            h.decks
        );
        let mut overlap = h.decks[0].clone();
        overlap.edge_z = [1.0, 1.2, 1.65];
        h.decks.push(overlap);
        assert!(h.validate().is_err());
    }
}
