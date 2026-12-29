//! Фактический объём по сторонам от диаметральной плоскости Y = 0.
//! Кромка измеряется в точках открытых связей с морем на последнем шаге.
use super::{FloodingNetwork, OpeningKind, Port};

impl FloodingNetwork {
    /// Слева (Y < 0), справа (Y > 0), м³. На детальном настиле
    /// суммируем реальные столбы, в остальных помещениях разрезаем клин.
    pub fn water_by_side(&self) -> [f64; 2] {
        let mut result = [0.; 2];
        for (i, c) in self.compartments.iter().enumerate() {
            if c.water <= 0. {
                continue;
            }
            let edge = c.y_center - c.breadth * 0.5;
            let port = if let Some(v) = self.deck_flow.port_volume(i) {
                v.clamp(0., c.water)
            } else if edge >= 0. {
                0.
            } else if edge + c.breadth <= 0. {
                c.water
            } else {
                let mut left = c.clone();
                left.breadth = -edge;
                left.y_center = edge * 0.5;
                left.below(self.surface_normal(i), self.surface(i).elevation)
                    .clamp(0., c.water)
            };
            result[0] += port;
            result[1] += c.water - port;
        }
        for (p, volume) in self.falling_water() {
            result[usize::from(p.y >= 0.)] += volume;
        }
        result
    }

    /// Минимальный вертикальный зазор от локальной волны до открытой
    /// кромки, м. Отрицательный зазор означает погружение, не расход.
    pub fn gunwale_clearance(&self) -> [Option<f64>; 2] {
        let mut result: [Option<f64>; 2] = [None; 2];
        if !self.spatial {
            return result;
        }
        for o in &self.openings {
            if o.kind != OpeningKind::Gunwale
                || !o.open
                || o.effective_area() <= 0.
                || (o.a != Port::Sea && o.b != Port::Sea)
            {
                continue;
            }
            let Some([_, y]) = o.xy else {
                continue;
            };
            if y.abs() < 1e-9 {
                continue;
            }
            let side = &mut result[usize::from(y > 0.)];
            let gap = self.sill(o) - self.sea_level - o.wave;
            *side = Some(side.map_or(gap, |x| x.min(gap)));
        }
        result
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::{Compartment, Opening, Vec3};

    #[test]
    fn side_volumes_follow_the_wedge_and_its_complement() {
        let mut net = FloodingNetwork::new(0.);
        net.spatial = true;
        net.add_compartment(Compartment::new("Трюм", 4., 2., 0., 2.).with_water(2.));
        for (sign, v, expected) in [
            (1., 2., [0., 2.]),
            (-1., 2., [2., 0.]),
            (1., 14., [6., 8.]),
            (-1., 14., [8., 6.]),
        ] {
            net.compartments[0].water = v;
            net.sample_sea(Vec3::new(0., -sign, 1.).normalize(), |_| 0.);
            let [l, r] = net.water_by_side();
            assert!((l - expected[0]).abs() < 1e-8 && (r - expected[1]).abs() < 1e-8);
            assert!((l + r - v).abs() < 1e-12);
        }
    }

    #[test]
    fn subdivision_and_local_slosh_conserve_both_sides() {
        let mut net = FloodingNetwork::new(0.);
        net.spatial = true;
        net.inertial = true;
        for (width, center) in [(2., -2.), (3., 0.5), (1., 2.5)] {
            let mut c = Compartment::new("Секция", 2., width, 0., 2.).with_water(2. * width);
            c.y_center = center;
            net.add_compartment(c);
        }
        net.step(0.01);
        assert_eq!(net.water_by_side(), [6., 6.]);
        net.sample_sea(Vec3::new(0., -0.1, 1.).normalize(), |_| 0.);
        net.run(1., 0.01);
        let [l, r] = net.water_by_side();
        assert!(r > l && (l + r - 12.).abs() < 1e-10);
    }

    #[test]
    fn lowest_open_rim_is_sampled_per_side() {
        let mut net = FloodingNetwork::new(1.0);
        net.spatial = true;
        net.add_compartment(Compartment::new("Лодка", 4., 2., 0., 2.));
        for xy in [[1., -1.], [3., -1.], [1., 1.]] {
            let mut edge = Opening::new(
                "Борт",
                Port::Sea,
                Port::Compartment(0),
                2.,
                3.,
                OpeningKind::Gunwale,
            );
            edge.span = 2.;
            edge.xy = Some(xy);
            net.add_opening(edge);
        }
        net.sample_sea(Vec3::z(), |p| if p.x > 2. { 1.25 } else { 0. });
        assert_eq!(net.gunwale_clearance(), [Some(-0.25), Some(1.)]);
        net.openings[1].open = false;
        net.openings[2].open = false;
        assert_eq!(net.gunwale_clearance(), [Some(1.), None]);
    }
}
