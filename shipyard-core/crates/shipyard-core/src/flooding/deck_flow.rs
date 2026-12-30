//! Локальная мелкая вода на открытом настиле. Индексы отсеков и проёмов
//! остаются прежними. Подробное поле живёт только в новом рейсе.
use super::{hold, FloodingNetwork, OpeningKind, Port, Vec3, WaterSurface};
mod distribution;
mod flight;
pub(super) mod layout;
pub(crate) mod levels;
pub(super) mod meeting;
pub(super) mod mesh;
mod plume;
mod ports;
pub(super) mod reflection;
mod storage;
mod strike;
pub(super) mod transport;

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
    solid: bool,
    // Грани +X, +Y, −X, −Y. У проёма храним знак расхода в графе.
    near: [usize; 4],
    edge: [Option<(usize, f64)>; 4],
}

#[derive(Clone, Debug, PartialEq)]
struct Patch {
    start: usize,
    shape: [usize; 2],
    axes: [layout::Axis; 2],
    volume: f64,
    p: [f64; 2],
    centroid: Vec3,
    // Высота, при которой последнее сведение не выявило переполнения.
    // После локального притока или отбора распределение нужно проверить снова.
    checked_height: Option<f64>,
}
impl Patch {
    fn range(&self) -> std::ops::Range<usize> {
        self.start..self.start + self.shape[0] * self.shape[1]
    }
    fn index(&self, x: Vec3) -> usize {
        let [i, j] = [0, 1].map(|a| self.axes[a].index(x[a]));
        self.start + i + self.shape[0] * j
    }
    fn measure(&mut self, tiles: &[Tile], water: &[Water], height: f64, cols: &storage::Columns) {
        self.volume = 0.;
        self.p = [0.; 2];
        self.centroid = Vec3::zeros();
        self.checked_height = Some(height);
        for k in self.range() {
            let w = water[k];
            if w.v <= 0. {
                continue;
            }
            let t = &tiles[k];
            let limit = match cols.get(k) {
                Some(Some(s)) => s.end[super::layers::N - 1],
                _ => t.area * height,
            };
            if w.v > limit {
                self.checked_height = None;
            }
            self.volume += w.v;
            for a in 0..2 {
                self.p[a] += w.p[a];
            }
            self.centroid += storage::centroid(cols, k, t, w.v) * w.v;
        }
        if self.volume > 0. {
            self.centroid /= self.volume;
        }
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
    storage: storage::Columns,
    strikes: strike::Faces,
    passages: Vec<usize>,
    gates: Vec<layout::Gate>,
    managed: Vec<bool>,
    // Подписанный расход на гранях со скачком дна за текущий тик.
    falls: std::collections::BTreeMap<(usize, usize), f64>,
    air: Vec<flight::Flight>,
    // После переноса известны число и суммарный объём оставшихся порций.
    // Брызги и новые выпуски дописываются за этой границей.
    air_prefix: (usize, f64),
    ballistic: bool,
    sequence: u64,
    impact: f64,
    wet: bool,
    stopped: bool,
}

impl Floor {
    fn build(net: &FloodingNetwork, z: f64) -> Self {
        let mut f = Self { ballistic: net.ballistic_hatch, ..Self::default() };
        let mut widths = vec![0.; net.compartments.len()];
        let mut links = Vec::new();
        for (k, o) in net.openings.iter().enumerate() {
            let link = match o.kind {
                OpeningKind::Passage => hold::floor_link(net, o, z),
                OpeningKind::Door if net.floor_posts.is_some() => {
                    let mut door = o.clone();
                    door.open = true;
                    hold::floor_link(net, &door, z)
                }
                _ => None,
            };
            if let Some(link) = link {
                for (i, w) in link.ids.into_iter().zip(link.widths) {
                    widths[i] = w;
                }
                links.push((k, link));
            }
        }
        // Общие линии поперёк стыка сохраняют совпадение граней.
        let mut lines: Vec<_> = net
            .floor_posts
            .iter()
            .chain(net.flow_levels.iter().map(|l| &l.posts))
            .flatten()
            .copied()
            .collect();
        lines.extend(
            net.profile_steps
                .iter()
                .map(|s| [s.a[0], s.a[1], s.b[0], s.b[1]]),
        );
        let cuts = layout::cuts(&lines);
        f.managed.resize(net.openings.len(), false);
        for (i, c) in net.compartments.iter().enumerate() {
            f.patches.push(None);
            let Some(posts) = net.posts_at(c.base_z) else {
                continue;
            };
            let z = c.base_z;
            if c.weather_deck || !c.vented || c.length.min(c.breadth) < 0.04 {
                continue;
            }
            let width = widths[i].max(c.breadth);
            let low = [c.x_start, c.y_center - width * 0.5];
            let axes = [0, 1].map(|a| layout::Axis::new(low[a], [c.length, width][a], &cuts[a]));
            let shape = [axes[0].n, axes[1].n];
            let [nx, ny] = shape;
            if nx.saturating_mul(ny) > MAX_TILES - f.tiles.len() {
                return Self {
                    stopped: true,
                    ..Self::default()
                };
            }
            let mut free_area = 0.;
            let local: Vec<_> = posts
                .iter()
                .filter(|p| {
                    p[0] < low[0] + c.length
                        && p[1] < low[1] + width
                        && p[2] > low[0]
                        && p[3] > low[1]
                })
                .collect();
            let stairs: Vec<_> = net
                .profile_steps
                .iter()
                .filter(|s| {
                    (z - net.flow_floor.unwrap_or(z)).abs() < 1e-7
                        && s.a[0] < low[0] + c.length
                        && s.a[1] < low[1] + width
                        && s.b[0] > low[0]
                        && s.b[1] > low[1]
                })
                .collect();
            let start = f.tiles.len();
            for j in 0..ny {
                for x in 0..nx {
                    let k = f.tiles.len();
                    let (cx, sx) = axes[0].band(x);
                    let (cy, sy) = axes[1].band(j);
                    let bed = stairs
                        .iter()
                        .filter(|s| s.covers(0, cx) && s.covers(1, cy))
                        .map(|s| s.a[2])
                        .fold(z, f64::max);
                    let center = Vec3::new(cx, cy, bed);
                    let dx = [sx, sy];
                    let solid = local
                        .iter()
                        .any(|p| cx > p[0] && cy > p[1] && cx < p[2] && cy < p[3]);
                    if !solid {
                        free_area += sx * sy;
                    }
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
                        solid,
                        near,
                        edge: [None; 4],
                    });
                    f.water.push(Water {
                        v: c.water / (nx * ny) as f64,
                        p: [0.; 2],
                    });
                }
            }
            if !lines.is_empty() {
                if free_area == 0. && c.water > 0. {
                    return Self {
                        stopped: true,
                        ..Self::default()
                    };
                }
                for k in start..f.tiles.len() {
                    f.water[k].v = if f.tiles[k].solid {
                        0.
                    } else {
                        c.water * f.tiles[k].area / free_area
                    };
                }
            }
            f.patches[i] = Some(Patch {
                start,
                shape,
                axes,
                volume: c.water,
                p: [0.; 2],
                centroid: c.center(),
                checked_height: None,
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
            let door = net.openings[k].kind == OpeningKind::Door;
            let mut pairs = Vec::new();
            for (i, j) in l.into_iter().zip(r) {
                if f.tiles[i].solid || f.tiles[j].solid {
                    continue;
                }
                if door {
                    pairs.push((i, j));
                } else {
                    f.tiles[i].near[dir] = j;
                    f.tiles[j].near[dir ^ 2] = i;
                }
                f.tiles[i].edge[dir] = Some((k, 1.));
                f.tiles[j].edge[dir ^ 2] = Some((k, -1.));
            }
            if door {
                f.gates.push(layout::Gate {
                    k,
                    direction: dir,
                    pairs,
                });
            } else {
                f.passages.push(k);
                f.managed[k] = true;
            }
        }
        for i in 0..f.tiles.len() {
            if !f.tiles[i].solid {
                continue;
            }
            for (d, j) in f.tiles[i].near.into_iter().enumerate() {
                if j != WALL {
                    f.tiles[j].near[d ^ 2] = WALL;
                }
            }
            f.tiles[i].near = [WALL; 4];
        }
        if net.floor_strikes && net.floor_reflection {
            f.strikes = f.strike_faces(net);
        }
        f.collect(&net.compartments);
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
    pub(super) fn filled_by_post(&self, i: usize) -> bool {
        self.patch(i)
            .is_some_and(|p| p.range().all(|k| self.tiles[k].solid))
    }
    pub(super) fn blocked(&self, i: usize, at: Vec3) -> bool {
        self.patch(i).is_some_and(|p| self.tiles[p.index(at)].solid)
    }
    pub(super) fn level(&self, i: usize, at: Vec3, up: Vec3) -> Option<f64> {
        let k = self.patch(i)?.index(at);
        let t = self.tiles[k];
        Some(up.x * at.x + up.y * at.y + up.z * (t.center.z + self.depth(k)))
    }
    pub(super) fn available(&self, i: usize, at: Vec3, sill: f64, up: Vec3) -> Option<f64> {
        let k = self.patch(i)?.index(at);
        let h = (self.level(i, at, up)? - sill) / up.z;
        let v = self.water[k].v;
        if let Some(Some(s)) = self.storage.get(k) {
            let below = s.volume((self.depth(k) - h).max(0.));
            return Some((v - below).clamp(0., v));
        }
        Some((h * self.tiles[k].area).clamp(0., v))
    }
    pub(super) fn add(&mut self, p: Port, at: Vec3, u: Vec3, v: f64) {
        let Port::Compartment(i) = p else { return };
        let Some(Some(p)) = self.patches.get_mut(i) else { return };
        // Билинейный отпечаток точки падения внутри принимающего участка.
        // В том числе при попадании ровно между двумя центрами.
        let [x, y] = [0, 1].map(|a| p.axes[a].fractional(at[a]));
        let k = p.start + x as usize + (y as usize) * p.shape[0];
        let stride = p.shape[0];
        let (x, y) = (x.fract(), y.fract());
        let stencil = [
            (k, (1. - x) * (1. - y)),
            (k + 1, x * (1. - y)),
            (k + stride, (1. - x) * y),
            (k + stride + 1, x * y),
        ];
        let Some(anchor) = p.free_index(&self.tiles, at) else {
            return;
        };
        p.checked_height = None;
        let inside = self.tiles[p.index(at)].solid;
        for (index, weight) in stencil {
            if weight <= 0. {
                continue;
            }
            // Не переносим часть струи под опору или по диагонали за её угол.
            let index = if self.tiles[index].solid || inside {
                anchor
            } else {
                index
            };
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
        let Some(Some(p)) = self.patches.get_mut(i) else { return };
        let k = p.index(at);
        if local && self.water[k].v > 0. {
            let scale = (1. - v / self.water[k].v).max(0.);
            p.checked_height = None;
            self.water[k].scale(scale);
        }
        // Насос из общего запаса учтём при сведении баланса.
    }
    fn collect(&mut self, compartments: &[super::Compartment]) {
        self.wet = !self.air.is_empty();
        for (patch, c) in self.patches.iter_mut().zip(compartments) {
            let Some(p) = patch else { continue };
            p.measure(&self.tiles, &self.water, c.height, &self.storage);
            self.wet |= p.volume > 0.;
        }
    }
    pub(crate) fn hash_into(&self, mut mix: impl FnMut(u64)) {
        if self.sequence != 0 {
            mix(self.sequence);
        }
        if !self.air.is_empty() {
            mix(0x464c49474854);
            mix(self.air.len() as u64);
            for f in &self.air {
                f.hash(&mut mix);
            }
        }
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
    pub(super) fn prepare_floor(&mut self, dt: f64) {
        let Some(z) = self.flow_floor else { return };
        if !self.spatial || self.shallow_water || self.deck_flow.stopped {
            return;
        }
        if self.deck_flow.patches.is_empty() {
            self.deck_flow = Floor::build(self, z);
        }
        self.deck_flow.falls.clear();
        self.deck_flow.update_gates(&self.openings);
        if self.up.z < 0.5
            || self.deck_flow.passages.iter().any(|&k| {
                self.openings
                    .get(k)
                    .map_or(true, |o| !o.open || o.patch_factor != 1.)
            })
        {
            self.stop_floor(dt);
        }
    }
    pub(super) fn sync_floor(&mut self, dt: f64) {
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
        f.wet = !f.air.is_empty();
        let mut overflow = false;
        for (patch, c) in f.patches.iter_mut().zip(&self.compartments) {
            let Some(p) = patch else { continue };
            // Перенос уже свёл объём, импульс и центр воды. Помпа может
            // менять только запас в графе, а локальный обмен — только
            // распределение при том же запасе. Проверяем оба признака.
            if p.volume != c.water || p.checked_height != Some(c.height) {
                let sum = p.range().map(|k| f.water[k].v).sum::<f64>();
                if sum != c.water {
                    if sum > 0. {
                        for k in p.range() {
                            f.water[k].scale(c.water / sum);
                        }
                    } else if c.water > 0. {
                        if let Some(k) = p.free_index(&f.tiles, c.center()) {
                            f.water[k].v = c.water;
                        }
                    }
                }
                p.measure(&f.tiles, &f.water, c.height, &f.storage);
            }
            f.wet |= p.volume > 0.;
            overflow |= p.checked_height.is_none();
        }
        if overflow {
            self.stop_floor(dt);
        }
    }
}

#[cfg(test)]
mod tests;
