//! Тонкостенное конструкционное сечение: обшивка «впечена» в свойства станции.
//!
//! Контур трактуется как срединная линия обшивки. Для прямолинейного ребра
//! интегралы берутся точно:
//! * `A = Σ t·L`
//! * `∫y dA = Σ t·L·(y₁+y₂)/2`
//! * `∫y² dA = Σ t·L·(y₁² + y₁y₂ + y₂²)/3`
//!
//! Момент инерции относительно нейтральной оси: `I = ∫y²dA − A·y_c²`,
//! моменты сопротивления `Z = I/c`, где c — расстояние до палубы/киля.

use crate::error::{CoreError, Result};
use crate::geometry::{bounds, Point2D};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize, Default)]
pub struct StructuralProperties {
    /// Площадь конструкционного материала в сечении, м².
    pub area: f64,
    /// Центроид материала (положение нейтральной оси), м.
    pub centroid: Point2D,
    /// Момент инерции относительно горизонтальной нейтральной оси, м⁴.
    pub i_about_x: f64,
    /// Момент инерции относительно вертикальной нейтральной оси, м⁴.
    pub i_about_y: f64,
    pub y_min: f64,
    pub y_max: f64,
    /// Момент сопротивления по палубе, м³.
    pub z_deck: f64,
    /// Момент сопротивления по килю, м³.
    pub z_keel: f64,
}

impl StructuralProperties {
    /// Погонная масса конструкции, кг/м.
    #[inline]
    pub fn mass_per_meter(&self, density: f64) -> f64 {
        self.area * density
    }
}

/// Тонкостенные свойства сечения с толщиной по рёбрам (`thickness.len() == poly.len()`,
/// thickness[i] — толщина ребра poly[i] → poly[i+1]).
pub fn thin_wall_properties(poly: &[Point2D], thickness: &[f64]) -> Result<StructuralProperties> {
    let n = poly.len();
    if n < 3 {
        return Err(CoreError::TooFewPoints { need: 3, got: n });
    }
    if thickness.len() != n {
        return Err(CoreError::Invalid(
            "толщин должно быть столько же, сколько рёбер контура",
        ));
    }
    let (mut a, mut sy, mut sx, mut iyy, mut ixx) = (0.0, 0.0, 0.0, 0.0, 0.0);
    for i in 0..n {
        let p = poly[i];
        let q = poly[(i + 1) % n];
        let t = thickness[i];
        if !(t > 0.0) {
            return Err(CoreError::Invalid("толщина обшивки должна быть > 0"));
        }
        let len = (q - p).length();
        let ae = t * len;
        a += ae;
        sy += ae * (p.y + q.y) * 0.5;
        sx += ae * (p.x + q.x) * 0.5;
        iyy += ae * (p.y * p.y + p.y * q.y + q.y * q.y) / 3.0;
        ixx += ae * (p.x * p.x + p.x * q.x + q.x * q.x) / 3.0;
    }
    if a <= 1e-15 {
        return Err(CoreError::Invalid("нулевая площадь конструкции"));
    }
    let c = Point2D::new(sx / a, sy / a);
    let i_x = (iyy - a * c.y * c.y).max(0.0);
    let i_y = (ixx - a * c.x * c.x).max(0.0);
    let b = bounds(poly);
    let c_deck = (b.max.y - c.y).max(1e-9);
    let c_keel = (c.y - b.min.y).max(1e-9);
    Ok(StructuralProperties {
        area: a,
        centroid: c,
        i_about_x: i_x,
        i_about_y: i_y,
        y_min: b.min.y,
        y_max: b.max.y,
        z_deck: i_x / c_deck,
        z_keel: i_x / c_keel,
    })
}

/// Равномерная толщина по всему контуру.
pub fn thin_wall_uniform(poly: &[Point2D], t: f64) -> Result<StructuralProperties> {
    thin_wall_properties(poly, &vec![t; poly.len()])
}

#[cfg(test)]
mod tests {
    use super::*;

    fn box_shell(b: f64, h: f64) -> Vec<Point2D> {
        vec![
            Point2D::new(-b / 2.0, 0.0),
            Point2D::new(b / 2.0, 0.0),
            Point2D::new(b / 2.0, h),
            Point2D::new(-b / 2.0, h),
        ]
    }

    /// Эталон: замкнутый прямоугольный тонкостенный контур b×h, толщина t:
    /// A = 2(b+h)t, I = t·b·h²/2 + t·h³/6, Z = I/(h/2).
    #[test]
    fn box_shell_matches_thin_wall_analytics() {
        let (b, h, t) = (6.0, 3.0, 0.01);
        let s = thin_wall_uniform(&box_shell(b, h), t).unwrap();
        let a_exp = 2.0 * (b + h) * t;
        let i_exp = t * b * h * h / 2.0 + t * h.powi(3) / 6.0;
        assert!((s.area - a_exp).abs() < 1e-12);
        assert!((s.centroid.y - h / 2.0).abs() < 1e-12);
        assert!(
            (s.i_about_x - i_exp).abs() < 1e-12,
            "I={} exp={i_exp}",
            s.i_about_x
        );
        assert!((s.z_deck - i_exp / (h / 2.0)).abs() < 1e-12);
        assert!((s.z_keel - s.z_deck).abs() < 1e-12);
        // Вертикальная ось: I_y = t·h·b²/2 + t·b³/6.
        let iy_exp = t * h * b * b / 2.0 + t * b.powi(3) / 6.0;
        assert!((s.i_about_y - iy_exp).abs() < 1e-12);
    }

    /// Линейность по толщине: удвоили t → удвоились A и I.
    #[test]
    fn properties_are_linear_in_thickness() {
        let p = box_shell(6.0, 3.0);
        let a = thin_wall_uniform(&p, 0.008).unwrap();
        let b = thin_wall_uniform(&p, 0.016).unwrap();
        assert!((b.area - 2.0 * a.area).abs() < 1e-12);
        assert!((b.i_about_x - 2.0 * a.i_about_x).abs() < 1e-12);
        assert!((b.z_deck - 2.0 * a.z_deck).abs() < 1e-12);
    }

    /// Толстая палуба поднимает нейтральную ось и увеличивает Z по килю.
    #[test]
    fn thicker_deck_moves_neutral_axis_up() {
        let p = box_shell(6.0, 3.0);
        // Рёбра: 0 = киль, 1 = правый борт, 2 = палуба, 3 = левый борт.
        let base = thin_wall_properties(&p, &[0.01, 0.01, 0.01, 0.01]).unwrap();
        let deck = thin_wall_properties(&p, &[0.01, 0.01, 0.03, 0.01]).unwrap();
        assert!(deck.centroid.y > base.centroid.y);
        assert!(deck.z_keel > base.z_keel);
        assert!(deck.area > base.area);
    }

    /// Погонная масса: стальная баржа 6×3, t=10 мм → 0.18 м²·7850 = 1413 кг/м.
    #[test]
    fn mass_per_meter_matches_analytics() {
        let s = thin_wall_uniform(&box_shell(6.0, 3.0), 0.01).unwrap();
        let expected = 2.0 * (6.0 + 3.0) * 0.01 * 7850.0;
        assert!((s.mass_per_meter(7850.0) - expected).abs() < 1e-9);
    }

    #[test]
    fn invalid_input_is_error() {
        let p = box_shell(6.0, 3.0);
        assert!(thin_wall_properties(&p, &[0.01; 3]).is_err());
        assert!(thin_wall_properties(&p, &[0.0; 4]).is_err());
        assert!(thin_wall_uniform(&p[..2], 0.01).is_err());
    }
}
