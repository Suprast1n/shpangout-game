//! Лофтинг: корпус из сечений → треугольный меш для рендера.
//!
//! Важно (столп 4.1): **меш — только для визуала**. Физика считает по сечениям,
//! поэтому точность лофта не влияет на гидростатику/прочность. Тем не менее
//! меш проверяется тестами на водонепроницаемость и на объём (теорема о
//! дивергенции), иначе «серая баржа» в Godot будет дырявой.

use super::{Hull, Point2D};
use crate::error::{CoreError, Result};

#[derive(Debug, Clone, PartialEq)]
pub struct LoftMesh {
    /// Original triangle per clipped face, for material and mass lookup.
    pub sources: Vec<[u32; 3]>,
    /// Вершины в корабельной СК: `[x_в_нос, y_на_борт, z_вверх]`.
    pub vertices: Vec<[f64; 3]>,
    /// Индексы треугольников, обход против часовой стрелки при взгляде снаружи.
    pub indices: Vec<u32>,
}

impl LoftMesh {
    pub fn triangle_count(&self) -> usize {
        self.indices.len() / 3
    }

    /// Объём по теореме о дивергенции: V = Σ (a × b)·c / 6.
    /// Совпадает с геометрическим объёмом только для замкнутого меша с
    /// наружными нормалями — это и есть наш тест водонепроницаемости.
    pub fn signed_volume(&self) -> f64 {
        let mut v = 0.0;
        for t in self.indices.chunks_exact(3) {
            let a = self.vertices[t[0] as usize];
            let b = self.vertices[t[1] as usize];
            let c = self.vertices[t[2] as usize];
            v += dot3(&cross3(&a, &b), &c) / 6.0;
        }
        v
    }
}

fn dot3(a: &[f64; 3], b: &[f64; 3]) -> f64 {
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}

fn cross3(a: &[f64; 3], b: &[f64; 3]) -> [f64; 3] {
    [
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    ]
}

/// Приводит контур к каноническому виду: CCW и старт с «килевой» точки
/// (минимум по y, при равенстве — по x). Без этого соседние станции
/// сшиваются с перекрутом.
fn canonical(section: &[Point2D]) -> Vec<Point2D> {
    let mut pts = section.to_vec();
    if super::signed_area(&pts) < 0.0 {
        pts.reverse();
    }
    let mut start = 0;
    for i in 1..pts.len() {
        if (pts[i].y, pts[i].x) < (pts[start].y, pts[start].x) {
            start = i;
        }
    }
    pts.rotate_left(start);
    pts
}

/// Пересемплирование контура по длине дуги ровно в `n` точек.
fn resample(section: &[Point2D], n: usize) -> Vec<Point2D> {
    let m = section.len();
    if m < 3 || n < 3 {
        return section.to_vec();
    }
    let lengths: Vec<f64> = (0..m)
        .map(|i| (section[(i + 1) % m] - section[i]).length())
        .collect();
    let perim: f64 = lengths.iter().sum();
    if perim <= 1e-12 {
        return vec![section[0]; n];
    }
    let mut cum = vec![0.0; m + 1];
    for i in 0..m {
        cum[i + 1] = cum[i] + lengths[i];
    }
    (0..n)
        .map(|k| {
            let target = perim * k as f64 / n as f64;
            // Ищем ребро, на которое попадает target (бинарно, детерминированно).
            let mut lo = 0usize;
            let mut hi = m;
            while hi - lo > 1 {
                let mid = (lo + hi) / 2;
                if cum[mid] <= target {
                    lo = mid;
                } else {
                    hi = mid;
                }
            }
            let a = section[lo];
            let b = section[(lo + 1) % m];
            let seg = cum[lo + 1] - cum[lo];
            let t = if seg > 1e-12 {
                (target - cum[lo]) / seg
            } else {
                0.0
            };
            a.lerp(b, t.clamp(0.0, 1.0))
        })
        .collect()
}

/// Канонический отсчёт для пробного сечения с несовпадающей разбивкой.
pub(super) fn matched_section(section: &[Point2D], n: usize) -> Vec<Point2D> {
    resample(&canonical(section), n)
}

/// Строит водонепроницаемый меш корпуса: боковая поверхность из квадов
/// + веерные заглушки на оконечностях.
pub fn loft(hull: &Hull, samples_per_section: usize) -> Result<LoftMesh> {
    loft_impl(hull, samples_per_section, false)
}

/// Физическая обшивка: борта, днище и торцы. Верх расчётного
/// объёма — вспомогательная граница, а не лист металла на палубе.
pub fn loft_skin(hull: &Hull, samples_per_section: usize) -> Result<LoftMesh> {
    let mut m = full_skin(hull, samples_per_section)?;
    if !hull.outlines.is_empty() {
        return Ok(hull.trimmed(m, false));
    }
    if !hull.sheets.is_empty() {
        m.indices = m
            .indices
            .chunks_exact(3)
            .filter(|t| hull.sheet_density(t) != Some(0.))
            .flatten()
            .copied()
            .collect();
    }
    Ok(m)
}
pub(super) fn full_skin(hull: &Hull, samples_per_section: usize) -> Result<LoftMesh> {
    loft_impl(hull, samples_per_section, hull.lofted_shell.is_some())
}

fn loft_impl(hull: &Hull, samples_per_section: usize, open_top: bool) -> Result<LoftMesh> {
    hull.validate()?;
    let s = hull.frames.len();
    let matched = hull.lofted_shell.is_some();
    let n = if matched {
        hull.frames[0].section.len()
    } else {
        samples_per_section.max(3)
    };
    let rings: Vec<Vec<Point2D>> = hull
        .frames
        .iter()
        .map(|f| {
            if matched {
                f.section.clone()
            } else {
                matched_section(&f.section, n)
            }
        })
        .collect();
    let mut vertices = Vec::with_capacity(s * n);
    for (si, f) in hull.frames.iter().enumerate() {
        for p in &rings[si] {
            vertices.push([f.station, p.x, p.y]);
        }
    }
    let stem = hull.sharp_bow();
    let top = 5 << hull.lofted_refinements.unwrap_or(0).min(2);
    // В замкнутом объёме объединяем парные вершины. У листов оставляем
    // разные индексы для нормалей двух бортов, разметки поясов и вырезов.
    let idx = |si: usize, i: usize| {
        let k = if stem && si == s-1 && !open_top {
            if rings[si][0].y == rings[si][top].y { 0 } else { i.min(n-i).min(top) }
        } else { i };
        (si * n + k) as u32
    };

    let mut indices: Vec<u32> = Vec::with_capacity((s - 1) * n * 6 + n * 6);
    let deck_edge = |j: usize| {
        if !open_top {
            return false;
        }
        let split = 1 << hull.lofted_refinements.unwrap_or(0);
        if n == 11 * split {
            // Ряды 5 и 6 — две кромки борта. После уточнения контура
            // между ними может быть несколько коллинеарных отрезков.
            return (5 * split..6 * split).contains(&j);
        }
        // Для простых вручную заданных сечений: горизонтальная верхняя грань.
        rings.iter().all(|ring| {
            let top = ring.iter().map(|p| p.y).fold(f64::NEG_INFINITY, f64::max);
            ring[j].y >= top - 1e-8 && ring[(j + 1) % n].y >= top - 1e-8
        })
    };
    let top_edges: Vec<bool> = (0..n).map(deck_edge).collect();
    // Борта: секции CCW в плоскости (Y,Z), станции растут по +X → нормали наружу.
    for si in 0..s - 1 {
        for (i, &skip) in top_edges.iter().enumerate() {
            if skip {
                continue;
            }
            let j = (i + 1) % n;
            indices.extend_from_slice(&[
                idx(si, i),
                idx(si, j),
                idx(si + 1, j),
                idx(si, i),
                idx(si + 1, j),
                idx(si + 1, i),
            ]);
        }
    }
    // Заглушки: корма (нормаль −X) — обратный обход, нос (+X) — прямой.
    if matched {
        for t in super::shell::cap(&rings[0])? {
            indices.extend_from_slice(&[idx(0, t[0]), idx(0, t[2]), idx(0, t[1])]);
        }
        if stem {
            // В вершине наклонного форштевня от каждого квада остаётся
            // лишь один треугольник. Торцевого листа здесь нет.
            indices = indices.chunks_exact(3).filter(|t| {
                vertices[t[1] as usize] != vertices[t[2] as usize]
                    && vertices[t[0] as usize] != vertices[t[1] as usize]
                    && vertices[t[0] as usize] != vertices[t[2] as usize]
            }).flatten().copied().collect();
        } else {
            for t in super::shell::cap(&rings[s - 1])? {
                indices.extend_from_slice(&[idx(s - 1, t[0]), idx(s - 1, t[1]), idx(s - 1, t[2])]);
            }
        }
    } else {
        for i in 1..n - 1 {
            indices.extend_from_slice(&[idx(0, 0), idx(0, i + 1), idx(0, i)]);
            indices.extend_from_slice(&[idx(s - 1, 0), idx(s - 1, i), idx(s - 1, i + 1)]);
        }
    }

    if s < 2 {
        return Err(CoreError::TooFewPoints { need: 2, got: s });
    }
    Ok(LoftMesh {
        vertices,
        indices,
        sources: Vec::new(),
    })
}

/// Проверка, что меш замкнут и ориентируем: каждое направленное ребро встречается
/// ровно один раз (и, значит, обратное ему — тоже ровно один раз).
pub fn is_watertight(mesh: &LoftMesh) -> bool {
    use std::collections::HashMap;
    let mut counts: HashMap<(u32, u32), u32> = HashMap::new();
    for t in mesh.indices.chunks_exact(3) {
        for k in 0..3 {
            let a = t[k];
            let b = t[(k + 1) % 3];
            if a == b {
                return false;
            }
            *counts.entry((a, b)).or_insert(0) += 1;
        }
    }
    counts.values().all(|&c| c == 1)
        && counts
            .iter()
            .all(|(&(a, b), _)| counts.contains_key(&(b, a)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stem_meets_deck_and_survives_refinement() {
        let json = include_str!("../../../../../shipyard-godot/blueprints/ladoga.json");
        for inclined in [false, true] {
            let mut h = Hull::from_json(json).unwrap();
            let end = h.frames.last_mut().unwrap();
            for p in &mut end.section {
                p.x = 0.;
                if inclined { p.y = 4.6; }
            }
            for level in 0..=2 {
                if level > 0 { h.refine_lofted_sections().unwrap(); }
                h.validate().unwrap();
                let mesh = loft(&h, 24).unwrap();
                assert!(is_watertight(&mesh) && mesh.signed_volume() > 0.);
                let skin = loft_skin(&h, 24).unwrap();
                assert!(skin.indices.chunks_exact(3).all(|t|
                    t.iter().any(|&i| skin.vertices[i as usize][0] < 24.)));
                let deck = h.decks[1].mesh_on(Some(&h));
                assert!(is_watertight(&deck));
                assert!(deck.vertices.iter().flatten().all(|v| v.is_finite()));
                assert!(deck.vertices.iter().filter(|v| v[0] == 24.).all(|v| v[1] == 0.));
                assert!(h.lofted_shell_load().0.is_finite());
            }
            h.frames[1].section = h.frames.last().unwrap().section.clone();
            assert!(h.validate().is_err());
        }
    }

    #[test]
    fn barge_loft_is_watertight_and_has_exact_volume() {
        let hull = Hull::barge("Баржа", 20.0, 6.0, 3.0, 11);
        // Периметр сечения 18 м, 24 точки → шаг 0.75 м, углы попадают в выборку.
        let mesh = loft(&hull, 24).unwrap();
        assert!(is_watertight(&mesh), "меш должен быть замкнут");
        assert_eq!(mesh.vertices.len(), 11 * 24);
        assert_eq!(mesh.triangle_count(), 10 * 24 * 2 + 2 * 22);
        // Эталон: объём меша = L·B·D.
        assert!(
            (mesh.signed_volume() - 20.0 * 6.0 * 3.0).abs() < 1e-8,
            "V={}",
            mesh.signed_volume()
        );
    }

    /// Наружные нормали: объём положителен, а не отрицателен.
    #[test]
    fn normals_point_outward() {
        let hull = Hull::barge("Баржа", 10.0, 4.0, 2.0, 5);
        let mesh = loft(&hull, 16).unwrap();
        assert!(mesh.signed_volume() > 0.0);
    }

    /// Неравномерные сечения: объём лофта ≈ объём по формуле усечённой призмы.
    #[test]
    fn tapered_hull_volume_matches_analytics() {
        // Корпус из двух сечений: квадрат 4×4 и квадрат 2×2, длина 6.
        let big = vec![
            Point2D::new(-2.0, 0.0),
            Point2D::new(2.0, 0.0),
            Point2D::new(2.0, 4.0),
            Point2D::new(-2.0, 4.0),
        ];
        let small = vec![
            Point2D::new(-1.0, 0.0),
            Point2D::new(1.0, 0.0),
            Point2D::new(1.0, 2.0),
            Point2D::new(-1.0, 2.0),
        ];
        let hull = Hull::new(
            "Усечённый",
            vec![
                crate::geometry::Frame::new(0.0, big),
                crate::geometry::Frame::new(6.0, small),
            ],
        );
        let mesh = loft(&hull, 24).unwrap();
        // Эталон (пирамида-«prismatoid» по Симпсону): V = L/6·(A1 + 4Am + A2),
        // среднее сечение 3×3 = 9 → V = 6/6·(16 + 36 + 4) = 56.
        let expected = 6.0 / 6.0 * (16.0 + 4.0 * 9.0 + 4.0);
        assert!(
            (mesh.signed_volume() - expected).abs() < 0.02 * expected,
            "V={} exp={expected}",
            mesh.signed_volume()
        );
    }

    #[test]
    fn canonical_form_is_stable_under_rotation_of_input() {
        let a = vec![
            Point2D::new(0.0, 0.0),
            Point2D::new(1.0, 0.0),
            Point2D::new(1.0, 1.0),
            Point2D::new(0.0, 1.0),
        ];
        let mut b = a.clone();
        b.rotate_left(2);
        assert_eq!(canonical(&a), canonical(&b));
        let mut c = a.clone();
        c.reverse();
        assert_eq!(canonical(&a), canonical(&c));
    }

    #[test]
    fn resample_preserves_perimeter_points_count() {
        let a = vec![
            Point2D::new(0.0, 0.0),
            Point2D::new(2.0, 0.0),
            Point2D::new(2.0, 1.0),
            Point2D::new(0.0, 1.0),
        ];
        let r = resample(&a, 12);
        assert_eq!(r.len(), 12);
        // Все точки лежат на границе прямоугольника.
        for p in &r {
            let on_edge = (p.x.abs() < 1e-12)
                || ((p.x - 2.0).abs() < 1e-12)
                || (p.y.abs() < 1e-12)
                || ((p.y - 1.0).abs() < 1e-12);
            assert!(on_edge, "точка вне границы: {p:?}");
        }
    }

    #[test]
    fn loft_rejects_single_station() {
        let hull = Hull::new(
            "Одно сечение",
            vec![crate::geometry::Frame::new(
                0.0,
                vec![
                    Point2D::new(-1.0, 0.0),
                    Point2D::new(1.0, 0.0),
                    Point2D::new(0.0, 1.0),
                ],
            )],
        );
        assert!(loft(&hull, 8).is_err());
    }
}
