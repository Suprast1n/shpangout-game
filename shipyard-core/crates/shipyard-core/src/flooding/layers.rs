//! Интегрирование вместимости и первых моментов по высоте. Вода у всех
//! полос одна, горизонт и количество воды определяются на весь отсек.
use super::{surface::Clip, Compartment, Vec3, WaterSurface};

pub(super) const N: usize = 16;

#[derive(Clone, Copy, Default)]
pub(super) struct Change {
    pub volume: [f64; 2],
    pub moment: [f64; 2],
}

#[derive(Clone, Debug, PartialEq)]
struct Band {
    size: Vec3,
    center: Vec3,
    volume: f64,
}

#[derive(Clone, Debug, PartialEq)]
pub(super) struct Layers {
    pub capacity: f64,
    bands: [Band; N],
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
    pub fn new(c: &Compartment, data: &[Change; N]) -> Option<Box<Self>> {
        let dz = c.height / N as f64;
        let base = c.plan_area() * dz;
        let mut capacity = 0.;
        let mut valid = true;
        let bands = std::array::from_fn(|i| {
            let change = data[i];
            let volume = base + change.volume[0] + change.volume[1];
            capacity += volume;
            // При двух направлениях сохраняем объём и горизонтальные
            // моменты. Ширину определяем по фактической площади полосы.
            let length = c.length + change.volume[0] / (dz * c.breadth);
            valid &= volume > 0.05 * base && length > 0.05 * c.length;
            let mut center = c.center();
            for a in 0..2 {
                center[a] = (base * center[a] + change.moment[a]) / volume.max(1e-15);
            }
            center.z = c.base_z + (i as f64 + 0.5) * dz;
            Band {
                size: Vec3::new(length, volume / (length * dz).max(1e-15), dz),
                center,
                volume,
            }
        });
        if !valid || capacity < c.water || !capacity.is_finite() {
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

    pub fn level(&self, mut water: f64) -> f64 {
        for b in &self.bands {
            if water < b.volume {
                return b.center.z + (water / b.volume - 0.5) * b.size.z;
            }
            water -= b.volume;
        }
        let last = &self.bands[N - 1];
        last.center.z + 0.5 * last.size.z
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
