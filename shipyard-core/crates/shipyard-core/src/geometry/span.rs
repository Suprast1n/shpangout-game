//! Free deckhouse spans. Endpoints are posts, never cached world coordinates.
use super::{Block, Component, Stock, Workbench};
use crate::{CoreError, Result};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Span {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub finish: Option<Finish>,
    pub a: u32,
    pub b: u32,
    pub beam: bool,
    pub material: Stock,
    pub mm: u16,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Finish {
    pub kind: u8, // 0 solid, 1 glass, 2 door, 3 empty opening
    pub width: u16,
    pub height: u16,
    pub sill: u16,
    pub offset: i16, // cm
    pub lining: i8,  // +/- face
}

#[derive(Debug, Serialize)]
pub struct Panel {
    pub corners: [[f64; 3]; 4],
    pub thickness: f64,
    pub kind: u8,
}

#[derive(Debug, Serialize)]
pub struct SpanBox {
    pub panels: Vec<Panel>,
    pub center: [f64; 3],
    pub size: [f64; 3],
    pub angle: f64,
    pub mass: f64,
}

impl SpanBox {
    fn radius(&self, angle: f64) -> f64 {
        let (s, c) = (angle - self.angle).sin_cos();
        (c.abs() * self.size[0] + s.abs() * self.size[1]) * 0.5
    }
    fn overlaps(&self, other: &Self) -> bool {
        if (self.center[2] - other.center[2]).abs() >= (self.size[2] + other.size[2]) * 0.5 - 1e-8 {
            return false;
        }
        [self.angle, other.angle].into_iter().all(|a| {
            [a, a + std::f64::consts::FRAC_PI_2]
                .into_iter()
                .all(|axis| {
                    let (s, c) = axis.sin_cos();
                    let delta = (self.center[0] - other.center[0]) * c
                        + (self.center[1] - other.center[1]) * s;
                    delta.abs() < self.radius(axis) + other.radius(axis) - 1e-8
                })
        })
    }
    pub fn x_limits(&self) -> (f64, f64) {
        let r = self.radius(0.);
        (self.center[0] - r, self.center[0] + r)
    }
    // Rotate the box approximation into ship axes, matching the diagonal body model.
    pub fn inertia(&self) -> [f64; 3] {
        let [l, w, h] = self.size;
        let (s, c) = self.angle.sin_cos();
        let k = self.mass / 12.;
        [
            k * ((s * l).powi(2) + (c * w).powi(2) + h * h),
            k * ((c * l).powi(2) + (s * w).powi(2) + h * h),
            k * (l * l + w * w),
        ]
    }
}

impl Span {
    fn slice(&self, a: &Block, b: &Block, level: f64) -> Result<SpanBox> {
        if ![a, b]
            .iter()
            .all(|p| p.kind == Component::Pillar && p.axes[0].unsigned_abs() == 3)
            || a.end()[2] != b.end()[2]
            || (a.at[2] != b.at[2] && (a.tip != [0; 2] || b.tip != [0; 2]))
            || a.size[2].min(b.size[2]) <= 10
        {
            return Err(CoreError::Invalid(
                "выберите вертикальные пиллерсы с общей отметкой верха",
            ));
        }
        let [x, y, _] = a.center_at(level);
        let z = if a.at[2] < b.at[2] { a } else { b }.center()[2];
        let [u, v, _] = b.center_at(level);
        let length = (u - x).hypot(v - y);
        let angle = (v - y).atan2(u - x);
        let (s, c) = angle.sin_cos();
        let edge = |p: &Block| {
            let [l, w, _] = p.dimensions();
            (l / c.abs()).min(w / s.abs()) * 0.5
        };
        let start = edge(a);
        let clear = length - start - edge(b);
        if clear < 0.01 || !(1..=50).contains(&self.mm) || (self.beam && self.mm >= 40) {
            return Err(CoreError::Invalid(
                "проверьте толщину и зазор между стойками",
            ));
        }
        let t = f64::from(self.mm) / 1000.;
        let height = a.dimensions()[2].max(b.dimensions()[2]);
        // The upper 10 cm is reserved for the beam, even if the sheet is placed first.
        let (width, h, mid) = if self.beam {
            (0.08, 0.10, z + (height - 0.10) * 0.5)
        } else {
            (t, height - 0.10, z - 0.05)
        };
        let void = if self.beam && self.material != Stock::Wood {
            (width - 2. * t) * (h - 2. * t)
        } else {
            0.
        };
        let m = clear * (width * h - void) * self.material.properties().density;
        let d = start + clear * 0.5;
        Ok(SpanBox {
            panels: vec![],
            center: [x + c * d, y + s * d, mid],
            size: [clear, width, h],
            angle,
            mass: m,
        })
    }
}

// Intersect the open height intervals of both separating axes. A mere touch is allowed.
pub(super) fn post_collision(a: &Block, b: &Block) -> bool {
    let mut lo = f64::from(a.at[2].max(b.at[2]));
    let mut hi = f64::from(a.end()[2].min(b.end()[2]));
    for k in 0..2 {
        let slope = |p: &Block| f64::from(p.tip[k]) / f64::from(p.size[2]);
        let intercept = |p: &Block| f64::from(p.at[k]) - slope(p) * f64::from(p.at[2]);
        let v = slope(a) - slope(b);
        let x = intercept(a) - intercept(b);
        let l = -f64::from(a.size[k]);
        let r = f64::from(b.size[k]);
        if v.abs() < 1e-12 {
            if x <= l || x >= r {
                return false;
            }
        } else {
            let (i, j) = ((l - x) / v, (r - x) / v);
            lo = lo.max(i.min(j));
            hi = hi.min(i.max(j));
        }
    }
    lo + 1e-8 < hi
}

impl Span {
    fn build(&self, a: &Block, b: &Block) -> Result<SpanBox> {
        use crate::hydrostatics::Vec3;
        let ht = a.dimensions()[2].max(b.dimensions()[2]);
        let (za, zb) = (a.center_at(0.)[2], b.center_at(0.)[2]);
        let floor = za.min(zb);
        let rise = (za - zb).abs();
        let (low, high) = if self.beam {
            (ht - 0.1, ht)
        } else {
            (0., ht - 0.1)
        };
        let mut out = self.slice(a, b, (low + high) * 0.5 / ht)?;
        let mut levels = vec![low, high];
        let mut hole = None;
        let mut lining = 0;
        if let Some(f) = &self.finish {
            if self.beam || f.lining.unsigned_abs() > 1 || f.kind > 3 {
                return Err(CoreError::Invalid("неверный тип заполнения"));
            }
            lining = f.lining;
            if f.kind != 0 {
                let sill = rise + f64::from(f.sill) * 0.01;
                let bottom = if f.sill == 0 { 0. } else { sill };
                let top = sill + f64::from(f.height) * 0.01;
                if f.width == 0
                    || f.height == 0
                    || top > high + 1e-8
                    || (f.kind == 2 && f.sill != 0)
                {
                    return Err(CoreError::Invalid("проём не помещается по высоте"));
                }
                let mid = f64::from(f.offset) * 0.01;
                let half = f64::from(f.width) * 0.005;
                hole = Some((bottom, top, mid - half, mid + half, f.kind));
                levels.extend([bottom, top]);
            }
        }
        levels.sort_by(f64::total_cmp);
        let mut sum = Vec3::zeros();
        let mut mass = 0.;
        let mut add = |points: [Vec3; 4], kind: u8, t: f64, density: f64| {
            for [i, j] in [[1, 2], [2, 3]] {
                let dm = (points[i] - points[0])
                    .cross(&(points[j] - points[0]))
                    .norm()
                    * 0.5
                    * t
                    * density;
                mass += dm;
                sum += (points[0] + points[i] + points[j]) * (dm / 3.);
            }
            out.panels.push(Panel {
                corners: points.map(Into::into),
                kind,
                thickness: t,
            });
        };
        for band in levels.windows(2) {
            let (z0, z1) = (band[0], band[1]);
            if z1 - z0 < 1e-8 {
                continue;
            }
            let sec = [self.slice(a, b, z0 / ht)?, self.slice(a, b, z1 / ht)?];
            let widths = [sec[0].size[0] * 0.5, sec[1].size[0] * 0.5];
            let mut pieces = vec![(widths.map(|r| -r), widths, 0)];
            if let Some((bottom, top, left, right, kind)) = hole {
                if z0 >= bottom && z1 <= top {
                    if widths
                        .iter()
                        .any(|r| left < -r + 0.005 || right > r - 0.005)
                    {
                        return Err(CoreError::Invalid("проём выходит за край листа"));
                    }
                    pieces = vec![
                        (widths.map(|r| -r), [left; 2], 0),
                        ([right; 2], widths, 0),
                        ([left; 2], [right; 2], kind),
                    ];
                }
            }
            for (l, r, kind) in pieces {
                if kind == 3 {
                    continue;
                }
                let point = |i: usize, x: f64, offset: f64| {
                    let q = &sec[i];
                    let (s, c) = q.angle.sin_cos();
                    Vec3::new(
                        q.center[0] + c * x - s * offset,
                        q.center[1] + s * x + c * offset,
                        // Нижняя кромка следует за опорами, верх и перемычка горизонтальны.
                        if band[i] == 0. && za != zb {
                            za + (zb - za) * (0.5 + x / q.size[0])
                        } else {
                            floor + band[i]
                        },
                    )
                };
                let corners = |o: f64| {
                    [
                        point(0, l[0], o),
                        point(0, r[0], o),
                        point(1, r[1], o),
                        point(1, l[1], o),
                    ]
                };
                let t = out.size[1];
                let rho = self.material.properties().density;
                let (thickness, density) = match kind {
                    1 => (0.006, 2500.),
                    2 => (0.035, 650.),
                    _ if self.beam => (t, out.mass / (out.size[0] * t * 0.1)),
                    _ => (t, rho),
                };
                add(corners(0.), kind, thickness, density);
                if lining != 0 && kind == 0 {
                    add(
                        corners(f64::from(lining) * (t * 0.5 + 0.006)),
                        4,
                        0.012,
                        650.,
                    );
                }
            }
        }
        if mass <= 0. {
            return Err(CoreError::Invalid("пустая панель"));
        }
        out.center = (sum / mass).into();
        out.mass = mass;
        Ok(out)
    }
}
impl Workbench {
    pub fn span_boxes(&self) -> Result<Vec<SpanBox>> {
        if self.spans.is_empty() {
            return Ok(vec![]);
        }
        let by_id: BTreeMap<_, _> = self.blocks.iter().map(|p| (p.id, p)).collect();
        let mut keys = BTreeSet::new();
        let mut boxes = Vec::new();
        for link in &self.spans {
            if link.a == link.b || !keys.insert((link.a.min(link.b), link.a.max(link.b), link.beam))
            {
                return Err(CoreError::Invalid("повтор пролёта"));
            }
            let post = |id| {
                by_id
                    .get(&id)
                    .copied()
                    .ok_or(CoreError::Invalid("стойка пролёта отсутствует"))
            };
            let a = post(link.a)?;
            let b = post(link.b)?;
            let built = link.build(a, b)?;
            // Reject folding through zero width between the sampled levels.
            let delta = |k: usize| (f64::from(b.tip[k]) - f64::from(a.tip[k])) * 0.01;
            let (dx, dy) = (delta(0), delta(1));
            if dx != 0. || dy != 0. {
                let (start, end) = (a.center_at(0.), b.center_at(0.));
                let closest =
                    ((start[0] - end[0]) * dx + (start[1] - end[1]) * dy) / (dx * dx + dy * dy);
                link.slice(a, b, closest.clamp(0., 1.))?;
            }
            let height = a.dimensions()[2].max(b.dimensions()[2]);
            let tilted = self.blocks.iter().any(|p| p.tip != [0; 2]);
            let samples = if tilted { 12 } else { 1 };
            let base = a.center_at(0.)[2].min(b.center_at(0.)[2]);
            let floor = base + if link.beam { height - 0.1 } else { 0. };
            let ceiling = floor + built.size[2];
            for step in 0..=samples {
                let frac = f64::from(step) / f64::from(samples);
                let z = if link.beam {
                    height - 0.1 + frac * 0.1
                } else {
                    frac * (height - 0.1)
                };
                let span = link.slice(a, b, z / height)?;
                let world_z = base + z;

                for k in 0..2 {
                    let r = span.radius(k as f64 * std::f64::consts::FRAC_PI_2);
                    let min = -(self.bounds[k] / 2) as f64 * 0.01;
                    if span.center[k] - r < min - 1e-8
                        || span.center[k] + r > min + self.bounds[k] as f64 * 0.01 + 1e-8
                    {
                        return Err(CoreError::Invalid("пролёт за пределами верфи"));
                    }
                }
                if self.blocks.iter().any(|b| {
                    b.id != link.a
                        && b.id != link.b
                        && floor + 1e-8 < b.end()[2] as f64 * 0.01
                        && ceiling - 1e-8 > b.at[2] as f64 * 0.01
                        && span.overlaps(&SpanBox {
                            panels: vec![],
                            center: {
                                let mut center = b.center_at(
                                    ((world_z - b.at[2] as f64 * 0.01) / b.dimensions()[2])
                                        .clamp(0., 1.),
                                );
                                center[2] = b.center()[2];
                                center
                            },
                            size: b.dimensions(),
                            angle: 0.,
                            mass: 0.,
                        })
                }) {
                    return Err(CoreError::Invalid("пролёт пересекает другую деталь"));
                }
                for prior in &self.spans[..boxes.len()] {
                    if [link.a, link.b]
                        .iter()
                        .any(|id| *id == prior.a || *id == prior.b)
                    {
                        continue;
                    }
                    let p = post(prior.a)?;
                    let q = post(prior.b)?;
                    let bottom = p.center_at(0.)[2].min(q.center_at(0.)[2]);
                    let dz = world_z - bottom;
                    let h = p.dimensions()[2].max(q.dimensions()[2]);
                    let (lo, hi) = if prior.beam {
                        (h - 0.1, h)
                    } else {
                        (0., h - 0.1)
                    };
                    if dz < lo - 1e-8 || dz > hi + 1e-8 {
                        continue;
                    }

                    if floor >= bottom + hi - 1e-8
                        || floor + built.size[2] <= bottom + lo + 1e-8
                    {
                        continue;
                    }
                    let other = prior.slice(p, q, dz / h)?;
                    if span.overlaps(&other) {
                        return Err(CoreError::Invalid("пролёты пересекаются"));
                    }
                }
            }
            boxes.push(built);
        }
        Ok(boxes)
    }
}
