//! Двумерные уравнения мелкой воды на смежных прямоугольниках.
//! Объём хранится в самом трюме, горизонтальный импульс / ρ — в momentum.
mod front;
use super::{sheet::Face, FloodingNetwork, Opening, OpeningKind, Port, Vec3};
use crate::GRAVITY;
use front::Stencil;

#[derive(Clone, Copy, Default)]
struct Flux {
    speed: f64,
    volume: f64,
    impulse: [f64; 2],
    pressure: [f64; 2],
}

#[derive(Default, Clone, Copy)]
struct Budget {
    out: f64,
    incoming: f64,
    delta: f64,
    impulse: [f64; 2],
    // По умолчанию грани отражающие. Снимаем отражение у открытых.
    open: [usize; 2],
    wall_normal: [f64; 2],
}
pub(super) struct Grid {
    selected: Vec<bool>,
    faces: Vec<(usize, Face, Flux)>,
    budgets: Vec<Budget>,
    pub steps: usize,
}

impl FloodingNetwork {
    /// Средние за последний тик сила (Н) и момент (Н·м) о заданной
    /// точке. Все векторы в корабельных осях, без веса воды.
    pub fn current_load_at(&self, point: Vec3) -> (Vec3, Vec3) {
        let (force, torque) = self.current_load;
        (force, torque - point.cross(&force))
    }

    // Относительный импульс и его момент о начале координат, без ρ.
    fn channel_momentum(&self) -> (Vec3, Vec3) {
        let mut p = Vec3::zeros();
        let mut l = Vec3::zeros();
        for (i, q) in self
            .momentum
            .iter()
            .take(self.compartments.len())
            .enumerate()
        {
            if *q == [0.; 2] {
                continue;
            }
            let v = Vec3::new(q[0], q[1], 0.);
            p += v;
            l += self.surface(i).centroid.cross(&v);
        }
        (p, l)
    }

    /// Усреднённая по глубине скорость вдоль осей корпуса, м/с.
    pub fn current(&self, i: usize) -> [f64; 2] {
        let v = self.compartments[i].water;
        if v <= 1e-10 {
            return [0.; 2];
        }
        if let Some((p, _)) = self.turning.momentum(i) {
            return [p.x / v, p.y / v];
        }
        if let Some(u) = self.deck_flow.current(i) {
            return u;
        }
        self.momentum
            .get(i)
            .copied()
            .unwrap_or_default()
            .map(|p| p / v)
    }

    /// Вход за кромку. Используем уже ограниченный объём за подшаг
    /// и смоченную площадь отверстия. Скорость направлена внутрь палубы.
    pub(super) fn ship_water(&mut self, k: usize, moved: f64, dt: f64) {
        let o = &self.openings[k];
        if !self.weather_flow || o.kind != OpeningKind::Gunwale || o.span <= 0. || self.up.z < 0.5 {
            return;
        }
        let i = match (o.a, o.b) {
            (Port::Sea, Port::Compartment(i)) if moved > 0. => i,
            (Port::Compartment(i), Port::Sea) if moved < 0. => i,
            _ => return,
        };
        let c = &self.compartments[i];
        if !c.weather_deck {
            return;
        }
        let depth = (self.sea_level + o.wave - self.sill(o)) / self.up.z;
        let area = o.effective_area() * (depth / o.span).clamp(0., 1.);
        if area <= 1e-12 {
            return;
        }
        let arm = c.center() - self.opening_center(o);
        let axis = usize::from(arm.y.abs() / c.breadth > arm.x.abs() / c.length);
        if arm[axis].abs() < 1e-9 {
            return;
        }
        if let Some(q) = self.momentum.get_mut(i) {
            let u = (moved.abs() / (dt * area)).min(2. * (GRAVITY * c.height).sqrt());
            q[axis] += arm[axis].signum() * moved.abs() * u;
        }
    }

    pub(super) fn wave_face(&self, o: &Opening) -> Option<Face> {
        // В трюме по-прежнему работает собственный мелкомасштабный расчёт.
        // Крышка, порог, узкая дверь и щели остаются рёбрами гидравлики.
        let weather = self.weather_flow
            && [o.a, o.b]
                .into_iter()
                .all(|p| matches!(p, Port::Compartment(i) if self.compartments[i].weather_deck));
        if !self.shallow_water && !weather {
            return None;
        }
        let f = self.channel_at(o, weather)?;
        for i in [f.left, f.right] {
            let c = &self.compartments[i];
            if [c.length, c.breadth][f.axis] < 0.05 || !self.is_vented(i) {
                return None;
            }
        }
        Some(f)
    }

    // Интеграл глубины поперёк грани. Учитываем сухую часть при крене.
    fn face_depth(&self, i: usize, o: &Opening, face: Face) -> f64 {
        let c = &self.compartments[i];
        if c.water <= 1e-10 {
            return 0.;
        }
        if c.free_volume() <= 1e-10 {
            return c.height;
        }
        let n = self.surface_normal(i);
        let mut pt = self.opening_center(o);
        // Над седловатостью считаем глубины с двух сторон от общего
        // верхнего порога. Равный уровень даёт нулевой расход.
        pt.z = if self.weather_flow && c.weather_deck {
            self.compartments[face.left]
                .base_z
                .max(self.compartments[face.right].base_z)
        } else {
            c.base_z
        };
        let h = (self.surface(i).elevation - n.dot(&pt)) / n.z;
        let delta = 0.5 * face.width * n[1 - face.axis].abs() / n.z;
        let positive = |x: f64| {
            if x >= delta {
                x
            } else if x <= -delta {
                0.
            } else {
                (x + delta).powi(2) / (4. * delta)
            }
        };
        (positive(h) - positive(h - c.height)).clamp(0., c.height)
    }

    fn flux(&self, o: &Opening, f: Face, stencil: &[Stencil]) -> Flux {
        if self.weather_front && self.compartments[f.left].weather_deck {
            return self.front_flux(o, f, stencil);
        }
        let [l, r] = [f.left, f.right].map(|i| self.face_depth(i, o, f));
        if l + r == 0. {
            return Flux::default();
        }
        let k = f.axis;
        let g = GRAVITY * self.up.z;
        let (u, v) = (self.current(f.left), self.current(f.right));
        let speed = (u[k].abs() + (g * l).sqrt()).max(v[k].abs() + (g * r).sqrt());
        let pressure = [0.5 * g * l * l, 0.5 * g * r * r];
        // Поток Русанова для U=(h,hu,hv). Одна оценка на обе стороны.
        let volume = 0.5 * (l * u[k] + r * v[k] + speed * (l - r));
        let mut impulse = [0, 1]
            .map(|j| 0.5 * (l * u[k] * u[j] + r * v[k] * v[j] + speed * (l * u[j] - r * v[j])));
        impulse[k] += 0.5 * (pressure[0] + pressure[1]);
        Flux {
            speed,
            volume,
            impulse,
            pressure,
        }
    }

    pub(super) fn channel_flow(&self, o: &Opening) -> Option<f64> {
        let f = self.wave_face(o)?;
        let faces = self
            .openings
            .iter()
            .enumerate()
            .filter_map(|(i, opening)| self.wave_face(opening).map(|face| (i, face)));
        let stencil = Stencil::collect(self, faces);
        Some(self.flux(o, f, &stencil).volume * f.width * f.sign)
    }
}

impl Grid {
    pub fn new(net: &FloodingNetwork, dt: f64) -> Self {
        let mut faces = Vec::new();
        let mut selected = Vec::new();
        let mut steps = 1;
        if (net.shallow_water || net.weather_flow) && net.spatial {
            selected.resize(net.openings.len(), false);
            for (index, o) in net.openings.iter().enumerate() {
                if let Some(face) = net.wave_face(o) {
                    selected[index] = true;
                    faces.push((index, face, Flux::default()));
                }
            }
            let stencil = Stencil::collect(net, faces.iter().map(|&(i, f, _)| (i, f)));
            for (index, face, flux) in &mut faces {
                // Условие Куранта по фактической скорости сигнала с обеих
                // сторон. Сухая палуба не требует дробить шаг всего судна.
                *flux = net.flux(&net.openings[*index], *face, &stencil);
                for i in [face.left, face.right] {
                    let c = &net.compartments[i];
                    let dx = [c.length, c.breadth][face.axis];
                    steps = steps.max((dt * flux.speed / (0.45 * dx)).ceil() as usize);
                }
            }
        }
        let count = if faces.is_empty() {
            0
        } else {
            net.compartments.len()
        };

        Self {
            selected,
            faces,
            steps,
            budgets: vec![Budget::default(); count],
        }
    }

    pub fn is_empty(&self) -> bool {
        self.faces.is_empty()
    }

    pub fn handles(&self, k: usize) -> bool {
        self.selected.get(k).copied().unwrap_or(false)
    }

    pub fn advance(&mut self, net: &mut FloodingNetwork, h: f64, dt: f64) {
        // Обрамляем только шаг мелкой воды. Пробоины и насосы меняют
        // запас отдельно. Закрытие последней двери тоже гасит импульс.
        let before =
            (net.current_feedback && net.spatial && (net.shallow_water || net.weather_flow))
                .then(|| net.channel_momentum());
        net.momentum.resize(self.budgets.len(), [0.; 2]);
        if !self.faces.is_empty() {
            self.transport(net, h, dt);
            net.refresh_surfaces();
        }
        if let Some((p, l)) = before {
            let (after_p, after_l) = net.channel_momentum();
            let scale = net.rho / dt;
            net.current_load.0 += (p - after_p) * scale;
            net.current_load.1 += (l - after_l) * scale;
        }
    }

    fn transport(&mut self, net: &mut FloodingNetwork, h: f64, dt: f64) {
        self.budgets.fill(Budget::default());
        for (_, f, flux) in &self.faces {
            let dv = flux.volume * f.width * h;
            for (i, d, wall) in [(f.left, -dv, -1.), (f.right, dv, 1.)] {
                let b = &mut self.budgets[i];
                b.out += (-d).max(0.);
                b.incoming += d.max(0.);
                b.open[f.axis] += 1;
                b.wall_normal[f.axis] += wall;
            }
        }
        // Единый лимит для всех одновременных расходов из одной ячейки.
        // Входящая вода доступна для следующего подшага.
        for (b, c) in self.budgets.iter_mut().zip(&net.compartments) {
            b.out = if b.out > c.water { c.water / b.out } else { 1. };
            b.incoming = if b.incoming > c.free_volume() {
                c.free_volume() / b.incoming
            } else {
                1.
            };
        }
        for &(index, f, flux) in &self.faces {
            let (src, dst) = if flux.volume >= 0. {
                (f.left, f.right)
            } else {
                (f.right, f.left)
            };
            let scale = self.budgets[src].out.min(self.budgets[dst].incoming);
            let area_time = scale * h * f.width;
            let dv = flux.volume * area_time;
            for (i, sign, p) in [
                (f.left, -1., flux.pressure[0]),
                (f.right, 1., flux.pressure[1]),
            ] {
                let b = &mut self.budgets[i];
                b.delta += sign * dv;
                for k in 0..2 {
                    // Давление собственного столба у грани компенсирует
                    // уклон дна. Горизонтальное зеркало остаётся в покое.
                    let own = if k == f.axis { p } else { 0. };
                    b.impulse[k] += sign * area_time * (flux.impulse[k] - own);
                }
            }
            net.record_flow(index, dv * f.sign, dt);
        }
        for (i, b) in self.budgets.iter().enumerate() {
            if !net.shallow_water && !net.compartments[i].weather_deck {
                continue;
            }
            let u = net.current(i);
            let c = &mut net.compartments[i];
            let volume = (c.water + b.delta).clamp(0., c.volume());
            let speed = (GRAVITY * c.height).sqrt();
            let wave = (GRAVITY * net.up.z * c.water / c.plan_area()).sqrt();
            for (k, span) in [c.length, c.breadth].into_iter().enumerate() {
                // Отражение от непроницаемой стороны с зеркальной скоростью.
                let walls = 2. - b.open[k] as f64;
                let drag = (walls * (u[k].abs() + wave) + b.wall_normal[k] * u[k]) * h / span;
                let p = net.momentum[i][k] * (1. - drag).max(0.) + b.impulse[k];
                net.momentum[i][k] = if b.open[k] == 0 || volume <= 1e-10 {
                    0.
                } else {
                    p.clamp(-2. * speed * volume, 2. * speed * volume)
                };
            }
            c.water = volume;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::{Compartment, OpeningKind, Port, Vec3};

    // Поперечный проход шириной 1 м. Притолока ниже потолка.
    fn lane() -> FloodingNetwork {
        let mut n = FloodingNetwork::new(0.);
        n.spatial = true;
        n.shallow_water = true;
        for i in 0..20 {
            let mut c = Compartment::new("Коридор", 1., 0.5, 0., 3.).with_water(0.25);
            c.y_center = (i as f64 - 9.5) * 0.5;
            n.add_compartment(c);
            if i > 0 {
                let mut o = Opening::new(
                    "Дверь",
                    Port::Compartment(i - 1),
                    Port::Compartment(i),
                    2.,
                    1.,
                    OpeningKind::Door,
                );
                o.span = 2.;
                o.xy = Some([0.5, (i as f64 - 10.) * 0.5]);
                n.add_opening(o);
            }
        }
        n
    }

    #[test]
    fn deck_front_is_symmetric_and_does_not_read_through_a_closed_door() {
        let mut n = lane();
        n.shallow_water = false;
        n.weather_flow = true;
        n.weather_front = true;
        for (i, c) in n.compartments.iter_mut().enumerate() {
            c.weather_deck = true;
            c.water = if (8..12).contains(&i) { 0.2 } else { 0. };
        }
        let rate = (8. / 27.) * 0.4 * (GRAVITY * 0.4).sqrt();
        assert!((n.opening_flow(&n.openings[11]) - rate).abs() < 1e-12);
        assert!((n.opening_flow(&n.openings[7]) + rate).abs() < 1e-12);
        for k in [3, 15] {
            n.openings[k].open = false;
        }
        for _ in 0..180 {
            n.step(1. / 120.);
            for i in 0..10 {
                assert!((n.compartments[i].water - n.compartments[19 - i].water).abs() < 1e-10);
                assert!((n.current(i)[1] + n.current(19 - i)[1]).abs() < 1e-10);
            }
            assert!((n.total_water() - 0.8).abs() < 1e-11);
            assert_eq!(n.compartments[3].water, 0.);
            assert_eq!(n.compartments[16].water, 0.);
        }
        assert!(n.compartments[4].water > 0.);
    }

    #[test]
    fn deck_front_rest_on_steps_and_across_heel() {
        let mut n = lane();
        n.shallow_water = false;
        n.weather_flow = true;
        n.weather_front = true;
        n.sample_sea(Vec3::new(0., -0.03, 1.).normalize(), |_| 0.);
        for (i, c) in n.compartments.iter_mut().enumerate() {
            c.weather_deck = true;
            c.base_z = if i < 10 { 0. } else { 0.1 };
            c.water = c.plan_area() * (0.6 + 0.03 * c.y_center - c.base_z);
        }
        for o in &mut n.openings[9..] {
            o.z += 0.1;
        }
        assert!(n.wave_face(&n.openings[9]).is_some());
        let initial = n.total_water();
        n.run(1., 1. / 120.);
        for i in 0..20 {
            assert!(n.current(i)[1].abs() < 1e-10);
        }
        assert!((n.total_water() - initial).abs() < 1e-10);
    }

    #[test]
    fn water_on_deck_keeps_moving_between_equal_levels() {
        let mut n = lane();
        n.shallow_water = false;
        n.weather_flow = true;
        n.weather_front = true;
        n.current_feedback = true;
        for c in &mut n.compartments {
            c.weather_deck = true;
        }
        let dt = 1. / 120.;
        let before = n.total_water();
        n.momentum = vec![[0., 0.25]; n.compartments.len()];
        // Одинаковая глубина и скорость 1 м/с. Через закрытую стенку
        // поток не идёт, на открытой грани q=hu=0.5 м²/с.
        n.openings[9].open = false;
        n.step(dt);
        assert_eq!(n.openings[9].moved, 0.);
        assert!((n.openings[8].moved - 0.5).abs() < 1e-10);
        assert!(n.compartments[9].water > 0.25);
        assert!(n.compartments[10].water < 0.25);
        assert!(n.current_load_at(Vec3::zeros()).0.y > 0.);
        for _ in 0..240 {
            n.step(dt);
            assert!((n.total_water() - before).abs() < 1e-10);
        }
    }

    #[test]
    fn wave_momentum_stays_above_the_closed_hatch() {
        let mut n = lane();
        n.shallow_water = false;
        n.weather_flow = true;
        n.weather_front = true;
        n.sea_level = 0.2;
        for c in &mut n.compartments {
            c.weather_deck = true;
            c.water = 0.;
        }
        let mut edge = Opening::new(
            "Кромка",
            Port::Sea,
            Port::Compartment(0),
            1.,
            0.5,
            OpeningKind::Gunwale,
        );
        edge.span = 1.;
        edge.xy = Some([0.5, -5.]);
        let k = n.add_opening(edge);
        let below = n.add_compartment(Compartment::new("Трюм", 1., 1., -1., 1.));
        n.add_opening(
            Opening::new(
                "Люк",
                Port::Compartment(0),
                Port::Compartment(below),
                0.4,
                0.,
                OpeningKind::Hatch,
            )
            .closed(),
        );
        n.step(1. / 120.);
        let q = n.openings[k].moved;
        assert!(q > 0.);
        assert!((n.current(0)[1] - q / 0.2).abs() < 1e-10);
        assert_eq!(n.compartments[below].water, 0.);
        n.openings[k].open = false;
        n.run(1., 1. / 120.);
        assert!(n.compartments[1].water > 0.);
        assert!((n.total_water() - q / 120.).abs() < 1e-10);
        assert_eq!(n.compartments[below].water, 0.);
    }

    #[test]
    fn heel_reversal_requires_time_to_turn_the_current() {
        for waves in [false, true] {
            for hz in [120, 240] {
                let mut n = lane();
                n.shallow_water = waves;
                let dt = 1. / hz as f64;
                for step in 0..hz * 2 {
                    let angle = if step < hz / 2 { 3_f64 } else { -3_f64 }.to_radians();
                    n.sample_sea(Vec3::new(0., -angle.sin(), angle.cos()), |_| 0.);
                    n.step(dt);
                    assert!((n.total_water() - 5.).abs() < 1e-11);
                    if step == hz / 2 {
                        if waves {
                            assert!(n.openings[9].moved > 0. && n.current(10)[1] > 0.);
                        } else {
                            assert!(n.openings[9].moved < 0.);
                        }
                    }
                }
                assert!(n.openings[9].moved < 0.);
            }
        }
    }

    #[test]
    fn closing_door_blocks_moving_water_and_submerged_lintel_uses_head() {
        let mut n = lane();
        n.compartments[9].water = 0.6;
        n.step(1. / 120.);
        assert!(n.current(10)[1] > 0.);
        n.openings[9].open = false;
        let right = |n: &FloodingNetwork| n.compartments[10..].iter().map(|c| c.water).sum::<f64>();
        let v = right(&n);
        n.run(1., 1. / 120.);
        assert!((right(&n) - v).abs() < 1e-12);
        assert_eq!(n.openings[9].moved, 0.);
        n.openings[9].open = true;
        n.compartments[9].water = 1.2;
        n.refresh_surfaces();
        let o = &n.openings[9];
        assert!(n.wave_face(o).is_none());
        assert_eq!(n.opening_flow(o), n.local_flow(o));
    }

    #[test]
    fn still_water_on_sloped_floor_stays_at_rest() {
        let mut n = lane();
        n.sample_sea(Vec3::new(0., -0.03, 1.).normalize(), |_| 0.);
        for c in &mut n.compartments {
            c.water = 0.5 * (0.5 + 0.03 * c.y_center);
        }
        n.run(1., 1. / 120.);
        for (i, c) in n.compartments.iter().enumerate() {
            assert!((c.water - 0.5 * (0.5 + 0.03 * c.y_center)).abs() < 1e-10);
            assert!(n.current(i)[1].abs() < 1e-10);
        }
    }

    #[test]
    fn dry_front_spreads_both_ways_without_losing_water() {
        let mut n = lane();
        for c in &mut n.compartments {
            c.water = 0.;
        }
        n.compartments[10].water = 0.9;
        for _ in 0..50 {
            n.step(0.1);
            assert!((n.total_water() - 0.9).abs() < 1e-12);
            assert!(n
                .compartments
                .iter()
                .all(|c| (0.0..=c.volume()).contains(&c.water)));
        }
        assert!(n.compartments[3].water > 0. && n.compartments[17].water > 0.);
    }

    #[test]
    fn closing_last_passage_returns_impulse_once() {
        let mut n = lane();
        n.current_feedback = true;
        n.compartments.truncate(2);
        n.openings.truncate(1);
        n.compartments[0].water = 0.6;
        n.step(1. / 120.);
        let p = n.rho
            * (0..2)
                .map(|i| n.current(i)[1] * n.compartments[i].water)
                .sum::<f64>();
        assert!(p > 0.);
        n.openings[0].open = false;
        for hz in [120., 240.] {
            let mut closed = n.clone();
            closed.step(1. / hz);
            let (f, m) = closed.current_load_at(Vec3::zeros());
            assert!((f.y / hz - p).abs() < 1e-10);
            assert!((m.z / hz - 0.5 * p).abs() < 1e-10);
            closed.step(1. / hz);
            assert_eq!(
                closed.current_load_at(Vec3::zeros()),
                (Vec3::zeros(), Vec3::zeros())
            );
        }
    }

    #[test]
    fn reflected_wave_balances_linear_and_angular_impulse_over_substeps() {
        let mut n = lane();
        n.current_feedback = true;
        n.compartments[1].water = 0.85;
        let origin = Vec3::new(1.3, 2., 1.5);
        let mut impulse = Vec3::zeros();
        let mut angular = Vec3::zeros();
        let mut signs = [false; 2];
        for _ in 0..80 {
            n.step(0.15);
            let (f, m) = n.current_load_at(origin);
            impulse += f * 0.15;
            angular += m * 0.15;
            if f.y.abs() > 10. {
                signs[usize::from(f.y > 0.)] = true;
            }
            let mut p = impulse;
            let mut l = angular;
            for (i, c) in n.compartments.iter().enumerate() {
                let v = n.current(i);
                let q = Vec3::new(v[0], v[1], 0.) * (c.water * n.rho);
                p += q;
                l += (n.surface(i).centroid - origin).cross(&q);
            }
            assert!(p.norm() < 1e-8 && l.norm() < 1e-8);
        }
        assert_eq!(signs, [true, true]);
    }
}
