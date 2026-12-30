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
    fn sweep(&self, n: &FloodingNetwork, wall: &Wall, changes: &mut Changes) {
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
            for pair in cuts.windows(2) {
                let mid = 0.5 * (pair[0] + pair[1]);
                let half = 0.5 * (pair[1] - pair[0]);
                let mut dv = 0.;
                let mut m = [0.; 2];
                for (x, wx) in GAUSS {
                    let s = u + 0.5 * width * x;
                    for (t, wz) in GAUSS {
                        let shift = self.offset(s, mid + half * t);
                        let v = shift * (0.5 * width * half * wx * wz);
                        dv += v;
                        m[axis] += v * (xy[axis] + 0.5 * shift);
                        m[1 - axis] += v * s;
                    }
                }
                for (i, sign) in [(minus, 1.), (plus, -1.)] {
                    let c = &n.compartments[i];
                    let index = (((mid - c.base_z) / c.height * N as f64) as usize).min(N - 1);
                    let d = &mut changes.entry(i).or_default()[index];
                    d.volume[axis] += sign * dv;
                    for (v, delta) in d.moment.iter_mut().zip(m) {
                        *v += sign * delta;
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
        if !self.bracing.coupled {
            return;
        }
        let walls = &self.bracing.walls;
        let mut shapes = Vec::new();
        for (slot, w) in walls.iter().enumerate() {
            if w.panels.is_empty() {
                continue;
            }
            // Детальный настил хранит воду и импульс в собственных столбцах.
            // Нельзя одновременно пересчитывать их как прямоугольный отсек.
            if w.panels.iter().any(|&p| {
                let o = &self.openings[self.panels[p].seam];
                [o.a, o.b]
                    .iter()
                    .any(|&v| matches!(v,Port::Compartment(i) if self.deck_flow.contains(i)))
            }) {
                continue;
            }
            shapes.push((slot, Shape::new(self, w), false));
        }
        if shapes.is_empty() {
            return;
        }
        // Если жидкость заперта, ограничиваем ход только соседних листов.
        // В каждом повторе замораживается хотя бы одна новая стенка.
        let layers = loop {
            let mut changes = Changes::new();
            for (slot, s, _) in &shapes {
                s.sweep(self, &walls[*slot], &mut changes);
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
                } else if let Some(l) = Layers::new(&self.compartments[i], &data) {
                    layers.push((i, Some(l)));
                } else {
                    locked.insert(i);
                }
            }
            if locked.is_empty() {
                break layers;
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
                return;
            }
        };
        for (slot, s, _) in shapes {
            self.bracing.walls[slot].accepted = Some(s);
        }
        for (i, l) in layers {
            self.compartments[i].layers = l;
            if let Some(key) = self.surface_keys.get_mut(i) {
                *key = [u64::MAX; 4];
            }
            self.refresh_surface(i);
        }
    }
}
