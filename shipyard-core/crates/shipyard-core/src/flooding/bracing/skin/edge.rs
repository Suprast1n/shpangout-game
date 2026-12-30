//! Доводим кромку зеркала до листа. Исходная сетка часто имеет только
//! две точки на многометровом пролёте, где обе кромки закреплены.
use super::{FloodingNetwork, Port, Shape};
use crate::flooding::{Compartment, WaterVertex};

struct Edge<'a> {
    axis: usize,
    at: f64,
    reach: f64,
    shape: &'a Shape,
}

impl Edge<'_> {
    fn shift(&self, v: &mut WaterVertex) {
        let p = v.position;
        let u = p[1 - self.axis];
        let h = p.z;
        let s = self.shape;
        if u < s.x[0].0 || u > s.x[s.x.len() - 1].0 || h < s.z[0].0 || h > s.z[s.z.len() - 1].0 {
            return;
        }
        let weight = (1. - (p[self.axis] - self.at).abs() / self.reach).max(0.);
        v.position[self.axis] += weight * s.offset(u, h);
    }
}

fn refine(t: [WaterVertex; 3], edges: &[Edge<'_>], depth: u8, out: &mut Vec<WaterVertex>) {
    let mut biggest = 0.12;
    let mut split = None;
    if depth < 12 {
        for k in 0..3 {
            let span = (t[k].position - t[(k + 1) % 3].position).abs();
            for w in edges {
                let d = span[1 - w.axis].max(span.z);
                if d > biggest {
                    biggest = d;
                    split = Some(k);
                }
            }
        }
    }
    if let Some(i) = split {
        let (a, b, c) = (t[i], t[(i + 1) % 3], t[(i + 2) % 3]);
        let m = WaterVertex {
            position: (a.position + b.position) * 0.5,
            normal: a.normal,
            uv: [(a.uv[0] + b.uv[0]) * 0.5, a.uv[1]],
        };
        refine([a, m, c], edges, depth + 1, out);
        refine([m, b, c], edges, depth + 1, out);
    } else {
        for mut v in t {
            for w in edges {
                w.shift(&mut v);
            }
            out.push(v);
        }
    }
}

impl FloodingNetwork {
    pub(in crate::flooding) fn fit_water_edge(
        &self,
        i: usize,
        c: &Compartment,
        start: usize,
        out: &mut Vec<WaterVertex>,
    ) {
        let mut edges = Vec::new();
        for wall in &self.bracing.walls {
            let Some(shape) = &wall.accepted else {
                continue;
            };
            for &j in &wall.panels {
                let o = &self.openings[self.panels[j].seam];
                if ![o.a, o.b].contains(&Port::Compartment(i)) {
                    continue;
                }
                let axis = wall.axis;
                let at = self.opening_center(o)[axis];
                edges.push(Edge {
                    axis,
                    at,
                    reach: [c.length, c.breadth][axis],
                    shape,
                });
                break;
            }
        }
        if edges.is_empty() {
            return;
        }
        let src = out.split_off(start);
        for t in src.chunks_exact(3) {
            refine([t[0], t[1], t[2]], &edges, 0, out);
        }
    }
}
