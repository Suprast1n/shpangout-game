//! Free deckhouse spans. Endpoints are vertical posts, never cached world coordinates.
use super::{Block, Component, Stock, Workbench};
use crate::{CoreError, Result};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Span {
    pub a: u32,
    pub b: u32,
    pub beam: bool,
    pub material: Stock,
    pub mm: u16,
}

#[derive(Debug, Serialize)]
pub struct SpanBox {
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
    fn resolve(&self, a: &Block, b: &Block) -> Result<SpanBox> {
        if ![a, b]
            .iter()
            .all(|p| p.kind == Component::Pillar && p.axes[0].unsigned_abs() == 3)
            || a.at[2] != b.at[2]
            || a.size[2] != b.size[2]
            || a.size[2] <= 10
        {
            return Err(CoreError::Invalid(
                "выберите вертикальные пиллерсы одного яруса и высоты",
            ));
        }
        let [x, y, z] = a.center();
        let [u, v, _] = b.center();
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
        let height = a.dimensions()[2];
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
            center: [x + c * d, y + s * d, mid],
            size: [clear, width, h],
            angle,
            mass: m,
        })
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
            let span = link.resolve(post(link.a)?, post(link.b)?)?;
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
                    && span.overlaps(&SpanBox {
                        center: b.center(),
                        size: b.dimensions(),
                        angle: 0.,
                        mass: 0.,
                    })
            }) || boxes.iter().zip(&self.spans).any(|(other, prior)| {
                let joint = [link.a, link.b]
                    .iter()
                    .any(|id| *id == prior.a || *id == prior.b);
                !joint && span.overlaps(other)
            }) {
                return Err(CoreError::Invalid("пролёт пересекает другую деталь"));
            }
            boxes.push(span);
        }
        Ok(boxes)
    }
}
