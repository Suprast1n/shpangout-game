//! Свободный перелив над низкой переборкой. Соседние участки расхода
//! задают сечения одного листа. Не соединяем сухие места и встречные струи.
use super::{FloodingNetwork, Opening, Port, Vec3, WaterVertex};
use crate::flooding::{OpeningKind, WaterJet};

#[derive(Clone, Copy)]
pub(super) struct Strip {
    from: usize,
    to: usize,
    along: usize,
    sill: f64,
    width: f64,
    jet: WaterJet,
}

impl Strip {
    pub(super) fn new(net: &FloodingNetwork, o: &Opening, jet: WaterJet) -> Option<Self> {
        if o.kind != OpeningKind::Door || o.door_seal.is_some() || o.patch_factor != 1. {
            return None;
        }
        let (Port::Compartment(a), Port::Compartment(b)) = (o.a, o.b) else {
            return None;
        };
        net.wall_columns(o)?;
        let p = &net.compartments[a];
        let q = &net.compartments[b];
        let sill = o.z - o.span / 2.;
        let ceiling = (p.base_z + p.height).min(q.base_z + q.height);
        if sill <= p.base_z.max(q.base_z) + 1e-7 || (sill + o.span - ceiling).abs() > 1e-7 {
            return None;
        }
        let along = usize::from(jet.velocity.x.abs() > jet.velocity.y.abs());
        let (from, to) = if jet.flow > 0. { (a, b) } else { (b, a) };
        Some(Self {
            from,
            to,
            along,
            sill,
            width: o.area / o.span,
            jet,
        })
    }

    fn meets(self, next: Self) -> bool {
        self.from == next.from
            && self.to == next.to
            && self.along == next.along
            && (self.sill - next.sill).abs() < 1e-7
            && (self.jet.lip[1 - self.along] - next.jet.lip[1 - self.along]).abs() < 1e-7
            && (self.jet.lip[self.along] + self.width / 2. - next.jet.lip[self.along]
                + next.width / 2.)
                .abs()
                < 1e-7
    }

    fn vertex(self, u: f64, offset: f64) -> WaterVertex {
        let j = self.jet;
        let t = j.seconds * u;
        let v = j.velocity + j.gravity * t;
        let mut position = j.point(t);
        position[self.along] += offset;
        // На кромке середина струи ниже её поверхности на Q/(2bv).
        // В конце поверхность приходит в точку падения из расчёта струи.
        position.z += (1. - u * u) * j.flow.abs() / (2. * self.width * v.norm().max(1e-8));
        let forward = j.velocity.normalize();
        let normal = (Vec3::z() * forward.dot(&v) - forward * v.z)
            .try_normalize(1e-10)
            .unwrap_or_else(Vec3::z);
        WaterVertex {
            position,
            normal,
            uv: [t as f32, 18.],
        }
    }
}

pub(super) fn draw(strips: &mut [Strip], out: &mut Vec<WaterVertex>) {
    strips.sort_by(|a, b| {
        (a.from, a.to, a.along)
            .cmp(&(b.from, b.to, b.along))
            .then_with(|| a.sill.total_cmp(&b.sill))
            .then_with(|| a.jet.lip[a.along].total_cmp(&b.jet.lip[b.along]))
    });
    let mut previous: Option<(Strip, f64)> = None;
    for (i, &s) in strips.iter().enumerate() {
        let mut join = |offset: f64| {
            if let Some((p, start)) = previous {
                let row = |k: usize| {
                    let u = k as f64 / 8.;
                    [p.vertex(u, start), s.vertex(u, offset)]
                };
                let mut a = row(0);
                for k in 1..=8 {
                    let b = row(k);
                    let mut quad = [a[0], a[1], b[0], b[0], a[1], b[1]];
                    let n = (a[1].position - a[0].position).cross(&(b[0].position - a[0].position));
                    if n.dot(&a[0].normal) < 0. {
                        quad.swap(1, 2);
                        quad.swap(4, 5);
                    }
                    out.extend(quad);
                    a = b;
                }
            }
            previous = Some((s, offset));
        };
        if i == 0 || !strips[i - 1].meets(s) {
            join(-s.width / 2.);
        }
        join(0.);
        if !strips.get(i + 1).is_some_and(|&n| s.meets(n)) {
            join(s.width / 2.);
            previous = None;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::Compartment;

    fn over_wall(depths: [f64; 2]) -> FloodingNetwork {
        let mut net = FloodingNetwork::new(0.);
        net.spatial = true;
        net.local_heads = true;
        net.flow_floor = Some(0.);
        for (h, y) in depths.into_iter().zip([-0.3, 0.3]) {
            let mut c = Compartment::new("Трюм", 0.9, 0.6, 0., 1.)
                .at_x(-0.45)
                .with_water(h * 0.54);
            c.y_center = y;
            net.add_compartment(c);
        }
        // Намеренно меняем порядок участков вдоль кромки.
        for x in [0., 0.3, -0.3] {
            let mut o = Opening::new(
                "Над переборкой",
                Port::Compartment(0),
                Port::Compartment(1),
                0.18,
                0.7,
                OpeningKind::Door,
            );
            o.xy = Some([x, 0.]);
            o.span = 0.6;
            net.add_opening(o);
        }
        net.step(1. / 120.);
        net
    }

    #[test]
    fn wet_crest_is_one_sheet_in_both_directions() {
        for h in [[0.55, 0.16], [0.16, 0.55]] {
            let mut net = over_wall(h);
            let initial = net.total_water();
            let mesh = net.water_triangles();
            let mut width = 0.;
            for tri in mesh.chunks_exact(3).filter(|v| v[0].uv[1] == 18.) {
                assert!(tri.iter().all(|v| (v.normal.norm() - 1.).abs() < 1e-10));
                let mut lip = tri.iter().filter(|v| v.uv[0] == 0.);
                if let (Some(a), Some(b)) = (lip.next(), lip.next()) {
                    width += (a.position.x - b.position.x).abs();
                }
            }
            assert!((width - 0.9).abs() < 1e-10);
            assert!(mesh.iter().all(|v| v.uv[1] < 9.5 || v.uv[1] == 18.));
            // Струя в середине прекратилась. Не перекрываем сухую часть листом.
            net.openings[0].moved = 0.;
            let split = net.water_triangles();
            let mut seen = false;
            for tri in split.chunks_exact(3).filter(|v| v[0].uv[1] == 18.) {
                seen = true;
                assert!(
                    tri.iter().all(|v| v.position.x >= 0.15 - 1e-9)
                        || tri.iter().all(|v| v.position.x <= -0.15 + 1e-9)
                );
            }
            assert!(seen);
            assert_eq!(net.total_water(), initial);
        }
    }

    #[test]
    fn submerged_flow_does_not_draw_a_flying_sheet() {
        let n = over_wall([0.55, 0.49]);
        assert!(n.openings.iter().all(|o| o.moved > 0.));
        assert!(n.water_triangles().iter().all(|v| v.uv[1] < 1.5));
    }
}
