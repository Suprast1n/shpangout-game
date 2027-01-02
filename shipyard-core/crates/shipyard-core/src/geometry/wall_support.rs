//! Опоры стального листа в плоскости переборки. Разметка одинакова
//! для инспектора верфи и сборки швов в графе затопления.
use super::{Component, Hull, Part, Stock, GRID};
use serde::Serialize;

const EPS: f64 = 1e-7;
type Point = [f64; 3];

#[derive(Debug, Serialize)]
pub struct Bay {
    pub start: f64,
    pub end: f64,
    pub pitch_m: f64,
    pub yield_pa: f64,
}

#[derive(Debug, Serialize)]
pub struct WallLayout {
    pub bays: Vec<Bay>,
    pub ribs: usize,
    pub posts: usize,
    pub beams: usize,
    pub assumed: bool,
    pub limited: bool,
    /// Индексы профилей верфи и координаты неподвижных кромок и рам.
    #[serde(skip)]
    pub(crate) members: Vec<usize>,
    #[serde(skip)]
    pub(crate) fixed: Vec<f64>,
    #[serde(skip)]
    pub(crate) frame_slot: Option<usize>,
}

impl WallLayout {
    // Расчётный срез жидкости может пересекать несколько пролётов листа.
    // Дробим только шов, без дополнительных ячеек и проёмов двери.
    pub(crate) fn portions(&self, lo: f64, hi: f64) -> impl Iterator<Item = (f64, f64, f64)> + '_ {
        self.bays.iter().filter_map(move |b| {
            let a = lo.max(b.start);
            let z = hi.min(b.end);
            (z - a > EPS).then_some((a, z, b.pitch_m))
        })
    }
}

// Совместно работающие участки одного прямого профиля должны закрыть
// весь промежуток. Пересечение в одной точке опорой не считается.
fn continuous(mut intervals: Vec<(f64, f64)>, mut at: f64, end: f64) -> bool {
    intervals.sort_by(|x, y| x.0.total_cmp(&y.0));
    for (a, b) in intervals {
        if a > at + EPS {
            break;
        }
        at = at.max(b);
        if at >= end - EPS {
            return true;
        }
    }
    false
}

fn sort_unique(points: &mut Vec<f64>) {
    points.sort_by(f64::total_cmp);
    points.dedup_by(|a, b| (*a - *b).abs() < EPS);
}

impl Hull {
    /// Только реальный контур набора. Промежуточные расчётные сечения
    /// обводов сами по себе не подкрепляют продольную стену.
    fn side_supports(&self) -> Vec<[Point; 2]> {
        if self.lofted_shell.is_none() {
            return vec![];
        }
        if !self.rib_runs.is_empty() || self.has_arch() {
            return self.rib_lines();
        }
        let mut lines = vec![];
        for frame in &self.frames {
            let pts = &frame.section;
            for (p, q) in pts.iter().zip(pts.iter().cycle().skip(1)) {
                lines.push([[frame.station, p.x, p.y], [frame.station, q.x, q.y]]);
            }
        }
        lines
    }

    pub fn wall_layouts(&self, parts: &[Part]) -> Vec<Option<WallLayout>> {
        let ribs = if parts.iter().any(|w| w.steel_wall() && w.a[1] == w.b[1]) {
            self.side_supports()
        } else {
            vec![]
        };
        let curved = self.deck_beams().unwrap_or_default();
        parts
            .iter()
            .map(|w| {
                if !w.steel_wall() {
                    return None;
                }
                let n = usize::from(w.a[1] == w.b[1]);
                let u = 1 - n;
                let (start, end) = (w.a[u], w.b[u]);
                let (lo, hi) = (w.a[2], w.b[2]);
                let inside = |x: f64| x > start + EPS && x < end - EPS;
                let mut cuts = vec![start, end];
                let mut beams = vec![];
                let mut fixed = vec![start, end];
                let mut members = vec![];
                for (i, b) in self
                    .workbench
                    .iter()
                    .flat_map(|bench| &bench.blocks)
                    .enumerate()
                {
                    if !matches!(
                        b.kind,
                        Component::Pillar
                            | Component::Webframe
                            | Component::Beam
                            | Component::Girder
                    ) || b.material != Stock::Steel
                        || b.tip != [0; 2]
                        || curved.contains_key(&b.id)
                    {
                        continue;
                    }
                    let a = b.at.map(|x| f64::from(x) * GRID);
                    let z = b.end().map(|x| f64::from(x) * GRID);
                    if w.a[n] < a[n] - EPS || w.a[n] > z[n] + EPS {
                        continue;
                    }
                    let axis = usize::from(b.axes[0].unsigned_abs());
                    let x = (a[u] + z[u]) * 0.5;
                    let level = (a[2] + z[2]) * 0.5;
                    if axis == 3 && inside(x) {
                        if let Some([bottom, top]) =
                            self.wall_post_seat(w, [a[0], a[1]], [z[0], z[1]])
                        {
                            if b.at[2] <= bottom && b.end()[2] >= top {
                                cuts.push(x);
                                members.push(i);
                            }
                        }
                    }
                    if axis == u + 1
                        && level > lo + EPS
                        && level < hi - EPS
                        && a[u] <= start + EPS
                        && z[u] >= end - EPS
                    {
                        beams.push(level);
                        members.push(i);
                    }
                }
                sort_unique(&mut cuts);
                let posts = cuts.len().saturating_sub(2);
                if n == 1 {
                    // Шпангоут 40 × 40 мм. Собираем касающиеся отрезки одного
                    // шпангоута, включая промежуточные точки триангуляции обводов.
                    let mut runs = Vec::<(f64, Vec<(f64, f64)>)>::new();
                    for [p, q] in &ribs {
                        if !inside(p[0]) || (p[0] - q[0]).abs() > EPS {
                            continue;
                        }
                        let (mut a, mut b) = (p[2], q[2]);
                        let dy = q[1] - p[1];
                        let y = w.a[1] - p[1];
                        if dy.abs() <= EPS {
                            if y.abs() > 0.02 + EPS {
                                continue;
                            }
                        } else {
                            let cross = |v: f64| p[2] + (q[2] - p[2]) * (v / dy).clamp(0., 1.);
                            a = cross(y - 0.02);
                            b = cross(y + 0.02);
                        }
                        if (a - b).abs() < EPS {
                            continue;
                        }
                        if let Some((x, spans)) = runs.last_mut() {
                            if (*x - p[0]).abs() < EPS {
                                spans.push((a.min(b), a.max(b)));
                                continue;
                            }
                        }
                        runs.push((p[0], vec![(a.min(b), a.max(b))]));
                    }
                    for (x, spans) in runs {
                        if continuous(spans, lo, hi) {
                            fixed.push(x);
                            cuts.push(x);
                        }
                    }
                    sort_unique(&mut cuts);
                }
                sort_unique(&mut fixed);
                let ribs = cuts.len().saturating_sub(2 + posts);
                sort_unique(&mut beams);
                let count = beams.len();
                // При сплошных горизонтальных связях берём наибольший пролёт
                // по высоте. Работа двух направлений одновременно не суммируется.
                let vertical = if count == 0 {
                    f64::INFINITY
                } else {
                    beams.push(hi);
                    beams
                        .iter()
                        .fold((lo, 0_f64), |(prev, m), &z| (z, m.max(z - prev)))
                        .1
                };
                let assumed = w.gauge_mm.is_none() && posts + ribs + count == 0;
                let mut limited = false;
                let bays = cuts
                    .windows(2)
                    .map(|p| {
                        let clear = (p[1] - p[0]).min(vertical);
                        let span = if assumed { clear.min(0.6) } else { clear };
                        let pitch_m = span.clamp(0.1, 3.);
                        limited |= pitch_m != span;
                        let yield_pa = 2.
                            * crate::materials::Material::STEEL.yield_strength
                            * (w.gauge_m() / pitch_m).powi(2);
                        Bay {
                            start: p[0],
                            end: p[1],
                            pitch_m,
                            yield_pa,
                        }
                    })
                    .collect();
                Some(WallLayout {
                    bays,
                    members,
                    fixed,
                    frame_slot: None,
                    ribs,
                    posts,
                    beams: count,
                    assumed,
                    limited,
                })
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        flooding::FloodingNetwork,
        geometry::{Block, Tool, Workbench},
    };

    fn wall() -> Part {
        Part {
            kind: Tool::Wall,
            material: Stock::Steel,
            a: [0., -2., 0.],
            b: [0., 2., 3.],
            seam_rows: 0,
            gauge_mm: Some(6.),
        }
    }
    fn post(id: u32, y: i32) -> Block {
        Block {
            id,
            kind: Component::Webframe,
            material: Stock::Steel,
            at: [0, y - 6, 0],
            size: [16, 12, 300],
            gauge_mm: 6,
            axes: [3, 1, 2],
            tip: [0; 2],
            door_gap_mm: 0,
            colors: std::array::from_fn(|_| "83949f".into()),
            glow: [false; 6],
            name: "Стойка".into(),
            active: true,
            limit: 90.,
            coal_pct: None,
            decor_profile: None,
            drive: None,
        }
    }
    fn hull(blocks: Vec<Block>) -> Hull {
        let mut h = Hull::barge("Трюм", 10., 4., 3., 5);
        h.parts.push(wall());
        h.workbench = Some(Workbench {
            blocks,
            bounds: [1200, 600, 400],
            step_cm: 1,
            links: vec![],
            spans: vec![],
        });
        h
    }

    #[test]
    fn only_full_contact_and_correct_orientation() {
        let mut short = post(2, 50);
        short.size[2] = 299;
        let mut miss = post(3, -100);
        miss.at[0] = 1;
        let mut wrong = post(4, -50);
        wrong.axes = [1, 2, 3];
        let mut wood = post(5, 100);
        wood.material = Stock::Wood;
        let mut tilted = post(6, 140);
        tilted.kind = Component::Pillar;
        tilted.tip = [10, 0];
        let h = hull(vec![short, miss, wrong, wood, tilted, post(1, 0)]);
        let layouts = h.wall_layouts(&h.parts);
        let layout = layouts[0].as_ref().unwrap();
        assert_eq!((layout.posts, layout.bays.len()), (1, 2));
        assert!(layout.bays.iter().all(|b| b.pitch_m == 2.));
    }

    #[test]
    fn uneven_posts_and_door_do_not_create_extra_rooms_or_double_the_seam() {
        let mut h = hull(vec![post(1, -140), post(2, -40), post(3, 110)]);
        h.parts.push(Part {
            kind: Tool::Door,
            a: [0., -0.8, 0.2],
            b: [0., 0.3, 2.],
            seam_rows: 0,
            gauge_mm: None,
            ..wall()
        });
        let n = FloodingNetwork::from_design(&h, 0.).unwrap();
        let mut bare = h.clone();
        bare.workbench = None;
        let old = FloodingNetwork::from_design(&bare, 0.).unwrap();
        assert_eq!(n.compartments.len(), old.compartments.len());
        let seams: f64 = n
            .panels
            .iter()
            .map(|p| n.openings[p.seam].area / 0.008)
            .sum();
        assert!((seams - 4.).abs() < 1e-10);
        let parts: Vec<_> = n.panels.iter().filter(|p| p.door.is_some()).collect();
        assert_eq!(parts.len(), 2);
        assert_eq!(parts[0].door, parts[1].door);
        assert!((parts[0].pitch_m - 1.).abs() < 1e-10);
        assert!((parts[1].pitch_m - 1.5).abs() < 1e-10);
        assert!(n.panels.iter().all(|p| p.gauge_m == 0.006));
    }

    #[test]
    fn full_horizontal_beam_limits_the_longer_vertical_gap() {
        let mut b = post(1, 0);
        b.kind = Component::Beam;
        b.size = [12, 400, 16];
        b.at = [0, -200, 92];
        b.axes = [2, -1, 3];
        let h = hull(vec![b.clone()]);
        let n = FloodingNetwork::from_design(&h, 0.).unwrap();
        assert_eq!(n.panels[0].pitch_m, 2.);
        b.size[1] -= 1;
        let h = hull(vec![b]);
        let layout = h.wall_layouts(&h.parts);
        let l = layout[0].as_ref().unwrap();
        assert_eq!(l.beams, 0);
        assert!(l.limited);
    }

    #[test]
    fn rib_series_only_where_the_longitudinal_wall_meets_the_side() {
        let mut h = hull(vec![]);
        h.lofted_shell = Some(true);
        h.rib_runs = vec![[-2., 2., 0.5]];
        let mut w = wall();
        w.a = [-2., 1.99, 0.];
        w.b = [2., 1.99, 3.];
        let mut inside = w;
        inside.a[1] = 0.;
        inside.b[1] = 0.;
        let result = h.wall_layouts(&[w, inside]);
        let l = result[0].as_ref().unwrap();
        assert_eq!(l.ribs, 7);
        assert!(l.bays.iter().all(|b| b.pitch_m == 0.5));
        assert_eq!(result[1].as_ref().unwrap().ribs, 0);
        assert!(!continuous(vec![(0., 1.3), (1.4, 3.)], 0., 3.));
    }

    #[test]
    fn post_clears_the_chine_across_both_flanges() {
        let mut h = hull(vec![post(1, 100)]);
        h.fit_walls = true;
        // На правом борту днище поднимается на 0,5 м за метр.
        for f in &mut h.frames {
            for p in &mut f.section {
                if p.x > 0. && p.y == 0. {
                    p.y = 2.;
                }
            }
        }
        let seat = h.wall_post_seat(&wall(), [0., 0.94], [0.16, 1.06]);
        assert_eq!(seat, Some([153, 300]));
        assert!(h.wall_post_seat(&wall(), [0., 1.98], [0.16, 2.1]).is_none());
        for (z, count) in [(153, 1), (154, 0)] {
            let b = &mut h.workbench.as_mut().unwrap().blocks[0];
            b.at[2] = z;
            b.size[2] = 300 - z;
            assert_eq!(h.wall_layouts(&h.parts)[0].as_ref().unwrap().posts, count);
        }
    }

    #[test]
    fn old_wall_round_trip_and_bad_gauges() {
        let mut h = hull(vec![]);
        h.parts[0].gauge_mm = None;
        let s = h.to_json().unwrap();
        assert!(!s.contains("gauge_mm"));
        let old = Hull::from_json(&s).unwrap();
        assert_eq!(
            FloodingNetwork::from_design(&old, 0.).unwrap().panels[0].pitch_m,
            0.6
        );
        for v in [f64::NAN, -2., 0., 1.99, 40.01] {
            h.parts[0].gauge_mm = Some(v);
            assert!(h.validate().is_err());
        }
        let mut w = wall();
        w.material = Stock::Wood;
        assert!(w.validate().is_err());
    }
}
