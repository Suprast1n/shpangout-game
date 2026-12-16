//! Квазистатическая свободная поверхность в прямоугольной ячейке.
//! Уровень — проекция на мировую вертикаль относительно начала корпуса.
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
        let center = self.center();
        let size = Vec3::new(self.length, self.breadth, self.height);
        let span = size.component_mul(&up).abs();
        let mid = up.dot(&center);
        let half = span.sum() * 0.5;
        let fill = self.fill_fraction();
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
            let (mut lo, mut hi) = (0., half);
            for _ in 0..38 {
                let h = (lo + hi) * 0.5;
                if clipped(span, h).0 < f {
                    lo = h;
                } else {
                    hi = h;
                }
            }
            let h = (lo + hi) * 0.5;
            let (v, m) = clipped(span, h);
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
        let span = Vec3::new(self.length, self.breadth, self.height)
            .component_mul(&up)
            .abs();
        let h = sill - up.dot(&self.center());
        let v = clipped(span, span.sum() * 0.5 - h.abs()).0;
        self.volume() * if h > 0. { 1. - v } else { v }
    }
}

// Доля единичного куба под плоскостью и первые моменты. Включение-исключение
// по вершинам симплекса. Почти параллельные оси исключаем для устойчивости.
fn clipped(span: Vec3, mut h: f64) -> (f64, Vec3) {
    let mut mask = 0;
    let mut n = 0;
    let mut denom = 1.;
    for i in 0..3 {
        if span[i] > span.max() * 1e-5 {
            mask |= 1 << i;
            n += 1;
            denom *= span[i] * n as f64;
        } else {
            h -= 0.5 * span[i];
        }
    }
    let mut volume = 0.;
    let mut first = Vec3::zeros();
    for subset in 0_u32..8 {
        if subset & !mask != 0 {
            continue;
        }
        let corner = Vec3::new(
            (subset & 1) as f64,
            ((subset >> 1) & 1) as f64,
            ((subset >> 2) & 1) as f64,
        );
        let r = h - span.dot(&corner);
        if r <= 0. {
            continue;
        }
        let dv = if subset.count_ones() % 2 == 0 {
            1.
        } else {
            -1.
        } * r.powi(n)
            / denom;
        volume += dv;
        for i in 0..3 {
            first[i] += dv
                * if mask & (1 << i) == 0 {
                    0.5
                } else {
                    corner[i] + r / ((n + 1) as f64 * span[i])
                };
        }
    }
    (volume.clamp(0., 1.), first)
}

#[cfg(test)]
mod tests {
    use super::*;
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
