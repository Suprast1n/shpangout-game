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
        self.draw_air(out);
        let mut parent: Vec<_> = (0..4 * self.tiles.len()).collect();
        for (i, t) in self.tiles.iter().enumerate() {
            for axis in 0..2 {
                let j = t.near[axis];
                if j == WALL || (self.tiles[j].center.z - t.center.z).abs() > 1e-7 {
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
                if t.near[dir] == WALL
                    || (t.center.z - self.tiles[t.near[dir]].center.z).abs() > 1e-7
                {
                    face([foot(points[a]), foot(points[b]), points[b]], false);
                    face([foot(points[a]), points[b], points[a]], false);
                }
            }
            face([foot(points[0]), foot(points[2]), foot(points[1])], false);
            face([foot(points[0]), foot(points[3]), foot(points[2])], false);
            for (dir, (a, b)) in EDGE.into_iter().enumerate() {
                let j = t.near[dir];
                if j == WALL || self.tiles[j].center.z >= t.center.z - 1e-7 {
                    continue;
                }
                let flow = if dir < 2 {
                    self.falls.get(&(i, j)).copied().unwrap_or(0.)
                } else {
                    -self.falls.get(&(j, i)).copied().unwrap_or(0.)
                };
                if flow > 1e-8 {
                    self.curtain(out, [points[a], points[b]], j, flow, up);
                }
            }
        }
    }

    // Геометрия листа воды на перепаде. Весь объём уже в решателе.
    // Скорость на кромке получаем из фактически перенесённого расхода.
    fn curtain(&self, out: &mut Vec<WaterVertex>, edge: [Vec3; 2], j: usize, flow: f64, up: Vec3) {
        let t = self.tiles[j];
        let mid = (edge[0] + edge[1]) * 0.5;
        let mut delta = t.center - mid;
        delta.z = 0.;
        let reach = delta.norm();
        if reach < 1e-8 {
            return;
        }
        let forward = delta / reach;
        let width = (edge[0] - edge[1]).xy().norm();
        let bottom = t.center.z + self.water[j].v / t.area;
        let drop = mid.z - bottom;
        if drop <= 1e-5 || width < 1e-8 {
            return;
        }
        let gravity = crate::GRAVITY * up.z;
        let time = (2. * drop / gravity).sqrt();
        // Критическая глубина на свободной кромке: q² = g h³.
        let speed = (gravity * flow / width).cbrt();
        let distance = (speed * time).min(reach * 1.7);
        let point = |u: f64, side: usize| {
            let mut position = edge[side] + forward * (distance * u);
            position.z += (bottom - position.z) * u * u;
            let normal = (forward * (2. * drop * u) + Vec3::z() * distance).normalize();
            WaterVertex {
                position,
                normal,
                uv: [(u * time) as f32, 18. + side as f32],
            }
        };
        for k in 0..6 {
            let (a, b) = (k as f64 / 6., (k + 1) as f64 / 6.);
            for (u, s) in [(a, 0), (a, 1), (b, 0), (b, 0), (a, 1), (b, 1)] {
                out.push(point(u, s));
            }
        }
    }
}
