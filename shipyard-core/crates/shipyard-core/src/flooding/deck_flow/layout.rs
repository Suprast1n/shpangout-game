//! Разметка настила в координатах корпуса. Габариты стойки добавляют
//! линии на связанных уровнях. Стойка занимает площадь только там, где пересекает пол.
use super::{Floor, Patch, Tile, Vec3, MAX_TILES, SPACING, WALL};
use crate::geometry::{Component, Hull};

// В отсутствие грузового трюма выбираем нижний плоский настил плана
// с проходом. Площадки массивов и наружную палубу не принимаем за пол.
pub(in crate::flooding) fn interior_level(hull: &Hull) -> Option<f64> {
    use crate::geometry::Tool;
    hull.parts
        .iter()
        .filter(|p| p.kind == Tool::Floor && p.a[2] > hull.min_y() && p.a[2] < hull.depth())
        .filter(|floor| {
            hull.parts.iter().any(|o| {
                matches!(o.kind, Tool::Door | Tool::Stairs)
                    && (o.a[2] - floor.a[2]).abs() < 1e-7
                    && (0..2).all(|a| floor.covers(a, (o.a[a] + o.b[a]) * 0.5))
            })
        })
        .map(|p| p.a[2])
        .min_by(f64::total_cmp)
}

pub(in crate::flooding) fn posts(hull: &Hull, z: f64) -> Vec<[f64; 4]> {
    let Some(w) = &hull.workbench else {
        return Vec::new();
    };
    w.blocks
        .iter()
        .filter_map(|b| {
            if b.kind != Component::Pillar || b.axes[0].unsigned_abs() != 3 {
                return None;
            }
            let lo = b.center_at(0.)[2];
            let [dx, dy, dz] = b.dimensions();
            if lo > z + 1e-7 || lo + dz <= z + 1e-7 {
                return None;
            }
            let [x, y, _] = b.center_at(((z - lo) / dz).clamp(0., 1.));
            Some([x - dx / 2., y - dy / 2., x + dx / 2., y + dy / 2.])
        })
        .collect()
}

// Для всех соседей одинаковые разрезы вдоль общей грани. Не округляем
// десятисантиметровый пиллерс до шага основной сетки.
#[derive(Clone, Debug, PartialEq)]
pub(super) struct Axis {
    low: f64,
    dx: f64,
    pub(super) n: usize,
    edges: Vec<f64>,
}
impl Axis {
    pub(super) fn new(low: f64, length: f64, cuts: &[f64]) -> Self {
        let n = (length / SPACING).ceil().max(1.) as usize;
        let mut a = Self {
            low,
            dx: length / n as f64,
            n,
            edges: vec![],
        };
        let hi = low + length;
        let start = cuts.partition_point(|&x| x <= low + 1e-7);
        let end = cuts.partition_point(|&x| x < hi - 1e-7);
        if start >= end || n > MAX_TILES {
            return a;
        }
        a.edges.push(low);
        let mut x = low;
        for y in cuts[start..end].iter().copied().chain([hi]) {
            let count = ((y - x) / SPACING - 1e-10).ceil().max(1.) as usize;
            if a.edges.len() + count > MAX_TILES + 1 {
                a.n = MAX_TILES + 1;
                return a;
            }
            for k in 1..=count {
                a.edges.push(x + (y - x) * k as f64 / count as f64);
            }
            x = y;
        }
        a.n = a.edges.len() - 1;
        a
    }
    pub(super) fn band(&self, k: usize) -> (f64, f64) {
        if self.edges.is_empty() {
            return (self.low + (k as f64 + 0.5) * self.dx, self.dx);
        }
        let (a, b) = (self.edges[k], self.edges[k + 1]);
        ((a + b) * 0.5, b - a)
    }
    pub(super) fn index(&self, x: f64) -> usize {
        if self.edges.is_empty() {
            return (((x - self.low) / self.dx) as usize).min(self.n - 1);
        }
        self.edges
            .partition_point(|&e| e <= x)
            .saturating_sub(1)
            .min(self.n - 1)
    }
    pub(super) fn fractional(&self, x: f64) -> f64 {
        if self.edges.is_empty() {
            return ((x - self.low) / self.dx - 0.5).clamp(0., (self.n - 1) as f64);
        }
        let i = self.index(x);
        let a = if self.band(i).0 > x {
            i.saturating_sub(1)
        } else {
            i
        };
        if a + 1 == self.n {
            return a as f64;
        }
        let left = self.band(a).0;
        a as f64 + ((x - left) / (self.band(a + 1).0 - left)).clamp(0., 1.)
    }
}

pub(super) fn cuts(posts: &[[f64; 4]]) -> [Vec<f64>; 2] {
    [0, 1].map(|i| {
        let mut a: Vec<_> = posts.iter().flat_map(|p| [p[i], p[2 + i]]).collect();
        a.sort_by(f64::total_cmp);
        a.dedup_by(|a, b| (*a - *b).abs() < 1e-7);
        a
    })
}

impl Patch {
    pub(super) fn free_index(&self, tiles: &[Tile], at: Vec3) -> Option<usize> {
        let k = self.index(at);
        if !tiles[k].solid {
            return Some(k);
        }
        self.range().filter(|&j| !tiles[j].solid).min_by(|&a, &b| {
            (tiles[a].center - at)
                .norm_squared()
                .total_cmp(&(tiles[b].center - at).norm_squared())
        })
    }
}

// Актуальное состояние проёма меняет только пары граней на его ширине.
// При закрытии гидравлика щелей остаётся в обычном решателе.
#[derive(Clone, Debug, PartialEq)]
pub(super) struct Gate {
    pub k: usize,
    pub direction: usize,
    pub pairs: Vec<(usize, usize)>,
}
impl Floor {
    pub(in crate::flooding) fn update_gates(&mut self, openings: &[crate::flooding::Opening]) {
        for gate in &self.gates {
            // Затопленный до притолоки проём ограничен по высоте.
            // Для него снова действует интеграл давления через отверстие.
            let open = openings.get(gate.k).is_some_and(|o| {
                o.open
                    && o.patch_factor == 1.
                    && gate.pairs.iter().all(|&(i, j)| {
                        let sill = self.tiles[i].center.z.max(self.tiles[j].center.z);
                        [i, j].iter().all(|&k| {
                            let t = self.tiles[k];
                            if self.storage.is_empty() {
                                self.water[k].v < (o.span + (sill - t.center.z)) * t.area
                            } else {
                                self.depth(k) < o.span + (sill - t.center.z)
                            }
                        })
                    })
            });
            if open == self.managed[gate.k] {
                continue;
            }
            let dir = gate.direction;
            for &(a, b) in &gate.pairs {
                self.tiles[a].near[dir] = if open { b } else { WALL };
                self.tiles[b].near[dir ^ 2] = if open { a } else { WALL };
            }
            self.managed[gate.k] = open;
        }
    }
}
