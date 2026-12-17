//! Газовая часть того же проёма, что пропускает воду. Перенос
//! пассивной примеси при двустороннем перемешивании воздуха.
use super::{FloodingNetwork, Opening, Port};

impl FloodingNetwork {
    /// Площадь выше обеих свободных поверхностей. Пустая ячейка не
    /// закрывает проём в собственном полу, полностью залитая закрывает.
    pub fn dry_area(&self, o: &Opening) -> f64 {
        if o.has_door_seal() {
            return o
                .door_leaks()
                .iter()
                .flatten()
                .map(|leak| self.dry_area(leak))
                .sum();
        }
        if !o.open && !o.cracked {
            return 0.;
        }
        let level = |p| match p {
            Port::Sea => self.sea_level + o.wave,
            Port::Compartment(i) => {
                let c = &self.compartments[i];
                if c.water <= 0. {
                    f64::NEG_INFINITY
                } else if c.free_volume() <= 1e-10 {
                    f64::INFINITY
                } else {
                    self.level_at(i, self.opening_center(o))
                }
            }
        };
        let depth = level(o.a).max(level(o.b)) - self.sill(o);
        let height = o.span * self.up.z.abs();
        if depth < 0. {
            o.effective_area()
        } else if height <= 1e-10 {
            0.
        } else {
            o.effective_area() * (1. - depth / height).max(0.)
        }
    }

    pub fn smoke_test(&mut self, cell: usize) -> bool {
        if !self.spatial
            || cell >= self.compartments.len()
            || self.compartments[cell].free_volume() <= 1e-9
        {
            return false;
        }
        self.compartments[cell].smoke_kg += 0.01;
        self.history.push((
            self.time,
            format!("Дымовая проба · {}", self.compartments[cell].name),
        ));
        true
    }

    pub(super) fn exchange_air(&mut self, dt: f64) {
        if !self.compartments.iter().any(|c| c.smoke_kg > 0.) {
            return;
        }
        for o in &self.openings {
            let area = self.dry_area(o);
            if area <= 0. {
                continue;
            }
            let state = |p| match p {
                Port::Sea => (0., 0.),
                Port::Compartment(i) => {
                    let c = &self.compartments[i];
                    (1. / c.air_volume(), c.smoke_kg / c.air_volume())
                }
            };
            let (ia, ca) = state(o.a);
            let (ib, cb) = state(o.b);
            let r = ia + ib;
            if r == 0. {
                continue;
            }
            // Точное решение для пары хорошо перемешанных объёмов.
            // 0,15 м/с — оценка интенсивности обмена, без термотяги.
            let dm = (ca - cb) * (-(-0.15 * area * r * dt).exp_m1()) / r;
            for (p, delta) in [(o.a, -dm), (o.b, dm)] {
                if let Port::Compartment(i) = p {
                    let c = &mut self.compartments[i];
                    c.smoke_kg = (c.smoke_kg + delta).max(0.);
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::{Compartment, OpeningKind};

    #[test]
    fn one_gap_carries_water_and_smoke_until_drowned() {
        let mut n = FloodingNetwork::new(0.);
        n.spatial = true;
        for _ in 0..2 {
            n.add_compartment(Compartment::new("каюта", 2., 1., 0., 3.));
        }
        let mut o = Opening::new(
            "проём",
            Port::Compartment(0),
            Port::Compartment(1),
            2.,
            1.,
            OpeningKind::Passage,
        );
        o.span = 2.;
        n.add_opening(o);
        n.compartments[0].water = 2.;
        assert!(n.smoke_test(0));
        assert_eq!(n.dry_area(&n.openings[0]), 1.);
        n.step(0.01);
        assert!(n.compartments[1].water > 0. && n.compartments[1].smoke_kg > 0.);
        assert!((n.compartments.iter().map(|c| c.smoke_kg).sum::<f64>() - 0.01).abs() < 1e-12);
        n.compartments[0].water = 5.;
        n.refresh_surfaces();
        assert_eq!(n.dry_area(&n.openings[0]), 0.);
        let smoke = n.compartments[1].smoke_kg;
        n.exchange_air(10.);
        assert_eq!(n.compartments[1].smoke_kg, smoke);
    }
}
