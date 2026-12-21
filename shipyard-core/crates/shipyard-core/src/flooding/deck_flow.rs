//! Локальная мелкая вода на открытом настиле. Индексы отсеков и проёмов
//! остаются прежними. Подробное поле живёт только в новом рейсе.
use super::{hold, FloodingNetwork, OpeningKind, Port, Vec3, WaterSurface};
mod mesh;
mod transport;

const SPACING: f64 = 0.32;
const MAX_TILES: usize = 65536;
const WALL: usize = usize::MAX;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
struct Water {
    v: f64,
    p: [f64; 2], // горизонтальный импульс / плотность
}
impl Water {
    fn speed(&self) -> [f64; 2] {
        if self.v <= 1e-14 {
            [0.; 2]
        } else {
            self.p.map(|x| x / self.v)
        }
    }
    fn scale(&mut self, s: f64) {
        self.v *= s;
        self.p = self.p.map(|x| x * s);
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
struct Tile {
    center: Vec3,
    size: [f64; 2],
    area: f64,
    owner: usize,
    // Грани +X, +Y, −X, −Y. У проёма храним знак расхода в графе.
    near: [usize; 4],
    edge: [Option<(usize, f64)>; 4],
}

#[derive(Clone, Debug, PartialEq)]
struct Patch {
    start: usize,
    shape: [usize; 2],
    low: [f64; 2],
    dx: [f64; 2],
    volume: f64,
    p: [f64; 2],
    centroid: Vec3,
}
impl Patch {
    fn range(&self) -> std::ops::Range<usize> {
        self.start..self.start + self.shape[0] * self.shape[1]
    }
    fn index(&self, x: Vec3) -> usize {
        let [i, j] =
            [0, 1].map(|a| (((x[a] - self.low[a]) / self.dx[a]) as usize).min(self.shape[a] - 1));
        self.start + i + self.shape[0] * j
    }
    fn rim(&self, side: usize) -> Vec<usize> {
        let [nx, ny] = self.shape;
        let (start, n, step) = match side {
            0 => (0, nx, 1),
            1 => (nx - 1, ny, nx),
            2 => ((ny - 1) * nx, nx, 1),
            _ => (0, ny, nx),
        };
        (0..n).map(|k| self.start + start + k * step).collect()
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub(crate) struct Floor {
    patches: Vec<Option<Patch>>,
    tiles: Vec<Tile>,
    water: Vec<Water>,
    passages: Vec<usize>,
    managed: Vec<bool>,
    wet: bool,
    stopped: bool,
}

impl Floor {
    fn build(net: &FloodingNetwork, z: f64) -> Self {
        let mut f = Self::default();
        let mut widths = vec![0.; net.compartments.len()];
        let mut links = Vec::new();
        for (k, o) in net.openings.iter().enumerate() {
            if o.kind != OpeningKind::Passage {
                continue;
            }
            if let Some(link) = hold::floor_link(net, o, z) {
                for (i, w) in link.ids.into_iter().zip(link.widths) {
                    widths[i] = w;
                }
                links.push((k, link));
            }
        }
        f.managed.resize(net.openings.len(), false);
        for (i, c) in net.compartments.iter().enumerate() {
            f.patches.push(None);
            if c.weather_deck
                || !c.vented
                || (c.base_z - z).abs() > 1e-7
                || c.length.min(c.breadth) < 0.04
            {
                continue;
            }
            let width = widths[i].max(c.breadth);
            let shape = [c.length, width].map(|x| (x / SPACING).ceil().max(1.) as usize);
            let [nx, ny] = shape;
            if nx.saturating_mul(ny) > MAX_TILES - f.tiles.len() {
                return Self {
                    stopped: true,
                    ..Self::default()
                };
            }
            let dx = [c.length / nx as f64, width / ny as f64];
            let low = [c.x_start, c.y_center - width * 0.5];
            let start = f.tiles.len();
            for j in 0..ny {
                for x in 0..nx {
                    let k = f.tiles.len();
                    let center = Vec3::new(
                        low[0] + (x as f64 + 0.5) * dx[0],
                        low[1] + (j as f64 + 0.5) * dx[1],
                        z,
                    );
                    let near = [
                        if x + 1 < nx { k + 1 } else { WALL },
                        if j + 1 < ny { k + nx } else { WALL },
                        if x > 0 { k - 1 } else { WALL },
                        if j > 0 { k - nx } else { WALL },
                    ];
                    f.tiles.push(Tile {
                        center,
                        size: dx,
                        area: dx[0] * dx[1],
                        owner: i,
                        near,
                        edge: [None; 4],
                    });
                    f.water.push(Water {
                        v: c.water / (nx * ny) as f64,
                        p: [0.; 2],
                    });
                }
            }
            f.patches[i] = Some(Patch {
                start,
                shape,
                low,
                dx,
                volume: c.water,
                p: [0.; 2],
                centroid: c.center(),
            });
        }
        for (k, link) in links {
            let [a, b] = link.ids;
            let [sa, sb] = link.sides;
            let (Some(p), Some(q)) = (&f.patches[a], &f.patches[b]) else {
                continue;
            };
            let (l, r) = (p.rim(sa), q.rim(sb));
            let dir = (sa + 3) % 4;
            if l.len() != r.len()
                || l.iter().any(|&i| f.tiles[i].near[dir] != WALL)
                || r.iter().any(|&i| f.tiles[i].near[dir ^ 2] != WALL)
            {
                continue;
            }
            for (i, j) in l.into_iter().zip(r) {
                f.tiles[i].near[dir] = j;
                f.tiles[j].near[dir ^ 2] = i;
                f.tiles[i].edge[dir] = Some((k, 1.));
                f.tiles[j].edge[dir ^ 2] = Some((k, -1.));
            }
            f.passages.push(k);
            f.managed[k] = true;
        }
        f.collect();
        f
    }

    pub(super) fn handles(&self, k: usize) -> bool {
        self.managed.get(k) == Some(&true)
    }
    pub(super) fn active(&self) -> bool {
        !self.tiles.is_empty()
    }
    pub(super) fn wet(&self) -> bool {
        self.wet
    }
    fn patch(&self, i: usize) -> Option<&Patch> {
        self.patches.get(i)?.as_ref()
    }
    pub(super) fn contains(&self, i: usize) -> bool {
        self.patch(i).is_some()
    }
    pub(super) fn wettable(&self, p: Port) -> bool {
        matches!(p,Port::Compartment(i) if self.contains(i))
    }
    pub(super) fn current(&self, i: usize) -> Option<[f64; 2]> {
        let p = self.patch(i)?;
        Some(
            Water {
                v: p.volume,
                p: p.p,
            }
            .speed(),
        )
    }
    pub(super) fn surface(&self, i: usize, up: Vec3) -> Option<WaterSurface> {
        let p = self.patch(i)?;
        if p.volume <= 0. {
            return None;
        }
        Some(WaterSurface {
            centroid: p.centroid,
            elevation: self.level(i, p.centroid, up)?,
        })
    }
    pub(super) fn level(&self, i: usize, at: Vec3, up: Vec3) -> Option<f64> {
        let k = self.patch(i)?.index(at);
        let t = self.tiles[k];
        Some(up.x * at.x + up.y * at.y + up.z * (t.center.z + self.water[k].v / t.area))
    }
    pub(super) fn available(&self, i: usize, at: Vec3, sill: f64, up: Vec3) -> Option<f64> {
        let k = self.patch(i)?.index(at);
        let h = (self.level(i, at, up)? - sill) / up.z;
        Some((h * self.tiles[k].area).clamp(0., self.water[k].v))
    }
    pub(super) fn add(&mut self, p: Port, at: Vec3, u: Vec3, v: f64) {
        let Port::Compartment(i) = p else { return };
        let Some(p) = self.patch(i) else { return };
        // Билинейный отпечаток точки падения внутри принимающего участка.
        // В том числе при попадании ровно между двумя центрами.
        let [x, y] =
            [0, 1].map(|a| ((at[a] - p.low[a]) / p.dx[a] - 0.5).clamp(0., (p.shape[a] - 1) as f64));
        let k = p.start + x as usize + (y as usize) * p.shape[0];
        let stride = p.shape[0];
        let (x, y) = (x.fract(), y.fract());
        for (index, weight) in [
            (k, (1. - x) * (1. - y)),
            (k + 1, x * (1. - y)),
            (k + stride, (1. - x) * y),
            (k + stride + 1, x * y),
        ] {
            if weight <= 0. {
                continue;
            }
            let w = &mut self.water[index];
            w.v += v * weight;
            for a in 0..2 {
                w.p[a] += v * weight * u[a];
            }
        }
        self.wet = true;
    }
    pub(super) fn remove(&mut self, p: Port, at: Vec3, v: f64, local: bool) {
        let Port::Compartment(i) = p else { return };
        let Some(p) = self.patch(i) else { return };
        let k = p.index(at);
        if local && self.water[k].v > 0. {
            let scale = (1. - v / self.water[k].v).max(0.);
            self.water[k].scale(scale);
        }
        // Насос из общего запаса учтём при сведении баланса.
    }
    fn collect(&mut self) {
        self.wet = false;
        for p in self.patches.iter_mut().flatten() {
            p.volume = 0.;
            p.p = [0.; 2];
            p.centroid = Vec3::zeros();
            for k in p.range() {
                let w = self.water[k];
                if w.v <= 0. {
                    continue;
                }
                let t = &self.tiles[k];
                p.volume += w.v;
                for a in 0..2 {
                    p.p[a] += w.p[a];
                }
                p.centroid += (t.center + Vec3::z() * (0.5 * w.v / t.area)) * w.v;
            }
            if p.volume > 0. {
                p.centroid /= p.volume;
                self.wet = true;
            }
        }
    }
    pub(crate) fn hash_into(&self, mut mix: impl FnMut(u64)) {
        if self.stopped {
            mix(0x464c4f4f52);
        }
        if !self.wet {
            return;
        }
        for (k, w) in self.water.iter().enumerate().filter(|(_, w)| w.v > 0.) {
            mix(k as u64);
            for x in [w.v, w.p[0], w.p[1]] {
                mix(x.to_bits());
            }
        }
    }
}

impl FloodingNetwork {
    pub(super) fn prepare_floor(&mut self) {
        let Some(z) = self.flow_floor else { return };
        if !self.spatial || self.shallow_water || self.deck_flow.stopped {
            return;
        }
        if self.deck_flow.patches.is_empty() {
            self.deck_flow = Floor::build(self, z);
        }
        if self.up.z < 0.5
            || self.deck_flow.passages.iter().any(|&k| {
                self.openings
                    .get(k)
                    .map_or(true, |o| !o.open || o.patch_factor != 1.)
            })
        {
            self.deck_flow = Floor {
                stopped: true,
                ..Floor::default()
            };
        }
    }
    pub(super) fn sync_floor(&mut self) {
        let f = &mut self.deck_flow;
        if !f.active()
            || (!f.wet
                && !self
                    .compartments
                    .iter()
                    .enumerate()
                    .any(|(i, c)| c.water > 0. && f.contains(i)))
        {
            return;
        }
        // Сведение с графом после помп, перелива через верх и прочих источников.
        for (i, p) in f.patches.iter().enumerate() {
            let Some(p) = p else { continue };
            let v = self.compartments[i].water;
            let sum = p.range().map(|k| f.water[k].v).sum::<f64>();
            if sum == v {
                continue;
            }
            if sum > 0. {
                for k in p.range() {
                    f.water[k].scale(v / sum);
                }
            } else if v > 0. {
                let k = p.index(self.compartments[i].center());
                f.water[k].v = v;
            }
        }
        f.collect();
        if f.water
            .iter()
            .zip(&f.tiles)
            .any(|(w, t)| w.v > t.area * self.compartments[t.owner].height)
        {
            *f = Floor {
                stopped: true,
                ..Floor::default()
            };
            self.invalidate_surface_keys();
        }
    }
}

#[cfg(test)]
mod tests;
