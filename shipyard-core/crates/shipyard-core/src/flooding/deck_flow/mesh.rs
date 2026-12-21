//! Общие углы только через свободную грань. Четыре треугольника над
//! прямоугольником имеют среднюю глубину (2·среднее углов + центр)/3.
use super::{Floor, Vec3, WALL};
use crate::flooding::{sheet::root, WaterVertex};

#[derive(Clone, Copy, Default)]
struct Corner {
    sum: f64,
    count: usize,
    limit: Option<f64>,
}

// Углы от нижнего левого против часовой стрелки.
const EDGE: [(usize, usize); 4] = [(1, 2), (2, 3), (3, 0), (0, 1)];
impl Floor {
    pub(in crate::flooding) fn draw(&self, out: &mut Vec<WaterVertex>, up: Vec3) {
        if !self.wet {
            return;
        }
        let mut parent: Vec<_> = (0..4 * self.tiles.len()).collect();
        for (i, t) in self.tiles.iter().enumerate() {
            for axis in 0..2 {
                let j = t.near[axis];
                if j == WALL {
                    continue;
                }
                let (a, b) = EDGE[axis];
                let (c, d) = EDGE[axis + 2];
                for (u, v) in [(a, d), (b, c)] {
                    let r = root(&mut parent, 4 * i + u);
                    parent[r] = root(&mut parent, 4 * j + v);
                }
            }
        }
        let mut corner = vec![Corner::default(); parent.len()];
        let offset = |k: usize, s: [f64; 2]| {
            Vec3::new(
                if k == 1 || k == 2 { 0.5 } else { -0.5 } * s[0],
                if k >= 2 { 0.5 } else { -0.5 } * s[1],
                0.,
            )
        };
        for (i, t) in self.tiles.iter().enumerate() {
            let h = self.water[i].v / t.area;
            for k in 0..4 {
                let a = &mut corner[root(&mut parent, 4 * i + k)];
                a.sum += (h - up.dot(&offset(k, t.size)) / up.z).max(0.);
                a.count += 1;
                a.limit = Some(a.limit.map_or(1.5 * h, |x| x.min(1.5 * h)));
            }
        }
        for (i, t) in self.tiles.iter().enumerate() {
            let h = self.water[i].v / t.area;
            if h <= 0. {
                continue;
            }
            let mut middle = 3. * h;
            let points = [0, 1, 2, 3].map(|k| {
                let a = corner[root(&mut parent, 4 * i + k)];
                let depth = (a.sum / a.count as f64).min(a.limit.unwrap_or(0.));
                middle -= depth * 0.5;
                t.center + offset(k, t.size) + Vec3::z() * depth
            });
            let center = t.center + Vec3::z() * middle.max(0.);
            let mut face = |p: [Vec3; 3], top: bool| {
                let Some(normal) = (p[1] - p[0]).cross(&(p[2] - p[0])).try_normalize(1e-14) else {
                    return;
                };
                for position in p {
                    out.push(WaterVertex {
                        position,
                        normal,
                        uv: [
                            (position.z - t.center.z).max(0.) as f32,
                            if top { 1.25 } else { 0. },
                        ],
                    });
                }
            };
            let foot = |mut p: Vec3| {
                p.z = t.center.z;
                p
            };
            for (dir, (a, b)) in EDGE.into_iter().enumerate() {
                face([points[a], points[b], center], true);
                if t.near[dir] == WALL {
                    face([foot(points[a]), foot(points[b]), points[b]], false);
                    face([foot(points[a]), points[b], points[a]], false);
                }
            }
            face([foot(points[0]), foot(points[2]), foot(points[1])], false);
            face([foot(points[0]), foot(points[3]), foot(points[2])], false);
        }
    }
}
