//! Свободная поверхность в прямоугольной ячейке.
//! Уровень — константа плоскости n·x = elevation. При плескании n индивидуальна.
use super::Compartment;
use crate::hydrostatics::Vec3;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct WaterSurface {
    pub elevation: f64,
    pub centroid: Vec3,
}

impl Compartment {
    pub fn center(&self) -> Vec3 {
        Vec3::new(
            self.x_start + self.length * 0.5,
            self.y_center,
            self.base_z + self.height * 0.5,
        )
    }

    /// Объём и центр воды при заданной ориентации судна.
    pub fn water_surface(&self, up: Vec3) -> WaterSurface {
        self.surface_for(up, self.fill_fraction())
    }

    pub(super) fn surface_for(&self, up: Vec3, fill: f64) -> WaterSurface {
        if let Some(l) = &self.layers {
            return l.surface(up, fill);
        }
        Self::rect_surface(
            self.center(),
            Vec3::new(self.length, self.breadth, self.height),
            up,
            fill,
        )
    }

    pub(super) fn rect_surface(center: Vec3, size: Vec3, up: Vec3, fill: f64) -> WaterSurface {
        let span = size.component_mul(&up).abs();
        let mid = up.dot(&center);
        let half = span.sum() * 0.5;
        let f = fill.min(1.0 - fill);
        if f <= 0.0 {
            return WaterSurface {
                elevation: mid + if fill > 0.5 { half } else { -half },
                centroid: center,
            };
        }
        // При небольшом наклоне плоскость пересекает все четыре боковые стенки.
        // В этом случае интегралы линейной глубины и её квадрата точны без поиска.
        let mut shift = Vec3::zeros();
        let elevation;
        let k = span.imax();
        if span[k] * f >= half - span[k] * 0.5 {
            elevation = mid + (fill - 0.5) * span[k];
            let mut variance = 0.;
            for j in 0..3 {
                if j != k {
                    shift[j] = -size[j].powi(2) * up[j] / (12. * fill * span[k]);
                    variance += span[j].powi(2) / 12.;
                }
            }
            shift[k] =
                up[k].signum() * size[k] * 0.5 * (fill - 1. + variance / (fill * span[k].powi(2)));
        } else {
            // Отсечение полупространством. При заполнении > 1/2 считаем
            // меньший воздушный клин и вычитаем его первый момент.
            let clip = Clip::new(span);
            let h = clip.height(half, f);
            let (v, m) = clip.moments(h);
            elevation = mid + if fill > 0.5 { half - h } else { h - half };
            if v > 0. {
                for j in 0..3 {
                    shift[j] =
                        up[j].signum() * size[j] * (m[j] / v - 0.5).clamp(-0.5, 0.5) * f / fill;
                }
            }
        }
        WaterSurface {
            elevation,
            centroid: center + shift,
        }
    }

    pub(super) fn below(&self, up: Vec3, sill: f64) -> f64 {
        if let Some(l) = &self.layers {
            return l.below(up, sill);
        }
        let span = Vec3::new(self.length, self.breadth, self.height)
            .component_mul(&up)
            .abs();
        let h = sill - up.dot(&self.center());
        let v = Clip::new(span).volume(span.sum() * 0.5 - h.abs());
        self.volume() * if h > 0. { 1. - v } else { v }
    }
}

// Доля единичного куба под плоскостью и первые моменты. Включение-исключение
// по вершинам симплекса. Почти параллельные оси исключаем для устойчивости.
pub(super) struct Clip {
    span: Vec3,
    n: i32,
    denom: f64,
    excluded: [f64; 3],
    terms: [(Vec3, f64, f64); 8],
    count: usize,
}

impl Clip {
    pub(super) fn new(span: Vec3) -> Self {
        let mut clip = Self {
            span,
            n: 0,
            denom: 1.,
            excluded: [0.; 3],
            terms: [(Vec3::zeros(), 0., 0.); 8],
            count: 0,
        };
        let mut mask = 0;
        let tolerance = span.max() * 1e-5;
        for i in 0..3 {
            if span[i] > tolerance {
                mask |= 1 << i;
                clip.n += 1;
                clip.denom *= span[i] * clip.n as f64;
            } else {
                clip.excluded[i] = 0.5 * span[i];
            }
        }
        for subset in 0_u32..8 {
            if subset & !mask != 0 {
                continue;
            }
            let corner = Vec3::new(
                (subset & 1) as f64,
                ((subset >> 1) & 1) as f64,
                ((subset >> 2) & 1) as f64,
            );
            let sign = if subset.count_ones() % 2 == 0 {
                1.
            } else {
                -1.
            };
            clip.terms[clip.count] = (corner, span.dot(&corner), sign);
            clip.count += 1;
        }
        clip
    }

    fn height(&self, half: f64, fraction: f64) -> f64 {
        // При умеренном крене все четыре верхние вершины выше границы
        // поиска. У нижних вершин сохраняем порядок и деление каждого
        // слагаемого на знаменатель, как в общем расчёте объёма.
        if self.n == 3 && self.span.z >= half {
            let lower = &self.terms[..4];
            Self::bisect(half, fraction, |h| {
                let mut v = 0.;
                for &(_, offset, sign) in lower {
                    let r = h - offset;
                    if r > 0. {
                        v += sign * r.powi(3) / self.denom;
                    }
                }
                v.clamp(0., 1.)
            })
        } else {
            Self::bisect(half, fraction, |h| self.volume(h))
        }
    }

    fn bisect(mut hi: f64, fraction: f64, volume: impl Fn(f64) -> f64) -> f64 {
        let mut lo = 0.;
        for _ in 0..38 {
            let h = (lo + hi) * 0.5;
            if volume(h) < fraction {
                lo = h;
            } else {
                hi = h;
            }
        }
        (lo + hi) * 0.5
    }

    pub(super) fn volume(&self, h: f64) -> f64 {
        // Поиск уровня использует только объём. Сохраняем тот же порядок
        // операций, а первый момент считаем один раз после двоичного поиска.
        match self.n {
            1 => self.volume_of_order::<1>(h),
            2 => self.volume_of_order::<2>(h),
            3 => self.volume_of_order::<3>(h),
            // Вырожденная ячейка. Это та же формула, что и при n = 0.
            _ => self.volume_of_order::<0>(h),
        }
    }

    #[inline]
    fn volume_of_order<const ORDER: i32>(&self, h: f64) -> f64 {
        // Показатель постоянен для цикла; компилятор раскрывает powi в
        // простые умножения. Порядок слагаемых и 38 итераций не меняются.
        let h = ((h - self.excluded[0]) - self.excluded[1]) - self.excluded[2];
        let mut volume = 0.;
        for &(_, offset, sign) in &self.terms[..self.count] {
            let r = h - offset;
            if r > 0. {
                volume += sign * r.powi(ORDER) / self.denom;
            }
        }
        volume.clamp(0., 1.)
    }

    fn moments(&self, h: f64) -> (f64, Vec3) {
        let h = ((h - self.excluded[0]) - self.excluded[1]) - self.excluded[2];
        let mut volume = 0.;
        let mut first = Vec3::zeros();
        let tolerance = self.span.max() * 1e-5;
        for &(corner, offset, sign) in &self.terms[..self.count] {
            let r = h - offset;
            if r <= 0. {
                continue;
            }
            let dv = sign * r.powi(self.n) / self.denom;
            volume += dv;
            for i in 0..3 {
                first[i] += dv
                    * if self.span[i] <= tolerance {
                        0.5
                    } else {
                        corner[i] + r / ((self.n + 1) as f64 * self.span[i])
                    };
            }
        }
        (volume.clamp(0., 1.), first)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn wedge_height_matches_full_search_bit_for_bit() {
        for span in [
            Vec3::new(0.17, 0.03, 2.8),
            Vec3::new(0.05, 0.7, 0.75),
            Vec3::new(0.7, 0.05, 0.74999),
            Vec3::new(1e-10, 0.3, 5.),
            Vec3::new(1., 1., 1.),
            Vec3::new(4., 0.05, 0.01),
        ] {
            let clip = Clip::new(span);
            let half = span.sum() * 0.5;
            for k in 0..=500 {
                let fraction = k as f64 / 1000.;
                let full = Clip::bisect(half, fraction, |h| clip.volume(h));
                assert_eq!(clip.height(half, fraction).to_bits(), full.to_bits());
            }
        }
    }

    #[test]
    fn clip_volume_matches_unspecialized_calculation_bit_for_bit() {
        for span in [
            Vec3::zeros(),
            Vec3::new(0.0, 0.19, 3.2),
            Vec3::new(3.2, 0.0, 0.0),
            Vec3::new(2.89, 0.17, 0.003),
            Vec3::new(100., 12., 0.0002),
        ] {
            let clip = Clip::new(span);
            for i in -1..205 {
                let h = span.sum() * i as f64 / 200.;
                let adjusted = ((h - clip.excluded[0]) - clip.excluded[1]) - clip.excluded[2];
                let mut reference = 0.;
                for &(_, offset, sign) in &clip.terms[..clip.count] {
                    let r = adjusted - offset;
                    if r > 0. {
                        reference += sign * r.powi(std::hint::black_box(clip.n)) / clip.denom;
                    }
                }
                assert_eq!(
                    clip.volume(h).to_bits(),
                    reference.clamp(0., 1.).to_bits()
                );
            }
        }
    }

    #[test]
    fn triangular_wedge_and_air_complement() {
        let mut c = Compartment::new("клин", 4., 2., 0., 2.).with_water(2.);
        let up = Vec3::new(0., -1., 1.).normalize();
        let s = c.water_surface(up);
        assert!(s.elevation.abs() < 1e-9);
        assert!((s.centroid - Vec3::new(2., 2. / 3., 1. / 3.)).norm() < 1e-9);
        c.water = 14.;
        assert!((c.water_surface(up).centroid.y - 2. / 21.).abs() < 1e-9);
    }
    #[test]
    fn corner_tetrahedron_and_inversion() {
        let c = Compartment::new("куб", 1., 1., 0., 1.).with_water(1. / 6.);
        let s = c.water_surface(Vec3::new(1., 1., 1.).normalize());
        assert!((s.centroid - Vec3::new(0.25, -0.25, 0.25)).norm() < 1e-9);
        assert!((c.water_surface(-Vec3::z()).centroid.z - 11. / 12.).abs() < 1e-9);
    }
}
