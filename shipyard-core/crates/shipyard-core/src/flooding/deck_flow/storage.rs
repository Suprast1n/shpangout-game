//! Вытеснение на настиле. У стенки меняем зависимость V(h), не саму воду.
//! Для переноса, местного напора и зеркала обращаем одну и ту же функцию.
use super::{Floor, Tile, Vec3};
use crate::flooding::layers::{Change, N};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Clone, Debug, PartialEq)]
pub(in crate::flooding) struct Storage {
    dz: f64,
    pub(super) end: [f64; N],
    area: [f64; N],
    // Горизонтальные моменты полного слоя относительно начала корабельной СК.
    moment: [[f64; 2]; N],
    min_ratio: f64,
}

impl Storage {
    fn new(t: &Tile, height: f64, change: &[Change; N]) -> Option<Box<Self>> {
        let dz = height / N as f64;
        let mut s = Box::new(Self {
            dz,
            end: [0.; N],
            area: [0.; N],
            moment: [[0.; 2]; N],
            min_ratio: 1.,
        });
        let mut total = 0.;
        for (i, d) in change.iter().enumerate() {
            let v = t.area * dz + d.volume[0] + d.volume[1];
            if v <= 0.1 * t.area * dz || !v.is_finite() {
                return None;
            }
            total += v;
            s.end[i] = total;
            s.area[i] = v / dz;
            s.min_ratio = s.min_ratio.min(s.area[i] / t.area);
            s.moment[i] = [0, 1].map(|a| t.area * dz * t.center[a] + d.moment[a]);
        }
        Some(s)
    }

    fn band(&self, v: f64) -> usize {
        self.end.partition_point(|&e| e <= v).min(N - 1)
    }

    fn start(&self, i: usize) -> f64 {
        if i == 0 {
            0.
        } else {
            self.end[i - 1]
        }
    }

    fn depth(&self, v: f64) -> f64 {
        let i = self.band(v);
        self.dz * i as f64 + (v - self.start(i)) / self.area[i]
    }

    pub(super) fn volume(&self, depth: f64) -> f64 {
        let i = ((depth / self.dz) as usize).min(N - 1);
        self.start(i) + (depth - self.dz * i as f64) * self.area[i]
    }

    fn center(&self, v: f64, bed: f64) -> Vec3 {
        let mut sum = Vec3::zeros();
        let last = self.band(v);
        for i in 0..=last {
            let dv = if i == last { v } else { self.end[i] } - self.start(i);
            let f = dv / (self.end[i] - self.start(i));
            sum.x += f * self.moment[i][0];
            sum.y += f * self.moment[i][1];
            sum.z += dv * (bed + i as f64 * self.dz + 0.5 * dv / self.area[i]);
        }
        sum / v
    }
}

pub(in crate::flooding) type Columns = Vec<Option<Box<Storage>>>;

#[inline]
pub(super) fn depth(cols: &Columns, k: usize, v: f64, area: f64) -> f64 {
    match cols.get(k) {
        Some(Some(s)) => s.depth(v),
        _ => v / area,
    }
}

pub(super) fn centroid(cols: &Columns, k: usize, t: &Tile, v: f64) -> Vec3 {
    if v > 0. {
        if let Some(Some(s)) = cols.get(k) {
            return s.center(v, t.center.z);
        }
    }
    t.center + Vec3::z() * (0.5 * v / t.area)
}

impl Floor {
    // Границы столбцов вдоль листа. Совмещаем их с разрезами по швам.
    pub(in crate::flooding) fn wall_cuts(&self, owner: usize, axis: usize, cuts: &mut Vec<f64>) {
        let Some(p) = self.patch(owner) else { return };
        let a = &p.axes[1 - axis];
        for i in 1..a.n {
            let (x, dx) = a.band(i);
            let u = x - 0.5 * dx;
            if u > cuts[0] + 1e-10 && u < cuts[1] - 1e-10 {
                cuts.push(u);
            }
        }
    }

    // Не выдавливаем воду из объёма, занятого пиллерсом или ступенью.
    pub(in crate::flooding) fn wall_tile(
        &self,
        owner: usize,
        at: Vec3,
    ) -> Result<Option<usize>, ()> {
        let Some(p) = self.patch(owner) else {
            return Ok(None);
        };
        let k = p.index(at);
        let t = self.tiles[k];
        if t.solid || (at.z - t.center.z).abs() > 1e-7 {
            return Err(());
        }
        Ok(Some(k))
    }

    pub(in crate::flooding) fn wall_storage(
        &self,
        rooms: &[super::super::Compartment],
        changes: BTreeMap<usize, Box<[Change; N]>>,
        locked: &mut BTreeSet<usize>,
    ) -> Columns {
        if changes.is_empty() {
            return vec![];
        }
        let mut cols = vec![None; self.tiles.len()];
        for (k, data) in changes {
            let t = &self.tiles[k];
            let h = rooms[t.owner].height;
            if data
                .iter()
                .all(|d| d.volume == [0.; 2] && d.moment == [0.; 2])
            {
                if self.water[k].v > t.area * h {
                    locked.insert(t.owner);
                }
                continue;
            }
            let Some(s) = Storage::new(t, h, &data) else {
                locked.insert(t.owner);
                continue;
            };
            if self.water[k].v > s.end[N - 1] {
                locked.insert(t.owner);
            }
            cols[k] = Some(s);
        }
        cols
    }

    pub(in crate::flooding) fn apply_storage(
        &mut self,
        cols: Columns,
        rooms: &[super::super::Compartment],
    ) {
        if cols.is_empty() && self.storage.is_empty() {
            return;
        }
        self.storage = cols;
        self.collect(rooms);
    }

    #[inline]
    pub(super) fn depth(&self, k: usize) -> f64 {
        depth(&self.storage, k, self.water[k].v, self.tiles[k].area)
    }

    #[inline]
    pub(super) fn min_ratio(&self, k: usize) -> f64 {
        match self.storage.get(k) {
            Some(Some(s)) => s.min_ratio,
            _ => 1.,
        }
    }

    pub(super) fn free_area(&self, k: usize) -> f64 {
        match self.storage.get(k) {
            Some(Some(s)) => s.area[s.band(self.water[k].v)],
            _ => self.tiles[k].area,
        }
    }
}

// Измерение для проб на детальном настиле. Отсутствие настила и сухая точка
// различаются, чтобы смена модели не выглядела как успешный опыт.
impl super::FloodingNetwork {
    pub fn floor_depth_at(&self, i: usize, x: f64, y: f64) -> Option<f64> {
        if !x.is_finite() || !y.is_finite() {
            return None;
        }
        let f = &self.deck_flow;
        let k = f.patch(i)?.index(Vec3::new(x, y, 0.));
        let t = f.tiles[k];
        if t.solid
            || (x - t.center.x).abs() > 0.5 * t.size[0] + 1e-8
            || (y - t.center.y).abs() > 0.5 * t.size[1] + 1e-8
        {
            return None;
        }
        Some(f.depth(k))
    }
}

impl Floor {
    pub(in crate::flooding) fn column_area(&self, k: usize) -> f64 {
        self.tiles[k].area
    }
    pub(in crate::flooding) fn column_owner(&self, k: usize) -> usize {
        self.tiles[k].owner
    }
}
