//! Clip in panel coordinates, interpolating on the original shell triangles.
use super::{Hull, LoftMesh};
use crate::hydrostatics::Vec3;
use serde::{Deserialize, Serialize};
type UV = [f64; 2];
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Outline {
    pub corners: Vec<UV>,
    pub port: Option<[f64; 4]>,
}
fn side(a: UV, b: UV, p: UV) -> f64 {
    (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])
}
impl Outline {
    pub fn valid(&self) -> bool {
        let n = self.corners.len();
        (3..=4).contains(&n)
            && self
                .corners
                .iter()
                .flatten()
                .all(|v| (0.0..=1.).contains(v))
            && (0..n).all(|i| {
                side(
                    self.corners[i],
                    self.corners[(i + 1) % n],
                    self.corners[(i + 2) % n],
                ) > 1e-6
            })
            && self.port.map_or(true, |[x, y, w, h]| {
                w > 0.
                    && h > 0.
                    && (0..n).all(|i| {
                        let a = self.corners[i];
                        let b = self.corners[(i + 1) % n];
                        side(a, b, [x, y]) > ((b[0] - a[0]) * h).hypot((b[1] - a[1]) * w)
                    })
            })
    }
}
#[derive(Clone, Copy)]
struct V {
    uv: UV,
    p: Vec3,
}
fn clip(mut poly: Vec<V>, edges: &[UV]) -> (Vec<V>, Vec<Vec<V>>) {
    let mut outside = vec![];
    for i in 0..edges.len() {
        if poly.len() < 3 {
            break;
        }
        let dist = |v: V| side(edges[i], edges[(i + 1) % edges.len()], v.uv);
        let (mut yes, mut no) = (vec![], vec![]);
        let mut a = poly[poly.len() - 1];
        for b in poly {
            let (da, db) = (dist(a), dist(b));
            if (da < 0.) != (db < 0.) {
                let t = da / (da - db);
                let v = V {
                    uv: std::array::from_fn(|j| a.uv[j] + t * (b.uv[j] - a.uv[j])),
                    p: a.p + (b.p - a.p) * t,
                };
                yes.push(v);
                no.push(v);
            }
            if db >= 0. {
                yes.push(b)
            } else {
                no.push(b)
            }
            a = b;
        }
        if no.len() >= 3 {
            outside.push(no);
        }
        poly = yes;
    }
    (poly, outside)
}
impl Hull {
    pub(super) fn trimmed(&self, mut mesh: LoftMesh, holes: bool) -> LoftMesh {
        let n = self.frames[0].section.len();
        let stride = 1usize << self.lofted_refinements.unwrap_or(0);
        let original = std::mem::take(&mut mesh.indices);
        for t in original.chunks_exact(3) {
            let src = [t[0], t[1], t[2]];
            let a = t[0] as usize;
            let key = a / n * 11 + (a % n) / stride;
            let cut = self
                .outlines
                .get(&key)
                .filter(|_| a / n != t[2] as usize / n);
            if let Some(shape) = cut {
                let tri = src.map(|id| {
                    let k = id as usize;
                    let j = (a % n) % stride + usize::from(k % n != a % n);
                    V {
                        uv: [(k / n - a / n) as f64, j as f64 / stride as f64],
                        p: Vec3::from(mesh.vertices[k]),
                    }
                });
                let (inside, mut removed) = clip(tri.to_vec(), &shape.corners);
                let kept = if let Some([x, y, w, h]) = shape.port {
                    let ring: Vec<_> = (0..32)
                        .map(|i| {
                            let angle = f64::from(i) * std::f64::consts::TAU / 32.;
                            [x + w * angle.cos(), y + h * angle.sin()]
                        })
                        .collect();
                    let (port, metal) = clip(inside, &ring);
                    removed.push(port);
                    metal
                } else {
                    vec![inside]
                };
                for poly in if holes { removed } else { kept } {
                    for j in 2..poly.len() {
                        let [u, v, w] = [poly[0].p, poly[j - 1].p, poly[j].p];
                        if (v - u).cross(&(w - u)).norm() < 1e-10 {
                            continue;
                        }
                        for p in [u, v, w] {
                            mesh.indices.push(mesh.vertices.len() as u32);
                            mesh.vertices.push(p.into());
                        }
                        mesh.sources.push(src);
                    }
                }
            } else if (self.sheet_density(t) == Some(0.)) == holes {
                mesh.indices.extend_from_slice(t);
                mesh.sources.push(src);
            }
        }
        mesh
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{flooding::FloodingNetwork, geometry::loft_skin};
    #[test]
    fn cut_and_metal_partition_the_same_curved_surface() {
        let mut h = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/empty.json"
        ))
        .unwrap();
        h.shape_shell(crate::geometry::ShellSeed {
            x0: -6.,
            length: 12.,
            z: 0.3,
            height: 2.5,
            stern: 2.,
            beam: 5.,
            bow: 1.,
            count: 9,
        })
        .unwrap();
        h.lofted_shell = Some(true);
        h.edit_sheet(3, 0, 1, 8.).unwrap();
        let initial = h.lofted_shell_load().0;
        let count = h.frames.len();
        for corners in [
            vec![[0., 0.], [1., 0.], [0., 1.]],
            vec![[0., 0.], [1., 0.], [0.8, 1.], [0.2, 1.]],
        ] {
            let shape = Outline {
                corners,
                port: Some([0.3, 0.25, 0.08, 0.1]),
            };
            h.outlines.insert(33, shape);
            let holes = h.sheet_holes().unwrap();
            let area: f64 = holes.iter().map(|(_, a)| a).sum();
            assert!(area > 0.);
            assert!(
                (initial
                    - h.lofted_shell_load().0
                    - area * 0.008 * crate::materials::Material::STEEL.density)
                    .abs()
                    < 1e-7
            );
            assert_eq!(h.frames.len(), count);
            let mut net = FloodingNetwork::from_design(&h, 1.).unwrap();
            net.step(1. / 120.);
            assert!(net.total_water() > 0.);
            assert_eq!(
                loft_skin(&h, 24).unwrap(),
                loft_skin(&Hull::from_json(&h.to_json().unwrap()).unwrap(), 24).unwrap()
            );
        }
        assert!(h.insert_station(-0.75).is_err());
        h.refine_lofted_sections().unwrap();
        assert!(!h.sheet_holes().unwrap().is_empty());
        h.outlines.get_mut(&33).unwrap().port = Some([0., 0., 0.3, 0.3]);
        assert!(h.validate().is_err());
    }
}
