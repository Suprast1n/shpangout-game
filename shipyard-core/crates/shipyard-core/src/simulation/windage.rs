//! Парусность: две проекции надводного силуэта при исходной ватерлинии.
use crate::geometry::{Frame, Hull};
use crate::hydrostatics::{Vec3, WaterPlane};

const RHO_AIR: f64 = 1.225;
const CD: [f64; 2] = [0.80, 1.05];
const STRIPS: usize = 96;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Windage {
    pub area: [f64; 2],
    pub center: [Vec3; 2],
    pub top: f64,
}

struct Rect {
    left: f64,
    right: f64,
    low: f64,
    high: f64,
}

impl Windage {
    pub fn from_hull(hull: &Hull, plane: WaterPlane) -> Self {
        let mut silhouettes: [Vec<Rect>; 2] = std::array::from_fn(|_| Vec::new());
        let water_z = |x: f64, y: f64| {
            (plane.offset - x * plane.normal.x - y * plane.normal.y) / plane.normal.z.max(0.1)
        };
        let station_box = |frame: &Frame| {
            frame.section.iter().fold(
                [f64::INFINITY, f64::NEG_INFINITY, f64::INFINITY, f64::NEG_INFINITY],
                |r, p| [r[0].min(p.x), r[1].max(p.x), r[2].min(p.y), r[3].max(p.y)],
            )
        };
        for f in &hull.frames {
            let [l, r, bottom, top] = station_box(f);
            silhouettes[0].push(Rect {
                left: l, right: r, low: bottom.max(water_z(f.station, 0.5 * (l + r))), high: top,
            });
        }
        for pair in hull.frames.windows(2) {
            let (a, b) = (&pair[0], &pair[1]);
            let (ra, rb) = (station_box(a), station_box(b));
            for i in 0..4 {
                let left = a.station + (b.station - a.station) * f64::from(i) / 4.0;
                let right = a.station + (b.station - a.station) * f64::from(i + 1) / 4.0;
                let t = (f64::from(i) + 0.5) / 4.0;
                let bottom = ra[2] + t * (rb[2] - ra[2]);
                let top = ra[3] + t * (rb[3] - ra[3]);
                silhouettes[1].push(Rect {
                    left, right, low: bottom.max(water_z(0.5 * (left + right), 0.0)), high: top,
                });
            }
        }
        let mut add_box = |low: [f64; 3], high: [f64; 3]| {
            let wet = water_z(0.5 * (low[0] + high[0]), 0.5 * (low[1] + high[1]));
            for (i, list) in silhouettes.iter_mut().enumerate() {
                list.push(Rect {
                    left: low[1 - i], right: high[1 - i], low: low[2].max(wet), high: high[2],
                });
            }
        };
        if let Some(w) = &hull.workbench {
            for block in w.blocks.iter().filter(|b| b.kind.is_solid()) {
                let size = block.dimensions();
                let a = block.center_at(0.0);
                let b = block.center_at(1.0);
                add_box(
                    [a[0].min(b[0]) - 0.5 * size[0], a[1].min(b[1]) - 0.5 * size[1], a[2]],
                    [a[0].max(b[0]) + 0.5 * size[0], a[1].max(b[1]) + 0.5 * size[1], b[2]],
                );
            }
            for span in w.span_boxes().unwrap_or_default() {
                for panel in span.panels.iter().filter(|p| p.kind != 3) {
                    let mut low = [f64::INFINITY; 3];
                    let mut high = [f64::NEG_INFINITY; 3];
                    for p in panel.corners {
                        for k in 0..3 {
                            low[k] = low[k].min(p[k]);
                            high[k] = high[k].max(p[k]);
                        }
                    }
                    add_box(low, high);
                }
            }
        }
        let top = silhouettes[1].iter().map(|r| r.high).fold(0.0_f64, f64::max);
        let [head, side] = silhouettes.map(project);
        Self {
            area: [head.0, side.0],
            center: [Vec3::new(0.0, head.1, head.2), Vec3::new(side.1, 0.0, side.2)],
            top,
        }
    }

    /// Относительная скорость воздуха направлена туда, куда дует ветер.
    /// Возвращаются сила и момент относительно ЦТ в осях корпуса.
    pub fn load(&self, relative_air_body: Vec3, cg_body: Vec3) -> (Vec3, Vec3) {
        let mut force = Vec3::zeros();
        let mut torque = Vec3::zeros();
        for (i, cd) in CD.into_iter().enumerate() {
            let speed = relative_air_body[i];
            let mut f = Vec3::zeros();
            f[i] = 0.5 * RHO_AIR * cd * self.area[i] * speed * speed.abs();
            force += f;
            torque += (self.center[i] - cg_body).cross(&f);
        }
        (force, torque)
    }
}

// Квадратура по горизонтали и объединение по вертикали: закрытые друг
// другом стенки и палубы не учитываются дважды.
fn project(mut rects: Vec<Rect>) -> (f64, f64, f64) {
    rects.retain(|r| r.right > r.left && r.high > r.low);
    if rects.is_empty() {
        return (0.0, 0.0, 0.0);
    }
    let left = rects.iter().map(|r| r.left).fold(f64::INFINITY, f64::min);
    let right = rects.iter().map(|r| r.right).fold(f64::NEG_INFINITY, f64::max);
    rects.sort_by(|a, b| a.low.total_cmp(&b.low));
    let pitch = (right - left) / STRIPS as f64;
    let mut integral = (0.0, 0.0, 0.0);
    for i in 0..STRIPS {
        let x = left + (i as f64 + 0.5) * pitch;
        let mut top = f64::NEG_INFINITY;
        for r in rects.iter().filter(|r| r.left <= x && x < r.right) {
            let z0 = r.low.max(top);
            if r.high > z0 {
                let section = (r.high - z0) * pitch;
                integral.0 += section;
                integral.1 += section * x;
                integral.2 += section * 0.5 * (z0 + r.high);
                top = r.high;
            }
        }
    }
    if integral.0 > 0.0 {
        (integral.0, integral.1 / integral.0, integral.2 / integral.0)
    } else {
        (0.0, 0.0, 0.0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rectangular_barge_wind_pressure_and_moment() {
        let model = Windage::from_hull(&Hull::barge("Баржа", 20., 6., 3., 5), WaterPlane::upright(1.));
        assert!((model.area[0] - 12.).abs() < 1e-10 && (model.area[1] - 40.).abs() < 1e-10);
        let cg = Vec3::new(-1., 0., 1.);
        let (f, t) = model.load(Vec3::new(0., 10., 0.), cg);
        assert!((f.y - 2572.5).abs() < 1e-8 && (t.x + 2572.5).abs() < 1e-8 && (t.z - 2572.5).abs() < 1e-8);
        assert_eq!(model.load(Vec3::zeros(), cg), (Vec3::zeros(), Vec3::zeros()));
        let (fast, _) = model.load(Vec3::new(0., 20., 0.), cg);
        assert!((fast.y / f.y - 4.).abs() < 1e-12);
    }

    #[test]
    fn raised_deckhouse_adds_area_but_overlapping_panels_do_not() {
        let side = || Rect { left: -10., right: 10., low: 1., high: 3. };
        let house = || Rect { left: -5., right: 5., low: 2.5, high: 5. };
        let bare = project(vec![side()]);
        let dressed = project(vec![side(), house()]);
        assert!((dressed.0 - bare.0 - 20.).abs() < 1e-10 && dressed.2 > bare.2);
        assert_eq!(dressed, project(vec![side(), house(), house()]));
    }
    #[test]
    fn actual_workbench_deckhouse_increases_both_areas() {
        use crate::geometry::{Block, Component, Stock, Workbench};
        let mut hull = Hull::barge("Баржа", 20., 6., 3., 5);
        let plane = WaterPlane::upright(1.);
        let bare = Windage::from_hull(&hull, plane);
        hull.workbench = Some(Workbench {
            spans: vec![], bounds: [2500, 1000, 1000], step_cm: 25, links: vec![],
            blocks: vec![Block {
                coal_pct: None,
                decor_profile: None,
                drive: None,
                id: 1, kind: Component::Block, gauge_mm: 6, door_gap_mm: 0,
                at: [-500, -150, 300], size: [1000, 300, 200], tip: [0; 2],
                axes: [1, 2, 3], material: Stock::Wood,
                colors: std::array::from_fn(|_| "aabbcc".into()), glow: [false; 6],
                name: "Рубка".into(), limit: 0., active: true,
            }],
        });
        let house = Windage::from_hull(&hull, plane);
        assert!((house.area[0] - bare.area[0] - 6.).abs() < 1e-8);
        assert!((house.area[1] - bare.area[1] - 20.).abs() < 1e-8);
        assert!(house.center[1].z > bare.center[1].z);
    }

}
