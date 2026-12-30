//! Гладкая поверхность над связанными участками настила.
//! Четверть площади каждого участка принадлежит его угловому узлу.
use super::{Floor, Vec3, WALL};
use crate::flooding::{sheet::root, WaterVertex};

#[derive(Clone, Copy, Default)]
struct Corner {
    water: f64,
    area: f64,
    reduction: f64,
    normal: Vec3,
}

// Углы от нижнего левого против часовой стрелки.
const EDGE: [(usize, usize); 4] = [(1, 2), (2, 3), (3, 0), (0, 1)];
impl Floor {
    // Градиент глубины для отрисовки. Сравниваем уклоны свободной
    // поверхности в мировой вертикали, чтобы сохранить покой при крене.
    // Крутой фронт не продолжаем сквозь стену или на соседнюю ступень.
    fn draw_slope(&self, i: usize, h: f64, up: Vec3) -> [f64; 2] {
        let t = &self.tiles[i];
        [0, 1].map(|axis| {
            let rest = -up[axis] / up.z;
            let slope = |dir: usize| {
                let j = t.near[dir];
                if j == WALL || (self.tiles[j].center.z - t.center.z).abs() > 1e-7 {
                    return None;
                }
                let other = &self.tiles[j];
                let d = self.depth(j);
                Some((d - h) / (other.center[axis] - t.center[axis]) - rest)
            };
            let change = match (slope(axis), slope(axis + 2)) {
                (Some(a), Some(b)) if a * b > 0. => a.signum() * a.abs().min(b.abs()),
                (Some(a), None) | (None, Some(a)) => a,
                _ => 0.,
            };
            rest + change
        })
    }

    pub(in crate::flooding) fn draw(
        &self,
        out: &mut Vec<WaterVertex>,
        up: Vec3,
        net: Option<&super::FloodingNetwork>,
    ) {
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
        // Ограничиваем наклон в сухой части клина. Поправки противоположных
        // углов взаимно сокращаются, даже если на полу всего миллиметр.
        for (i, t) in self.tiles.iter().enumerate() {
            if t.solid {
                continue;
            }
            let h = self.depth(i);
            let slope = if h > 0. { self.draw_slope(i, h, up) } else { [0.; 2] };
            for k in 0..4 {
                let a = &mut corner[root(&mut parent, 4 * i + k)];
                let r = offset(k, t.size);
                let rise = (slope[0] * r.x + slope[1] * r.y).clamp(-h, h);
                a.water += (h + rise) * t.area;
                a.area += t.area;
            }
        }
        let corners =
            |i: usize, parent: &mut [usize]| [0, 1, 2, 3].map(|k| root(parent, 4 * i + k));
        for (i, t) in self.tiles.iter().enumerate() {
            if t.solid {
                continue;
            }
            let ids = corners(i, &mut parent);
            let d = ids.map(|j| corner[j].water / corner[j].area);
            let n = Vec3::new(
                (d[0] + d[3] - d[1] - d[2]) * 0.5 * t.size[1],
                (d[0] + d[1] - d[2] - d[3]) * 0.5 * t.size[0],
                t.area,
            );
            // Общий узел не должен увлажнять сухой настил. Ограничиваем
            // сумму высот до 5h, оставляя в центре хотя бы h/2. Нормали
            // берём по плавному уклону до локальной коррекции объёма.
            let sum = d.iter().sum::<f64>();
            let h = self.depth(i);
            let reduction = if sum > 5. * h { 1. - 5. * h / sum } else { 0. };
            for j in ids {
                corner[j].reduction = corner[j].reduction.max(reduction);
                corner[j].normal += n;
            }
        }
        let mut start = out.len();
        let finish = |owner: usize, start: usize, out: &mut Vec<WaterVertex>| {
            if let Some(n) = net {
                let c = &n.compartments[owner];
                if c.layers.is_some() && start < out.len() {
                    n.fit_water_edge(owner, c, start, out);
                }
            }
        };
        for (i, t) in self.tiles.iter().enumerate() {
            if i > 0 && self.tiles[i - 1].owner != t.owner {
                finish(self.tiles[i - 1].owner, start, out);
                start = out.len();
            }
            if t.solid {
                continue;
            }
            let h = self.depth(i);
            if h <= 0. {
                continue;
            }
            let ids = corners(i, &mut parent);
            let depth = ids.map(|j| {
                let c = corner[j];
                (1. - c.reduction) * c.water / c.area
            });
            // Интеграл четырёх треугольников равен A (Σd + 2m) / 6.
            let middle = 3. * h - depth.iter().sum::<f64>() * 0.5;
            let points = [0, 1, 2, 3].map(|k| t.center + offset(k, t.size) + Vec3::z() * depth[k]);
            let center = t.center + Vec3::z() * middle;
            let normals = ids.map(|j| corner[j].normal.normalize());
            let center_normal = normals.iter().sum::<Vec3>().normalize();
            for (a, b) in EDGE {
                for (position, normal) in [
                    (points[a], normals[a]),
                    (points[b], normals[b]),
                    (center, center_normal),
                ] {
                    out.push(WaterVertex {
                        position,
                        normal,
                        uv: [(position.z - t.center.z).max(0.) as f32, 1.25],
                    });
                }
            }
            let mut face = |p: [Vec3; 3]| {
                let Some(normal) = (p[1] - p[0]).cross(&(p[2] - p[0])).try_normalize(1e-14) else {
                    return;
                };
                for position in p {
                    out.push(WaterVertex {
                        position,
                        normal,
                        uv: [(position.z - t.center.z).max(0.) as f32, 0.],
                    });
                }
            };
            let foot = |mut p: Vec3| {
                p.z = t.center.z;
                p
            };
            for (dir, (a, b)) in EDGE.into_iter().enumerate() {
                if t.near[dir] == WALL
                    || (t.center.z - self.tiles[t.near[dir]].center.z).abs() > 1e-7
                {
                    face([foot(points[a]), foot(points[b]), points[b]]);
                    face([foot(points[a]), points[b], points[a]]);
                }
            }
            face([foot(points[0]), foot(points[2]), foot(points[1])]);
            face([foot(points[0]), foot(points[3]), foot(points[2])]);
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
        if let Some(t) = self.tiles.last() {
            finish(t.owner, start, out);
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
        let bottom = t.center.z + self.depth(j);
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

// Для профильной палубы собираем только связанную поверхность. Разные
// отметки аппроксимации настила в графе не создают водопадов на стыках.
pub(in crate::flooding) fn draw_weather(
    net: &super::FloodingNetwork,
    hull: &crate::geometry::Hull,
    cut: &[bool],
    out: &mut Vec<WaterVertex>,
) -> bool {
    use super::{OpeningKind, Port, Tile, Water};
    if !net.weather_flow && net.profile_steps.is_empty() {
        return false;
    }
    let deck = hull.decks.iter().find(|d| d.follow_hull
        && d.x[0] <= hull.frames[0].station && d.x[1] >= hull.frames[hull.frames.len()-1].station
        && hull.decks.iter().all(|other| other.edge_height(0.) <= d.edge_height(0.)));
    let rim = hull.depth();
    let on_rim = deck.is_some_and(|d| d.camber==0. && d.controls().all(|p| (p[1]-rim).abs()<1e-7));
    let mut tile_id = vec![WALL; net.compartments.len()];
    let mut surface = Floor::default();
    for (i, c) in net.compartments.iter().enumerate() {
        if !c.weather_deck || cut[i] {
            continue;
        }
        tile_id[i] = surface.tiles.len();
        surface.tiles.push(Tile {
            // На плоских верхних настилах сохраняем собственную отметку.
            // Профиль восстанавливаем после сшивания общей поверхности.
            center: Vec3::new(c.center().x, c.y_center,
                if deck.is_some() && c.base_z < rim-1e-7 {0.} else {c.base_z}),
            size: [c.length, c.breadth],
            area: c.plan_area(),
            owner: i,
            solid: false,
            near: [WALL; 4],
            edge: [None; 4],
        });
        surface.water.push(Water {
            v: c.water,
            p: [0.; 2],
        });
        surface.wet |= c.water > 0.;
    }
    if !surface.wet {
        return true;
    }
    for o in &net.openings {
        let (Port::Compartment(a), Port::Compartment(b)) = (o.a, o.b) else {
            continue;
        };
        let (i, j) = (tile_id[a], tile_id[b]);
        if i == WALL || j == WALL || !o.open || o.kind != OpeningKind::Passage || o.span <= 0. {
            continue;
        }
        let (l, r) = (surface.tiles[i], surface.tiles[j]);
        let delta = r.center - l.center;
        let axis = usize::from(delta.y.abs() > delta.x.abs());
        if delta[1 - axis].abs() > 1e-7
            || (delta[axis].abs() - (l.size[axis] + r.size[axis]) * 0.5).abs() > 1e-7
            || (l.size[1 - axis] - r.size[1 - axis]).abs() > 1e-7
        {
            continue;
        }
        let dir = axis + if delta[axis] > 0. { 0 } else { 2 };
        surface.tiles[i].near[dir] = j;
        surface.tiles[j].near[dir ^ 2] = i;
    }
    let start = out.len();
    surface.draw(out, net.up, None);
    let mut spans = std::collections::BTreeMap::new();
    for v in &mut out[start..] {
        let p = &mut v.position;
        if let Some(deck) = deck {
            let span = spans.entry(p.x.to_bits()).or_insert_with(|| deck.span(Some(hull), p.x));
            if let Some(span) = *span {
                if on_rim || p.z < rim {
                    p.y = p.y.clamp(span.0, span.1);
                }
                if !on_rim && p.z < rim {
                    p.z += deck.height_with_span(p.x, p.y, span);
                }
            } else if !on_rim && p.z < rim {
                p.z += deck.edge_height(p.x);
            }
        }
        v.uv[1] = if v.uv[1] > 0. { 5. } else { 4. };
    }
    true
}
