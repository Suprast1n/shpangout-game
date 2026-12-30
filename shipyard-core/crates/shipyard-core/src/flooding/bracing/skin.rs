//! Общая форма листа для гидравлики, кадра и контакта с игроком.
//! Плоскость листа задаётся координатами (u,z), смещение по его нормали.
use super::{Wall, EPS};
use crate::flooding::{FloodingNetwork, Opening, Port, Vec3};
use serde::Serialize;
mod edge;
mod volume;

#[derive(Debug, Serialize)]
pub struct SkinDoor {
    pub panel: usize,
    pub frame: [f64; 4],
    pub component: Option<u32>,
}

#[derive(Debug, Serialize)]
pub struct SkinLayout {
    pub slot: usize,
    pub axis: usize,
    pub at: f64,
    pub width: [f64; 2],
    pub height: [f64; 2],
    pub size: [usize; 2],
    pub gauge: f64,
    pub members: Vec<u32>,
    pub doors: Vec<SkinDoor>,
}

impl Wall {
    fn width(&self) -> [f64; 2] {
        [self.fixed[0], self.fixed[self.fixed.len() - 1]]
    }

    fn size(&self) -> [usize; 2] {
        let [a, b] = self.width();
        [
            ((b - a) * 20.).ceil().clamp(16., 384.) as usize + 1,
            ((self.height[1] - self.height[0]) * 10.)
                .ceil()
                .clamp(8., 64.) as usize
                + 1,
        ]
    }
}

// Координата живой опоры и её прогиб посередине длины. У неподвижных
// кромок смещение нулевое. Выбывшая стойка изгибается вместе с листом.
#[derive(Debug, Clone, Copy, PartialEq)]
struct Line(f64, f64);

fn interval(lines: &[Line], x: f64) -> (usize, f64) {
    let i = lines.partition_point(|p| p.0 < x).clamp(1, lines.len() - 1) - 1;
    (
        i,
        ((x - lines[i].0) / (lines[i + 1].0 - lines[i].0)).clamp(0., 1.),
    )
}
fn frame(lines: &[Line], i: usize, t: f64) -> f64 {
    let s = t * t * (3. - 2. * t);
    lines[i].1 * (1. - s) + lines[i + 1].1 * s
}
fn pinned(t: f64) -> f64 {
    // Нормированная упругая линия шарнирно опёртой балки под равномерной нагрузкой.
    3.2 * t * (1. - 2. * t * t + t * t * t)
}
fn fixed(t: f64) -> f64 {
    16. * (t * (1. - t)).powi(2)
}

#[derive(Clone, Debug, PartialEq)]
pub(super) struct Shape {
    x: Vec<Line>,
    z: Vec<Line>,
    plate: Vec<f64>,
    seams: Vec<(f64, f64, f64)>,
}

impl Shape {
    fn new(n: &FloodingNetwork, w: &Wall) -> Self {
        let mut x: Vec<_> = w.fixed.iter().map(|&v| Line(v, 0.)).collect();
        let mut z: Vec<_> = w.height.iter().map(|&v| Line(v, 0.)).collect();
        let mut seams = Vec::new();
        let reverse = |o: &Opening| match (o.a, o.b) {
            (Port::Compartment(a), Port::Compartment(b)) => {
                (n.compartments[b].center()[w.axis] - n.compartments[a].center()[w.axis]).signum()
            }
            _ => 0.,
        };
        let direction = reverse(&n.openings[n.panels[w.panels[0]].seam]);
        for &j in &w.members {
            let m = &n.bracing.members[j];
            if m.failed_at.is_none() {
                let row = if m.post { &mut x } else { &mut z };
                row.push(Line(m.at, direction * m.deflection_m()));
            }
        }
        for row in [&mut x, &mut z] {
            row.sort_by(|a, b| a.0.total_cmp(&b.0));
            row.dedup_by(|a, b| (a.0 - b.0).abs() <= EPS);
        }
        let mut plate = vec![0.; x.len() - 1];
        let mut area = vec![0.; plate.len()];
        for &j in &w.panels {
            let p = &n.panels[j];
            let o = &n.openings[p.seam];
            let Some(xy) = o.xy else { continue };
            let u = xy[1 - w.axis];
            let width = o.area / o.span;
            let (i, _) = interval(&x, u);
            let weight = width * p.height_m;
            area[i] += weight;
            // После отказа несколько старых швов относятся к одному пролёту.
            // Исключаем уже учтённое смещение опор из прогиба пластины.
            plate[i] += weight * reverse(o) * (p.bow_m - p.support_m);
            if o.open && (o.z - o.span * 0.5 - w.height[0]).abs() < EPS {
                seams.push((u - width * 0.5, u + width * 0.5, o.span * o.patch_factor));
            }
        }
        for (v, a) in plate.iter_mut().zip(area) {
            if a > 0. {
                *v /= a;
            }
        }
        Self { x, z, plate, seams }
    }

    pub(super) fn hash(&self, mix: &mut impl FnMut(u64)) {
        for row in [&self.x, &self.z] {
            mix(row.len() as u64);
            for line in row {
                mix(line.0.to_bits());
                mix(line.1.to_bits());
            }
        }
        for d in &self.plate {
            mix(d.to_bits());
        }
    }

    fn offset(&self, u: f64, z: f64) -> f64 {
        let (i, r) = interval(&self.x, u);
        let (k, t) = interval(&self.z, z);
        let norm = |lines: &[Line], v: f64| {
            ((v - lines[0].0) / (lines[lines.len() - 1].0 - lines[0].0)).clamp(0., 1.)
        };
        let post = frame(&self.x, i, r) * pinned(norm(&self.z, z));
        let beam = frame(&self.z, k, t) * pinned(norm(&self.x, u));
        // Два пересекающихся профиля имеют одно смещение в месте контакта.
        let support = if self.z.len() == 2 {
            post
        } else if self.x.len() == 2 {
            beam
        } else {
            0.5 * (post + beam)
        };
        support + self.plate[i] * fixed(r) * fixed(t)
    }
}

impl FloodingNetwork {
    pub fn skin_layout(&self) -> Vec<SkinLayout> {
        self.bracing
            .walls
            .iter()
            .enumerate()
            .filter_map(|(slot, w)| {
                let first = self.panels.get(*w.panels.first()?)?;
                let at = self.openings[first.seam].xy?[w.axis];
                let mut doors: Vec<SkinDoor> = Vec::new();
                for &j in &w.panels {
                    let Some(k) = self.panels[j].door else {
                        continue;
                    };
                    let o = &self.openings[k];
                    let Some(s) = o.door_seal else { continue };
                    if !doors.iter().any(|d| d.frame == s.frame) {
                        doors.push(SkinDoor {
                            panel: j,
                            frame: s.frame,
                            component: o.component_id,
                        });
                    }
                }
                Some(SkinLayout {
                    slot,
                    axis: w.axis,
                    at,
                    width: w.width(),
                    height: w.height,
                    size: w.size(),
                    gauge: first.gauge_m,
                    doors,
                    members: w
                        .members
                        .iter()
                        .map(|&i| self.bracing.members[i].id)
                        .collect(),
                })
            })
            .collect()
    }

    /// Каналы RG32F — перемещение вдоль нормали и раскрытие шва, оба в метрах.
    pub fn skin_pixels(&self, slot: usize) -> Vec<f32> {
        let Some(w) = self.bracing.walls.get(slot) else {
            return Vec::new();
        };
        if w.panels.is_empty() || self.panels.is_empty() {
            return Vec::new();
        }
        let fallback;
        let shape = if let Some(s) = &w.accepted {
            s
        } else {
            fallback = Shape::new(self, w);
            &fallback
        };
        let [cols, rows] = w.size();
        let [a, b] = w.width();
        let [lo, hi] = w.height;
        let mut data = vec![0.; cols * rows * 2];
        for i in 0..cols {
            let u = a + (b - a) * i as f64 / (cols - 1) as f64;
            let gap = shape
                .seams
                .iter()
                .filter(|(l, r, _)| u >= l - EPS && u <= r + EPS)
                .map(|&(_, _, v)| v)
                .fold(0., f64::max);
            for j in 0..rows {
                let z = lo + (hi - lo) * j as f64 / (rows - 1) as f64;
                let k = 2 * (j * cols + i);
                data[k] = shape.offset(u, z) as f32;
                data[k + 1] = gap as f32;
            }
        }
        data
    }

    pub(crate) fn skin_lip(&self, index: usize, lip: Vec3) -> Option<(usize, f64)> {
        self.bracing.walls.iter().find_map(|w| {
            let matched = w.panels.iter().any(|&j| {
                self.panels
                    .get(j)
                    .is_some_and(|p| p.seam == index || p.door == Some(index))
            });
            if !matched {
                return None;
            }
            let fallback;
            let shape = if let Some(s) = &w.accepted {
                s
            } else {
                fallback = Shape::new(self, w);
                &fallback
            };
            Some((w.axis, shape.offset(lip[1 - w.axis], lip.z)))
        })
    }
}
