//! Сообщение моря с открытой палубой, идущей от оконечности до оконечности.
use super::{FloodingNetwork, Opening, OpeningKind as Kind, Port};
use crate::geometry::Hull;

impl FloodingNetwork {
    pub(super) fn profile_edges(&mut self, hull: &Hull, id: usize, auto_tops: &[usize]) {
        let deck = &hull.decks[id];
        if !self.compartments.iter().any(|c| c.weather_deck) {
            return;
        }
        let outside = |i: usize| self.compartments[i].weather_deck;
        // Верхняя грань габарита корпуса не является отверстием в палубе.
        // Сохраняем позиции рёбер для приказов и существующих объектов.
        // В оконечностях часть столбцов пересекает обшивку только ниже
        // настила. Их верх тоже закрыт. Явные вырезы игрока не трогаем.
        for &k in auto_tops {
            self.openings[k].open = false;
        }
        for o in &mut self.openings {
            match (o.a, o.b) {
                (Port::Sea, Port::Compartment(_)) if o.kind == Kind::Gunwale => o.open = false,
                (Port::Compartment(i), Port::Compartment(j))
                    if o.kind == Kind::Passage && o.span > 0. && outside(i) != outside(j) =>
                {
                    o.open = false
                }
                _ => {}
            }
        }
        let mut edges = Vec::new();
        // По одному участку на борт у каждого поперечного среза палубы.
        let mut start = 0;
        while start < self.compartments.len() {
            let at = &self.compartments[start];
            let x = at.center().x;
            let mut end = start + 1;
            while end < self.compartments.len() && self.compartments[end].x_start == at.x_start {
                end += 1;
            }
            if let Some((lo, hi)) = deck.span(Some(hull), x) {
                let mut row = (start..end).filter(|&i| outside(i));
                if let Some(left) = row.next() {
                    let right = row.next_back().unwrap_or(left);
                    for (i, y) in [(left, lo), (right, hi)] {
                        let c = &self.compartments[i];
                        let sill = deck.edge_height(x);
                        let mut o = Opening::new(
                            "Кромка главной палубы",
                            Port::Sea,
                            Port::Compartment(i),
                            c.length * c.height,
                            sill + c.height * 0.5,
                            Kind::Gunwale,
                        );
                        o.xy = Some([x, y]);
                        o.span = c.height;
                        edges.push(o);
                    }
                }
            }
            start = end;
        }
        for o in edges {
            self.add_opening(o);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn raised_deck_keeps_a_wide_unobstructed_face() {
        let hull = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/cargo_steamer.json"
        ))
        .unwrap();
        let net = FloodingNetwork::from_design(&hull, 4.5).unwrap();
        let mut wide = 0;
        for o in net
            .openings
            .iter()
            .filter(|o| o.open && o.kind == Kind::Passage)
        {
            let (Port::Compartment(a), Port::Compartment(b)) = (o.a, o.b) else {
                continue;
            };
            let (l, r) = (&net.compartments[a], &net.compartments[b]);
            if l.weather_deck
                && r.weather_deck
                && l.base_z != r.base_z
                && l.breadth > 2.
                && l.y_center == r.y_center
            {
                let f = net.wave_face(o).expect("единая грань над седловатостью");
                assert!((f.width - l.breadth).abs() < 1e-8);
                wide += 1;
            }
        }
        assert!(wide > 0);
    }

    #[test]
    fn steamer_takes_water_at_deck_edges_only() {
        let hull = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/cargo_steamer.json"
        ))
        .unwrap();
        let net = FloodingNetwork::from_design(&hull, 4.5).unwrap();
        assert_eq!(net.profile_steps.len(), 23);
        assert_eq!(net.compartments[382].base_z, 4.86);
        assert_eq!(net.compartments[382].x_start, 0.);
        let deck = &hull.decks[net.openings.iter().find_map(|o| o.profile_hatch).unwrap()];
        let mut sides = [false; 2];
        for o in net.openings.iter().filter(|o| o.open) {
            match (o.a, o.b) {
                (Port::Sea, Port::Compartment(i)) => {
                    assert!(net.compartments[i].weather_deck);
                    assert_eq!(o.kind, Kind::Gunwale);
                    let [x, y] = o.xy.unwrap();
                    assert!((o.z - o.span * 0.5 - deck.edge_height(x)).abs() < 1e-8);
                    let (lo, hi) = deck.span(Some(&hull), x).unwrap();
                    assert!(y == lo || y == hi);
                    sides[usize::from(y > 0.)] = true;
                }
                (Port::Compartment(i), Port::Compartment(j)) => {
                    assert_eq!(
                        net.compartments[i].weather_deck,
                        net.compartments[j].weather_deck
                    );
                }
                _ => panic!("Неожиданное сообщение с морем"),
            }
        }
        assert_eq!(sides, [true; 2]);
    }
}
