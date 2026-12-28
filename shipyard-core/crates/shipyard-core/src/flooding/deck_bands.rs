//! Уточнение поперечного потока по свободному настилу при сборке рейса.
//! Отсеки, люки, помпы и команды сохраняют исходные индексы.
use super::{Compartment, FloodingNetwork, Opening, OpeningKind as Kind, Port};
use std::collections::BTreeSet;

// Одинаковые полосы исходят из одной пары поперечных границ чертежа.
fn band(c: &Compartment) -> (u64, u64) {
    (c.y_center.to_bits(), c.breadth.to_bits())
}

const EPS: f64 = 1e-7;
const MIN_WIDTH: f64 = 1.;
const LIMIT: usize = 16384;

impl FloodingNetwork {
    pub const DECK_DIVISIONS: usize = 4;
    pub(super) const MAX_DIVISIONS: usize = 8;

    // Если между центром крайней части и кромкой поменяется знак плеча,
    // входящий импульс окажется направлен наружу. Проверяем сразу самую
    // мелкую пробу, чтобы при сравнении сохранялся набор свободных полос.
    fn can_split(&self, i: usize, o: &Opening, other: Port) -> bool {
        let c = &self.compartments[i];
        if o.operable || o.component_id.is_some() || o.profile_hatch.is_some() {
            return false;
        }
        // Заглушки верхних граней старой огибающей.
        if !o.open && matches!(o.kind, Kind::Gunwale | Kind::Passage) {
            return true;
        }
        let Some([x, y]) = o.xy else {
            return false;
        };
        let dy = (y - c.y_center).abs();
        match (o.kind, other) {
            (Kind::Gunwale, Port::Sea) => {
                (x - c.center().x).abs() < EPS
                    && dy > 0.5 * c.breadth * (1. - 1. / Self::MAX_DIVISIONS as f64)
            }
            (Kind::Passage, Port::Compartment(j)) if o.span > 0. => {
                let b = &self.compartments[j];
                if !b.weather_deck {
                    return false;
                }
                if b.x_start == c.x_start {
                    (dy - 0.5 * c.breadth).abs() < EPS
                } else {
                    band(c) == band(b) && dy < EPS && (o.area / o.span - c.breadth).abs() < EPS
                }
            }
            _ => false,
        }
    }

    pub(super) fn refine_deck_bands(&mut self, count: usize) {
        if count <= 1 {
            return;
        }
        let mut bands = BTreeSet::new();
        for c in &self.compartments {
            if c.weather_deck && c.breadth >= MIN_WIDTH {
                bands.insert(band(c));
            }
        }
        // Одна полоса по всей длине, без висячих граней у соседей.
        let mut exclude = |i: usize| {
            let c = &self.compartments[i];
            if c.weather_deck {
                bands.remove(&band(c));
            }
        };
        for o in &self.openings {
            for (p, q) in [(o.a, o.b), (o.b, o.a)] {
                if let Port::Compartment(i) = p {
                    if self.compartments[i].weather_deck && !self.can_split(i, o, q) {
                        exclude(i);
                    }
                }
            }
        }
        for p in &self.pumps {
            exclude(p.from);
            if let Port::Compartment(i) = p.to {
                exclude(i);
            }
            for intake in &p.intakes {
                exclude(intake.from);
                exclude(intake.joint_cell);
            }
        }
        for wall in &self.bulkheads {
            exclude(wall.a);
            exclude(wall.b);
        }
        let selected: Vec<_> = self
            .compartments
            .iter()
            .enumerate()
            .filter(|(_, c)| c.weather_deck && bands.contains(&band(c)))
            .map(|(i, _)| i)
            .collect();
        if selected.is_empty() || self.compartments.len() + selected.len() * (count - 1) > LIMIT {
            return;
        }

        // Первую часть оставляем в прежнем слоте, остальные добавляем
        // в конец. Сеть собирается до поступления воды и до начала рейса.
        let mut parts = vec![Vec::new(); self.compartments.len()];
        for &i in &selected {
            let old = self.compartments[i].clone();
            for j in 0..count {
                let mut c = old.clone();
                c.breadth = old.breadth / count as f64;
                c.y_center = old.y_center + old.breadth * ((j as f64 + 0.5) / count as f64 - 0.5);
                c.air_volume0 = c.volume();
                c.name = format!("{}.{}", old.name, j + 1);
                let id = if j == 0 {
                    self.compartments[i] = c;
                    i
                } else {
                    self.add_compartment(c)
                };
                parts[i].push(id);
            }
        }

        // Продольные грани делят площадь, поперечные остаются на границе.
        let group = |port| match port {
            Port::Compartment(i) => parts[i].as_slice(),
            Port::Sea => &[][..],
        };
        let mut added = Vec::new();
        for o in &mut self.openings {
            if !o.open {
                continue;
            }
            let (a, b) = (group(o.a), group(o.b));
            if a.is_empty() && b.is_empty() {
                continue;
            }
            let Some([x, y]) = o.xy else {
                continue;
            };
            if !a.is_empty()
                && !b.is_empty()
                && self.compartments[a[0]].x_start != self.compartments[b[0]].x_start
            {
                o.area /= count as f64;
                for (j, (&l, &r)) in a.iter().zip(b).enumerate() {
                    let mut link = o.clone();
                    link.a = Port::Compartment(l);
                    link.b = Port::Compartment(r);
                    link.xy = Some([x, self.compartments[l].y_center]);
                    if j == 0 {
                        *o = link;
                    } else {
                        added.push(link);
                    }
                }
            } else {
                for (p, ids) in [(&mut o.a, a), (&mut o.b, b)] {
                    if !ids.is_empty() && y > self.compartments[ids[0]].y_center {
                        *p = Port::Compartment(ids[count - 1]);
                    }
                }
            }
        }
        self.openings.extend(added);
        for i in selected {
            for pair in parts[i].windows(2) {
                let c = &self.compartments[pair[0]];
                let mut o = Opening::new(
                    "Настил",
                    Port::Compartment(pair[0]),
                    Port::Compartment(pair[1]),
                    c.length * c.height,
                    c.base_z + 0.5 * c.height,
                    Kind::Passage,
                );
                o.span = c.height;
                o.xy = Some([c.center().x, c.y_center + 0.5 * c.breadth]);
                self.add_opening(o);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::Hull;

    #[test]
    fn steamer_refines_only_the_free_bands_and_preserves_indices() {
        let hull = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/cargo_steamer.json"
        ))
        .unwrap();
        let base = FloodingNetwork::with_deck_divisions(&hull, 4.5, 1).unwrap();
        let fine = FloodingNetwork::from_design(&hull, 4.5).unwrap();
        assert_eq!(
            fine,
            FloodingNetwork::with_deck_divisions(&hull, 4.5, 4).unwrap()
        );
        assert!(FloodingNetwork::with_deck_divisions(&hull, 4.5, 0).is_err());
        assert!(FloodingNetwork::with_deck_divisions(&hull, 4.5, 9).is_err());
        let mut changed = 0;
        for (i, c) in base.compartments.iter().enumerate() {
            if *c != fine.compartments[i] {
                assert!(c.weather_deck && (c.y_center.abs() - 4.575).abs() < EPS);
                assert!((fine.compartments[i].breadth - 0.4125).abs() < EPS);
                changed += 1;
            }
        }
        assert!(changed > 0);
        assert_eq!(
            fine.compartments.len(),
            base.compartments.len() + 3 * changed
        );
        assert_eq!(fine.compartments[382], base.compartments[382]);
        assert_eq!(fine.pumps, base.pumps);
        for (k, o) in base.openings.iter().enumerate() {
            let other = &fine.openings[k];
            if o.kind != Kind::Passage && o.kind != Kind::Gunwale {
                assert_eq!(o, other);
            } else if o.kind == Kind::Gunwale && o.open {
                assert_eq!(o.xy, other.xy);
                assert_eq!(o.area, other.area);
                let Port::Compartment(i) = other.b else {
                    panic!("Кромка");
                };
                let y = other.xy.unwrap()[1];
                assert!((y - fine.compartments[i].y_center) * y > 0.);
            }
        }
    }

    fn two_bays() -> FloodingNetwork {
        let mut n = FloodingNetwork::new(0.);
        n.spatial = true;
        n.weather_flow = true;
        n.weather_front = true;
        for x in [0., 3.] {
            let mut c = Compartment::new("Палуба", 3., 2., 0., 1.).at_x(x);
            c.weather_deck = true;
            n.add_compartment(c);
        }
        let mut o = Opening::new(
            "Проход",
            Port::Compartment(0),
            Port::Compartment(1),
            2.,
            0.5,
            Kind::Passage,
        );
        o.span = 1.;
        o.xy = Some([3., 0.]);
        n.add_opening(o);
        n
    }

    #[test]
    fn split_keeps_open_area_and_impulse_of_a_longitudinal_front() {
        let mut n = two_bays();
        let mut fine = n.clone();
        fine.refine_deck_bands(4);
        assert_eq!(fine.compartments.len(), 8);
        let mut area = 0.;
        for o in &fine.openings {
            let f = fine.wave_face(o).expect("стык должен пропускать импульс");
            if f.axis == 0 {
                area += o.area;
            }
        }
        assert!((area - 2.).abs() < 1e-12);
        for network in [&mut n, &mut fine] {
            for c in &mut network.compartments {
                if c.x_start == 0. {
                    c.water = c.plan_area() * 0.4;
                }
            }
            network.run(0.5, 1. / 120.);
        }
        let sum = |n: &FloodingNetwork| {
            n.compartments
                .iter()
                .enumerate()
                .filter(|(_, c)| c.x_start > 0.)
                .fold([0., 0.], |[v, p], (i, c)| {
                    [v + c.water, p + c.water * n.current(i)[0]]
                })
        };
        for (a, b) in sum(&n).into_iter().zip(sum(&fine)) {
            assert!(a > 0. && (a - b).abs() < 1e-10);
        }
    }

    #[test]
    fn door_or_pump_keeps_the_whole_band_intact() {
        for pump in [true, false] {
            let mut n = two_bays();
            if pump {
                n.add_pump(super::super::Pump::new("Насос", 0, Port::Sea, 0.1, 1000.));
            } else {
                n.openings[0].kind = Kind::Door;
                n.openings[0].open = false;
            }
            let original = n.clone();
            n.refine_deck_bands(4);
            assert_eq!(original, n);
        }
    }
}
