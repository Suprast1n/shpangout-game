//! Интегральные свойства замкнутого полигона (контур шпангоута).
//!
//! Все формулы — точные для прямолинейных рёбер (Green / shoelace), а не
//! приближения. Ориентация контура нормализуется внутри, поэтому CW и CCW
//! дают одинаковый физический ответ.

use super::Point2D;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Bounds {
    pub min: Point2D,
    pub max: Point2D,
}

impl Bounds {
    pub fn width(&self) -> f64 {
        self.max.x - self.min.x
    }
    pub fn height(&self) -> f64 {
        self.max.y - self.min.y
    }
}

/// Моменты инерции относительно осей, проходящих через центроид.
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct SecondMoments {
    /// ∫(y − y_c)² dA — относительно горизонтальной оси.
    pub i_about_x: f64,
    /// ∫(x − x_c)² dA — относительно вертикальной оси.
    pub i_about_y: f64,
    /// ∫(x − x_c)(y − y_c) dA — центробежный.
    pub i_xy: f64,
}

/// Геометрические свойства замкнутого сечения (по площади, ограниченной контуром).
///
/// Для шпангоута: `i_about_x` — момент инерции относительно горизонтальной оси
/// (нужен для вертикального изгиба корпусной балки, если считать по площади),
/// `i_about_y` — относительно вертикальной (нужен для горизонтального изгиба).
/// Конструкционный (тонкостенный) расчёт — в [`crate::structure`].
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct SectionProperties {
    /// Площадь, м².
    pub area: f64,
    /// Центроид площади, м.
    pub centroid: Point2D,
    /// ∫(y − y_c)² dA, м⁴.
    pub i_about_x: f64,
    /// ∫(x − x_c)² dA, м⁴.
    pub i_about_y: f64,
    /// ∫(x − x_c)(y − y_c) dA, м⁴.
    pub i_xy: f64,
    pub bounds: Bounds,
}

impl Default for SectionProperties {
    fn default() -> Self {
        Self {
            area: 0.0,
            centroid: Point2D::ZERO,
            i_about_x: 0.0,
            i_about_y: 0.0,
            i_xy: 0.0,
            bounds: Bounds {
                min: Point2D::ZERO,
                max: Point2D::ZERO,
            },
        }
    }
}

/// Знаковая площадь (CCW > 0), формула шнурования.
pub fn signed_area(poly: &[Point2D]) -> f64 {
    let n = poly.len();
    if n < 3 {
        return 0.0;
    }
    let mut s = 0.0;
    for i in 0..n {
        let a = poly[i];
        let b = poly[(i + 1) % n];
        s += a.cross(b);
    }
    0.5 * s
}

/// Площадь, м² (всегда ≥ 0).
#[inline]
pub fn area(poly: &[Point2D]) -> f64 {
    signed_area(poly).abs()
}

/// Центроид площади. Для вырожденного контура — среднее вершин (без NaN).
pub fn centroid(poly: &[Point2D]) -> Point2D {
    let n = poly.len();
    if n == 0 {
        return Point2D::ZERO;
    }
    let a = signed_area(poly);
    if a.abs() < 1e-14 {
        let sx: f64 = poly.iter().map(|p| p.x).sum();
        let sy: f64 = poly.iter().map(|p| p.y).sum();
        return Point2D::new(sx / n as f64, sy / n as f64);
    }
    let mut cx = 0.0;
    let mut cy = 0.0;
    for i in 0..n {
        let p = poly[i];
        let q = poly[(i + 1) % n];
        let cr = p.cross(q);
        cx += (p.x + q.x) * cr;
        cy += (p.y + q.y) * cr;
    }
    Point2D::new(cx / (6.0 * a), cy / (6.0 * a))
}

pub fn perimeter(poly: &[Point2D]) -> f64 {
    let n = poly.len();
    if n < 2 {
        return 0.0;
    }
    (0..n).map(|i| (poly[(i + 1) % n] - poly[i]).length()).sum()
}

pub fn bounds(poly: &[Point2D]) -> Bounds {
    if poly.is_empty() {
        return Bounds {
            min: Point2D::ZERO,
            max: Point2D::ZERO,
        };
    }
    let mut min = poly[0];
    let mut max = poly[0];
    for p in &poly[1..] {
        min.x = min.x.min(p.x);
        min.y = min.y.min(p.y);
        max.x = max.x.max(p.x);
        max.y = max.y.max(p.y);
    }
    Bounds { min, max }
}

/// Моменты инерции относительно центроида (точные для полигона).
pub fn second_moments(poly: &[Point2D]) -> SecondMoments {
    let n = poly.len();
    if n < 3 {
        return SecondMoments::default();
    }
    let a_signed = signed_area(poly);
    if a_signed.abs() < 1e-14 {
        return SecondMoments::default();
    }
    // Нормализуем ориентацию знаком, чтобы не копировать контур.
    let sign = if a_signed < 0.0 { -1.0 } else { 1.0 };
    let c = centroid(poly);
    let (mut ix, mut iy, mut ixy) = (0.0, 0.0, 0.0);
    for i in 0..n {
        let p = poly[i];
        let q = poly[(i + 1) % n];
        let cr = sign * p.cross(q);
        ix += cr * (p.y * p.y + p.y * q.y + q.y * q.y);
        iy += cr * (p.x * p.x + p.x * q.x + q.x * q.x);
        ixy += cr * (p.x * q.y + 2.0 * p.x * p.y + 2.0 * q.x * q.y + q.x * p.y);
    }
    let a = a_signed.abs();
    SecondMoments {
        i_about_x: ix / 12.0 - a * c.y * c.y,
        i_about_y: iy / 12.0 - a * c.x * c.x,
        i_xy: ixy / 24.0 - a * c.x * c.y,
    }
}

/// Полный набор геометрических свойств сечения.
pub fn section_properties(poly: &[Point2D]) -> SectionProperties {
    let m = second_moments(poly);
    SectionProperties {
        area: area(poly),
        centroid: centroid(poly),
        i_about_x: m.i_about_x,
        i_about_y: m.i_about_y,
        i_xy: m.i_xy,
        bounds: bounds(poly),
    }
}

/// Симметрия редактора: из правой половины (от ДП внизу до ДП вверху)
/// собирает замкнутый симметричный контур.
pub fn mirror_starboard_half(half: &[Point2D]) -> Vec<Point2D> {
    let mut out: Vec<Point2D> = half.to_vec();
    for p in half.iter().rev() {
        let m = Point2D::new(-p.x, p.y);
        // Не дублируем точки, лежащие на ДП.
        if m.x.abs() < 1e-12
            && out
                .last()
                .map(|l| (l.y - m.y).abs() < 1e-12)
                .unwrap_or(false)
        {
            continue;
        }
        out.push(m);
    }
    // Убираем возможное замыкающее дублирование первой точки.
    if out.len() > 2 {
        if let (Some(first), Some(last)) = (out.first().copied(), out.last().copied()) {
            if (first - last).length() < 1e-12 {
                out.pop();
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Эталон: параллельный перенос не меняет центроидные моменты инерции.
    #[test]
    fn inertia_is_translation_invariant() {
        let p = vec![
            Point2D::new(-3.0, 0.0),
            Point2D::new(3.0, 0.0),
            Point2D::new(3.0, 3.0),
            Point2D::new(-3.0, 3.0),
        ];
        let shifted: Vec<Point2D> = p.iter().map(|q| *q + Point2D::new(10.0, -4.0)).collect();
        let a = second_moments(&p);
        let b = second_moments(&shifted);
        assert!((a.i_about_x - b.i_about_x).abs() < 1e-9);
        assert!((a.i_about_y - b.i_about_y).abs() < 1e-9);
    }

    /// Эталон: теорема Гюйгенса–Штейнера I_base = I_c + A·d².
    #[test]
    fn parallel_axis_theorem_holds() {
        let (b, h) = (6.0, 3.0);
        let p = vec![
            Point2D::new(-b / 2.0, 0.0),
            Point2D::new(b / 2.0, 0.0),
            Point2D::new(b / 2.0, h),
            Point2D::new(-b / 2.0, h),
        ];
        let s = section_properties(&p);
        // Момент относительно килевой линии y=0.
        let i_base: f64 = (0..p.len())
            .map(|i| {
                let a = p[i];
                let c = p[(i + 1) % p.len()];
                a.cross(c) * (a.y * a.y + a.y * c.y + c.y * c.y) / 12.0
            })
            .sum();
        let expected = s.i_about_x + s.area * s.centroid.y.powi(2);
        assert!((i_base - expected).abs() < 1e-10);
    }
}
