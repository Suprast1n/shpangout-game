//! Передача уже рассчитанного импульса отражения на примыкающий лист.
//! Грани у наружного борта, пиллерса и подступенка сюда не попадают.
use super::{FloodingNetwork, Floor, Port};
use std::collections::BTreeMap;

pub(super) type Faces = BTreeMap<(usize, usize), Vec<Face>>;

#[derive(Clone, Debug, PartialEq)]
pub(super) struct Face {
    panel: usize,
    sign: f64,
    sheet: Band,
    cut: Option<(usize, Band)>,
}

#[derive(Clone, Debug, PartialEq)]
struct Band {
    fraction: f64, // доля ширины грани
    bottom: f64,
    top: f64,
}

impl Band {
    // Доля разности двух треугольных эпюр внутри прямоугольника.
    // Интеграл над отметкой z пропорционален (h-z)₊². Разность квадратов
    // раскладываем до деления, чтобы не потерять точность при h* ≈ h.
    fn share(&self, h: f64, star: f64) -> f64 {
        let above = |z: f64| {
            let z = z.max(0.);
            let a = (h - z).max(0.);
            let b = (star - z).max(0.);
            let slope = if z <= h.min(star) {
                1.
            } else if z >= h.max(star) {
                0.
            } else {
                (b - a) / (star - h)
            };
            slope * (a + b) / (star + h)
        };
        self.fraction * (above(self.bottom) - above(self.top)).max(0.)
    }
}

impl Floor {
    pub(super) fn strike_faces(&self, net: &FloodingNetwork) -> Faces {
        let mut faces = Faces::new();
        for (panel, p) in net.panels.iter().enumerate() {
            let o = &net.openings[p.seam];
            let (Port::Compartment(a), Port::Compartment(b), Some(xy)) = (o.a, o.b, o.xy) else {
                continue;
            };
            let axis = p.axis;
            let u = 1 - axis;
            let half = 0.5 * o.area / o.span;
            let forward = net.compartments[a].center()[axis] < net.compartments[b].center()[axis];
            for (room, positive, sign) in [(a, forward, 1.), (b, !forward, -1.)] {
                let Some(patch) = self.patch(room) else {
                    continue;
                };
                let dir = if positive { axis } else { axis + 2 };
                for i in patch.rim((dir + 1) % 4) {
                    let t = &self.tiles[i];
                    let plane = t.center[axis] + (if positive { 0.5 } else { -0.5 }) * t.size[axis];
                    if t.solid || (plane - xy[axis]).abs() > 1e-7 {
                        continue;
                    }
                    let l = (xy[u] - half).max(t.center[u] - 0.5 * t.size[u]);
                    let r = (xy[u] + half).min(t.center[u] + 0.5 * t.size[u]);
                    if r - l < 1e-9 {
                        continue;
                    }
                    let bottom = o.z - 0.5 * o.span - t.center.z;
                    let top = bottom + p.height_m;
                    let sheet = Band {
                        fraction: (r - l) / t.size[u],
                        bottom,
                        top,
                    };
                    // У поднятого порога или затопленной притолоки решатель
                    // проёма работает отдельно. За открытое полотно не бьём.
                    let cut = p.door.and_then(|k| {
                        let d = &net.openings[k];
                        let mid = d.xy?[u];
                        let w = 0.5 * d.area / d.span;
                        let width = r.min(mid + w) - l.max(mid - w);
                        let low = d.z - 0.5 * d.span - t.center.z;
                        let band = Band {
                            fraction: width / t.size[u],
                            bottom: bottom.max(low),
                            top: top.min(low + d.span),
                        };
                        (width > 0. && band.top > band.bottom).then_some((k, band))
                    });
                    faces.entry((i, dir)).or_default().push(Face {
                        panel,
                        sign,
                        sheet,
                        cut,
                    });
                }
            }
        }
        faces
    }

    pub(super) fn strike(
        &self,
        net: &mut FloodingNetwork,
        key: (usize, usize),
        h: f64,
        star: f64,
        impulse: f64,
    ) {
        let Some(faces) = self.strikes.get(&key) else {
            return;
        };
        for face in faces {
            let mut share = face.sheet.share(h, star);
            if let Some((k, cut)) = &face.cut {
                let door = &net.openings[*k];
                if door.open {
                    share -= door.patch_factor * cut.share(h, star);
                }
            }
            net.panels[face.panel].strike.impulse_ns +=
                face.sign * net.rho * impulse * share.max(0.);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::{Compartment, Opening, OpeningKind, SteelPanel};
    use crate::GRAVITY;
    const DT: f64 = 1. / 120.;

    fn tank() -> FloodingNetwork {
        let mut n = FloodingNetwork::new(0.);
        n.spatial = true;
        n.current_feedback = true;
        n.flow_floor = Some(0.);
        n.local_heads = true;
        n.floor_reflection = true;
        n.floor_strikes = true;
        for x in [-1., 0.] {
            n.add_compartment(
                Compartment::new("Трюм", 1., 2., 0., 3.)
                    .at_x(x)
                    .with_water(2.),
            );
        }
        // Граница двух листов не совпадает с сеткой настила.
        for (mid, width) in [(-0.65, 0.7), (0.35, 1.3)] {
            let mut seam = Opening::new(
                "Шов",
                Port::Compartment(0),
                Port::Compartment(1),
                0.008 * width,
                0.004,
                OpeningKind::BulkheadRupture,
            )
            .closed();
            seam.xy = Some([0., mid]);
            seam.span = 0.008;
            seam.patch_factor = 0.;
            let k = n.add_opening(seam);
            n.panels.push(SteelPanel::new(k, None, 0, 3., 0.6, 0.006));
        }
        n
    }

    fn send(n: &mut FloodingNetwork, side: usize, steps: usize) {
        let f = Floor::build(n, 0.);
        let dir = if side == 0 { 0 } else { 2 };
        for i in f.patch(side).unwrap().rim((dir + 1) % 4) {
            for _ in 0..steps {
                // h=1, h*=2 при u=√(3g/4). Избыток силы 1.5ρg на метр.
                let (impulse, star) = n.reflect(
                    1.,
                    (0.75 * GRAVITY).sqrt(),
                    GRAVITY,
                    DT * f.tiles[i].size[1] / steps as f64,
                    DT,
                    false,
                );
                f.strike(n, (i, dir), 1., star, impulse);
            }
        }
        // Вместо фиктивного импульса корпусу меняется только состояние листов.
        assert_eq!(n.current_load, Default::default());
    }

    #[test]
    fn shares_are_local_signed_and_conservative() {
        for steps in [1, 9] {
            let mut n = tank();
            send(&mut n, 0, steps);
            let per_m = 1.5 * GRAVITY * n.rho * DT;
            for (p, w) in n.panels.iter().zip([0.7, 1.3]) {
                assert!((p.strike.impulse_ns - w * per_m).abs() < 1e-10);
            }
            send(&mut n, 1, steps);
            for p in &n.panels {
                assert!(p.strike.impulse_ns.abs() < 1e-10);
            }
        }
    }

    #[test]
    fn open_leaf_and_dry_steel_do_not_take_the_hit() {
        let mut n = tank();
        let mut o = Opening::new(
            "Проём",
            Port::Compartment(0),
            Port::Compartment(1),
            0.7,
            0.5,
            OpeningKind::Door,
        );
        o.span = 1.;
        o.xy = Some([0., -0.65]);
        o.open = true;
        n.panels[0].door = Some(n.add_opening(o));
        n.panels[1].height_m = 0.5;
        send(&mut n, 0, 1);
        // Лист 1: остаётся треугольник выше открытой двери. Лист 2:
        // только нижние 0,5 м прямоугольной части эпюры (до кромки).
        let j = GRAVITY * n.rho * DT;
        assert!((n.panels[0].strike.impulse_ns - 0.5 * 0.7 * j).abs() < 1e-10);
        assert!((n.panels[1].strike.impulse_ns - 0.5 * 1.3 * j).abs() < 1e-10);
    }

    #[test]
    fn reflection_changes_neither_water_nor_hull_kick() {
        let mut n = tank();
        n.prepare_floor(DT);
        let rim = n.deck_flow.patch(0).unwrap().rim(1);
        let w = &mut n.deck_flow.water[rim[0]];
        w.p[0] = w.v;
        let mut control = n.clone();
        control.floor_strikes = false;
        for world in [&mut n, &mut control] {
            world.advance_floor(DT, DT);
            world.finish_strikes(DT);
            world.advance_panels(DT);
        }
        assert_eq!(n.deck_flow.water, control.deck_flow.water);
        assert_eq!(n.current_load, control.current_load);
        assert!(n.current_load.0.x > 0.);
        assert!(n.panels[0].strike_pa > 0.);
        assert_eq!(n.panels[1].strike_pa, 0.);
        assert_eq!(control.panels[0].strike_pa, 0.);
        assert_eq!(n.panels[0].strike.impulse_ns, 0.);
    }

    #[test]
    fn still_water_and_old_recipes() {
        let mut n = tank();
        for _ in 0..120 {
            n.step(DT);
        }
        assert!(n.panels.iter().all(|p| p.strike_pa == 0. && p.bow_m == 0.));
        n.floor_strikes = false;
        let recipe = serde_json::to_string(&n).unwrap();
        assert!(!recipe.contains("floor_strikes"));
        let old: FloodingNetwork = serde_json::from_str(&recipe).unwrap();
        assert!(!old.floor_strikes && Floor::build(&old, 0.).strikes.is_empty());
    }
}
