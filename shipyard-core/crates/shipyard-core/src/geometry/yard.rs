//! Конструктивный набор и подгонка стен к проектной поверхности.
use super::{clip_half_plane, HalfPlane, Hull, Part, Point2D as P};
use crate::{CoreError, Result};

type V = [f64; 3];
impl Hull {
    /// Диапазоны в метрах. Общую границу соседних серий ставим один раз.
    pub fn rib_stations(&self) -> Result<Vec<f64>> {
        let mut xs = Vec::new();
        if self.rib_runs.is_empty() {
            return Ok(xs);
        }
        if self.lofted_shell.is_none() || self.frames.len() < 2 || self.rib_runs.len() > 128 {
            return Err(CoreError::Invalid(
                "Для набора нужен корпус с сечениями и до 128 серий",
            ));
        }
        let lo = self.frames[0].station;
        let hi = self.frames[self.frames.len() - 1].station;
        let mut last = lo;
        for &[a, b, d] in &self.rib_runs {
            if !(lo <= a && a >= last && a <= b && b <= hi && d >= 0.05 && d.is_finite()) {
                return Err(CoreError::Invalid(
                    "Проверьте границы серий от кормы к носу и шпацию от 5 см",
                ));
            }
            let n = ((b - a) / d + 1e-8).floor();
            if n > 2048. {
                return Err(CoreError::Invalid("Предел набора 2048 рам"));
            }
            for i in 0..=n as usize {
                let x = (a + d * i as f64).min(b);
                if xs.last().is_none_or(|v: &f64| (x - v).abs() > 1e-8) {
                    xs.push(x);
                }
            }
            if xs.len() > 2048 {
                return Err(CoreError::Invalid("Предел набора 2048 рам"));
            }
            last = b;
        }
        Ok(xs)
    }

    /// Обе половины каждого пояса пересекаются по его диагонали.
    pub(crate) fn contour(&self, x: f64) -> Vec<P> {
        if self.frames.len() < 2
            || x < self.frames[0].station
            || x > self.frames[self.frames.len() - 1].station
        {
            return vec![];
        }
        let i = self
            .frames
            .partition_point(|f| f.station < x)
            .clamp(1, self.frames.len() - 1);
        let (a, b) = (&self.frames[i - 1], &self.frames[i]);
        let t = (x - a.station) / (b.station - a.station);
        let mut points = vec![];
        if a.section.len() != b.section.len() {
            return points;
        }
        for j in 0..a.section.len() {
            points.push(a.section[j].lerp(b.section[j], t));
            if t > 0. && t < 1. {
                points.push(a.section[j].lerp(b.section[(j + 1) % b.section.len()], t));
            }
        }
        points
    }

    pub fn rib_lines(&self) -> Vec<[V; 2]> {
        let mut lines = Vec::new();
        let xs = if self.rib_runs.is_empty() && self.has_arch() {
            self.stations()
        } else {
            self.rib_stations().unwrap_or_default()
        };
        for x in xs {
            if self.sharp_bow() && self.frames.last().is_some_and(|f| (f.station-x).abs()<1e-8) {
                continue;
            }
            let ring = self.contour(x);
            for (p, q) in ring.iter().zip(ring.iter().cycle().skip(1)) {
                if p != q {
                    lines.push([[x, p.x, p.y], [x, q.x, q.y]]);
                }
            }
        }
        self.crown_ribs(&mut lines);
        lines
    }

    // В координатах стены u (вдоль стены), z. Вертикальные рёбра
    // нулевой ширины не участвуют в интеграле по полосам.
    pub(crate) fn wall_edges(&self, axis: usize, level: f64) -> Vec<[P; 2]> {
        let mut edges = Vec::new();
        if axis == 0 {
            let ring = self.contour(level);
            edges.extend(
                ring.iter()
                    .zip(ring.iter().cycle().skip(1))
                    .map(|(&a, &b)| [a, b]),
            );
        } else {
            for pair in self.frames.windows(2) {
                let (a, b) = (&pair[0], &pair[1]);
                if a.section.len() != b.section.len() {
                    continue;
                }
                for j in 0..a.section.len() {
                    let k = (j + 1) % a.section.len();
                    let p = (a.station, a.section[j]);
                    let q = (b.station, b.section[k]);
                    for mid in [(a.station, a.section[k]), (b.station, b.section[j])] {
                        let mut first = None;
                        for ((xa, pa), (xb, pb)) in [(p, mid), (mid, q), (q, p)] {
                            if (pa.x > level) != (pb.x > level) {
                                let t = (level - pa.x) / (pb.x - pa.x);
                                let v = P::new(xa + (xb - xa) * t, pa.lerp(pb, t).y);
                                if let Some(v0) = first {
                                    edges.push([v0, v]);
                                }
                                first = Some(v);
                            }
                        }
                    }
                }
            }
        }
        edges.retain(|[p, q]| (p.x - q.x).abs() > 1e-10);
        edges
    }

    /// Посадка прямой стойки по всей ширине полки. На каждом сечении
    /// оставляем только высоту, общую для обеих кромок и всех скул между
    /// ними. Снаружи корпуса и в раздельных полостях стойку не проводим.
    pub fn wall_post_seat(&self, wall: &Part, a: [f64; 2], b: [f64; 2]) -> Option<[i32; 2]> {
        let (mut low, mut high) = (wall.a[2], wall.b[2]);
        if !self.fit_walls {
            return Some([
                ((low + 1e-8) * 100.).floor() as i32,
                ((high - 1e-8) * 100.).ceil() as i32,
            ]);
        }
        let stations = self
            .frames
            .iter()
            .map(|f| f.station)
            .filter(|&x| x > a[0] && x < b[0]);
        for x in [a[0], (a[0] + b[0]) * 0.5, b[0]]
            .into_iter()
            .chain(stations)
        {
            let edges = self.wall_edges(0, x);
            let mut ys = vec![a[1], b[1]];
            ys.extend(
                edges
                    .iter()
                    .flatten()
                    .map(|p| p.x)
                    .filter(|&y| y > a[1] && y < b[1]),
            );
            ys.sort_by(f64::total_cmp);
            ys.dedup_by(|p, q| (*p - *q).abs() < 1e-8);
            for span in ys.windows(2) {
                let mid = (span[0] + span[1]) * 0.5;
                let mut hits = Vec::new();
                for [p, q] in &edges {
                    if (p.x < mid) != (q.x < mid) {
                        let z = |y| p.y + (q.y - p.y) * (y - p.x) / (q.x - p.x);
                        hits.push([z(mid), z(span[0]), z(span[1])]);
                    }
                }
                hits.sort_by(|u, v| u[0].total_cmp(&v[0]));
                let mut usable = hits.chunks_exact(2).filter_map(|pair| {
                    let lo = low.max(pair[0][1].max(pair[0][2]));
                    let hi = high.min(pair[1][1].min(pair[1][2]));
                    (lo < hi).then_some((lo, hi))
                });
                let range = usable.next()?;
                if usable.next().is_some() {
                    return None;
                }
                (low, high) = range;
            }
        }
        // Габарит профиля задаётся целыми сантиметрами. Округляем внутрь.
        let z0 = ((low - 1e-8) * 100.).ceil() as i32;
        let z1 = ((high + 1e-8) * 100.).floor() as i32;
        (z1 > z0).then_some([z0, z1])
    }

    /// Обрезаем оставшуюся после проёмов прямоугольную часть стены.
    /// На каждом интервале границы линейны. Учитываем и вогнутые сечения.
    pub(crate) fn wall_faces(
        &self,
        p: &Part,
        us: [f64; 2],
        zs: [f64; 2],
        mut emit: impl FnMut([V; 3]),
    ) {
        let axis = usize::from(p.a[1] == p.b[1]);
        let level = p.a[axis];
        let to_xyz = |q: P| {
            if axis == 0 {
                [level, q.x, q.y]
            } else {
                [q.x, level, q.y]
            }
        };
        let edges = self.wall_edges(axis, level);
        let mut cuts = us.to_vec();
        for q in edges.iter().flatten() {
            if q.x > us[0] && q.x < us[1] {
                cuts.push(q.x);
            }
        }
        cuts.sort_by(f64::total_cmp);
        cuts.dedup_by(|a, b| (*a - *b).abs() < 1e-10);
        for span in cuts.windows(2) {
            let (l, r) = (span[0], span[1]);
            let mid = (l + r) * 0.5;
            let mut hits = vec![];
            for &[a, b] in &edges {
                if (a.x < mid) != (b.x < mid) {
                    let z = |u| a.y + (b.y - a.y) * ((u - a.x) / (b.x - a.x));
                    hits.push([z(l), z(r), z(mid)]);
                }
            }
            hits.sort_by(|a, b| a[2].total_cmp(&b[2]));
            for pair in hits.chunks_exact(2) {
                let (a, b) = (pair[0], pair[1]);
                let polygon = [
                    P::new(l, a[0]),
                    P::new(r, a[1]),
                    P::new(r, b[1]),
                    P::new(l, b[0]),
                ];
                let poly = clip_half_plane(&polygon, &HalfPlane::upright(zs[1]));
                let poly = clip_half_plane(&poly, &HalfPlane::new(P::new(0., -1.), -zs[0]));
                for i in 2..poly.len() {
                    emit([to_xyz(poly[0]), to_xyz(poly[i - 1]), to_xyz(poly[i])]);
                }
            }
        }
    }
}

impl Hull {
    pub fn wall_triangles(&self) -> Vec<[V; 3]> {
        let mut out = vec![];
        if self.fit_walls {
            super::part::panels(&self.parts, Some(self), |tri| out.push(tri));
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::{Stock, Tool};

    fn test_hull() -> Hull {
        let mut h = Hull::barge("Набор", 10., 4., 3., 3);
        h.lofted_shell = Some(false);
        h.fit_walls = true;
        h.rib_runs = vec![[-5., 0., 1.], [0., 5., 0.5]];
        h
    }

    #[test]
    fn spacing_independent_of_form_and_no_double_frame() {
        let mut h = test_hull();
        let xs = h.rib_stations().unwrap();
        assert_eq!(xs.len(), 16);
        assert_eq!(xs[6], 0.5);
        let before = h.frames.clone();
        let (mass, moment) = h.lofted_member_load();
        let dm = 14. * 0.04 * 0.04 * 7850.;
        assert!((mass - 16. * dm).abs() < 1e-8);
        assert!((moment[0] - xs.iter().sum::<f64>() * dm).abs() < 1e-8);
        assert_eq!(h.frames, before);
        assert_eq!(Hull::from_json(&h.to_json().unwrap()).unwrap(), h);
        for run in [[-6., 0., 1.], [0., 1., 0.], [0., 6., 1.], [-1., 0., 0.01]] {
            h.rib_runs = vec![run];
            assert!(h.validate().is_err());
        }
    }

    #[test]
    fn transverse_and_longitudinal_walls_lose_outside_area_and_door_once() {
        let mut h = test_hull();
        let wall = Part {
            seam_rows: 0,
            gauge_mm: None,
            kind: Tool::Wall,
            a: [0., -5., 0.],
            b: [0., 5., 4.],
            material: Stock::Steel,
        };
        h.parts = vec![
            wall,
            Part {
                kind: Tool::Door,
                a: [0., -0.5, 0.],
                b: [0., 0.5, 2.],
                ..wall
            },
            Part {
                a: [-7., 0., -1.],
                b: [7., 0., 5.],
                ..wall
            },
        ];
        let (m, mom) = super::super::part::panels(&h.parts, Some(&h), |_| {});
        assert!((m - 40. * 31.4).abs() < 1e-9);
        assert!((mom[2] - 61. * 31.4).abs() < 1e-9);
        h.parts = vec![wall];
        for f in &mut h.frames {
            f.section[0].x = -1.;
            f.section[1].x = 1.;
        }
        let (m, _) = super::super::part::panels(&h.parts, Some(&h), |_| {});
        assert!((m - 9. * 31.4).abs() < 1e-9);
        assert!(h
            .wall_triangles()
            .iter()
            .flatten()
            .all(|v| v[1].abs() <= 1. + v[2] / 3. + 1e-9));
    }
}

impl super::Workbench {
    /// Допуск к тяге. Вал без парового оборудования сохраняет прежний привод.
    /// Установка с паровой машиной требует замкнутого контура именно этой машины.
    pub fn shaft_supplied(&self, shaft: u32) -> bool {
        use super::Component::*;
        if !self
            .blocks
            .iter()
            .any(|b| matches!(b.kind, SteamEngine | Boiler | Condenser))
        {
            return true;
        }
        !self.shaft_paths(shaft).is_empty()
    }

    /// Через какие котлы замыкается контур конкретного вала.
    pub(crate) fn shaft_paths(&self, shaft: u32) -> Vec<(u32,u32)> {
        use super::{Channel, Component::*};
        let mut ids = Vec::new();
        let adjacent = |id, channel, kind| {
            self.links
                .iter()
                .filter_map(|l| {
                    if l.channel != channel {
                        return None;
                    }
                    let target = if l.a == id {
                        l.b
                    } else if l.b == id {
                        l.a
                    } else {
                        return None;
                    };
                    self.blocks
                        .iter()
                        .find(|b| b.id == target && b.active && b.kind == kind)
                        .map(|b| b.id)
                })
                .collect::<Vec<_>>()
        };
        for engine in adjacent(shaft, Channel::Torque, SteamEngine) {
            let sources = adjacent(engine, Channel::Steam, Boiler);
            for condenser in adjacent(engine, Channel::Steam, Condenser) {
                for pump in adjacent(condenser, Channel::Fluid, Pump) {
                    for id in adjacent(pump, Channel::Fluid, Boiler) {
                        if sources.contains(&id) { ids.push((id,engine)); }
                    }
                }
            }
        }
        ids.sort_unstable();
        ids.dedup();
        ids
    }
}

#[test]
fn ladoga_requires_a_complete_steam_return_to_the_same_boiler() {
    use super::{Channel, Component};
    let json = include_str!("../../../../../shipyard-godot/blueprints/ladoga.json");
    let h = Hull::from_json(json).unwrap();
    h.validate().unwrap();
    let w = h.workbench.unwrap();
    let prop = w
        .blocks
        .iter()
        .find(|b| b.kind == Component::Propeller)
        .unwrap();
    let id = w.shaft_for(prop).unwrap().id;
    assert!(w.shaft_supplied(id));
    for channel in [Channel::Torque, Channel::Steam, Channel::Fluid] {
        let mut cut = w.clone();
        cut.links.retain(|l| l.channel != channel);
        assert!(!cut.shaft_supplied(id));
    }
    let mut broken = w.clone();
    broken.links.retain(|l| {
        !(l.channel == Channel::Steam && l.a == 3 || l.channel == Channel::Fluid && l.b == 4)
    });
    assert!(!broken.shaft_supplied(id));
    let mut disabled = w.clone();
    disabled
        .blocks
        .iter_mut()
        .find(|b| b.kind == Component::Pump)
        .unwrap()
        .active = false;
    assert!(!disabled.shaft_supplied(id));
}
