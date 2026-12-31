//! 2D-геометрия шпангоутов: площадь, центроид, моменты инерции, клиппинг
//! полуплоскостью. Собственный простой клиппер (Sutherland–Hodgman), без
//! внешних геометрических библиотек — как согласовано в стеке.

mod camber;
pub use camber::DeckBeam;
mod sweep;
mod hatch_frame;
mod shaft;
mod plant;
pub use hatch_frame::HatchFrame;
pub mod longitudinal;
pub use longitudinal::{LongRun, Route};
mod beam_run;
pub use beam_run::{BeamRun, RunReport};
mod binding;
pub use binding::Binding;
mod block_hull;
mod clip;
pub(crate) mod deck;
pub use deck::{Deck, DeckHatch};
mod hull;
mod member;
pub use member::Profile;
mod span;
pub use span::{Finish, Span, SpanBox};
mod workbench;
pub use workbench::{BilgePipe, Manifold, SuctionBranch, Block, Channel, Component, DriveChannel, DriveSettings, Link, SteamPipe, Workbench, GRID};
mod loft;
mod lines;
pub use lines::{Line, LinesEdit};
mod outline;
mod plating;
mod rivets;
pub use outline::{Cut, Outline};
pub use rivets::{Joint, Rivets};
mod shell;
mod yard;
pub use shell::ShellSeed;
mod wall_support;
pub use wall_support::{Bay, WallLayout};
mod part;
pub use part::{panel_load, Part, Stock, Tool};
mod point;
mod polygon;
mod presets;

pub use clip::{chord_eps, clip_half_plane, waterline_chords, HalfPlane};
pub use hull::{CompartmentId, Frame, Hull};
pub use loft::{is_watertight, loft, loft_skin, LoftMesh};
pub use point::Point2D;
pub use polygon::{
    area, bounds, centroid, mirror_starboard_half, perimeter, second_moments, section_properties,
    signed_area, Bounds, SecondMoments, SectionProperties,
};
pub use presets::{preset, preset_names};

#[cfg(test)]
mod tests {
    use super::*;

    fn rect(x0: f64, y0: f64, x1: f64, y1: f64) -> Vec<Point2D> {
        vec![
            Point2D::new(x0, y0),
            Point2D::new(x1, y0),
            Point2D::new(x1, y1),
            Point2D::new(x0, y1),
        ]
    }

    /// Эталон: прямоугольник b×h, A = b·h, центроид в центре,
    /// I_x = b·h³/12, I_y = h·b³/12.
    #[test]
    fn rectangle_area_centroid_inertia_match_analytics() {
        let (b, h) = (6.0, 3.0);
        let p = rect(-b / 2.0, 0.0, b / 2.0, h);
        let s = section_properties(&p);
        assert!((s.area - b * h).abs() < 1e-12);
        assert!((s.centroid.x - 0.0).abs() < 1e-12);
        assert!((s.centroid.y - h / 2.0).abs() < 1e-12);
        assert!((s.i_about_x - b * h.powi(3) / 12.0).abs() < 1e-12);
        assert!((s.i_about_y - h * b.powi(3) / 12.0).abs() < 1e-12);
        assert!(s.i_xy.abs() < 1e-12);
    }

    /// Эталон: прямоугольный треугольник, A = b·h/2, центроид (b/3, h/3),
    /// I_x(центроид) = b·h³/36.
    #[test]
    fn triangle_area_centroid_inertia_match_analytics() {
        let (b, h) = (4.0, 3.0);
        let p = vec![
            Point2D::new(0.0, 0.0),
            Point2D::new(b, 0.0),
            Point2D::new(0.0, h),
        ];
        let s = section_properties(&p);
        assert!((s.area - b * h / 2.0).abs() < 1e-12);
        assert!((s.centroid.x - b / 3.0).abs() < 1e-12);
        assert!((s.centroid.y - h / 3.0).abs() < 1e-12);
        assert!((s.i_about_x - b * h.powi(3) / 36.0).abs() < 1e-12);
        assert!((s.i_about_y - h * b.powi(3) / 36.0).abs() < 1e-12);
    }

    /// Эталон: трапеция с нижним основанием a, верхним b, высотой h:
    /// A = (a+b)h/2, y_c = h(2b+a)/(3(a+b)).
    #[test]
    fn trapezoid_area_and_centroid_match_analytics() {
        let (a, b, h) = (6.0, 2.0, 4.0);
        let p = vec![
            Point2D::new(-a / 2.0, 0.0),
            Point2D::new(a / 2.0, 0.0),
            Point2D::new(b / 2.0, h),
            Point2D::new(-b / 2.0, h),
        ];
        let s = section_properties(&p);
        let a_exp = (a + b) * h / 2.0;
        let yc_exp = h * (2.0 * b + a) / (3.0 * (a + b));
        assert!((s.area - a_exp).abs() < 1e-12);
        assert!((s.centroid.y - yc_exp).abs() < 1e-12);
        assert!(s.centroid.x.abs() < 1e-12);
    }

    /// Ориентация контура не должна влиять на физические свойства.
    #[test]
    fn orientation_does_not_change_properties() {
        let mut p = rect(-3.0, 0.0, 3.0, 3.0);
        let cw: Vec<Point2D> = p.iter().rev().copied().collect();
        let a = section_properties(&p);
        let b = section_properties(&cw);
        assert!((a.area - b.area).abs() < 1e-12);
        assert!((a.centroid - b.centroid).length() < 1e-12);
        assert!((a.i_about_x - b.i_about_x).abs() < 1e-12);
        p.reverse();
        assert!(signed_area(&p) < 0.0);
    }

    /// Вырожденный контур (все точки на одной линии) не должен давать NaN.
    #[test]
    fn degenerate_polygon_is_safe() {
        let p = vec![
            Point2D::new(0.0, 0.0),
            Point2D::new(1.0, 0.0),
            Point2D::new(2.0, 0.0),
        ];
        let s = section_properties(&p);
        assert_eq!(s.area, 0.0);
        assert!(s.centroid.x.is_finite() && s.centroid.y.is_finite());
        assert!(s.i_about_x.is_finite());
    }

    /// Симметрия редактора: правая половина → замкнутый симметричный контур.
    #[test]
    fn mirror_half_builds_symmetric_section() {
        // Правая половина баржи: от ДП внизу → борт → палуба → ДП вверху.
        let half = vec![
            Point2D::new(0.0, 0.0),
            Point2D::new(3.0, 0.0),
            Point2D::new(3.0, 3.0),
            Point2D::new(0.0, 3.0),
        ];
        let full = mirror_starboard_half(&half);
        let s = section_properties(&full);
        assert!((s.area - 18.0).abs() < 1e-12);
        assert!(s.centroid.x.abs() < 1e-12);
        assert!((s.centroid.y - 1.5).abs() < 1e-12);
    }

    #[test]
    fn perimeter_of_rectangle() {
        let p = rect(-3.0, 0.0, 3.0, 3.0);
        assert!((perimeter(&p) - 18.0).abs() < 1e-12);
    }
}
