use super::*;
use crate::flooding::{Compartment, Opening, Pump};

fn lane(n: usize) -> FloodingNetwork {
    let mut net = FloodingNetwork::new(0.);
    net.spatial = true;
    net.current_feedback = true;
    net.flow_floor = Some(0.);
    for i in 0..n {
        let x = i as f64 * 2.;
        net.add_compartment(Compartment::new("Настил", 2., 1., 0., 2.).at_x(x));
        if i > 0 {
            let mut o = Opening::new(
                "Переход",
                Port::Compartment(i - 1),
                Port::Compartment(i),
                2.,
                1.,
                OpeningKind::Passage,
            );
            o.xy = Some([x, 0.]);
            o.span = 2.;
            net.add_opening(o);
        }
    }
    net
}
#[test]
fn dam_break_reaches_probes_in_order_and_conserves_volume() {
    for hz in [120, 240] {
        let mut n = lane(20);
        for c in &mut n.compartments[..5] {
            c.water = 0.8;
        }
        let mut times = [0.; 4];
        for i in 1..=6 * hz {
            n.step(1. / hz as f64);
            assert!(n.balance.residual().abs() < 1e-10);
            assert!((n.total_water() - 4.).abs() < 1e-9);
            assert!(n
                .deck_flow
                .water
                .iter()
                .all(|w| w.v >= 0. && w.v.is_finite()));
            if i == hz / 2 {
                assert!(n.compartments[10].water < 1e-10);
            }
            if i == hz {
                assert!(n.current(5)[0] > 0.);
            }
            for (p, t) in times.iter_mut().enumerate() {
                let v = n.compartments[6 + p].water;
                if *t == 0. && v >= 0.002 {
                    *t = i as f64 / hz as f64;
                }
            }
        }
        println!("Прорыв {hz} Гц, приход 2 л за отметки 2, 4, 6, 8 м: {times:?}");
        assert!(times[0] > 0. && times.windows(2).all(|p| p[0] < p[1]));
        assert_eq!(n.compartments[19].water, 0.);
    }
}
#[test]
fn lake_at_rest_and_transverse_current_after_heel() {
    let mut n = lane(3);
    for c in &mut n.compartments {
        c.water = 0.2;
    }
    n.run(1., 1. / 120.);
    for i in 0..3 {
        assert!(n.current(i).iter().all(|v| v.abs() < 1e-12));
        assert!((n.compartments[i].water - 0.2).abs() < 1e-10);
    }
    n.up = Vec3::new(0., -0.05, 1.).normalize();
    n.run(0.2, 1. / 120.);
    let speed = n.current(1)[1];
    assert!(speed > 0.01);
    assert!(n.surface(1).centroid.y > 0.);
    n.up.y *= -1.;
    n.step(1. / 120.);
    assert!(n.current(1)[1] > 0.);
    n.run(0.4, 1. / 120.);
    assert!(n.current(1)[1] < 0.);
    assert!((n.total_water() - 0.6).abs() < 1e-10);
}

#[test]
fn barrier_is_impermeable_and_pump_does_not_duplicate_water() {
    let mut n = lane(3);
    n.openings[1].open = false;
    n.compartments[0].water = 0.5;
    let mut pump = Pump::new("Помпа", 0, Port::Sea, 0.01, 100.);
    pump.on = true;
    n.power_budget_w = 200.;
    n.add_pump(pump);
    n.run(1., 1. / 120.);
    assert!(n.compartments[1].water > 0.);
    assert_eq!(n.compartments[2].water, 0.);
    assert!((n.total_water() - 0.49).abs() < 1e-10);
    let mesh = n.water_triangles();
    let mut v = 0.;
    for a in mesh.chunks_exact(3).filter(|a| a[0].uv[1] == 1.25) {
        let [p, q, r] = [0, 1, 2].map(|i| a[i].position);
        v += (q - p).cross(&(r - p)).z * (p.z + q.z + r.z) / 6.;
    }
    assert!((v - n.total_water()).abs() < 1e-9);
}

#[test]
fn legacy_recipe_uses_the_previous_solver() {
    let mut n = lane(2);
    n.flow_floor = None;
    n.compartments[0].water = 0.5;
    let json = serde_json::to_string(&n).unwrap();
    assert!(!json.contains("flow_floor"));
    let mut loaded: FloodingNetwork = serde_json::from_str(&json).unwrap();
    loaded.step(1. / 120.);
    assert!(!loaded.deck_flow.active());
    assert!(loaded.compartments[1].water > 0.);
}

#[test]
fn thin_film_accelerates_and_reverses_on_a_continuous_slope() {
    let mut n = lane(5);
    for c in &mut n.compartments {
        c.water = 0.004;
    }
    n.up = Vec3::new(0.06, 0., 1.).normalize();
    n.step(1. / 120.);
    let u = n.current(2)[0];
    assert!(u < -0.003 && u > -0.006, "Тонкая плёнка: {u}");
    n.up.x *= -1.;
    n.run(0.1, 1. / 120.);
    assert!(n.current(2)[0] > 0.);
}

#[test]
fn pressure_at_the_opening_can_drain_water_back_to_sea() {
    let mut n = lane(2);
    n.compartments[0].water = 0.4;
    let k = n.side_breach(0, 0.02, 0.08, 0.16, true).unwrap();
    n.step(1. / 120.);
    assert!(n.openings[k].moved < 0. && n.balance.discharged > 0.);
    assert!(n.balance.residual().abs() < 1e-10);
    n.openings[k].patch_factor = 0.;
    let held = n.total_water();
    n.run(1., 1. / 120.);
    assert!((n.total_water() - held).abs() < 1e-10 && n.openings[k].moved == 0.);
}

#[test]
fn equal_and_opposite_impulses_with_no_external_exchange() {
    let mut n = lane(4);
    n.compartments[1].water = 0.07;
    n.step(1. / 120.);
    let p = n.deck_flow.momentum();
    n.up = Vec3::new(0.03, 0.01, 1.).normalize();
    n.step(1. / 120.);
    let q = n.deck_flow.momentum();
    let (force, torque) = n.current_load_at(Vec3::zeros());
    assert!(force.norm() > 0.);
    assert!((force / 120. + (q.0 - p.0) * n.rho).norm() < 1e-9);
    assert!((torque / 120. + (q.1 - p.1) * n.rho).norm() < 1e-9);
}

#[test]
fn tilted_deck_supports_a_level_lake_across_open_passages() {
    let mut n = lane(3);
    n.up = Vec3::new(0.03, -0.05, 1.).normalize();
    let level = 0.4;
    for c in &mut n.compartments {
        c.water = c.length * c.breadth * (level - n.up.x * c.center().x) / n.up.z;
    }
    n.prepare_floor();
    let f = &mut n.deck_flow;
    for (t, w) in f.tiles.iter().zip(&mut f.water) {
        w.v = t.area * (level - n.up.dot(&t.center)) / n.up.z;
    }
    f.collect();
    let initial = n.total_water();
    n.run(1., 1. / 120.);
    assert!(n.deck_flow.wet());
    assert!((n.total_water() - initial).abs() < 1e-10);
    for w in &n.deck_flow.water {
        assert!(w.speed().iter().all(|v| v.abs() < 1e-10));
    }
    let top: Vec<_> = n
        .water_triangles()
        .into_iter()
        .filter(|v| v.uv[1] == 1.25)
        .collect();
    assert!(!top.is_empty());
    for v in top {
        assert!((n.up.dot(&v.position) - level).abs() < 1e-10);
    }
}
