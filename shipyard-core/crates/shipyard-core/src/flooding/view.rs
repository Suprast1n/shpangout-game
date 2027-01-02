//! Геометрия для режима осмотра. Считываем готовый шаг решателя.
//! На открытых гранях восстанавливаем общий профиль из объёмов и наклонов.
mod crest;
mod turning;
use super::{Compartment, FloodingNetwork, Opening, Port, Vec3};

#[derive(Debug, Clone, Copy)]
pub struct WaterVertex {
    pub position: Vec3,
    pub normal: Vec3,
    /// Для объёма — глубина под зеркалом (стенка) либо высота над полом
    /// (зеркало); второй компонент — тип (0 стенка, 1 зеркало, 1.125 переход, 1.25 мелкая вода).
    /// При больших углах 1.5 — глубина по нормали до ближайшей стенки.
    /// Для струи — путь вдоль потока и 2..3 поперёк него.
    /// Метка +4: палубная вода над пределами гидростатической оболочки.
    /// 8..9 — сток за борт, UV.x — относительный путь струи 0..1.
    /// 10..11 и 12..13 — свободная струя внутрь и наружу, UV.x — время полёта.
    /// 14..15 и 16..17 — место падения внутри и снаружи.
    /// 18..19 — перелив через ступень или верх переборки, UV.x — время от кромки, с.
    /// 20 — общая поверхность летящей воды, UV.x — среднее время полёта.
    /// 21..29 — брызги. |UV.x| — радиус, 4(|UV.y−25|−1) — скорость.
    /// Знаки UV.x и UV.y−25 задают угол, normal задаёт направление полёта.
    /// 32..33 и 34..35 — течь у поперечной и продольной переборки.
    /// UV.x в секундах, остаток после вычитания метки — доля пролёта.
    pub uv: [f32; 2],
}

impl FloodingNetwork {
    /// Треугольники против часовой стрелки, в системе судна. Каждый заполненный
    /// объём замкнут с учётом соседей. Струи служат только для указания направления перелива.
    pub fn water_triangles(&self) -> Vec<WaterVertex> {
        self.water_triangles_at(None::<fn(Vec3) -> f64>)
    }

    /// Знаковое расстояние до внешней поверхности по мировой вертикали.
    pub fn water_triangles_at(&self, sea: Option<impl Fn(Vec3) -> f64>) -> Vec<WaterVertex> {
        self.projected_triangles(sea, |_| None, None, None, None)
    }

    /// Совмещаем только меш свободной струи с листом на границе расчётной ячейки.
    pub(crate) fn projected_triangles(
        &self,
        sea: Option<impl Fn(Vec3) -> f64>,
        side_y: impl Fn(&Opening) -> Option<f64>,
        hold: Option<(f64, Vec3)>,
        hull: Option<&crate::geometry::Hull>,
        shift: Option<&dyn Fn(Vec3) -> Vec3>,
    ) -> Vec<WaterVertex> {
        let mut out = Vec::new();
        // Над открытым вырезом нет сплошного настила. Остаток напора
        // на входе в люк нельзя показывать висящим в воздухе зеркалом.
        let mut cut = vec![false; self.compartments.len()];
        if !self.profile_steps.is_empty() {
            for o in &self.openings {
                if o.profile_hatch.is_some()
                    && o.open
                    && o.effective_area() > 0.
                    && self.deck_flow.wettable(o.b)
                    && o.moved >= 0.
                {
                    if let Port::Compartment(i) = o.a {
                        cut[i] = true;
                    }
                }
            }
        }
        let weather = hull.is_some_and(|h| super::deck_flow::mesh::draw_weather(self,h,&cut,&mut out));
        let sheets = self.sheets();
        self.deck_flow.draw(&mut out, self.up, Some(self));
        let pool = hold
            .filter(|_| !self.deck_flow.active() && !self.turning.active())
            .map(|(floor, up)| super::hold::Hold::new(self, floor, up));
        for (i, c) in self.compartments.iter().enumerate() {
            if c.water > 0. && !(weather && c.weather_deck) && !cut[i] && !self.deck_flow.contains(i) {
                let start = out.len();
                // В грузовом трюме показываем горизонтальное зеркало. Берём
                // фактический запас ячейки и штатный расчёт уровня с мировой
                // вертикалью. Инерционную нормаль решателя не перезаписываем.
                if let Some(n) = self.turning.normal(i) {
                    turning::draw(&mut out, c, n, self.surface(i).elevation);
                } else if let Some((_, up)) =
                    hold.filter(|(floor, _)| !c.weather_deck && (c.base_z - floor).abs() < 1e-6)
                {
                    if !pool.as_ref().is_some_and(|p| p.draw(i, c, &mut out)) {
                        clip_cell(&mut out, c, up, c.water_surface(up).elevation);
                    }
                } else if let Some(s) = sheets.get(i).filter(|s| s.active()) {
                    s.draw(c, &mut out);
                } else {
                    clip_cell(
                        &mut out,
                        c,
                        self.surface_normal(i),
                        self.surface(i).elevation,
                    );
                }
                if c.layers.is_some() {
                    self.fit_water_edge(i, c, start, &mut out);
                }
                if c.weather_deck {
                    for v in &mut out[start..] {
                        v.uv[1] += 4.;
                    }
                }
            }
        }
        let mut crests = Vec::new();
        self.indexed_streams(shift, hull, |index, o, jet| {
            if self.deck_flow.handles(index) || pool.as_ref().is_some_and(|p| p.joined(index)) {
                return;
            }
            if (weather || self.weather_flow) && o.kind == super::OpeningKind::Passage && o.span > 0. && [o.a, o.b]
                .iter().all(|p| matches!(p, Port::Compartment(i) if self.compartments[*i].weather_deck)) {
                return;
            }
            if let Some(mut j) = jet {
                if let Some(y) = side_y(o) {
                    j.lip.y = y;
                }
                if let Some(distance) = sea.as_ref().filter(|_| j.outside) {
                    j.meet_sea(distance);
                }
                if let Some(frame) = &o.slit_frame {
                    if o.kind == super::OpeningKind::BulkheadRupture {
                        j.draw_seam(&mut out, frame[1] * o.slit_length);
                    } else {
                        j.draw_slot(&mut out, Some(o.slit_length), Some(frame[1]));
                    }
                } else if o.span > 0.
                    && (o.kind == super::OpeningKind::BulkheadRupture
                        || (o.area >= o.span * o.span
                            && self.openings[index].has_door_seal()
                            && self.skin_lip(index, j.lip).is_some()))
                {
                    j.draw_slot(&mut out, Some(o.area / o.span), None);
                } else if let Some(strip) = crest::Strip::new(self, o, j) {
                    crests.push(strip);
                } else {
                    j.draw(&mut out);
                }
            } else if o.slit_frame.is_some() || matches!(
                o.kind,
                super::OpeningKind::BulkheadRupture | super::OpeningKind::Door
            ) && self.skin_lip(index, self.opening_center(o)).is_some()
            {
                // Под водой нет воздушного участка струи.
            } else if self.wall_columns(o).is_none()
                && ![o.a, o.b]
                    .iter()
                    .any(|p| matches!(p,Port::Compartment(i) if self.turning.normal(*i).is_some()))
            {
                // У погружённого выреза вся струя уже под поверхностью.
                if ![o.a, o.b]
                    .iter()
                    .any(|p| matches!(p, Port::Compartment(i) if cut[*i]))
                {
                    self.spill(&mut out, o);
                }
            }
        });
        crest::draw(&mut crests, &mut out);
        out
    }

    fn spill(&self, out: &mut Vec<WaterVertex>, o: &Opening) {
        let (src, dst) = if o.moved > 0. { (o.a, o.b) } else { (o.b, o.a) };
        let Port::Compartment(j) = dst else {
            if let Port::Compartment(i) = src {
                if self.compartments[i].weather_deck
                    && matches!(o.kind, super::OpeningKind::Gunwale | super::OpeningKind::Scupper)
                {
                    self.deck_runoff(out, o, i);
                }
            }
            return;
        };
        let receiver = &self.compartments[j];
        let up = self.surface_normal(j);
        let tag: f32 = if receiver.weather_deck {
            4.
        } else {
            0.
        };
        // Без положения наружной пробоины неизвестно, с какого борта
        // рисовать струю. Масса воды в ячейке видна в любом случае.
        if o.xy.is_none() && src == Port::Sea {
            return;
        }
        let mut lip = self.opening_center(o);
        let mut direction = receiver.center() - lip;
        if let Port::Compartment(i) = src {
            direction = receiver.center() - self.compartments[i].center();
        }
        let across_x = direction.x.abs() > direction.y.abs();
        let axis = usize::from(!across_x);
        let mut forward = Vec3::zeros();
        forward[axis] = direction[axis].signum();
        let dims = [receiver.length, receiver.breadth];
        let width = if o.span > 0. {
            lip.z -= 0.5 * o.span;
            (o.area / o.span).min(dims[1 - axis])
        } else {
            o.effective_area().sqrt().min(dims[1 - axis])
        };
        let mut side = Vec3::zeros();
        side[1 - axis] = width * 0.49;
        // Кромка в плане. Расстояние до воды измеряем по мировой вертикали.
        // В сухой ячейке ограничиваем падение её полом.
        let level = self.surface(j).elevation;
        let mut last = None;
        let mut path = 0.;
        let reach = (0.11 + o.moved.abs().sqrt() * 0.32).min(dims[axis] * 0.4);
        for k in 0..=6 {
            let t = k as f64 / 6.;
            let mut edge = [lip - side, lip + side];
            for v in &mut edge {
                *v += forward * reach * t;
                let floor = receiver.base_z;
                let landing = if up.z > 1e-6 {
                    ((level - up.x * v.x - up.y * v.y) / up.z).max(floor)
                } else {
                    return;
                };
                v.z -= (v.z - landing).max(0.) * t * t;
            }
            if let Some(prev) = last {
                let previous: [Vec3; 2] = prev;
                let fall = (previous[0].z - edge[0].z).max(previous[1].z - edge[1].z);
                if fall > 0.0001 {
                    let distance = path
                        + ((edge[0] - previous[0]).norm() + (edge[1] - previous[1]).norm()) * 0.5;
                    let a = |p, s: f64, y: f32| WaterVertex {
                        position: p,
                        normal: up.normalize(),
                        uv: [s as f32, y + tag],
                    };
                    let quad = [
                        a(previous[0], path, 2.),
                        a(previous[1], path, 3.),
                        a(edge[0], distance, 2.),
                        a(edge[1], distance, 3.),
                    ];
                    for n in [0, 1, 2, 2, 1, 3] {
                        out.push(quad[n]);
                    }
                    path = distance;
                }
            }
            last = Some(edge);
        }
    }

    fn deck_runoff(&self, out: &mut Vec<WaterVertex>, o: &Opening, i: usize) {
        let c = &self.compartments[i];
        let mut lip = self.opening_center(o);
        lip.z -= o.span * 0.5;
        let d = lip - c.center();
        let axis = usize::from(d.y.abs() / c.breadth > d.x.abs() / c.length);
        let mut side = Vec3::zeros();
        side[1 - axis] = if o.kind == super::OpeningKind::Scupper {
            0.48 * o.area / o.span
        } else {
            0.49 * [c.length, c.breadth][1 - axis]
        };
        let strength = o.moved.abs().sqrt();
        let reach = (0.09 + strength * 0.26).min(0.55);
        let drop = (0.12 + strength * 0.40).min(0.85);
        let vertex = |t: f64, s: f64| {
            let mut position = lip + s * side;
            position[axis] += reach * t * d[axis].signum();
            position.z -= drop * t * t;
            WaterVertex {
                position,
                normal: Vec3::z(),
                uv: [t as f32, (8.5 + 0.5 * s) as f32],
            }
        };
        for step in 0..4 {
            let a = step as f64 / 4.;
            let b = a + 0.25;
            for (p, s) in [(a, -1.), (a, 1.), (b, -1.), (b, -1.), (a, 1.), (b, 1.)] {
                out.push(vertex(p, s));
            }
        }
    }
}

fn clip_cell(out: &mut Vec<WaterVertex>, c: &Compartment, up: Vec3, head: f64) {
    c.clipped_faces(up, head, |face, free| {
        fan(out, face, up, head, c.base_z, if free { 1. } else { 0. });
    });
}

pub(super) fn fan(
    out: &mut Vec<WaterVertex>,
    face: &[Vec3],
    up: Vec3,
    head: f64,
    floor: f64,
    kind: f32,
) {
    for pair in face.windows(2).skip(1) {
        let Some(normal) = (pair[0] - face[0])
            .cross(&(pair[1] - face[0]))
            .try_normalize(1e-14)
        else {
            continue;
        };
        for position in [face[0], pair[0], pair[1]] {
            out.push(WaterVertex {
                position,
                normal,
                uv: [
                    (if kind == 1. {
                        position.z - floor
                    } else {
                        head - up.dot(&position)
                    })
                    .max(0.) as f32,
                    kind,
                ],
            });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::OpeningKind;

    #[test]
    fn hold_lid_is_level_and_keeps_shallow_volume() {
        let mut net = FloodingNetwork::new(0.);
        net.spatial = true;
        let mut cell = Compartment::new("Трюм", 10., 2., 4.86, 3.);
        cell.water = 0.018;
        net.add_compartment(cell);
        for sign in [-1., 1.] {
            let up = Vec3::new(0., sign * 0.06, 1.).normalize();
            let vertices = net.projected_triangles(
                None::<fn(Vec3) -> f64>,
                |_| None,
                Some((4.86, up)),
                None,
                None,
            );
            let mut volume = 0.;
            let mut lid = 0;
            // Треугольный клин, V = L·h²/(2·tan крена).
            let h = (2.0_f64 * 0.018 * 0.06 / 10.).sqrt();
            for tri in vertices.chunks_exact(3) {
                let [a, b, c] = [0, 1, 2].map(|i| tri[i].position);
                volume += a.dot(&b.cross(&c)) / 6.;
                if tri[0].uv[1] == 1. {
                    lid += 1;
                    for p in [a, b, c] {
                        assert!(p.y * sign < 0.);
                        assert!((p.z + sign * 0.06 * p.y - (4.86 - 0.06 + h)).abs() < 1e-9);
                    }
                }
            }
            assert!(lid > 0 && (volume - 0.018).abs() < 1e-9);
        }
    }

    #[test]
    fn clipped_water_is_closed_and_conserves_volume_at_any_attitude() {
        let mut n = FloodingNetwork::new(1.);
        n.spatial = true;
        n.add_compartment(Compartment::new("трюм", 6., 4., 0.3, 3.).at_x(-5.));
        for normal in [
            Vec3::z(),
            Vec3::x(),
            Vec3::new(-1., 1., 0.1),
            Vec3::new(0.13, -0.5, 1.),
            -Vec3::z(),
        ] {
            n.up = normal.normalize();
            for volume in [0., 0.01, 13., 36., 70., 72.] {
                n.compartments[0].water = volume;
                let mesh = n.water_triangles();
                let mut sum = 0.;
                for tri in mesh.chunks_exact(3) {
                    let a = tri[0].position;
                    let b = tri[1].position;
                    let c = tri[2].position;
                    sum += a.dot(&b.cross(&c)) / 6.;
                    if tri[0].uv[1] == 1. {
                        assert!(tri[0].normal.dot(&n.up) > 0.999999);
                        for v in tri {
                            assert!((n.up.dot(&v.position) - n.surface(0).elevation).abs() < 1e-8);
                            assert!((f64::from(v.uv[0]) - (v.position.z - 0.3)).abs() < 1e-6);
                        }
                    }
                }
                assert!((sum - volume).abs() < 1e-7, "{sum} вместо {volume}");
                assert_eq!(mesh.is_empty(), volume == 0.);
            }
        }
    }

    #[test]
    fn crest_sheet_tracks_measured_flow_and_stops_when_shut() {
        let mut net = FloodingNetwork::new(0.);
        net.spatial = true;
        let a = net.add_compartment(
            Compartment::new("гребень", 0.02, 2., 1., 1.)
                .at_x(-0.02)
                .with_water(0.01),
        );
        let b = net.add_compartment(Compartment::new("приёмник", 3., 2., 0., 2.));
        let mut o = Opening::new(
            "перелив",
            Port::Compartment(b),
            Port::Compartment(a),
            2.,
            1.5,
            OpeningKind::Passage,
        );
        o.xy = Some([0., 0.]);
        o.span = 1.;
        net.add_opening(o);
        let jet = |net: &FloodingNetwork| {
            net.water_triangles()
                .into_iter()
                .filter(|v| v.uv[1] >= 2.)
                .collect::<Vec<_>>()
        };
        assert!(jet(&net).is_empty());
        net.step(1. / 120.);
        let sheet = jet(&net);
        assert!(net.openings[0].moved < 0. && !sheet.is_empty());
        assert!(sheet
            .iter()
            .all(|v| v.position.x >= 0. && v.position.z <= 1.));
        assert!(sheet.iter().any(|v| v.position.z < 0.01));
        net.openings[0].open = false;
        net.step(1. / 120.);
        assert!(jet(&net).is_empty());
    }
}
