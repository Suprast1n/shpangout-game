//! Начальные планировки. Решатель работает с геометрией узлов и рёбер,
//! ему неизвестны тип судна, режим игры и названия помещений.
use super::{Compartment, FloodingNetwork, Opening, OpeningKind as Kind, Port};
use crate::{geometry::Hull, CoreError, Result};

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Layout {
    Deck,
    Passages,
    Open,
}

impl FloodingNetwork {
    pub fn fit_interior(&mut self, hull: &Hull, draft: f64, layout: Layout) -> Result<()> {
        self.fit_dry_layout(hull, draft)?;
        self.spatial = true;
        self.inertial = true;
        let n = self.compartments.len();
        if n < 2 {
            return Err(CoreError::Invalid(
                "для планировки нужны минимум две секции",
            ));
        }
        let h = hull.depth() - hull.min_y();
        let base = hull.min_y();
        if layout == Layout::Open {
            // Открытая лодка: поперечных водонепроницаемых стенок нет.
            self.openings.clear();
            self.bulkheads.clear();
            self.pumps.clear();
            for i in 1..n {
                let left = &self.compartments[i - 1];
                let right = &self.compartments[i];
                let mut pass = Opening::new(
                    format!("Проход {i}"),
                    Port::Compartment(i - 1),
                    Port::Compartment(i),
                    left.breadth.min(right.breadth) * h,
                    base + 0.5 * h,
                    Kind::Passage,
                );
                pass.span = h;
                self.add_opening(pass);
            }
        } else {
            // Двери шаблона имеют порог и конечную высоту.
            for o in &mut self.openings {
                if o.kind == Kind::Door {
                    o.span = (0.8 * h).min(1.9);
                    o.z = base + (0.05 * h).min(0.1) + o.span * 0.5;
                    o.area = o.area.min(o.span * hull.breadth() * 0.25);
                }
            }
        }
        let mut previous: [Option<usize>; 2] = [None, None];
        for i in 0..n {
            let section = self.compartments[i].clone();
            let x = section.center().x;
            let width = section.breadth;
            let side_width = (0.16 * width).min(1.4);
            if layout == Layout::Passages {
                let center = &mut self.compartments[i];
                center.breadth -= 2. * side_width;
                center.air_volume0 = center.volume();
            }
            for (j, (side, sign)) in [("ЛБ", -1.), ("ПБ", 1.)].into_iter().enumerate() {
                let y = sign * 0.5 * (width - side_width);
                let mut room = i;
                if layout == Layout::Passages {
                    let mut corridor = Compartment::new(
                        format!("{side}·{}", i + 1),
                        section.length,
                        side_width,
                        base,
                        h,
                    )
                    .at_x(section.x_start);
                    corridor.y_center = y;
                    room = self.add_compartment(corridor);
                    let height = (h * 0.8).min(1.95);
                    let mut door = Opening::new(
                        format!("{side} → {}", section.name),
                        Port::Compartment(room),
                        Port::Compartment(i),
                        height * (section.length * 0.3).min(0.85),
                        base + height * 0.5 + (0.05 * h).min(0.1),
                        Kind::Door,
                    );
                    door.xy = Some([x, sign * (width * 0.5 - side_width)]);
                    door.span = height;
                    self.add_opening(door);
                    if let Some(prev) = previous[j] {
                        let c = &self.compartments[prev];
                        let mut pass = Opening::new(
                            format!("{side} {i}–{}", i + 1),
                            Port::Compartment(prev),
                            Port::Compartment(room),
                            h * side_width.min(c.breadth),
                            base + 0.5 * h,
                            Kind::Passage,
                        );
                        pass.xy = Some([section.x_start, 0.5 * (y + c.y_center)]);
                        pass.span = h;
                        self.add_opening(pass);
                    }
                    previous[j] = Some(room);
                }
                let port = Port::Compartment(room);
                if layout == Layout::Open {
                    let mut edge = Opening::new(
                        format!("{side}·{}", i + 1),
                        Port::Sea,
                        port,
                        section.length * h,
                        hull.depth() + 0.5 * h,
                        Kind::Gunwale,
                    );
                    edge.xy = Some([x, sign * 0.5 * width]);
                    edge.span = h;
                    self.add_opening(edge);
                } else {
                    if i == n / 2 {
                        let mut window = Opening::new(
                            side,
                            Port::Sea,
                            port,
                            (section.length * 0.25).min(0.65) * (h * 0.15).min(0.45),
                            base + 0.77 * h,
                            Kind::Window,
                        )
                        .closed();
                        window.span = (h * 0.15).min(0.45);
                        window.xy = Some([x, sign * 0.5 * width]);
                        window.glazing_pa = Some([6500., 18000.]);
                        self.add_opening(window);
                    }
                    if i == n - 1 {
                        let mut vent = Opening::new(
                            side,
                            Port::Sea,
                            port,
                            (0.008 * width * section.length).min(0.12),
                            hull.depth() + (h * 0.05).min(0.25),
                            Kind::Vent,
                        );
                        vent.xy = Some([x, y]);
                        self.add_opening(vent);
                    }
                }
            }
        }
        self.validate()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn passages_do_not_duplicate_displacement_and_transfer_water_along_one_side() {
        let hull = Hull::barge("корпус", 24., 6., 3., 11);
        let mut net = FloodingNetwork::new(1.);
        for i in 0..3 {
            net.add_compartment(Compartment::new(i.to_string(), 1., 1., 0., 1.));
        }
        net.fit_interior(&hull, 1., Layout::Passages).unwrap();
        let volume: f64 = net.compartments.iter().map(Compartment::volume).sum();
        assert!((volume - hull.enclosed_volume()).abs() < 1e-10);
        net.compartments[3].water = 5.;
        for o in &mut net.openings {
            if o.kind == Kind::Door {
                o.open = false;
            }
        }
        net.run(8., 1. / 120.);
        assert!(net.compartments[7].water > 0.1);
        assert_eq!(net.compartments[8].water, 0.);
        assert_eq!(net.compartments[1].water, 0.);
        assert!((net.total_water() - 5.).abs() < 1e-10);
        assert!(net.water_center().unwrap().y < -2.);
        for o in &mut net.openings {
            if o.kind == Kind::Door {
                o.open = true;
            }
        }
        net.run(4., 1. / 120.);
        assert!(net.compartments[1].water > 0.);
        assert!((net.total_water() - 5.).abs() < 1e-10);
    }
}
