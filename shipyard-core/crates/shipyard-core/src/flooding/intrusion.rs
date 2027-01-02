//! Занятый обшивкой объём в координатах трюма. Контур известен при ударе,
//! уровень меняется каждый шаг. Храним интегралы по высоте, а не воду.
use super::{
    layers::{Change, N},
    Compartment, FloodingNetwork, Vec3,
};
use std::collections::BTreeMap;
mod lock;

pub(super) type Changes = BTreeMap<usize, Box<[Change; N]>>;

#[derive(Clone, Debug, Default, PartialEq)]
pub(super) struct Footprint {
    pub rooms: Changes,
    pub columns: Changes,
    // В трюме без локального настила уточняем лишь пересечённые
    // обшивкой полосы. Ключ — номер помещения и номер полосы.
    pub fine: Changes,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub(super) struct Intrusion {
    // Первое попадание возможно ещё до инициализации детального настила.
    pending: Option<Vec<(Vec3, Vec3, f64)>>,
    pub target: Footprint,
    pub applied: Footprint,
    pub waiting: bool,
    springs: BTreeMap<usize, lock::Spring>,
    load_pa: f64,
    peak_pa: f64,
}

fn loss(data: &[Change; N]) -> f64 {
    -data.iter().map(|d| d.volume[1]).sum::<f64>()
}

// Отсекаем отрезок перемещения металла по границам помещения.
// Габарит на плане отличаем от эквивалентной ширины по объёму у скулы.
fn clip(c: &Compartment, p: Vec3, u: Vec3) -> Option<(f64, f64)> {
    let half = c.plan_breadth.unwrap_or(c.breadth) * 0.5;
    let low = Vec3::new(c.x_start, c.y_center - half, c.base_z);
    let high = Vec3::new(c.x_end(), c.y_center + half, c.base_z + c.height);
    let (mut a, mut b) = (0.0_f64, 1.0_f64);
    for k in 0..3 {
        if u[k].abs() < 1e-14 {
            if p[k] < low[k] || p[k] >= high[k] {
                return None;
            }
        } else {
            let l = (low[k] - p[k]) / u[k];
            let h = (high[k] - p[k]) / u[k];
            a = a.max(l.min(h));
            b = b.min(l.max(h));
        }
        if b <= a {
            return None;
        }
    }
    Some((a, b))
}

fn add(data: &mut Changes, i: usize, k: usize, v: f64, p: Vec3) {
    let d = &mut data.entry(i).or_default()[k];
    d.volume[1] -= v;
    d.moment[0] -= v * p.x;
    d.moment[1] -= v * p.y;
}

impl Footprint {
    fn project(n: &FloodingNetwork, strips: &[(Vec3, Vec3, f64)]) -> Self {
        let mut out = Self::default();
        let mut lo = Vec3::repeat(f64::INFINITY);
        let mut hi = -lo;
        for &(p, u, _) in strips {
            lo = lo.inf(&p).inf(&(p + u));
            hi = hi.sup(&p).sup(&(p + u));
        }
        for (i, c) in n.compartments.iter().enumerate() {
            let r = c.plan_breadth.unwrap_or(c.breadth) * 0.5;
            if c.weather_deck
                || c.x_start > hi.x
                || c.x_end() < lo.x
                || c.base_z > hi.z
                || c.base_z + c.height < lo.z
                || c.y_center - r > hi.y
                || c.y_center + r < lo.y
            {
                continue;
            }
            let steps = if n.deck_flow.contains(i) { 1 } else { N };
            let dz = c.height / (N * steps) as f64;
            for &(p, u, v) in strips {
                let Some((a, b)) = clip(c, p, u) else {
                    continue;
                };
                let index =
                    |t: f64| ((((p.z + t * u.z) - c.base_z) / dz) as usize).min(N * steps - 1);
                let (l, h) = (index(a), index(b));
                for k in l.min(h)..=l.max(h) {
                    let (mut left, mut right) = (a, b);
                    if u.z.abs() > 1e-14 {
                        let t = (c.base_z + dz * k as f64 - p.z) / u.z;
                        let s = t + dz / u.z;
                        left = left.max(t.min(s));
                        right = right.min(t.max(s));
                    }
                    if right <= left {
                        continue;
                    }
                    let at = p + u * (0.5 * (left + right));
                    let Ok(tile) = n.deck_flow.wall_tile(i, Vec3::new(at.x, at.y, c.base_z)) else {
                        continue;
                    };
                    let mut dv = v * (right - left);
                    if let Some(j) = tile {
                        // Часть полосы должна оставаться проходимой для схемы мелкой воды.
                        let used = out.columns.get(&j).map_or(0., |bands| -bands[k].volume[1]);
                        dv = dv.min((0.85 * n.deck_flow.column_area(j) * dz - used).max(0.));
                        add(&mut out.columns, j, k, dv, at);
                    }
                    if steps > 1 {
                        add(&mut out.fine, i * N + k / N, k % N, dv, at);
                    }
                    add(&mut out.rooms, i, k / steps, dv, at);
                }
            }
        }
        out
    }
}

fn interpolate(dst: &mut [Change; N], old: Option<&[Change; N]>, f: f64) {
    for (k, d) in dst.iter_mut().enumerate() {
        let a = old.map_or(Change::default(), |b| b[k]);
        d.volume[1] = a.volume[1] + f * (d.volume[1] - a.volume[1]);
        for j in 0..2 {
            d.moment[j] = a.moment[j] + f * (d.moment[j] - a.moment[j]);
        }
    }
}

impl FloodingNetwork {
    pub(crate) fn displace_shell(&mut self, strips: impl Iterator<Item = (Vec3, Vec3, f64)>) {
        self.intrusion.pending = Some(strips.filter(|s| s.2 > 0.).collect());
    }

    pub(super) fn project_shell(&mut self) {
        if let Some(pieces) = self.intrusion.pending.take() {
            self.intrusion.target = Footprint::project(self, &pieces);
            self.intrusion.waiting = true;
        }
    }

    // Не обрезаем массу запертой воды при заполнении до потолка. После
    // оттока через реальный проём или помпу оставшийся ход станет доступен.
    pub(super) fn shell_step(&self) -> (Footprint, bool) {
        let prior = &self.intrusion.applied;
        if !self.intrusion.waiting {
            return (prior.clone(), false);
        }
        let mut next = self.intrusion.target.clone();
        // Если при новом суммарном прогибе край пятна вышел из трюма,
        // надо также пересчитать освободившиеся участки.
        for &i in prior.rooms.keys() {
            next.rooms.entry(i).or_default();
        }
        let mut wait = false;
        let mut factors = BTreeMap::new();
        for (&i, bands) in &mut next.rooms {
            let c = &self.compartments[i];
            let old = prior.rooms.get(&i).map(Box::as_ref);
            let extra = loss(bands) - old.map_or(0., loss);
            let mut factor = 1.0_f64;
            if extra > 0. {
                factor = factor.min((c.free_volume() - 1e-10).max(0.) / extra);
            }
            // Очень мелкий расчётный объём у оконечности тоже не инвертируем.
            let cap = 0.85 * c.plan_area() * c.height / N as f64;
            for (k, row) in bands.iter().enumerate() {
                let used = old.map_or(0., |b| -b[k].volume[1]);
                if -row.volume[1] > cap {
                    factor = factor.min((cap - used).max(0.) / (-row.volume[1] - used));
                }
            }
            if factor < 1. {
                wait = true;
                factors.insert(i, factor);
                interpolate(bands, old, factor);
            }
        }
        for (&key, bands) in &mut next.fine {
            if let Some(&f) = factors.get(&(key / N)) {
                interpolate(bands, prior.fine.get(&key).map(Box::as_ref), f);
            }
        }
        if !self.deck_flow.active() {
            next.columns.clear();
        }
        for (&j, bands) in &mut next.columns {
            if let Some(&f) = factors.get(&self.deck_flow.column_owner(j)) {
                interpolate(bands, prior.columns.get(&j).map(Box::as_ref), f);
            }
        }
        (next, wait)
    }

    /// Суммарная потеря вместимости от обшивки и наибольшая прибавка
    /// уровня в ровном положении при той же воде и тех же переборках.
    pub fn shell_storage(&self) -> (f64, f64) {
        let mut volume = 0.;
        let mut rise = 0.0_f64;
        for (&i, d) in &self.intrusion.applied.rooms {
            let c = &self.compartments[i];
            volume += loss(d);
            if let Some(l) = &c.layers {
                rise = rise.max(c.level() - l.without_shell(c.water));
            }
        }
        (volume, rise)
    }

    pub(crate) fn hash_intrusion(&self, mut mix: impl FnMut(u64)) {
        if self.intrusion.peak_pa > 0. {
            mix(self.intrusion.peak_pa.to_bits());
            mix(self.intrusion.load_pa.to_bits());
        }
        let applied = &self.intrusion.applied;
        for (&i, bands) in applied
            .rooms
            .iter()
            .chain(&applied.fine)
            .chain(&applied.columns)
        {
            mix(i as u64);
            for b in bands.iter() {
                for v in [b.volume[1], b.moment[0], b.moment[1]] {
                    mix(v.to_bits());
                }
            }
        }
    }
}

#[cfg(test)]
mod tests;
