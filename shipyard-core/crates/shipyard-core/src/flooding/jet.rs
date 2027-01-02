//! Свободная часть струи. Расход читается уже после ограничений переноса.
//! Не переносит массу повторно и не прикладывает к судну дополнительных сил.
use super::{FloodingNetwork, Opening, OpeningKind, Port, Vec3, WaterVertex};
use crate::GRAVITY;
mod seam;

#[derive(Clone, Copy, Debug)]
pub struct WaterJet {
    pub lip: Vec3,
    pub velocity: Vec3,
    pub gravity: Vec3,
    pub seconds: f64,
    pub flow: f64,
    impact_normal: Vec3,
    pub outside: bool,
}

impl WaterJet {
    pub fn point(&self, t: f64) -> Vec3 {
        self.lip + (self.velocity + self.gravity * (0.5 * t)) * t
    }

    // Тонкую стойку можно перелететь между двумя пробами двоичного поиска.
    // Ограничиваем поиск первым пересечением параболы с гранью стойки.
    fn until_post(&self, posts: &[[f64; 4]], mut end: f64) -> f64 {
        for p in posts {
            for axis in 0..2 {
                let other = 1 - axis;
                let v = self.velocity[axis];
                let a = self.gravity[axis];
                for edge in [p[axis], p[axis + 2]] {
                    let d = edge - self.lip[axis];
                    let disc = v * v + 2. * a * d;
                    if disc < 0. {
                        continue;
                    }
                    // Устойчивая форма для малых ускорений и близких граней.
                    let q = -v - disc.sqrt().copysign(v);
                    let roots = if a == 0. {
                        [if v != 0. { d / v } else { -1. }, -1.]
                    } else if q == 0. {
                        [0., -1.]
                    } else {
                        [q / a, -2. * d / q]
                    };
                    for t in roots {
                        if t > 0. && t < end {
                            let at = self.point(t)[other];
                            if at >= p[other] && at <= p[other + 2] {
                                end = t;
                            }
                        }
                    }
                }
            }
        }
        end
    }

    pub fn landing(&self) -> Vec3 {
        self.point(self.seconds)
    }

    // На выходе уровень моря под местом падения может отличаться от уровня
    // у борта. Меняется только длина видимого участка, уже измеренный Q сохраняется.
    pub(super) fn meet_sea(&mut self, distance: &impl Fn(Vec3) -> f64) {
        let (mut lo, mut hi) = (0., 4.);
        for _ in 0..20 {
            let mid = 0.5 * (lo + hi);
            if distance(self.point(mid)) > 0. {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        self.seconds = lo;
    }

    pub(super) fn draw(&self, out: &mut Vec<WaterVertex>) {
        self.draw_slot(out, None, None);
    }

    pub(super) fn draw_slot(
        &self,
        out: &mut Vec<WaterVertex>,
        width: Option<f64>,
        tangent: Option<Vec3>,
    ) {
        // Сечение сужается при разгоне: A(s) |v(s)| = |Q|.
        if self.seconds <= 1e-4 {
            return;
        }
        const N: usize = 16;
        let mut last = None;
        let across = tangent.unwrap_or_else(|| {
            self.velocity
                .cross(&self.gravity)
                .try_normalize(1e-8)
                .unwrap_or_else(Vec3::x)
        });
        // Участки разошедшегося шва примыкают к соседним. Прямоугольное
        // сечение сохраняет толщину на стыках. Нормали там не заворачиваем.
        let ribbon = tangent.is_some() && width.is_some_and(|w| w > 0.);
        for k in 0..=12 {
            let time = self.seconds * k as f64 / 12.;
            let v = self.velocity + self.gravity * time;
            let radius = (self.flow.abs() / (std::f64::consts::PI * v.norm().max(1e-4))).sqrt();
            let cross = across.cross(&v).try_normalize(1e-8).unwrap_or_else(Vec3::y);
            let ring: [_; N + 1] = std::array::from_fn(|i| {
                let s = i as f64 / N as f64;
                let (a, b) = (std::f64::consts::TAU * s).sin_cos();
                // У прорези вместо круглой струи эллипс той же площади.
                let (offset, normal) = if ribbon {
                    let half = 0.5 * width.unwrap();
                    let speed = across.cross(&v).norm().max(1e-4);
                    let depth = self.flow.abs() / (4. * half * speed);
                    let (x, sign) = match i % N {
                        k @ 0..=7 => (k as f64 / 3.5 - 1., 1.),
                        k => (1. - (k - 8) as f64 / 3.5, -1.),
                    };
                    (across * (half * x) + cross * (sign * depth), cross * sign)
                } else if let Some(w) = width.filter(|w| *w > 0.) {
                    let side = 0.5 * w;
                    let height = radius * radius / side;
                    (
                        across * (side * a) + cross * (height * b),
                        (a * height * across + b * side * cross).normalize(),
                    )
                } else {
                    let normal = a * across + b * cross;
                    (normal * radius, normal)
                };
                WaterVertex {
                    position: self.point(time) + offset,
                    normal,
                    // UV.x в секундах даёт скорость движения бликов вдоль струи.
                    uv: [
                        time as f32,
                        // 11,25 и 13,25 отделяют полосу от круглой струи.
                        (if self.outside { 12. } else { 10. }) + if ribbon { 1.25 } else { s as f32 },
                    ],
                }
            });
            if let Some(prev) = last {
                let p: [WaterVertex; N + 1] = prev;
                for i in 0..N {
                    out.extend([p[i], ring[i], p[i + 1], p[i + 1], ring[i], ring[i + 1]]);
                }
            }
            last = Some(ring);
        }
        // Тонкий слой разбегающейся воды у точки удара, включая сухой настил.
        // Кромка слегка приподнята. Это оптическая деталь, без добавочного объёма.
        let up = self.impact_normal;
        let u = up
            .cross(&across)
            .try_normalize(1e-8)
            .unwrap_or_else(Vec3::x);
        let v = up.cross(&u);
        let speed = (self.velocity + self.gravity * self.seconds)
            .norm()
            .max(0.01);
        let r = (self.flow.abs() / (std::f64::consts::PI * speed)).sqrt();
        let splash = |i: usize, k: usize| {
            let s = i as f64 / N as f64;
            let (a, b) = (std::f64::consts::TAU * s).sin_cos();
            let d = u * a + v * b;
            let f = [0., 0.33, 1.][k];
            let h = [0.12, 0.65, 0.04][k];
            WaterVertex {
                position: self.landing() + r * (3.25 * d * f + up * h),
                normal: (up + 0.4 * d).normalize(),
                uv: [f as f32, (if self.outside { 16. } else { 14. }) + s as f32],
            }
        };
        for i in 0..N {
            let a = splash(i, 1);
            let b = splash(i + 1, 1);
            out.extend([
                splash(i, 0),
                b,
                a,
                a,
                b,
                splash(i, 2),
                b,
                splash(i + 1, 2),
                splash(i, 2),
            ]);
        }
    }
}

impl FloodingNetwork {
    /// Расход a→b (м³/с), открытая площадь (м²), напоры a и b над порогом (м).
    pub fn opening_sample(&self, k: usize) -> Option<[f64; 4]> {
        let o = self.openings.get(k)?;
        let area = if o.open || o.cracked || o.has_door_seal() {
            o.effective_area()
        } else {
            0.
        };
        let [a, b] = self.opening_heads(o).map(|(depth, air)| depth + air);
        Some([o.moved, area, a, b])
    }

    /// У щелей одной двери разные отметки. Не направляем суммарный дебит
    /// через сухие косяки. Широкое сообщение уже отрисовано единым зеркалом.
    pub fn visit_streams(&self, mut visit: impl FnMut(&Opening, Option<WaterJet>)) {
        self.indexed_streams(None, None, |_, o, j| visit(o, j));
    }

    // Кромка и нормаль относятся только к видимой струе. Граф, площадь
    // отверстия и уже перенесённый расход не меняются. Перенос выполняем
    // до расчёта времени полёта, иначе точка падения повисает над водой.
    fn bent_slit(&self, o: &Opening, shift: &dyn Fn(Vec3) -> Vec3) -> Option<Opening> {
        let [normal, along] = **o.slit_frame.as_ref()?;
        let p = self.opening_center(o);
        let move_by = shift(p);
        if move_by.norm_squared() < 1e-18 {
            return None;
        }
        let tangent = |v: Vec3| {
            let h = v * 0.001;
            (2. * h + shift(p + h) - shift(p - h)).try_normalize(1e-10)
        };
        let axis = tangent(along)?;
        let across = tangent(normal.cross(&along))?;
        let out = axis.cross(&across).try_normalize(1e-10)?;
        let q = p + move_by;
        let mut slit = o.clone();
        slit.xy = Some([q.x, q.y]);
        slit.z = q.z;
        slit.slit_frame = Some(Box::new([out, axis]));
        Some(slit)
    }

    pub(crate) fn indexed_streams(
        &self,
        shift: Option<&dyn Fn(Vec3) -> Vec3>,
        hull: Option<&crate::geometry::Hull>,
        mut visit: impl FnMut(usize, &Opening, Option<WaterJet>),
    ) {
        for (index, o) in self.openings.iter().enumerate() {
            if self.deck_flow.handles(index)
                || (!self.profile_steps.is_empty()
                    && o.profile_hatch.is_some()
                    && o.moved > 0.
                    && self.deck_flow.wettable(o.b))
            {
                continue;
            }
            if o.has_door_seal() {
                if o.seal_moved.iter().any(|q| q.abs() > 1e-8) {
                    for (band, q) in o.door_leaks().into_iter().zip(o.seal_moved) {
                        if let Some(mut slot) = band.filter(|_| q.abs() > 1e-8) {
                            slot.moved = q;
                            let wall = self.skin_lip(index, self.opening_center(&slot));
                            visit(index, &slot, self.jet_at(&slot, wall));
                        }
                    }
                }
            } else if o.moved.abs() > 1e-8 && self.channel(o).is_none() {
                if o.kind == OpeningKind::BulkheadRupture && o.span > 0. && o.patch_factor > 0. {
                    if let Some(panel) = self.panels.iter().find(|p| p.seam == index) {
                        if let Some(r) = &panel.rivets {
                            self.seam_streams(o, panel, r, hull, |slot, jet| {
                                visit(index, slot, jet)
                            });
                            continue;
                        }
                    }
                    // У шва открыта только нижняя часть. Сохраняем площадь
                    // и расход из решателя, меняем лишь видимую кромку.
                    let mut slot = o.clone();
                    slot.span = o.span * o.patch_factor;
                    slot.z = o.z - 0.5 * (o.span - slot.span);
                    slot.area = o.effective_area();
                    slot.patch_factor = 1.;
                    if let Some(wall) = self.skin_lip(index, self.opening_center(&slot)) {
                        visit(index, &slot, self.jet_at(&slot, Some(wall)));
                        continue;
                    }
                }
                let slit = shift.and_then(|f| self.bent_slit(o, f));
                let source = slit.as_ref().unwrap_or(o);
                visit(index, source, self.jet(source));
            }
        }
    }

    pub fn jet(&self, o: &Opening) -> Option<WaterJet> {
        self.jet_at(o, None)
    }

    // Смещение источника разрешено только для визуального обхода.
    // Место приложения импульса в решателе остаётся прежним.
    fn jet_at(&self, o: &Opening, wall: Option<(usize, f64)>) -> Option<WaterJet> {
        if o.xy.is_none()
            || o.moved.abs() < 1e-8
            || o.has_door_seal()
            || (wall.is_none()
                && !matches!(
                    o.kind,
                    OpeningKind::Breach
                        | OpeningKind::Window
                        | OpeningKind::Door
                        | OpeningKind::Hatch
                ))
        {
            return None;
        }
        let (i, outside) = match (o.a, o.b) {
            (Port::Sea, Port::Compartment(i)) => (i, o.moved < 0.),
            (Port::Compartment(i), Port::Sea) => (i, o.moved > 0.),
            (Port::Compartment(a), Port::Compartment(b)) => {
                (if o.moved > 0. { b } else { a }, false)
            }
            _ => return None,
        };
        let c = &self.compartments[i];
        let mut lip = self.opening_center(o);
        let offset = lip - c.center();
        // Нормаль к ближайшей боковой грани. Не рисуем боковую струю от днища.
        let dx = 0.5 * c.length - offset.x.abs();
        let dy = 0.5 * c.breadth - offset.y.abs();
        let hatch = o.kind == OpeningKind::Hatch;
        let turning = self.turning.normal(i).is_some();
        if (!hatch && o.slit_frame.is_none() && dx.min(dy) > 0.15) || (!turning && self.up.z < 0.1) {
            return None;
        }
        let axis = if let Some((axis, shift)) = wall {
            lip[axis] += shift;
            axis
        } else if hatch {
            2
        } else {
            usize::from(dy < dx)
        };
        let mut direction = Vec3::zeros();
        direction[axis] = offset[axis].signum() * if outside { 1. } else { -1. };
        // На скуле шов может оказаться далеко от вертикальной стенки ячейки.
        if let Some(frame) = &o.slit_frame {
            direction = if outside { frame[0] } else { -frame[0] };
        }
        let mut area = o.effective_area();
        if !hatch && o.span > 1e-6 {
            let depth = self.opening_heads(o)[usize::from(o.moved < 0.)].0;
            let wet = if self.up.z.abs() < 1e-10 {
                o.span
            } else {
                (depth / self.up.z.abs()).min(o.span)
            };
            lip.z -= self.up.z.signum() * (o.span - wet) * 0.5;
            area *= wet / o.span;
        }
        if area < 1e-8 {
            return None;
        }
        let velocity = direction * (o.moved.abs() / area);
        let gravity = -GRAVITY * self.up;
        let mut jet = WaterJet {
            lip,
            velocity,
            gravity,
            seconds: 0.,
            flow: o.moved,
            impact_normal: self.up,
            outside,
        };
        // До первого пересечения с водой, настилом или стенкой. Полёт в мире,
        // без добавочной силы в направлении наклонённой палубы.
        let (normal, level) = if outside {
            (self.up, self.sea_level + o.wave)
        } else {
            (self.surface_normal(i), self.surface(i).elevation)
        };
        let flying = |t| {
            let p = jet.point(t);
            let above = if outside {
                normal.dot(&p) > level
            } else {
                self.deck_flow
                    .level(i, p, self.up)
                    .map_or_else(|| normal.dot(&p) > level, |z| self.up.dot(&p) > z)
            };
            above
                && (outside
                    || (!self.deck_flow.blocked(i, p)
                        && p.z > c.base_z
                        && (!turning || p.z < c.base_z + c.height + 1e-7)
                        && p.x >= c.x_start
                        && p.x <= c.x_end()
                        && (p.y - c.y_center).abs() <= c.breadth * 0.5 + 1e-7))
        };
        if !flying(0.) {
            return None;
        }
        let (mut lo, mut hi) = (0., 4.);
        if !outside && self.deck_flow.contains(i) {
            hi = jet.until_post(self.posts_at(c.base_z).unwrap_or_default(), hi);
        }
        for _ in 0..24 {
            let mid = (lo + hi) * 0.5;
            if flying(mid) {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        jet.seconds = lo;
        let p = jet.landing();
        jet.impact_normal = if !outside && (p.z - c.base_z).abs() < 1e-5 {
            Vec3::z()
        } else if turning && !outside && (p.z - c.base_z - c.height).abs() < 1e-5 {
            -Vec3::z()
        } else if !outside && (p.dot(&normal) - level).abs() > 1e-5 {
            -direction
        } else {
            normal.normalize()
        };
        (lo > 1e-4).then_some(jet)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::{Compartment, Pump};

    fn room() -> FloodingNetwork {
        let mut n = FloodingNetwork::new(1.0);
        n.spatial = true;
        n.add_compartment(Compartment::new("А", 4., 4., 0., 3.));
        n.side_breach(0, 0.1, 1.2, 0.4, true).unwrap();
        n
    }

    #[test]
    fn inclined_seam_directs_its_actual_flow_across_the_lip() {
        let mut n = room();
        let o = &mut n.openings[0];
        o.xy = Some([0., 0.8]);
        o.z = 0.5;
        o.span = 0.;
        o.area = 0.0004;
        o.slit_length = 0.24;
        o.slit_frame = Some(Box::new([Vec3::new(0., 0.6, -0.8), Vec3::x()]));
        n.step(1. / 120.);
        let o = &n.openings[0];
        let jet = n.jet(o).unwrap();
        assert_eq!(jet.lip, n.opening_center(o));
        assert!(jet.velocity.y < 0. && jet.velocity.z > 0.);
        assert!((jet.velocity.norm() * o.area - o.moved).abs() < 1e-12);
        let mut vertices = vec![];
        jet.draw_slot(&mut vertices, Some(o.slit_length), Some(Vec3::x()));
        assert!(vertices.iter().all(|v| v.position.x.abs() <= 0.120001));
        let lip: Vec<_> = vertices.iter().filter(|v| v.uv == [0., 11.25]).collect();
        let depth = o.area / o.slit_length;
        for side in [-0.12, 0.12] {
            let at_end = lip
                .iter()
                .filter(|v| (v.position.x - side).abs() < 1e-8)
                .collect::<Vec<_>>();
            assert!(at_end.len() >= 2);
            assert!(at_end
                .iter()
                .any(|v| ((v.position - at_end[0].position).norm() - depth).abs() < 1e-10));
        }

        n.openings[0].patch_factor = 0.;
        n.step(1. / 120.);
        assert!(n.jet(&n.openings[0]).is_none());
    }

    #[test]
    fn wet_span_at_hull_then_patch_and_reverse() {
        let mut n = room();
        let dt = 1. / 120.;
        n.sample_sea(Vec3::z(), |p| -0.1 * p.y);
        n.step(dt);
        let q = n.openings[0].moved;
        // Средняя скорость на смоченной половине прямоугольника.
        let expected = 0.7 * (2. / 3.) * (2. * GRAVITY * 0.2).sqrt();
        assert!((q - expected * 0.05).abs() < 1e-10);
        let jet = n.jet(&n.openings[0]).unwrap();
        assert!((jet.velocity.y - expected).abs() < 1e-10);
        assert!((jet.landing().z - n.total_water() / 16.).abs() < 1e-5);
        n.openings[0].patch_factor = 0.25;
        n.step(dt);
        assert!((n.openings[0].moved - q / 4.).abs() < 1e-10);
        let v = n.total_water();
        n.openings[0].patch_factor = 0.;
        n.step(dt);
        assert_eq!(v, n.total_water());
        assert!(n.jet(&n.openings[0]).is_none());
        n.compartments[0].water = 32.;
        n.openings[0].patch_factor = 1.;
        n.sample_sea(Vec3::z(), |_| -0.2);
        n.step(dt);
        let jet = n.jet(&n.openings[0]).unwrap();
        assert!(jet.velocity.y < 0. && jet.outside && jet.flow < 0.);
        assert!((jet.landing().z - 0.8).abs() < 1e-5);
        assert!((n.balance.discharged + dt * jet.flow).abs() < 1e-12);
    }

    #[test]
    fn two_sea_ports_transfer_and_limited_pumps_balance() {
        let mut n = room();
        n.add_compartment(Compartment::new("Б", 4., 4., 0., 3.).at_x(4.));
        n.compartments[1].water = 32.;
        n.side_breach(1, 0.12, 1.3, 0., false).unwrap();
        n.sample_sea(Vec3::z(), |p| -p.y * 0.2);
        n.add_pump(Pump::new("За борт", 1, Port::Sea, 0.12, 2000.));
        n.add_pump(Pump::new(
            "В соседний",
            1,
            Port::Compartment(0),
            0.08,
            2000.,
        ));
        n.power_budget_w = 2000.;
        for pump in &mut n.pumps {
            pump.on = true;
        }
        for _ in 0..120 {
            n.step(1. / 120.);
            let b = n.balance;
            assert!(b.received > 0. && b.discharged > 0.);
            assert!((b.pumped * 120. - 0.06).abs() < 1e-12);
            assert!(b.residual().abs() < 1e-11);
        }
    }

    #[test]
    fn overhead_hatch_falls_down_without_counting_a_sea_inlet() {
        let mut n = room();
        n.openings.clear();
        n.add_compartment(Compartment::new("Верх", 4., 4., 3., 1.).with_water(2.));
        let mut o = Opening::new(
            "Люк",
            Port::Compartment(0),
            Port::Compartment(1),
            0.16,
            3.,
            OpeningKind::Hatch,
        );
        o.xy = Some([2., 0.]);
        n.add_opening(o);
        n.step(1. / 120.);
        let j = n.jet(&n.openings[0]).unwrap();
        assert!(j.flow < 0. && j.velocity.z < 0. && !j.outside);
        assert!(j.landing().z < 0.001);
        assert!((n.compartments[0].water + j.flow / 120.).abs() < 1e-12);
        assert_eq!(n.balance.received, 0.);
        assert!(n.balance.residual().abs() < 1e-12);
    }

    #[test]
    fn full_receiver_cannot_draw_a_jet() {
        let mut n = room();
        n.compartments[0].water = 48.;
        n.sea_level = 4.;
        n.step(1. / 120.);
        assert_eq!(n.balance.received, 0.);
        assert!(n.jet(&n.openings[0]).is_none());
    }
}
