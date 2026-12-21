//! Clip in panel coordinates, interpolating on the original shell triangles.
use super::{Hull, LoftMesh};
use crate::hydrostatics::Vec3;
use serde::{Deserialize, Serialize};
type UV = [f64; 2];
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Cut {
    pub rect: [f64; 4], // centre and radii on the developed panel
    pub shape: u8,      // ellipse, rectangle, diamond, custom
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub profile: Vec<UV>,
    pub fitting: u8, // open, grille, window, hatch
    pub mm: f64,
}
impl Cut {
    // Both clipping and the cover fan require a convex ring around the pivot.
    fn valid_profile(&self) -> bool {
        if self.shape != 3 {
            return self.shape < 3 && self.profile.is_empty();
        }
        let p = &self.profile;
        let n = p.len();
        (3..=32).contains(&n)
            && p.iter().flatten().all(|v| (-1.0..=1.0).contains(v))
            && (0..n).all(|i| {
                let j = (i + 1) % n;
                side(p[i], p[j], [0., 0.]) > 1e-6
                    && (0..n).all(|k| k == i || k == j || side(p[i], p[j], p[k]) > 1e-6)
            })
    }

    fn ring(&self) -> Vec<UV> {
        let [x, y, w, h] = self.rect;
        match self.shape {
            3 => self
                .profile
                .iter()
                .map(|[a, b]| [x + w * a, y + h * b])
                .collect(),
            1 => vec![
                [x - w, y - h],
                [x + w, y - h],
                [x + w, y + h],
                [x - w, y + h],
            ],
            2 => vec![[x, y - h], [x + w, y], [x, y + h], [x - w, y]],
            _ => (0..32)
                .map(|i| {
                    let a = f64::from(i) * std::f64::consts::TAU / 32.;
                    [x + w * a.cos(), y + h * a.sin()]
                })
                .collect(),
        }
    }
}
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Outline {
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub cuts: Vec<Cut>,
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
            && self.cuts.len() <= 8
            && (self.port.is_none() || self.cuts.is_empty())
            && self.cuts.iter().enumerate().all(|(i, c)| {
                let [x, y, w, h] = c.rect;
                c.fitting <= 3
                    && c.valid_profile()
                    && (1.0..=50.).contains(&c.mm)
                    && w > 0.
                    && h > 0.
                    && c.ring().iter().all(|&p| {
                        (0..n).all(|j| side(self.corners[j], self.corners[(j + 1) % n], p) > 1e-8)
                    })
                    && self.cuts[..i].iter().all(|q| {
                        let [a, b, u, v] = q.rect;
                        (a - x).abs() > w + u || (b - y).abs() > h + v
                    })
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
#[derive(Default)]
pub(crate) struct Fixture {
    pub area: f64,
    pub moment: Vec3,
    pub kind: u8,
    pub mm: f64,
}
type Fixtures = std::collections::BTreeMap<(usize, usize), Fixture>;
impl Hull {
    pub(crate) fn fixtures(&self) -> crate::Result<Fixtures> {
        let mut items = Fixtures::new();
        if self
            .outlines
            .values()
            .any(|o| o.cuts.iter().any(|c| c.fitting != 0))
        {
            self.cut_mesh(super::loft::full_skin(self, 24)?, true, &mut items);
        }
        Ok(items)
    }

    pub(super) fn trimmed(&self, mesh: LoftMesh, holes: bool) -> LoftMesh {
        self.cut_mesh(mesh, holes, &mut Fixtures::new())
    }
    fn cut_mesh(&self, mut mesh: LoftMesh, holes: bool, items: &mut Fixtures) -> LoftMesh {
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
                let mut kept = if let Some([x, y, w, h]) = shape.port {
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
                for (id, cut) in shape.cuts.iter().enumerate() {
                    let ring = cut.ring();
                    let [x, y, w, h] = cut.rect;
                    let mut next = Vec::new();
                    for poly in kept {
                        if (0..2).any(|axis| {
                            let c = [x, y][axis];
                            let r = [w, h][axis];
                            poly.iter().all(|v| v.uv[axis] <= c - r)
                                || poly.iter().all(|v| v.uv[axis] >= c + r)
                        }) {
                            next.push(poly);
                            continue;
                        }
                        let (inside, out) = clip(poly, &ring);
                        next.extend(out);
                        if cut.fitting == 0 {
                            removed.push(inside);
                        } else if holes {
                            for j in 2..inside.len() {
                                let (a, b, c) = (inside[0].p, inside[j - 1].p, inside[j].p);
                                let area = (b - a).cross(&(c - a)).norm() * 0.5;
                                if area > 1e-10 {
                                    let f = items.entry((key, id)).or_default();
                                    f.area += area;
                                    f.moment += (a + b + c) * (area / 3.);
                                    f.kind = cut.fitting;
                                    f.mm = cut.mm;
                                }
                            }
                        }
                    }
                    kept = next;
                }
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
    fn fixtures_share_pressure_and_preserve_the_opening_area() {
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
        let mut flows = Vec::new();
        for kind in 0..4 {
            h.outlines.insert(
                33,
                Outline {
                    corners: vec![[0., 0.], [1., 0.], [1., 1.], [0., 1.]],
                    port: None,
                    cuts: vec![Cut {
                        profile: vec![],
                        shape: 1,
                        fitting: kind,
                        rect: [0.5, 0.5, 0.15, 0.15],
                        mm: 6.,
                    }],
                },
            );
            let mut net = FloodingNetwork::from_design(&h, 0.7).unwrap();
            net.step(1. / 120.);
            flows.push(net.total_water());
            if kind >= 2 {
                assert_eq!(net.total_water(), 0.);
                let idx = net
                    .openings
                    .iter()
                    .position(|o| o.name.ends_with("33.0"))
                    .unwrap();
                net.openings[idx].open = true;
                net.step(1. / 120.);
                assert!(net.total_water() > 0.);
            }
            if kind == 2 {
                let mut medium = FloodingNetwork::from_design(&h, 1.3).unwrap();
                medium.step(1. / 120.);
                assert!(medium.openings.iter().any(|o| o.cracked && !o.open));
                let mut deep = FloodingNetwork::from_design(&h, 2.4).unwrap();
                deep.step(1. / 120.);
                assert!(deep.openings.iter().any(|o| o.shattered && o.open));
                h.outlines.get_mut(&33).unwrap().cuts[0].mm = 12.;
                let mut thick = FloodingNetwork::from_design(&h, 2.4).unwrap();
                thick.step(1. / 120.);
                assert!(!thick.openings.iter().any(|o| o.cracked));
            }
        }
        println!("flow per tick {flows:?}");
        assert!(flows[0] > 0. && flows[1] > 0.);
        let o = h.outlines.get_mut(&33).unwrap();
        o.cuts.push(Cut {
            profile: vec![],
            shape: 2,
            fitting: 2,
            rect: [0.85, 0.5, 0.08, 0.1],
            mm: 10.,
        });
        assert!(o.valid());
        o.cuts[1].shape = 3;
        o.cuts[1].profile = vec![[-1., -1.], [1., -1.], [1., 0.], [0., 1.], [-1., 0.]];
        assert!(o.valid());
        let json = serde_json::to_string(o).unwrap();
        assert_eq!(&serde_json::from_str::<Outline>(&json).unwrap(), o);
        let mut bad = o.clone();
        bad.cuts[1].profile[3] = [0., -0.1];
        assert!(!bad.valid());
        bad.cuts[1].profile[3] = [0., 1.1];
        assert!(!bad.valid());
        assert_eq!(h.fixtures().unwrap().len(), 2);
        h.outlines.get_mut(&33).unwrap().cuts[1].rect[0] = 0.5;
        assert!(h.validate().is_err());
    }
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
                cuts: vec![],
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
