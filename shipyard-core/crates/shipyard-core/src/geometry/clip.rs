//! Клиппинг полигона полуплоскостью (Sutherland–Hodgman) — «погружённая часть
//! сечения». Собственный клиппер, ~40 строк, без внешних зависимостей.
//!
//! Полуплоскость: `n·p ≤ d` — «внутри» (под водой). Для наклонной ватерлинии
//! (крен) нормаль поворачивается, что даёт точный наклонный срез без меша.

use super::{polygon, Point2D};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct HalfPlane {
    /// Единичная нормаль, направленная «наружу» (в сторону воздуха).
    pub normal: Point2D,
    /// Смещение: `n·p = d` — граница.
    pub offset: f64,
}

impl HalfPlane {
    /// Горизонтальная ватерлиния на высоте `level` (м от базовой линии).
    #[inline]
    pub fn upright(level: f64) -> Self {
        Self {
            normal: Point2D::new(0.0, 1.0),
            offset: level,
        }
    }

    /// Ватерлиния при крене `heel` (рад, + = правый борт вниз).
    /// `offset` — расстояние от начала корабельной СК до плоскости вдоль нормали.
    #[inline]
    pub fn heeled(heel: f64, offset: f64) -> Self {
        Self {
            normal: Point2D::new(-heel.sin(), heel.cos()),
            offset,
        }
    }

    #[inline]
    pub fn new(normal: Point2D, offset: f64) -> Self {
        Self { normal, offset }
    }

    /// Знаковое расстояние (нормаль единичная): < 0 — под водой.
    #[inline]
    pub fn signed_distance(&self, p: Point2D) -> f64 {
        self.normal.dot(p) - self.offset
    }

    /// Противоположная полуплоскость (часть выше ватерлинии).
    #[inline]
    pub fn flipped(&self) -> Self {
        Self {
            normal: -self.normal,
            offset: -self.offset,
        }
    }

    #[inline]
    pub fn with_offset(&self, offset: f64) -> Self {
        Self {
            normal: self.normal,
            offset,
        }
    }
}

/// Оставляет часть полигона, лежащую под полуплоскостью (`n·p ≤ d`).
/// Возвращает пустой вектор, если полигон целиком снаружи.
pub fn clip_half_plane(poly: &[Point2D], plane: &HalfPlane) -> Vec<Point2D> {
    let n = poly.len();
    if n < 3 {
        return Vec::new();
    }
    let mut out: Vec<Point2D> = Vec::with_capacity(n + 2);
    for i in 0..n {
        let a = poly[i];
        let b = poly[(i + 1) % n];
        let da = plane.signed_distance(a);
        let db = plane.signed_distance(b);
        if da <= 0.0 {
            out.push(a);
        }
        // Строгие знаки: точки ровно на плоскости уже добавлены как вершины.
        if (da < 0.0 && db > 0.0) || (da > 0.0 && db < 0.0) {
            let t = da / (da - db);
            out.push(a.lerp(b, t));
        }
    }
    dedup_consecutive(&mut out, 1e-12);
    out
}

fn dedup_consecutive(poly: &mut Vec<Point2D>, eps: f64) {
    if poly.len() < 2 {
        return;
    }
    let mut i = 0;
    while i < poly.len() {
        let j = (i + 1) % poly.len();
        if i != j && (poly[i] - poly[j]).length() <= eps && poly.len() > 2 {
            poly.remove(j);
        } else {
            i += 1;
        }
    }
}

/// Отрезки ватерлинии внутри сечения: рёбра клипнутого полигона, лежащие
/// ровно на плоскости. Для однокорпусного MVP-сечения — обычно один отрезок.
/// Концы упорядочены по `x` (левый борт → правый).
pub fn waterline_chords(
    clipped: &[Point2D],
    plane: &HalfPlane,
    eps: f64,
) -> Vec<(Point2D, Point2D)> {
    let n = clipped.len();
    let mut chords = Vec::new();
    if n < 2 {
        return chords;
    }
    for i in 0..n {
        let a = clipped[i];
        let b = clipped[(i + 1) % n];
        if plane.signed_distance(a).abs() <= eps && plane.signed_distance(b).abs() <= eps {
            let (l, r) = if a.x <= b.x { (a, b) } else { (b, a) };
            if (r.x - l.x) > eps {
                chords.push((l, r));
            }
        }
    }
    chords.sort_by(|p, q| p.0.x.total_cmp(&q.0.x));
    chords
}

/// Разумный допуск «точка на плоскости» по масштабу сечения.
pub fn chord_eps(poly: &[Point2D]) -> f64 {
    let b = polygon::bounds(poly);
    let scale = b.width().max(b.height()).max(1.0);
    1e-9 * scale
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::{area, centroid, section_properties};

    fn rect(x0: f64, y0: f64, x1: f64, y1: f64) -> Vec<Point2D> {
        vec![
            Point2D::new(x0, y0),
            Point2D::new(x1, y0),
            Point2D::new(x1, y1),
            Point2D::new(x0, y1),
        ]
    }

    #[test]
    fn fully_submerged_is_unchanged() {
        let p = rect(-3.0, 0.0, 3.0, 3.0);
        let c = clip_half_plane(&p, &HalfPlane::upright(10.0));
        assert!((area(&c) - 18.0).abs() < 1e-12);
    }

    #[test]
    fn fully_above_water_is_empty() {
        let p = rect(-3.0, 5.0, 3.0, 8.0);
        let c = clip_half_plane(&p, &HalfPlane::upright(1.0));
        assert!(c.is_empty());
        assert_eq!(area(&c), 0.0);
    }

    /// Эталон: баржа B=6, D=3, осадка T=1 → A = B·T, центроид на T/2.
    #[test]
    fn partially_submerged_rectangle_matches_analytics() {
        let p = rect(-3.0, 0.0, 3.0, 3.0);
        let plane = HalfPlane::upright(1.0);
        let c = clip_half_plane(&p, &plane);
        let s = section_properties(&c);
        assert!((s.area - 6.0).abs() < 1e-12);
        assert!((s.centroid.y - 0.5).abs() < 1e-12);
        assert!(s.centroid.x.abs() < 1e-12);
        let chords = waterline_chords(&c, &plane, chord_eps(&p));
        assert_eq!(chords.len(), 1);
        assert!((chords[0].0.x + 3.0).abs() < 1e-12);
        assert!((chords[0].1.x - 3.0).abs() < 1e-12);
    }

    /// Эталон: накренённая стенка-баржа (wall-sided).
    /// A = B·d/cos φ, x_c = sin φ·B²/(12 d), где d — смещение плоскости.
    #[test]
    fn heeled_box_matches_wall_sided_analytics() {
        let (b, depth) = (6.0, 4.0);
        let p = rect(-b / 2.0, 0.0, b / 2.0, depth);
        for heel in [0.05_f64, 0.15, 0.3] {
            let d = 1.0 * heel.cos(); // осадка по ДП = 1 м
            let plane = HalfPlane::heeled(heel, d);
            let s = section_properties(&clip_half_plane(&p, &plane));
            let a_exp = b * d / heel.cos();
            let cx_exp = heel.sin() * b * b / (12.0 * d);
            assert!((s.area - a_exp).abs() < 1e-10, "heel={heel}");
            assert!((s.centroid.x - cx_exp).abs() < 1e-10, "heel={heel}");
        }
    }

    /// Сохранение площади: под водой + над водой = вся площадь.
    #[test]
    fn clip_conserves_area_with_complement() {
        let p = vec![
            Point2D::new(-3.0, 0.0),
            Point2D::new(3.0, 0.0),
            Point2D::new(2.0, 4.0),
            Point2D::new(-1.0, 3.0),
            Point2D::new(-3.0, 1.5),
        ];
        for plane in [
            HalfPlane::upright(1.7),
            HalfPlane::heeled(0.4, 1.2),
            HalfPlane::new(Point2D::new(0.6, 0.8), 1.0),
        ] {
            let below = area(&clip_half_plane(&p, &plane));
            let above = area(&clip_half_plane(&p, &plane.flipped()));
            assert!((below + above - area(&p)).abs() < 1e-9);
        }
    }

    /// Эталон: треугольник вершиной вниз, срез на половине высоты.
    #[test]
    fn triangle_clip_matches_trapezoid_analytics() {
        // Треугольник: вершина (0,0), верхняя кромка от (-2,4) до (2,4).
        let p = vec![
            Point2D::new(0.0, 0.0),
            Point2D::new(2.0, 4.0),
            Point2D::new(-2.0, 4.0),
        ];
        let plane = HalfPlane::upright(2.0);
        let c = clip_half_plane(&p, &plane);
        // Подобный треугольник: масштаб 0.5 → площадь 0.25 от полной (8) = 2.
        assert!((area(&c) - 2.0).abs() < 1e-12);
        assert!((centroid(&c).y - 4.0 / 3.0).abs() < 1e-12);
    }

    /// Плоскость ровно через вершины: нет дублей и вырожденных рёбер.
    #[test]
    fn plane_through_vertices_is_robust() {
        let p = rect(-3.0, 0.0, 3.0, 3.0);
        let plane = HalfPlane::upright(3.0);
        let c = clip_half_plane(&p, &plane);
        assert!((area(&c) - 18.0).abs() < 1e-12);
        for i in 0..c.len() {
            let j = (i + 1) % c.len();
            assert!((c[i] - c[j]).length() > 1e-12, "дубль вершины");
        }
        let plane0 = HalfPlane::upright(0.0);
        let c0 = clip_half_plane(&p, &plane0);
        assert!(area(&c0) < 1e-12);
    }

    /// Вогнутый контур (L-форма): клиппер не должен «залипать».
    #[test]
    fn concave_polygon_clip_matches_analytics() {
        let p = vec![
            Point2D::new(0.0, 0.0),
            Point2D::new(4.0, 0.0),
            Point2D::new(4.0, 1.0),
            Point2D::new(1.0, 1.0),
            Point2D::new(1.0, 4.0),
            Point2D::new(0.0, 4.0),
        ];
        // Площадь L = 4*1 + 1*3 = 7. Срез y ≤ 1 → прямоугольник 4×1 = 4.
        assert!((area(&p) - 7.0).abs() < 1e-12);
        let c = clip_half_plane(&p, &HalfPlane::upright(1.0));
        assert!((area(&c) - 4.0).abs() < 1e-12);
        // Срез y ≤ 2 → 4 + 1 = 5.
        let c2 = clip_half_plane(&p, &HalfPlane::upright(2.0));
        assert!((area(&c2) - 5.0).abs() < 1e-12);
    }
}
