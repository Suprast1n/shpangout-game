use super::*;
use crate::flooding::{Compartment, Contact, DoorSeal, Opening};
use crate::geometry::{Hull, Part, Stock, Tool};
use crate::simulation::Order;

fn setup(pitch: f64) -> FloodingNetwork {
    let mut n = FloodingNetwork::new(0.);
    n.spatial = true;
    for (x, v) in [(-2., 19.2), (0., 0.)] {
        n.add_compartment(
            Compartment::new("Трюм", 2., 4., 0., 3.)
                .at_x(x)
                .with_water(v),
        );
    }
    let mut door = Opening::new(
        "Клинкет",
        Port::Compartment(0),
        Port::Compartment(1),
        1.8,
        1.,
        OpeningKind::Door,
    )
    .closed();
    door.xy = Some([0., 0.]);
    door.span = 1.8;
    door.door_seal = Some(DoorSeal::new(false, 1, [-0.5, 0.5, 0.1, 1.9]));
    n.add_opening(door);
    let mut slot = Opening::new(
        "Шов",
        Port::Compartment(0),
        Port::Compartment(1),
        0.032,
        0.004,
        OpeningKind::BulkheadRupture,
    )
    .closed();
    slot.xy = Some([0., 0.]);
    slot.span = 0.008;
    slot.patch_factor = 0.;
    n.add_opening(slot);
    n.panels
        .push(SteelPanel::new(1, Some(0), 0, 2.4, pitch, 0.004));
    n.validate().unwrap();
    n
}

#[test]
fn pressure_is_signed_and_recovers_without_yielding() {
    let mut n = setup(0.6);
    let dt = 1. / 120.;
    n.step(dt);
    let p = n.panels[0].pressure_pa;
    assert!((p - n.rho * GRAVITY * 1.2).abs() < 1e-8);
    let w = n.panels[0].bow_m;
    assert!(w > 0. && n.panels[0].set_m == 0.);
    n.compartments[1].water = 19.2;
    n.step(dt);
    assert_eq!(n.panels[0].bow_m, 0.);
    n.compartments[0].water = 0.;
    n.step(dt);
    assert!((n.panels[0].bow_m + w).abs() < 1e-12);
    assert!(n.openings.iter().all(|o| o.moved == 0.));
}

#[test]
fn overload_leaves_distinct_door_and_seam_flows_with_reverse_and_no_lost_water() {
    let mut n = setup(1.);
    let dt = 1. / 120.;
    let mut door_only = false;
    let mut total = 0.;
    for _ in 0..1200 {
        n.step(dt);
        let (door, seam) = (n.openings[0].moved, n.openings[1].moved);
        door_only |= door > 0. && seam == 0.;
        total += (door + seam) * dt;
        assert!((total - n.compartments[1].water).abs() < 1e-10);
        assert!(n.balance.residual().abs() < 1e-10);
    }
    assert!(door_only && n.openings.iter().all(|o| o.moved > 0.));
    let residual = n.panels[0].set_m;
    let leak = n.openings[1].effective_area();
    assert!(residual > 0.006 && leak > 0.);
    n.compartments[0].water = 8.;
    n.compartments[1].water = 8.;
    n.step(dt);
    assert!((n.panels[0].bow_m - residual).abs() < 1e-10);
    assert!(n.openings.iter().all(|o| o.moved == 0.));
    for k in 0..2 {
        assert!(!n.set_opening_open(if k == 0 { "Клинкет" } else { "Шов" }, k == 0));
        Order::SetOpening {
            index: k,
            open: k == 0,
        }
        .apply(&mut n);
    }
    assert!(!n.openings[0].open && n.openings[1].open);
    n.compartments[0].water = 0.;
    n.step(dt);
    assert!(n.openings.iter().all(|o| o.moved < 0.));
    assert!(n.openings[1].effective_area() >= leak);
}

#[test]
fn short_hit_flexes_only_the_loaded_wall_and_does_not_add_body_force() {
    let mut n = setup(1.);
    n.compartments[0].water = 0.;
    n.contacts.push(Contact {
        room: 0,
        face: 1,
        point: Vec3::new(0., 0., 1.2),
        area: 1.,
        impulse: 96.,
        pressure: 9600.,
    });
    n.advance_panels(0.01);
    assert!((n.panels[0].contact_pa - 1000.).abs() < 1e-9);
    assert!(n.panels[0].bow_m > 0. && n.panels[0].set_m == 0.);
    assert_eq!(
        n.current_load_at(Vec3::zeros()),
        (Vec3::zeros(), Vec3::zeros())
    );
    n.contacts[0].face = 0;
    n.advance_panels(0.01);
    assert_eq!(n.panels[0].bow_m, 0.);
}

#[test]
fn split_door_keeps_obstruction_and_does_not_apply_legacy_jam() {
    let mut n = setup(0.6);
    n.openings[0].component_id = Some(7);
    n.openings[0].door_seal.as_mut().unwrap().obstruction_m = 0.06;
    let mut other = n.openings[0].clone();
    other.door_seal.as_mut().unwrap().obstruction_m = 0.;
    n.add_opening(other);
    n.compartments[0].water = 24.;
    n.step(1. / 120.);
    assert_eq!(n.openings[2].door_seal.unwrap().jam_m, 0.);
    n.panels[0].pitch_m = 1.;
    n.run(1., 1. / 120.);
    let first = n.openings[0].door_seal.unwrap();
    let second = n.openings[2].door_seal.unwrap();
    assert!(first.jam_m > 0. && first.jam_m == second.jam_m);
    assert_eq!(first.gap_m(), 0.06);
}

#[test]
fn rejects_broken_links_and_illegal_dimensions() {
    for k in 0..6 {
        let mut n = setup(1.);
        match k {
            0 => n.panels[0].door = Some(3),
            1 => n.panels[0].axis = 2,
            2 => n.panels[0].gauge_m = 0.,
            3 => n.panels[0].seam = 0,
            4 => n.panels.push(n.panels[0].clone()),
            _ => n.openings[0].door_seal.as_mut().unwrap().cabin = true,
        }
        assert!(n.validate().is_err());
    }
}

#[test]
fn design_compiler_links_steel_wall_and_door_without_cutting_a_dry_path() {
    let mut hull = Hull::barge("Корпус", 10., 4., 3., 5);
    hull.parts = vec![
        Part {
            seam_rows: 0,
            gauge_mm: None,
            kind: Tool::Wall,
            a: [0., -2., 0.],
            b: [0., 2., 3.],
            material: Stock::Steel,
        },
        Part {
            seam_rows: 0,
            gauge_mm: None,
            kind: Tool::Door,
            a: [0., -0.5, 0.1],
            b: [0., 0.5, 2.],
            material: Stock::Steel,
        },
    ];
    let n = FloodingNetwork::from_design(&hull, 0.).unwrap();
    let panel = n.panels.iter().find(|p| p.door.is_some()).unwrap();
    assert_eq!(panel.gauge_m, 0.004);
    assert_eq!(n.openings[panel.door.unwrap()].kind, OpeningKind::Door);
    assert!(n
        .panels
        .iter()
        .all(|p| n.opening_sample(p.seam).unwrap()[1] == 0.));
    hull.parts[0].material = Stock::Wood;
    assert!(FloodingNetwork::from_design(&hull, 0.)
        .unwrap()
        .panels
        .is_empty());
}

#[test]
fn fatigue_uses_the_same_seam_for_both_directions_without_duplicating_volume() {
    use crate::flooding::Weld;
    let mut n = setup(0.6);
    let mut weld = Weld::new(0.004);
    weld.half_m = 0.025;
    n.panels[0].weld = Some(weld);
    n.validate().unwrap();
    let dt = 1. / 120.;
    for sign in [1., -1.] {
        n.compartments[0].water = if sign > 0. { 19.2 } else { 0. };
        n.compartments[1].water = 19.2 - n.compartments[0].water;
        n.step(dt);
        let p = &n.panels[0];
        let o = &n.openings[p.seam];
        assert_eq!(p.set_m, 0.);
        assert!(o.moved * sign > 0.);
        assert!((o.effective_area() - p.weld.as_ref().unwrap().area_m2(p.stress_pa)).abs() < 1e-14);
        assert!((n.total_water() - 19.2).abs() < 1e-12);
        assert!(n.balance.residual().abs() < 1e-12);
    }
}

#[test]
fn old_panel_has_no_weld_state_and_a_new_one_hashes_unfinished_cycles() {
    use crate::flooding::Weld;
    let mut n = setup(0.6);
    let old = serde_json::to_string(&n).unwrap();
    assert!(!old.contains("weld"));
    let mut w = Weld::new(0.0001);
    let mut hashes = Vec::new();
    for s in [0., 100e6, 50e6] {
        w.observe(s, 0.004, 4.);
        n.panels[0].weld = Some(w.clone());
        let mut data = Vec::new();
        n.hash_panels(|v| data.push(v));
        assert!(!hashes.contains(&data));
        hashes.push(data);
    }
    n.panels[0].weld = Some(Weld::new(0.005));
    assert!(n.validate().is_err());
}

fn work(patch: bool, install: bool) -> Order {
    Order::PanelWork {
        index: 0,
        patch,
        install,
    }
}

#[test]
fn compression_shore_lifts_off_and_breaks_without_buffering_the_overload() {
    let mut n = setup(0.6);
    let dt = 1. / 120.;
    n.step(dt);
    let bare = n.panels[0].stress_pa;
    work(false, true).apply(&mut n).unwrap();
    n.step(dt);
    let p = &n.panels[0];
    assert!(p.stress_pa < bare && p.stress_pa > 0.);
    let force = p.shore_force_n(&n.openings[p.seam]);
    assert!(force > 0. && force < SteelPanel::SHORE_LIMIT);
    assert!((force / SteelPanel::SHORE_STIFFNESS - p.bow_m).abs() < 1e-14);

    n.compartments[0].water = 0.;
    n.compartments[1].water = 19.2;
    n.step(dt);
    assert_eq!(n.panels[0].shore, Some(true));
    assert_eq!(n.panels[0].stress_pa, -bare);
    assert_eq!(n.panels[0].reaction_pa, 0.);
    n.compartments[1].water = 0.;
    n.compartments[0].water = 19.2;
    n.panels[0].pitch_m = 1.5;
    let mut control = n.clone();
    work(false, false).apply(&mut control).unwrap();
    control.step(dt);
    n.step(dt);
    assert_eq!(n.panels[0], control.panels[0]);
    assert!(n.history.iter().any(|e| e.1.contains("Срыв распорки")));
}

#[test]
fn clamped_seam_holds_water_but_keeps_fatigue_and_reopens_under_reversed_head() {
    let dt = 1. / 120.;
    let mut n = setup(0.6);
    assert!(n.check_work(0, true, true).is_err());
    let mut w = crate::flooding::Weld::new(0.004);
    w.half_m = 0.01;
    n.panels[0].weld = Some(w);
    n.step(dt);
    assert!(n.openings[1].moved > 0.);
    let wet = n.compartments[1].water;
    work(true, true).apply(&mut n).unwrap();
    n.step(dt);
    assert_eq!(n.compartments[1].water, wet);
    assert_eq!(n.openings[1].effective_area(), 0.);
    assert_eq!(n.openings[1].moved, 0.);
    assert!(n.panels[0].torn());
    assert!(
        n.panels[0]
            .weld
            .as_ref()
            .unwrap()
            .area_m2(n.panels[0].stress_pa)
            > 0.
    );
    for i in 0..4 {
        n.compartments[i % 2].water = wet;
        n.compartments[1 - i % 2].water = 19.2 - wet;
        n.step(dt);
        assert!(n.panels[0].patched);
        assert_eq!(n.openings[1].moved, 0.);
    }
    assert!(n.panels[0].weld.as_ref().unwrap().half_m > 0.01);
    let mut copy: FloodingNetwork =
        serde_json::from_str(&serde_json::to_string(&n).unwrap()).unwrap();
    copy.validate().unwrap();
    assert!(copy.panels[0].patched);
    copy.compartments[0].water = wet;
    copy.compartments[1].water = 19.2 - wet;
    work(true, false).apply(&mut copy).unwrap();
    copy.step(dt);
    assert!(copy.openings[1].moved < 0.);
    assert!((copy.total_water() - 19.2).abs() < 1e-12);
}

#[test]
fn local_head_can_strip_patch_in_either_direction_and_restore_flow_immediately() {
    for source in 0..2 {
        let mut n = setup(0.6);
        n.panels[0].peak_set_m = 0.009;
        n.compartments[source].water = 23.99;
        n.compartments[1 - source].water = 0.;
        work(true, true).apply(&mut n).unwrap();
        n.step(1. / 120.);
        assert!(!n.panels[0].patched);
        assert!(n.openings[1].moved.abs() > 0.);
        assert!(n.history.iter().any(|e| e.1.contains("сорвало пластырь")));
        assert!((n.total_water() - 23.99).abs() < 1e-12);
    }
}

#[test]
fn riveted_opening_moves_water_both_ways_and_patch_does_not_replace_pins() {
    let mut n = setup(0.6);
    let mut row = crate::flooding::SeamRivets::new(1);
    assert_eq!(row.advance(1e8, 4., 0.004, 0.1), 20);
    n.panels[0].rivets = Some(row);
    let dt = 1. / 120.;
    n.step(dt);
    assert!(n.openings[1].open && n.openings[1].moved > 0.);
    assert!((n.compartments[1].water - n.openings[1].moved * dt).abs() < 1e-10);
    n.panel_work(0, true, true);
    let held = n.compartments[1].water;
    n.step(dt);
    assert_eq!(n.compartments[1].water, held);
    assert!(n.panels[0].torn() && !n.openings[1].open);
    n.panel_work(0, true, false);
    // Меняем запасы местами, сохраняя уже перетёкшую часть.
    let (a, b) = n.compartments.split_at_mut(1);
    std::mem::swap(&mut a[0].water, &mut b[0].water);
    n.step(dt);
    assert!(n.openings[1].moved < 0.);
    assert!((n.total_water() - 19.2).abs() < 1e-10);
}

#[test]
fn weld_and_rivets_cannot_open_the_same_seam_twice() {
    let mut n = setup(0.6);
    n.panels[0].rivets = Some(crate::flooding::SeamRivets::new(1));
    n.validate().unwrap();
    n.panels[0].weld = Some(crate::flooding::Weld::new(0.0001));
    assert!(n.validate().is_err());
    n.panels[0].weld = None;
    for rows in [0, 3] {
        n.panels[0].rivets = Some(crate::flooding::SeamRivets::new(rows));
        assert!(n.validate().is_err());
    }
}

#[test]
fn broken_columns_draw_only_their_own_flow_and_follow_the_receiver() {
    let mut n = setup(0.6);
    let mut r = crate::flooding::SeamRivets::new(1);
    let step = 1. / 120.;
    assert_eq!(r.advance(225000., 0.6, 0.04, 0.012), 1);
    n.openings[1].area = 0.6 * 0.008;
    n.panels[0].gauge_m = 0.04;
    n.panels[0].rivets = Some(r);
    for sign in [1., -1.] {
        n.step(step);
        let mut jets = vec![];
        n.visit_streams(|slot, jet| {
            if slot.kind == OpeningKind::BulkheadRupture {
                jets.push(jet.unwrap());
                assert!((slot.slit_length - 0.2).abs() < 1e-10);
            }
        });
        assert_eq!(jets.len(), 1);
        let j = jets[0];
        assert!(j.lip.y.abs() < 1e-10 && j.velocity.x * sign > 0.);
        assert!((j.flow - n.openings[1].moved).abs() < 1e-12);
        assert!(j.landing().z >= -1e-6 && j.landing().z < j.lip.z);
        let (a, b) = n.compartments.split_at_mut(1);
        std::mem::swap(&mut a[0].water, &mut b[0].water);
    }
    n.panel_work(0, true, true);
    n.step(step);
    n.visit_streams(|o, _| assert_ne!(o.kind, OpeningKind::BulkheadRupture));
}

#[test]
fn fitted_seam_follows_both_slopes_and_does_not_duplicate_discharge() {
    use crate::geometry::Point2D;
    let mut h = Hull::barge("Скулы", 4., 4., 3., 3);
    h.fit_walls = true;
    for frame in &mut h.frames {
        frame.section = vec![
            Point2D::new(-2., 1.),
            Point2D::new(0., 0.),
            Point2D::new(2., 1.),
            Point2D::new(2., 3.),
            Point2D::new(-2., 3.),
        ];
    }
    let mut n = setup(0.6);
    let mut r = crate::flooding::SeamRivets::new(1);
    assert_eq!(r.advance(1e8, 4., 0.04, 0.1), 20);
    n.panels[0].gauge_m = 0.04;
    n.panels[0].rivets = Some(r);
    n.step(1. / 120.);
    let mut sum = 0.;
    let mut count = 0;
    n.indexed_streams(None, Some(&h), |i, slot, jet| {
        if i != 1 {
            return;
        }
        let j = jet.unwrap();
        count += 1;
        sum += j.flow;
        let floor = 0.5 * j.lip.y.abs();
        assert!((j.lip.z - 0.5 * slot.span - floor).abs() < 1e-10);
        assert!((j.landing().z - floor).abs() < 1e-6);
    });
    assert_eq!(count, 20);
    assert!((sum - n.openings[1].moved).abs() < 1e-12);
    n.compartments[1].water = 16.;
    n.step(1. / 120.);
    assert!(n.openings[1].moved > 0.);
    n.indexed_streams(None, Some(&h), |i, _, jet| {
        if i == 1 {
            assert!(jet.is_none());
        }
    });
}
