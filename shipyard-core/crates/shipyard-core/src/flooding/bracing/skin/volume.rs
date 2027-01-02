//! Один и тот же вытесненный объём зачисляется с противоположными знаками.
//! Перемещение металла само по себе никогда не переносит воду через стену.
use super::{FloodingNetwork, Port, Shape, Wall};
use crate::flooding::layers::{Change, Layers, N};
use std::collections::{BTreeMap, BTreeSet};

type Changes = BTreeMap<usize, Box<[Change; N]>>;

// Трёхточечная квадратура Гаусса. Внутри пролёта прогиб — полином
// степени не выше четырёх по каждой из координат.
const GAUSS: [(f64, f64); 3] = [
    (-0.7745966692414834, 5. / 9.),
    (0., 8. / 9.),
    (0.7745966692414834, 5. / 9.),
];

impl Shape {
    fn sweep(
        &self,
        n: &FloodingNetwork,
        wall: &Wall,
        changes: &mut Changes,
        columns: &mut Changes,
    ) {
        let axis = wall.axis;
        for &j in &wall.panels {
            let p = &n.panels[j];
            let o = &n.openings[p.seam];
            let (Port::Compartment(a), Port::Compartment(b), Some(xy)) = (o.a, o.b, o.xy) else {
                continue;
            };
            let u = xy[1 - axis];
            let width = o.area / o.span;
            let bottom = o.z - o.span * 0.5;
            let top = bottom + p.height_m;
            let (minus, plus) =
                if n.compartments[a].center()[axis] < n.compartments[b].center()[axis] {
                    (a, b)
                } else {
                    (b, a)
                };
            // Совмещаем разрезы по высоте даже у отсеков с разными настилами.
            let mut cuts = vec![bottom, top];
            for i in [minus, plus] {
                let c = &n.compartments[i];
                for k in 1..N {
                    let z = c.base_z + c.height * (k as f64 / N as f64);
                    if z > bottom && z < top {
                        cuts.push(z);
                    }
                }
            }
            cuts.extend(
                self.z
                    .iter()
                    .map(|l| l.0)
                    .filter(|&z| z > bottom && z < top),
            );
            cuts.sort_by(f64::total_cmp);
            cuts.dedup();
            // Нужен один интеграл для обоих помещений и столбцов у листа.
            // Разрезы двух настилов могут не совпадать.
            let mut across = vec![u - 0.5 * width, u + 0.5 * width];
            for i in [minus, plus] {
                n.deck_flow.wall_cuts(i, axis, &mut across);
            }
            across.sort_by(f64::total_cmp);
            across.dedup_by(|a, b| (*a - *b).abs() < 1e-10);
            for span in across.windows(2) {
                let du = if across.len() == 2 {
                    width
                } else {
                    span[1] - span[0]
                };
                let u = if across.len() == 2 {
                    u
                } else {
                    (span[0] + span[1]) * 0.5
                };
                let column = |i: usize| {
                    let mut at = n.compartments[i].center();
                    at[axis] = xy[axis];
                    at[1 - axis] = u;
                    at.z = n.compartments[i].base_z;
                    n.deck_flow.wall_tile(i, at)
                };
                let (Ok(left), Ok(right)) = (column(minus), column(plus)) else {
                    continue;
                };
                for pair in cuts.windows(2) {
                    let mid = 0.5 * (pair[0] + pair[1]);
                    let half = 0.5 * (pair[1] - pair[0]);
                    let mut dv = 0.;
                    let mut m = [0.; 2];
                    for (x, wx) in GAUSS {
                        let s = u + 0.5 * du * x;
                        for (t, wz) in GAUSS {
                            let shift = self.offset(s, mid + half * t);
                            let v = shift * (0.5 * du * half * wx * wz);
                            dv += v;
                            m[axis] += v * (xy[axis] + 0.5 * shift);
                            m[1 - axis] += v * s;
                        }
                    }
                    for ((i, sign), tile) in
                        [(minus, 1.), (plus, -1.)].into_iter().zip([left, right])
                    {
                        let c = &n.compartments[i];
                        let index = (((mid - c.base_z) / c.height * N as f64) as usize).min(N - 1);
                        let accumulate = |map: &mut Changes, key| {
                            let d = &mut map.entry(key).or_default()[index];
                            d.volume[axis] += sign * dv;
                            for (v, delta) in d.moment.iter_mut().zip(m) {
                                *v += sign * delta;
                            }
                        };
                        accumulate(changes, i);
                        if let Some(k) = tile {
                            accumulate(columns, k);
                        }
                    }
                }
            }
        }
    }

    fn flat(&mut self) {
        self.plate.fill(0.);
        for line in self.x.iter_mut().chain(&mut self.z) {
            line.1 = 0.;
        }
    }
}

impl FloodingNetwork {
    pub(in crate::flooding) fn update_wall_volumes(&mut self) {
        if !self.bracing.coupled && !self.intrusion.waiting {
            return;
        }
        let walls = &self.bracing.walls;
        let mut shapes = Vec::new();
        for (slot, w) in walls.iter().enumerate() {
            if !self.bracing.coupled || w.panels.is_empty() {
                continue;
            }
            // При воспроизведении старого рецепта детальный настил был жёстким.
            if !self.bracing.local
                && w.panels.iter().any(|&p| {
                    let o = &self.openings[self.panels[p].seam];
                    [o.a, o.b]
                        .iter()
                        .any(|&v| matches!(v,Port::Compartment(i) if self.deck_flow.contains(i)))
                })
            {
                continue;
            }
            shapes.push((slot, Shape::new(self, w), false));
        }
        if shapes.is_empty() && !self.intrusion.waiting {
            return;
        }
        // Если жидкость заперта, ограничиваем ход только соседних листов.
        // В каждом повторе замораживается хотя бы одна новая стенка.
        let (mut shell, mut waiting) = self.shell_step();
        let mut held_rooms = BTreeSet::new();
        let (layers, storage) = loop {
            let mut columns = if self.deck_flow.active() {
                shell.columns.clone()
            } else {
                Changes::new()
            };
            let mut changes = shell.rooms.clone();
            for (slot, s, _) in &shapes {
                s.sweep(self, &walls[*slot], &mut changes, &mut columns);
            }
            let mut locked = BTreeSet::new();
            let mut layers = Vec::new();
            for (i, data) in changes {
                if data
                    .iter()
                    .all(|d| d.volume == [0.; 2] && d.moment == [0.; 2])
                {
                    // Даже при возврате в исходную плоскость лист может
                    // вытеснить воду, заполнившую расширившееся помещение.
                    let c = &self.compartments[i];
                    if c.water <= c.plan_area() * c.height {
                        layers.push((i, None));
                    } else {
                        locked.insert(i);
                    }
                } else if let Some(l) = Layers::new(&self.compartments[i], &data, i, &shell) {
                    layers.push((i, Some(l)));
                } else {
                    locked.insert(i);
                }
            }
            let storage = self
                .deck_flow
                .wall_storage(&self.compartments, columns, &mut locked);
            if locked.is_empty() {
                break (layers, storage);
            }
            let mut retry = false;
            for (slot, s, held) in &mut shapes {
                let w = &walls[*slot];
                if *held
                    || !w.panels.iter().any(|&j| {
                        let o = &self.openings[self.panels[j].seam];
                        [o.a, o.b]
                            .iter()
                            .any(|v| matches!(v,Port::Compartment(i) if locked.contains(i)))
                    })
                {
                    continue;
                }
                if let Some(old) = &w.accepted {
                    let gaps = std::mem::take(&mut s.seams);
                    *s = old.clone();
                    s.seams = gaps;
                } else {
                    s.flat();
                }
                *held = true;
                retry = true;
            }
            if !retry {
                // У заполненного столбца настила сохраняем уже принятый прогиб.
                // Соседние помещения могут принять свой ход независимо.
                for i in locked {
                    if !shell.rooms.contains_key(&i) || !held_rooms.insert(i) {
                        continue;
                    }
                    shell.rooms.insert(
                        i,
                        self.intrusion
                            .applied
                            .rooms
                            .get(&i)
                            .cloned()
                            .unwrap_or_default(),
                    );
                    for j in i * N..(i + 1) * N {
                        if let Some(old) = self.intrusion.applied.fine.get(&j) {
                            shell.fine.insert(j, old.clone());
                        } else {
                            shell.fine.remove(&j);
                        }
                    }
                    if self.deck_flow.active() {
                        for (&k, data) in &mut shell.columns {
                            if self.deck_flow.column_owner(k) == i {
                                *data = self
                                    .intrusion
                                    .applied
                                    .columns
                                    .get(&k)
                                    .cloned()
                                    .unwrap_or_default();
                            }
                        }
                    }
                    waiting = true;
                    retry = true;
                }
                if !retry {
                    return;
                }
            }
        };
        self.intrusion.applied = shell;
        self.intrusion.waiting = waiting;
        for (slot, s, _) in shapes {
            self.bracing.walls[slot].accepted = Some(s);
        }
        self.deck_flow.apply_storage(storage, &self.compartments);
        // Если волна дошла до притолоки, перед первым переносом обновляем
        // выбор между общим фронтом и затопленным отверстием.
        if self.bracing.local {
            self.deck_flow.update_gates(&self.openings);
        }
        for (i, l) in layers {
            self.compartments[i].layers = l;
            if let Some(key) = self.surface_keys.get_mut(i) {
                *key = [u64::MAX; 4];
            }
            if self.spatial {
                self.refresh_surface(i);
            }
        }
    }
}
