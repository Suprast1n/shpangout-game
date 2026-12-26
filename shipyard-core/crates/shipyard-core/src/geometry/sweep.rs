//! Гнутый стрингер. Размеры в чертеже задают профиль и пределы по X.
//! Поперечные координаты вычисляются заново при каждой правке обводов.
use super::{Block, DeckBeam, Hull, GRID};
use crate::{CoreError::Invalid, Result};

impl Hull {
    pub(super) fn bent_path(&self, b: &Block, right: bool) -> Result<DeckBeam> {
        let p = b.profile()?.ok_or(Invalid("Нет профиля стрингера"))?;
        let mut xs = self.samples(b);
        let [_, _, z] = b.center();
        let low = z - p.height / 2.;
        let high = z + p.height / 2.;
        // Точные переломы у пересечений полок с рёбрами триангуляции.
        let (start, end) = (xs[0], xs[2]);
        for frames in self.frames.windows(2) {
            let (a, c) = (&frames[0], &frames[1]);
            if a.station >= end || c.station <= start || a.section.len() != c.section.len() {
                continue;
            }
            for (i, u) in a.section.iter().enumerate() {
                for v in [c.section[i], c.section[(i + 1) % c.section.len()]] {
                    if (v.y - u.y).abs() < 1e-10 {
                        continue;
                    }
                    for h in [low, high] {
                        let t = (h - u.y) / (v.y - u.y);
                        let x = a.station + t * (c.station - a.station);
                        if t > 0. && t < 1. && x > start && x < end {
                            xs.push(x);
                        }
                    }
                }
            }
        }
        xs.sort_by(f64::total_cmp);
        xs.dedup_by(|a, b| (*a - *b).abs() < 1e-8);
        let mut top = Vec::with_capacity(xs.len());
        for x in xs {
            let ring = self.contour(x);
            let mut l = f64::NEG_INFINITY;
            let mut r = f64::INFINITY;
            for h in [low, high]
                .into_iter()
                .chain(ring.iter().map(|q| q.y).filter(|v| *v > low && *v < high))
            {
                let (a, c) = self
                    .deck_horizontal_span(x, h)
                    .ok_or(Invalid("Стрингер выходит за борт"))?;
                l = l.max(a);
                r = r.min(c);
            }
            if r - l < p.width - 1e-8 {
                return Err(Invalid("В оконечности нет места для профиля"));
            }
            let y = if right {
                r - p.width / 2.
            } else {
                l + p.width / 2.
            };
            top.push([x, y]);
        }
        let w = self.workbench.as_ref().ok_or(Invalid("Нет набора"))?;
        let spans = w.span_boxes()?;
        let mut pieces = vec![];
        let mut length = 0.;
        let mut center = [0., 0., z];
        for pair in top.windows(2) {
            let [[a, u], [c, v]] = [pair[0], pair[1]];
            let ds = (c - a).hypot(v - u);
            // Проверяем и сам изгиб вне прямого посадочного габарита.
            let overlaps = |x: f64, y: f64, dx: f64, dy: f64| {
                let lo = a.max(x - dx);
                let hi = c.min(x + dx);
                if hi <= lo + 1e-8 {
                    return false;
                }
                let at = |q| u + (v - u) * (q - a) / (c - a);
                at(lo).min(at(hi)) < y + dy + p.width / 2. - 1e-8
                    && at(lo).max(at(hi)) > y - dy - p.width / 2. + 1e-8
            };
            for q in &w.blocks {
                if q.id == b.id
                    || f64::from(q.at[2]) * GRID >= high - 1e-8
                    || f64::from(q.end()[2]) * GRID <= low + 1e-8
                {
                    continue;
                }
                let [x, y, _] = q.center();
                let [dx, dy, _] = q.dimensions();
                if overlaps(
                    x,
                    y,
                    (dx + f64::from(q.tip[0]).abs() * GRID) / 2.,
                    (dy + f64::from(q.tip[1]).abs() * GRID) / 2.,
                ) {
                    return Err(Invalid("Изгиб стрингера пересекает деталь"));
                }
            }
            for q in &spans {
                let [x, y, h] = q.center;
                let [dx, dy, dz] = q.size;
                let (s, k) = q.angle.sin_cos();
                if (h - z).abs() < (dz + p.height) / 2. - 1e-8
                    && overlaps(
                        x,
                        y,
                        (dx * k.abs() + dy * s.abs()) / 2.,
                        (dx * s.abs() + dy * k.abs()) / 2.,
                    )
                {
                    return Err(Invalid("Изгиб стрингера пересекает пролёт"));
                }
            }
            let mut segment = p;
            segment.length = ds;
            let mass = ds * p.area * b.material.properties().density;
            let mut inertia = segment.inertia(mass);
            let delta = (inertia[1] - inertia[0]) * ((v - u) / ds).powi(2);
            inertia[0] += delta;
            inertia[1] -= delta;
            length += ds;
            let x = (a + c) / 2.;
            let y = (u + v) / 2.;
            center[0] += ds * x;
            center[1] += ds * y;
            pieces.push((mass, x, y, inertia));
        }
        if length <= 0. {
            return Err(Invalid("Нулевая длина стрингера"));
        }
        center[0] /= length;
        center[1] /= length;
        let mut inertia = [0.; 3];
        for (m, x, y, i) in pieces {
            let xx = m * (x - center[0]).powi(2);
            let yy = m * (y - center[1]).powi(2);
            inertia[0] += i[0] + yy;
            inertia[1] += i[1] + xx;
            inertia[2] += i[2] + xx + yy;
        }
        Ok(DeckBeam {
            horizontal: true,
            top,
            knees: vec![],
            length,
            thickness: f64::from(b.gauge_mm) * 0.001,
            mass: length * p.area * b.material.properties().density,
            center,
            inertia,
        })
    }
}
