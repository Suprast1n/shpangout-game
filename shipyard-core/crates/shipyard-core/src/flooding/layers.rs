//! Интегрирование вместимости и первых моментов по высоте. Вода у всех
//! полос одна, горизонт и количество воды определяются на весь отсек.
use super::{surface::Clip, Compartment, Vec3, WaterSurface};

pub(super) const N: usize = 16;

#[derive(Clone, Copy, Default, Debug, PartialEq)]
pub(super) struct Change {
    pub volume: [f64; 2],
    pub moment: [f64; 2],
}

#[derive(Clone, Debug, PartialEq)]
struct Band {
    size: Vec3,
    center: Vec3,
    volume: f64,
    before_shell: f64,
}

#[derive(Clone, Debug, PartialEq)]
pub(super) struct Layers {
    pub capacity: f64,
    bands: Vec<Band>,
}

impl Band {
    fn fraction(&self, up: Vec3, plane: f64) -> f64 {
        let span = self.size.component_mul(&up).abs();
        let h = plane - up.dot(&self.center);
        let half = span.sum() * 0.5;
        if h.abs() >= half {
            return if h > 0. { 1. } else { 0. };
        }
        let k = span.imax();
        if h.abs() <= span[k] - half {
            return 0.5 + h / span[k];
        }
        let v = Clip::new(span).volume(half - h.abs());
        if h > 0. {
            1. - v
        } else {
            v
        }
    }
}

impl Layers {
    pub fn new(
        c: &Compartment,
        data: &[Change; N],
        owner: usize,
        shell: &super::intrusion::Footprint,
    ) -> Option<Box<Self>> {
        let dz = c.height / N as f64;
        let base = c.plan_area() * dz;
        let mut capacity = 0.;
        let mut bands = Vec::with_capacity(N);
        for (i, change) in data.iter().enumerate() {
            let volume = base + change.volume[0] + change.volume[1];
            capacity += volume;
            let length = c.length + change.volume[0] / (dz * c.breadth);
            if volume <= 0.05 * base || length <= 0.05 * c.length {
                return None;
            }
            let loss = shell.rooms.get(&owner).map_or(Change::default(), |b| b[i]);
            let before = volume - loss.volume[1];
            // Сохраняем интеграл прогиба стенки. Перераспределяем по
            // высоте только объём обшивки, на едином зеркале помещения.
            let fine = shell.fine.get(&(owner * N + i)).filter(|rows| {
                rows.iter()
                    .all(|d| before + d.volume[1] * N as f64 > 0.05 * base)
            });
            let count = if fine.is_some() { N } else { 1 };
            let h = dz / count as f64;
            for k in 0..count {
                let mut v = volume;
                let mut moment = change.moment;
                if let Some(rows) = fine {
                    v = before / count as f64 + rows[k].volume[1];
                    for (a, m) in moment.iter_mut().enumerate() {
                        *m = (*m - loss.moment[a]) / count as f64 + rows[k].moment[a];
                    }
                }
                let mut center = c.center();
                for a in 0..2 {
                    center[a] = (base / count as f64 * center[a] + moment[a]) / v.max(1e-15);
                }
                center.z = c.base_z + (i as f64 + (k as f64 + 0.5) / count as f64) * dz;
                bands.push(Band {
                    size: Vec3::new(length, v / (length * h).max(1e-15), h),
                    center,
                    volume: v,
                    before_shell: before / count as f64,
                });
            }
        }
        if capacity < c.water || !capacity.is_finite() {
            return None;
        }
        Some(Box::new(Self { capacity, bands }))
    }

    pub fn below(&self, up: Vec3, plane: f64) -> f64 {
        self.bands
            .iter()
            .map(|b| b.fraction(up, plane) * b.volume)
            .sum()
    }

    pub fn level(&self, water: f64) -> f64 {
        self.level_by(water, |b| b.volume)
    }

    pub(super) fn without_shell(&self, water: f64) -> f64 {
        self.level_by(water, |b| b.before_shell)
    }

    fn level_by(&self, mut water: f64, capacity: impl Fn(&Band) -> f64) -> f64 {
        let mut top = 0.;
        for b in &self.bands {
            let v = capacity(b);
            if water < v {
                return b.center.z + (water / v - 0.5) * b.size.z;
            }
            water -= v;
            top = b.center.z + 0.5 * b.size.z;
        }
        top
    }

    pub fn surface(&self, up: Vec3, fill: f64) -> WaterSurface {
        let water = self.capacity * fill;
        let mut lo = f64::INFINITY;
        let mut hi = f64::NEG_INFINITY;
        for b in &self.bands {
            let mid = up.dot(&b.center);
            let half = 0.5 * up.abs().dot(&b.size);
            lo = lo.min(mid - half);
            hi = hi.max(mid + half);
        }
        let elevation = if fill <= 0. {
            lo
        } else if fill >= 1. {
            hi
        } else if up == Vec3::z() {
            self.level(water)
        } else {
            for _ in 0..40 {
                let h = 0.5 * (lo + hi);
                if self.below(up, h) < water {
                    lo = h;
                } else {
                    hi = h;
                }
            }
            (lo + hi) * 0.5
        };
        let mut moment = Vec3::zeros();
        let mut volume = 0.;
        for b in &self.bands {
            let f = if fill <= 0. || fill >= 1. {
                1.
            } else {
                b.fraction(up, elevation)
            };
            if f > 0. {
                let r = Compartment::rect_surface(b.center, b.size, up, f);
                moment += r.centroid * (b.volume * f);
                volume += b.volume * f;
            }
        }
        WaterSurface {
            elevation,
            centroid: if volume > 0. {
                moment / volume
            } else {
                self.bands[0].center
            },
        }
    }
}
