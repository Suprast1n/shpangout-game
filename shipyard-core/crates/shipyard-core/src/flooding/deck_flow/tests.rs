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
    n.prepare_floor(1. / 120.);
    let f = &mut n.deck_flow;
    for (t, w) in f.tiles.iter().zip(&mut f.water) {
        w.v = t.area * (level - n.up.dot(&t.center)) / n.up.z;
    }
    f.collect(&n.compartments);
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

#[test]
fn post_on_boundary_splits_the_wave_and_leaves_no_water_inside() {
    let mut n = lane(4);
    n.floor_posts = Some(vec![[3.75, -0.25, 4.25, 0.25]]);
    n.compartments[0].water = 0.8;
    let mut joined = false;
    for tick in 1..=480 {
        n.step(1. / 120.);
        let f = &n.deck_flow;
        assert!(f.active() && f.handles(1));
        assert!((n.total_water() - 0.8).abs() < 1e-10);
        let mut sides = [0.; 2];
        for (t, w) in f.tiles.iter().zip(&f.water) {
            if t.solid {
                assert_eq!(w.v, 0.);
                assert_eq!(t.near, [WALL; 4]);
            } else if (t.center.x - 4.).abs() < 0.25 {
                sides[usize::from(t.center.y > 0.)] += w.v;
            }
        }
        assert!((sides[0] - sides[1]).abs() < 1e-11);
        if tick == 120 {
            assert!(sides[0] > 0.001);
        }
        joined |= f.level(2, Vec3::new(4.5, 0., 0.), n.up).unwrap() > 0.002;
    }
    assert!(joined);
    let mesh = n.water_triangles();
    for a in mesh.chunks_exact(3).filter(|a| a[0].uv[1] == 1.25) {
        let c = (a[0].position + a[1].position + a[2].position) / 3.;
        assert!(c.y.abs() >= 0.25 || (c.x - 4.).abs() >= 0.25);
    }
}

#[test]
fn narrow_post_preserves_displaced_area_and_stops_a_direct_jet() {
    let mut n = lane(1);
    n.floor_posts = Some(vec![[0.95, -0.05, 1.05, 0.05]]);
    n.prepare_floor(1. / 120.);
    let f = &mut n.deck_flow;
    let area: f64 = f.tiles.iter().filter(|t| !t.solid).map(|t| t.area).sum();
    assert!((area - 1.99).abs() < 1e-12);
    f.add(
        Port::Compartment(0),
        Vec3::new(1., 0., 0.),
        Vec3::zeros(),
        0.005,
    );
    f.collect(&n.compartments);
    assert_eq!(f.water.iter().map(|w| w.v).sum::<f64>(), 0.005);
    assert_eq!(f.level(0, Vec3::new(1., 0., 0.), n.up), Some(0.));
}

#[test]
fn gate_closes_and_reopens_without_resetting_the_wave() {
    use crate::flooding::DoorSeal;
    let mut n = lane(2);
    n.floor_posts = Some(vec![]);
    let o = &mut n.openings[0];
    o.kind = OpeningKind::Door;
    o.door_seal = Some(DoorSeal::new(false, 1, [-0.5, 0.5, 0., 2.]));
    o.open = false;
    n.compartments[0].water = 0.6;
    n.run(0.3, 1. / 120.);
    assert_eq!(n.compartments[1].water, 0.);
    let mut blocked = n.clone();
    blocked.openings[0].door_seal.as_mut().unwrap().jam_m = 0.01;
    blocked.step(1. / 120.);
    n.openings[0].open = true;
    n.step(1. / 120.);
    let moved = n.compartments[1].water;
    assert!(n.deck_flow.handles(0) && moved > 0.);
    assert!((n.openings[0].moved - moved * 120.).abs() < 1e-11);
    assert!(blocked.compartments[1].water > 0. && blocked.compartments[1].water < moved);
    assert!(!blocked.deck_flow.handles(0));
    n.openings[0].open = false;
    n.run(0.2, 1. / 120.);
    assert!(n.deck_flow.active() && !n.deck_flow.handles(0));
    assert!((n.compartments[1].water - moved).abs() < 1e-12);
    assert!(n.current(1)[0].abs() > 1e-4);
    n.openings[0].open = true;
    n.run(0.1, 1. / 120.);
    assert!(n.compartments[1].water > moved);
    assert!((n.total_water() - 0.6).abs() < 1e-10);
}

#[test]
fn legacy_floor_keeps_hydraulic_door_flow() {
    let mut n = lane(2);
    n.openings[0].kind = OpeningKind::Door;
    n.compartments[0].water = 0.6;
    let json = serde_json::to_string(&n).unwrap();
    assert!(!json.contains("floor_posts"));
    n.step(1. / 120.);
    assert!(!n.deck_flow.handles(0));
    assert!(n.compartments[1].water > 0.);
}

#[test]
fn corridor_built_from_parts_only_drains_after_water_reaches_the_stairs() {
    use crate::geometry::{Hull, Part, Stock, Tool};
    let mut hull = Hull::barge("Коридор", 10., 4., 3., 5);
    let part = |kind, a, b| Part {
        seam_rows: 0,
        gauge_mm: None,
        kind,
        a,
        b,
        material: Stock::Steel,
    };
    hull.parts = vec![
        part(Tool::Floor, [-5., -2., 1.], [5., 2., 1.]),
        part(Tool::Wall, [-2., -2., 1.], [-2., 2., 3.]),
        part(Tool::Door, [-2., -0.5, 1.], [-2., 0.5, 3.]),
        part(Tool::Wall, [-2., -0.5, 1.], [5., -0.5, 3.]),
        part(Tool::Wall, [-2., 0.5, 1.], [5., 0.5, 3.]),
        part(Tool::Stairs, [4., -0.5, 1.], [5., 0.5, 1.]),
    ];
    let mut n = FloodingNetwork::from_design(&hull, 0.).unwrap();
    assert_eq!(n.flow_floor, Some(1.));
    let door = n
        .openings
        .iter()
        .position(|o| o.kind == OpeningKind::Door)
        .unwrap();
    for c in &mut n.compartments {
        if c.base_z == 1. && c.x_start < -2. {
            c.water = c.plan_area() * 0.3;
        }
    }
    let lower = |n: &FloodingNetwork| {
        n.compartments
            .iter()
            .filter(|c| c.base_z == 0.)
            .map(|c| c.water)
            .sum::<f64>()
    };
    n.openings[door].open = false;
    n.run(1., 1. / 120.);
    assert_eq!(lower(&n), 0.);
    n.openings[door].open = true;
    let mut first = None;
    for tick in 1..=720 {
        n.step(1. / 120.);
        assert!(n.deck_flow.handles(door));
        assert!((n.total_water() - 3.6).abs() < 1e-9);
        if tick == 60 {
            assert!(lower(&n) < 1e-8);
        }
        if first.is_none() && lower(&n) >= 0.002 {
            first = Some(tick);
        }
        assert!(n
            .compartments
            .iter()
            .filter(|c| c.base_z == 1. && c.x_start >= -2. && c.y_center.abs() > 0.5)
            .all(|c| c.water == 0.));
    }
    println!(
        "Коридор, 2 л внизу через {:?} шагов, всего внизу {:.4} л",
        first,
        lower(&n) * 1000.
    );
    assert!(first.is_some() && lower(&n) > 0.02);
}

#[test]
fn jet_hits_thin_post_before_it_can_land_on_the_far_side() {
    let mut n = lane(1);
    n.floor_posts = Some(vec![[0.95, -0.15, 1.05, -0.05]]);
    n.prepare_floor(1. / 120.);
    let k = n.side_breach(0, 0.02, 1., 0., true).unwrap();
    n.openings[k].moved = 0.04;
    let jet = n.jet(&n.openings[k]).unwrap();
    assert!((jet.seconds - 0.175).abs() < 1e-6);
    assert!((jet.landing().y + 0.15).abs() < 1e-6);
    assert!(jet.landing().z > 0.8);
}

#[test]
fn step_allows_backwater_only_above_the_lip() {
    let basin = |left, right| {
        let mut n = lane(2);
        n.flow_levels.push(levels::FlowLevel { z: 0.18, posts: vec![] });
        n.compartments[0].base_z = 0.18;
        n.compartments[1].height = 2.18;
        n.openings[0].z = 1.18;
        n.compartments[0].water = left;
        n.compartments[1].water = right;
        n
    };
    let sheet = |n: &FloodingNetwork| n.water_triangles().iter().any(|v| v.uv[1] >= 18.);
    let mut n = basin(0., 0.34);
    n.run(1., 1. / 120.);
    assert_eq!(n.compartments[0].water, 0.);
    assert!(!sheet(&n));
    let mut n = basin(0., 0.8);
    n.run(0.5, 1. / 120.);
    assert!(n.compartments[0].water > 0.01);
    assert!(!sheet(&n));
    assert!((n.total_water() - 0.8).abs() < 1e-10);
    let mut n = basin(0.6, 0.);
    n.step(1. / 120.);
    assert!(sheet(&n));
    let mut n = basin(0.4, 0.76);
    n.run(0.5, 1. / 120.);
    assert!(!sheet(&n));
    assert!(n.current(0)[0].abs() < 1e-12);
}

#[test]
fn flight_survives_closed_gate_and_fallback_without_losing_water() {
    let mut n = lane(2);
    n.flow_levels.push(levels::FlowLevel { z: 0.18, posts: vec![] });
    n.falling_streams = true;
    n.floor_posts = Some(vec![]);
    n.compartments[0].base_z = 0.18;
    n.compartments[0].water = 0.6;
    n.compartments[1].height = 2.18;
    n.openings[0].kind = OpeningKind::Door;
    n.openings[0].z = 1.18;
    let dt = 1. / 120.;
    n.step(dt);
    n.openings[0].open = false;
    let flying = n.airborne_volume();
    assert!(flying > 0.);
    let mut fallback = n.clone();
    fallback.up = Vec3::new(0., 0.96, 0.28);
    fallback.step(dt);
    assert_eq!(fallback.airborne_volume(), 0.);
    assert!((fallback.total_water() - 0.6).abs() < 1e-10);
    for _ in 0..10 {
        n.step(dt);
        assert_eq!(n.airborne_volume(), flying);
        assert_eq!(n.compartments[1].water, 0.);
        assert_eq!(n.landing_force(), 0.);
        assert!(n.water_triangles().iter().any(|v| v.uv[1] >= 18.));
    }
    n.run(0.3, dt);
    assert_eq!(n.airborne_volume(), 0.);
    assert!((n.compartments[1].water - flying).abs() < 1e-10);
    assert!(!n.water_triangles().iter().any(|v| v.uv[1] >= 18.));
}

#[test]
fn submerged_lip_keeps_the_bidirectional_flux_without_a_flight() {
    let mut n = lane(2);
    n.flow_levels.push(levels::FlowLevel { z: 0.18, posts: vec![] });
    n.compartments[0].base_z = 0.18;
    n.compartments[1].height = 2.18;
    n.openings[0].z = 1.18;
    n.falling_streams = true;
    for (left, right) in [(0.8, 0.5), (0., 0.8), (0.4, 0.76)] {
        let mut trial = n.clone();
        trial.compartments[0].water = left;
        trial.compartments[1].water = right;
        let mut reference = trial.clone();
        reference.falling_streams = false;
        reference.step(1. / 120.);
        trial.step(1. / 120.);
        assert_eq!(trial.compartments[1].water, reference.compartments[1].water);
        assert_eq!(trial.airborne_volume(), 0.);
        assert_eq!(trial.landing_force(), 0.);
    }
}

#[test]
fn microscopic_front_has_volume_but_no_full_width_curtain() {
    let mut n = lane(2);
    n.flow_levels.push(levels::FlowLevel { z: 0.18, posts: vec![] });
    n.compartments[0].base_z = 0.18;
    n.compartments[0].water = 1e-6;
    n.compartments[1].height = 2.18;
    n.openings[0].z = 1.18;
    n.falling_streams = true;
    n.step(1. / 120.);
    assert!(n.airborne_volume() > 0.);
    assert!(!n.water_triangles().iter().any(|v| v.uv[1] >= 18.));
    assert!((n.total_water() - 1e-6).abs() < 1e-15);
}

fn released(open: bool) -> FloodingNetwork {
    let mut n = lane(2);
    n.ballistic_hatch = true;
    n.falling_streams = true;
    if !open {
        n.openings.clear();
    }
    let h = 1. / 120.;
    n.prepare_floor(h);
    let released = n.deck_flow.hatch_drop(
        Port::Compartment(0),
        Vec3::new(1.9, 0., 1.5),
        [0.08, 0.2],
        0.002,
        h,
        crate::GRAVITY,
        None,
    );
    assert_eq!(released, 0.002);
    n
}

#[test]
fn airborne_sum_matches_full_scan_through_release_spray_and_landing() {
    let mut n = released(true);
    n.impact_spray = true;
    let h = 1. / 120.;
    let check = |n: &FloodingNetwork| {
        let volume: f64 = n.falling_water().map(|(_, v)| v).sum();
        assert_eq!(n.airborne_volume().to_bits(), volume.to_bits());
    };
    let mut spray = false;
    let mut total = 0.002;
    check(&n);
    for tick in 0..200 {
        if matches!(tick, 5 | 40 | 68) {
            total += n.deck_flow.hatch_drop(
                Port::Compartment(0),
                Vec3::new(1.9, 0., 1.5),
                [0.08, 0.2],
                0.00137,
                h,
                crate::GRAVITY,
                None,
            );
            check(&n);
        }
        n.step(h);
        check(&n);
        spray |= n.spray_volume() > 0.;
        assert!((n.total_water() - total).abs() < 1e-12);
    }
    assert!(spray);
    assert_eq!(n.airborne_volume(), 0.);
}

#[test]
fn drifting_water_crosses_an_open_passage_but_stops_at_a_wall() {
    for open in [true, false] {
        let mut n = released(open);
        n.up = Vec3::new(-0.25, 0., 1.).normalize();
        for tick in 0..70 {
            n.step(1. / 120.);
            if !open && tick == 48 {
                let mesh = n.water_triangles();
                assert!(mesh.iter().any(|v| v.uv[1] == 20.));
                assert!(mesh.iter().all(|v| v.position.x <= 2. + 1e-10));
            }
            assert!((n.total_water() - 0.002).abs() < 1e-12);
            if !open {
                assert!(n.falling_water().all(|(p, _)| p.x <= 2.));
            }
        }
        assert_eq!(n.airborne_volume(), 0.);
        let expected = if open { 0.002 } else { 0. };
        assert!((n.compartments[1].water - expected).abs() < 1e-10);
    }
}

#[test]
fn acceleration_after_release_changes_trajectory_and_rendering_is_read_only() {
    let mut n = released(true);
    let dt = 1. / 120.;
    n.run(0.1, dt);
    assert!(n.hatch_displacement().x.abs() < 1e-12);
    n.slosh.drive(
        Vec3::new(-2., 0., 0.),
        Vec3::zeros(),
        Vec3::zeros(),
        Vec3::zeros(),
    );
    for _ in 0..24 {
        n.step(dt);
    }
    let offset = n.hatch_displacement();
    assert!((offset.x - 0.04).abs() < 1e-10);
    let before = n.deck_flow.clone();
    let mesh = n.water_triangles();
    assert_eq!(before, n.deck_flow);
    assert!(mesh
        .iter()
        .any(|v| v.uv[1] == 20. && v.normal.x.abs() > 0.2));
    assert!(mesh
        .iter()
        .all(|v| v.position.z <= 1.5 + 1e-8 && v.position.z >= 0.));
}

#[test]
fn rotating_deck_deflects_an_already_falling_stream() {
    let mut n = released(true);
    n.run(0.1, 1. / 120.);
    let pivot = Vec3::new(1.9, 0., 1.5);
    n.slosh
        .drive(Vec3::zeros(), Vec3::zeros(), Vec3::x(), pivot);
    n.step(1. / 120.);
    assert!(n.hatch_displacement().y < -0.00005);
    assert!((n.airborne_volume() - 0.002).abs() < 1e-12);
}

#[test]
fn shared_surface_has_one_level_and_normal_on_each_side_of_passage() {
    let mut n = lane(2);
    n.compartments[0].water = 0.4;
    n.compartments[1].water = 0.04;
    n.step(1. / 120.);
    let mesh = n.water_triangles();
    let mut seam = std::collections::BTreeMap::new();
    for tri in mesh.chunks_exact(3).filter(|a| a[0].uv[1] == 1.25) {
        let side = if tri.iter().any(|v| v.position.x < 2. - 1e-8) {
            1
        } else {
            2
        };
        for v in tri.iter().filter(|v| (v.position.x - 2.).abs() < 1e-8) {
            let key = (v.position.y * 1e6).round() as i64;
            let (z, normal, faces) = seam.entry(key).or_insert((v.position.z, v.normal, 0));
            assert!((*z - v.position.z).abs() < 1e-10);
            assert!((*normal - v.normal).norm() < 1e-10);
            *faces |= side;
        }
    }
    assert!(seam.len() > 2 && seam.values().all(|(_, _, faces)| *faces == 3));
}

#[test]
fn smoothing_never_moves_visible_volume_across_the_front() {
    let mut n = lane(3);
    n.compartments[0].water = 0.1;
    n.step(1. / 120.);
    let mut volume = [0.; 3];
    for tri in n.water_triangles().chunks_exact(3).filter(|a| a[0].uv[1] == 1.25) {
        let [p, q, r] = [0, 1, 2].map(|i| tri[i].position);
        let zone = ((p.x + q.x + r.x) / 6.).floor() as usize;
        assert!(p.z >= 0. && q.z >= 0. && r.z >= 0.);
        volume[zone] += (q - p).cross(&(r - p)).z * (p.z + q.z + r.z) / 6.;
    }
    assert!(volume[1] > 0. && volume[2] == 0.);
    for (v, c) in volume.iter().zip(&n.compartments) {
        assert!((v - c.water).abs() < 1e-10);
    }
}

#[test]
fn secondary_drops_can_clear_an_edge_but_cannot_cross_a_wall() {
    for open in [true, false] {
        let mut n = released(open);
        n.impact_spray = true;
        let mut peak: f64 = 0.;
        let mut passed = false;
        for _ in 0..160 {
            n.step(1. / 120.);
            assert!((n.total_water() - 0.002).abs() < 1e-12);
            peak = peak.max(n.spray_volume());
            if n.spray_volume() > 0. {
                passed |= n.falling_water().any(|(p, _)| p.x > 2. && p.z > 0.01);
                if !open {
                    assert!(n.falling_water().all(|(p, _)| p.x <= 2.));
                }
            }
        }
        assert_eq!(passed, open);
        assert!((peak - 0.002 * 0.12).abs() < 1e-12);
        assert_eq!(n.airborne_volume(), 0.);
        if !open {
            assert_eq!(n.compartments[1].water, 0.);
        }
    }
}

#[test]
fn sync_tracks_redistribution_at_constant_volume_and_graph_only_pumping() {
    let mut n = lane(2);
    let dt = 1. / 120.;
    n.prepare_floor(dt);
    let port = Port::Compartment(0);
    let left = Vec3::new(0., -0.5, 0.);
    let right = Vec3::new(2., 0.5, 0.);
    let v = 0.01;
    n.compartments[0].water = v;
    n.deck_flow.add(port, left, Vec3::x(), v);
    n.sync_floor(dt);
    let initial = n.deck_flow.patch(0).unwrap().centroid;
    assert!(initial.x < 0.32);
    assert_eq!(n.deck_flow.current(0), Some([1., 0.]));

    // Одинаковый объём с противоположным импульсом на другом конце.
    n.deck_flow.remove(port, left, v, true);
    n.deck_flow.add(port, right, -Vec3::x(), v);
    n.sync_floor(dt);
    let p = n.deck_flow.patch(0).unwrap();
    assert_eq!(p.volume, v);
    assert!((initial.x + p.centroid.x - 2.).abs() < 1e-12);
    assert_eq!(n.deck_flow.current(0), Some([-1., 0.]));

    // Откачка только через граф сохраняет скорость остатка.
    n.compartments[0].water = v * 0.5;
    n.sync_floor(dt);
    assert_eq!(n.deck_flow.patch(0).unwrap().volume, v * 0.5);
    assert_eq!(n.deck_flow.current(0), Some([-1., 0.]));
    let unchanged = n.deck_flow.clone();
    n.sync_floor(dt);
    assert_eq!(n.deck_flow, unchanged);
    n.compartments[0].water = 0.;
    n.sync_floor(dt);
    assert!(!n.deck_flow.wet());
}

#[test]
fn sync_rechecks_local_overflow_after_concentrating_or_lowering_the_ceiling() {
    for concentrate in [true, false] {
        let mut n = lane(2);
        let dt = 1. / 120.;
        n.compartments[0].water = 0.5;
        n.prepare_floor(dt);
        n.sync_floor(dt);
        let volume = n.deck_flow.patch(0).unwrap().volume;
        n.compartments[0].water = volume;
        if concentrate {
            let f = &mut n.deck_flow;
            let cells = f.patch(0).unwrap().range();
            for k in cells {
                f.remove(Port::Compartment(0), f.tiles[k].center, f.water[k].v, true);
            }
            f.add(Port::Compartment(0), Vec3::zeros(), Vec3::zeros(), volume);
        } else {
            n.compartments[0].height = 0.1;
        }
        n.sync_floor(dt);
        assert!(n.deck_flow.stopped);
        assert_eq!(n.total_water(), volume);
    }
}

#[test]
fn reflected_jump_has_no_mass_flux_and_returns_momentum_only_once() {
    let dt = 1. / 120.;
    let h = 0.4;
    let speed = (0.75 * crate::GRAVITY * h).sqrt();
    for sign in [-1., 1.] {
        let mut n = lane(3);
        n.floor_reflection = true;
        for c in &mut n.compartments {
            c.water = h * c.plan_area();
        }
        n.prepare_floor(dt);
        for w in &mut n.deck_flow.water {
            w.p[0] = sign * speed * w.v;
        }
        let p = n.deck_flow.momentum();
        n.step(dt);
        let q = n.deck_flow.momentum();
        let (f, m) = n.current_load_at(Vec3::zeros());
        let [hit, step, relief] = n.wall_loads_n();
        // По скачку h* = 2h, ширина торца 1 м.
        let expected = 1.5 * n.rho * crate::GRAVITY * h * h;
        assert!((hit - expected).abs() < 1e-8);
        assert!(relief > 0. && step == 0.);
        assert!(sign * f.x > 0.);
        assert!((f * dt + (q.0 - p.0) * n.rho).norm() < 1e-9);
        assert!((m * dt + (q.1 - p.1) * n.rho).norm() < 1e-9);
        assert!((n.total_water() - 6. * h).abs() < 1e-12);
        assert!(n.current(1)[1].abs() < 1e-12);
    }
}

#[test]
fn incoming_lower_layer_reflects_while_upper_layer_falls() {
    let dt = 1. / 120.;
    for upper in [0, 1] {
        let lower = 1 - upper;
        let mut n = lane(2);
        n.floor_reflection = true;
        n.falling_streams = true;
        n.flow_levels.push(levels::FlowLevel { z: 0.18, posts: vec![] });
        n.compartments[upper].base_z = 0.18;
        n.compartments[lower].height = 2.18;
        n.openings[0].z = 1.18;
        n.compartments[upper].water = 0.2;
        n.compartments[lower].water = 0.1;
        n.prepare_floor(dt);
        for (t, w) in n.deck_flow.tiles.iter().zip(&mut n.deck_flow.water) {
            if t.owner == lower {
                w.p[0] = if upper == 0 { -0.3 } else { 0.3 } * w.v;
            }
        }
        // Обратный начальный профиль. Нижний слой уходит от ступени
        // к торцу канала, за ним продолжает поступать вода сверху.
        let mut out = n.clone();
        for w in &mut out.deck_flow.water {
            w.p[0] *= -1.;
        }
        out.step(dt);
        let [end, riser, relief] = out.wall_loads_n();
        assert!(end > 0. && riser == 0. && relief == 0.);
        assert!(out.airborne_volume() > 0.);
        assert!((out.total_water() - 0.3).abs() < 1e-12);

        n.step(dt);
        assert!(n.wall_loads_n()[1] > 0.);
        assert!(n.airborne_volume() > 0.);
        assert!((n.compartments[lower].water - 0.1).abs() < 1e-12);
        assert!((n.total_water() - 0.3).abs() < 1e-12);
        let mut landed = false;
        for _ in 0..120 {
            n.step(dt);
            landed |= n.landing_force() > 0.;
            assert!((n.total_water() - 0.3).abs() < 1e-10);
        }
        assert!(landed && n.compartments[lower].water > 0.1);
    }
}

#[test]
fn submerged_riser_uses_open_flux_and_a_flat_lake_has_no_wall_load() {
    let mut n = lane(2);
    n.floor_reflection = true;
    n.flow_levels.push(levels::FlowLevel { z: 0.18, posts: vec![] });
    n.compartments[0].base_z = 0.18;
    n.compartments[1].height = 2.18;
    n.openings[0].z = 1.18;
    n.compartments[0].water = 0.4;
    n.compartments[1].water = 0.76;
    n.run(0.1, 1. / 120.);
    assert!(n.wall_loads_n().iter().all(|v| v.abs() < 1e-9));
    for w in &mut n.deck_flow.water {
        w.p[0] = -0.2 * w.v;
    }
    n.step(1. / 120.);
    assert!(n.compartments[0].water > 0.4);
    assert_eq!(n.wall_loads_n()[1], 0.);
}

#[test]
fn head_on_front_gives_no_net_kick_and_keeps_all_water() {
    let mut n = lane(2);
    n.floor_reflection = true;
    n.floor_meeting = true;
    let dt = 1. / 120.;
    for c in &mut n.compartments {
        c.water = 0.4 * c.plan_area();
    }
    n.prepare_floor(dt);
    for (t, w) in n.deck_flow.tiles.iter().zip(&mut n.deck_flow.water) {
        let speed = (0.75 * crate::GRAVITY * 0.4).sqrt();
        w.p[0] = if t.owner == 0 { speed } else { -speed } * w.v;
    }
    for tick in 0..120 {
        n.step(dt);
        if tick == 0 {
            let [rise, x, _, _] = n.meeting_peak();
            assert!((rise - 0.4).abs() < 1e-11 && (x - 2.).abs() < 1e-10);
        }
        let (f, m) = n.current_load_at(Vec3::zeros());
        assert!(f.norm() < 1e-7 && m.norm() < 1e-7);
        assert!((n.total_water() - 1.6).abs() < 1e-10);
        assert!((n.compartments[0].water - 0.8).abs() < 1e-10);
    }
}

#[test]
fn wet_half_has_its_own_inertia_and_does_not_jump_when_roll_stops() {
    let mut n = lane(1);
    n.compartments[0].breadth = 3.;
    n.compartments[0].water = 1.5;
    n.prepare_floor(1. / 120.);
    for (t, w) in n.deck_flow.tiles.iter().zip(&mut n.deck_flow.water) {
        let span = (t.center.y + 0.5 * t.size[1]).clamp(0., t.size[1]);
        w.v = 0.5 * span * t.size[0];
    }
    n.deck_flow.collect(&n.compartments);
    let pivot = Vec3::new(1., 0.75, 0.25);
    let m = 1.5 * n.rho;
    let inertia = n.floor_inertia_at(0, pivot).unwrap();
    assert!((inertia.x - m * (2.25 + 0.25) / 12.).abs() < 1e-8);
    assert!((inertia.y - m * (4. + 0.25) / 12.).abs() < 1e-8);
    let sides = n.water_by_side();
    assert!(sides[0] < 1e-12 && (sides[1] - 1.5).abs() < 1e-12);
    n.up = Vec3::new(0., 0.2, 1.).normalize();
    assert_eq!(n.water_by_side(), sides);
    assert!(n.floor_inertia_at(1, pivot).is_none());
}

#[test]
fn dynamic_linear_surface_reaches_walls_without_center_spikes() {
    let mut n = lane(1);
    n.compartments[0].water = 0.8;
    n.prepare_floor(1. / 120.);
    for (t, w) in n.deck_flow.tiles.iter().zip(&mut n.deck_flow.water) {
        w.v = t.area * (0.4 + 0.12 * t.center.y);
    }
    n.deck_flow.collect(&n.compartments);
    let mesh = n.water_triangles();
    let mut count = 0;
    for v in mesh.iter().filter(|v| v.uv[1] == 1.25) {
        assert!((v.position.z - 0.4 - 0.12 * v.position.y).abs() < 1e-10);
        count += 1;
    }
    assert!(count > 0);
}

#[test]
fn tilted_bulkhead_with_a_submerged_port_keeps_still_water_at_rest() {
    let mut n = lane(2);
    n.local_heads = true;
    n.up = Vec3::new(0.03, -0.05, 1.).normalize();
    let o = &mut n.openings[0];
    o.kind = OpeningKind::Door;
    o.area = 0.02;
    o.z = 0.2;
    o.span = 0.1;
    o.xy = Some([2., 0.1]);
    let level = 0.5;
    for c in &mut n.compartments {
        c.water = c.plan_area() * (level - n.up.x * c.center().x) / n.up.z;
    }
    n.prepare_floor(1. / 120.);
    let f = &mut n.deck_flow;
    for (t, w) in f.tiles.iter().zip(&mut f.water) {
        w.v = t.area * (level - n.up.dot(&t.center)) / n.up.z;
    }
    f.collect(&n.compartments);
    let initial = n.water_by_side();
    for _ in 0..240 {
        n.step(1. / 120.);
        let [q, _, left, right] = n.opening_sample(0).unwrap();
        assert!((left - right).abs() < 1e-12 && q == 0.);
    }
    assert!(n
        .water_by_side()
        .iter()
        .zip(initial)
        .all(|(a, b)| (a - b).abs() < 1e-10));
}

#[test]
fn bulkhead_port_uses_local_water_and_stays_dry_above_the_crest() {
    let mut n = lane(2);
    n.local_heads = true;
    n.compartments[0].water = 0.4;
    let o = &mut n.openings[0];
    o.kind = OpeningKind::Door;
    o.area = 0.02;
    o.z = 0.4;
    o.span = 0.1;
    n.step(1. / 120.);
    assert_eq!(n.openings[0].moved, 0.);
    n.openings[0].z = 0.1;
    n.step(1. / 120.);
    let q = n.openings[0].moved;
    assert!(q > 0. && (n.compartments[1].water - q / 120.).abs() < 1e-12);
    n.openings[0].open = false;
    n.run(1., 1. / 120.);
    assert_eq!(n.openings[0].moved, 0.);
    assert!((n.compartments[1].water - q / 120.).abs() < 1e-12);
    assert!((n.total_water() - 0.4).abs() < 1e-12);
}

#[test]
fn handover_keeps_both_momenta_and_reacts_only_once() {
    let mut n = lane(1);
    n.large_angles = true;
    n.inertial = true;
    n.compartments[0].water = 1.2;
    n.step(1. / 120.);
    for (k, w) in n.deck_flow.water.iter_mut().enumerate() {
        w.p = [w.v * 0.1, w.v * (0.2 + k as f64 * 0.02)];
    }
    n.deck_flow.collect(&n.compartments);
    let (p, l) = n.deck_flow.momentum();
    let dt = 1. / 120.;
    n.up = Vec3::y();
    n.step(dt);
    let (first, spin) = n.turning_momentum(0).unwrap();
    assert!((p * n.rho - first).norm() < 1e-9);
    assert!((l * n.rho - spin).norm() < 1e-9);
    assert_eq!(
        n.current_load_at(Vec3::zeros()),
        (Vec3::zeros(), Vec3::zeros())
    );
    let mut sum = (Vec3::zeros(), Vec3::zeros());
    for _ in 0..240 {
        n.step(dt);
        let (f, t) = n.current_load_at(Vec3::zeros());
        sum.0 += f * dt;
        sum.1 += t * dt;
        let (a, b) = n.turning_momentum(0).unwrap();
        assert!((sum.0 + a - first).norm() < 1e-7);
        assert!((sum.1 + b - spin).norm() < 1e-7);
    }
    assert!((n.total_water() - 1.2).abs() < 1e-10);
}

#[test]
fn shell_sweep_raises_the_local_column_then_water_spreads_without_a_source() {
    let mut n = lane(2);
    for c in &mut n.compartments {
        c.water = 0.4;
    }
    let dt = 1. / 120.;
    n.step(dt);
    let at = Vec3::new(0.35, 0., 0.);
    let original = n.floor_depth_at(0, at.x, at.y).unwrap();
    n.displace_shell([(at, Vec3::z() * 0.06, 0.001)].into_iter());
    n.step(dt);
    let raised = n.floor_depth_at(0, at.x, at.y).unwrap();
    assert!(raised > original);
    assert!((n.shell_storage().0 - 0.001).abs() < 1e-10);
    for _ in 0..360 {
        n.step(dt);
    }
    assert!(n.compartments[1].water > 0.4);
    assert!((n.total_water() - 0.8).abs() < 1e-10);
    assert!(n.deck_flow.active());
}
