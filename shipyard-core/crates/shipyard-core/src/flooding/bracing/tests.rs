use super::*;
use crate::geometry::{Stock, Tool, Workbench};

fn post(id: u32, y: i32, t: u16) -> Block {
    Block {
        id,
        kind: Component::Webframe,
        material: Stock::Steel,
        at: [-6, y - 8, 0],
        size: [12, 16, 300],
        axes: [3, 1, 2],
        gauge_mm: t,
        tip: [0; 2],
        door_gap_mm: 0,
        colors: std::array::from_fn(|_| "83949f".into()),
        glow: [false; 6],
        name: "Стойка".into(),
        active: true,
        limit: 90.,
        coal_pct: None,
        decor_profile: None,
        drive: None,
    }
}

fn wall(blocks: Vec<Block>) -> FloodingNetwork {
    let mut hull = Hull::barge("Стойки", 10., 4., 3., 5);
    hull.parts.push(Part {
        kind: Tool::Wall,
        material: Stock::Steel,
        a: [0., -2., 0.],
        b: [0., 2., 3.],
        seam_rows: 0,
        gauge_mm: Some(4.),
    });
    hull.workbench = Some(Workbench {
        blocks,
        bounds: [1200, 600, 400],
        step_cm: 1,
        links: vec![],
        spans: vec![],
    });
    FloodingNetwork::from_design(&hull, 0.).unwrap()
}

fn press(n: &mut FloodingNetwork, pressure: f64) {
    for p in &mut n.panels {
        p.pressure_pa = pressure;
        p.support_m = 0.;
    }
    n.bracing
        .resolve(&mut n.panels, &n.openings, n.time, &mut n.history);
}

#[test]
fn loss_widens_two_bays_and_transfers_to_neighbours_without_moving_water() {
    let mut n = wall(vec![post(1, -100, 8), post(2, 0, 2), post(3, 100, 8)]);
    let count = (n.openings.len(), n.compartments.len());
    press(&mut n, 2000.);
    for m in &n.bracing.members {
        assert!((m.force_n - 6000.).abs() < 1e-8);
    }
    let before = n.panels.iter().map(|p| p.support_m).fold(0., f64::max);
    assert!(before > 0.);
    press(&mut n, 4000.);
    assert_eq!(n.history.len(), 1);
    let b = &n.bracing.members;
    assert!(b[1].failed_at.is_some());
    assert_eq!(b[1].force_n, 0.);
    for i in [0, 2] {
        assert!((b[i].force_n - 18000.).abs() < 1e-8);
    }
    assert_eq!((n.openings.len(), n.compartments.len()), count);
    assert_eq!(n.total_water(), 0.);
    assert!(n.panels.iter().any(|p| p.pitch_m == 2.));
    assert!(n.panels.iter().any(|p| p.pitch_m == 1.));
    press(&mut n, -4000.);
    assert_eq!(n.history.len(), 1);
    assert!((n.bracing.members[0].force_n + 18000.).abs() < 1e-8);
    assert!(n.panels.iter().all(|p| p.support_m <= 0.));
}

#[test]
fn cascade_is_independent_of_insertion_order_and_irreversible() {
    let mut a = vec![post(1, -100, 4), post(2, 0, 2), post(3, 100, 4)];
    let mut n = wall(a.clone());
    a.reverse();
    let mut reversed = wall(a);
    for f in [&mut n, &mut reversed] {
        press(f, 5000.);
        // 15 кН до первого отказа, затем по 22,5 кН при пределе около 20 кН.
        for b in &f.bracing.members {
            assert!(b.failed_at.is_some());
            let expected = if b.id == 2 { 15000. } else { 22500. };
            assert!((b.failure_force_n - expected).abs() < 1e-8);
        }
        assert!(f.panels.iter().all(|p| p.pitch_m == 3.));
        assert_eq!(f.history.len(), 3);
        let mut saved: FloodingNetwork =
            serde_json::from_str(&serde_json::to_string(f).unwrap()).unwrap();
        saved.validate().unwrap();
        press(&mut saved, 0.);
        assert!(saved
            .bracing
            .members
            .iter()
            .all(|m| m.failed_at.is_some() && m.force_n == 0.));
        assert!(saved.history.is_empty());
    }
}

#[test]
fn horizontal_beam_bends_and_can_lose_its_flange() {
    let mut b = post(1, 0, 2);
    b.kind = Component::Beam;
    b.size = [12, 400, 16];
    b.at = [-6, -200, 142];
    b.axes = [2, 3, 1];
    let mut n = wall(vec![b]);
    press(&mut n, 200.);
    let beam = &n.bracing.members[0];
    assert!(beam.local_nm.is_some() && !beam.post);
    assert!((beam.force_n - 1200.).abs() < 1e-9);
    assert!(beam.deflection_m() > 0.);
    assert!(n.panels.iter().all(|p| p.pitch_m == 1.5));
    press(&mut n, -12000.);
    assert!(n.bracing.members[0].failed_at.is_some());
    assert!(n.panels.iter().all(|p| p.pitch_m == 3.));
}

#[test]
fn one_load_split_between_post_beam_and_edges() {
    let mut b = post(2, 0, 8);
    b.kind = Component::Beam;
    b.size = [12, 400, 16];
    // Профили касаются противоположных сторон одного листа.
    b.at = [0, -200, 142];
    b.axes = [2, -1, 3];
    let mut upright = post(1, 0, 8);
    upright.at[0] = -12;
    let mut n = wall(vec![upright, b]);
    press(&mut n, 1000.);
    let m = &n.bracing.members;
    let ratio = 3_f64.powi(4) / 4_f64.powi(4);
    assert!((m[0].force_n + m[1].force_n - 6000.).abs() < 1e-8);
    assert!((m[0].force_n / m[1].force_n - ratio).abs() < 1e-12);
}

#[test]
fn invalid_connections_and_future_failures_rejected() {
    let n = wall(vec![post(1, 0, 8)]);
    let mut bad = n.clone();
    bad.bracing.walls[0].panels.push(usize::MAX);
    assert!(bad.validate().is_err());
    let mut bad = n.clone();
    bad.bracing.members[0].failed_at = Some(1.);
    assert!(bad.validate().is_err());
    let mut bad = n;
    bad.bracing.members[0].inertia = 0.;
    assert!(bad.validate().is_err());
}

#[test]
fn skin_interpolates_real_bays_then_follows_the_failed_post() {
    let mut n = wall(vec![post(1, -100, 8), post(2, 0, 2), post(3, 100, 8)]);
    let layout = n.skin_layout();
    assert_eq!(layout.len(), 1);
    let [nx, ny] = layout[0].size;
    let mid = 2 * ((ny / 2) * nx + nx / 2);
    assert!(n.skin_pixels(0).iter().all(|&x| x == 0.));
    press(&mut n, 2000.);
    for p in &mut n.panels {
        p.bow_m = 0.02 + p.support_m;
    }
    let intact = n.skin_pixels(0);
    let deflection = n.bracing.members[1].deflection_m();
    assert!(((intact[mid] as f64).abs() - deflection).abs() < 1e-8);
    assert!(intact[..2 * nx].iter().all(|&x| x == 0.));
    press(&mut n, 4000.);
    for p in &mut n.panels {
        p.bow_m = 0.02 + p.support_m;
    }
    let after = n.skin_pixels(0);
    assert!(after[mid].abs() > 0.02);
    assert!((after[mid - 2] - after[mid + 2]).abs() < 1e-7);
    assert!(after[mid - 2].abs() < after[mid].abs());
    assert_eq!(after[2 * nx * (ny / 2)], 0.);
    assert!(n.skin_pixels(usize::MAX).is_empty());
}

#[test]
fn render_seam_uses_actual_opening_and_flow_without_another_force() {
    use crate::flooding::Port;
    let mut n = wall(vec![post(1, 0, 8)]);
    let k = n.panels[0].seam;
    let o = &mut n.openings[k];
    o.open = true;
    o.patch_factor = 0.25;
    o.moved = 0.006;
    let area = o.effective_area();
    let (Port::Compartment(a), Port::Compartment(b)) = (o.a, o.b) else {
        panic!()
    };
    n.compartments[a].water = 4.;
    n.refresh_surfaces();
    let before = serde_json::to_string(&n).unwrap();
    let mut jets = vec![];
    n.visit_streams(|_, j| jets.extend(j));
    assert_eq!(jets.len(), 1);
    let j = jets[0];
    assert!((j.lip.z - 0.001).abs() < 1e-10);
    assert!((j.velocity.norm() * area - 0.006).abs() < 1e-12);
    assert!(j.velocity.x < 0.);
    assert!(n.jet(&n.openings[k]).is_none());
    assert_eq!(serde_json::to_string(&n).unwrap(), before);
    n.compartments[b].water = 4.;
    n.refresh_surfaces();
    n.visit_streams(|_, j| assert!(j.is_none()));
    n.compartments[a].water = 0.;
    n.openings[k].moved = -0.006;
    n.refresh_surfaces();
    let mut back = vec![];
    n.visit_streams(|_, j| back.extend(j));
    assert_eq!(back.len(), 1);
    assert!(back[0].velocity.x > 0.);
}

fn deflect(n: &mut FloodingNetwork, m: f64) {
    for p in &mut n.panels {
        p.bow_m = m;
    }
    n.refresh_surfaces();
    n.update_wall_volumes();
}

#[test]
fn displaced_capacity_is_paired_and_the_wet_part_changes_head_and_moment() {
    use crate::hydrostatics::Vec3;
    let mut n = wall(vec![post(1, 0, 8)]);
    for c in &mut n.compartments {
        c.water = 0.5 * c.volume();
    }
    let initial = n.total_water();
    let mut moved = 0.;
    let mut signed = 0.;
    deflect(&mut n, 0.12);
    for (i, c) in n.compartments.iter().enumerate() {
        let v = c.volume() - c.plan_area() * c.height;
        signed += v;
        moved += v.max(0.);
        if v.abs() < 1e-12 {
            continue;
        }
        let s = n.surface(i);
        assert!((c.level() - s.elevation).abs() < 1e-10);
        assert!((s.elevation - 1.5) * v < 0.);
        assert!((s.centroid.x - c.center().x).abs() > 1e-4);
        for up in [
            Vec3::z(),
            Vec3::new(-0.02, 0.4, 1.).normalize(),
            -Vec3::z(),
            Vec3::y(),
        ] {
            let wet = c.water_surface(up);
            assert!((c.below(up, wet.elevation) - c.water).abs() < 1e-8);
            assert!(wet.centroid.iter().all(|v| v.is_finite()));
        }
    }
    assert!(signed.abs() < 1e-11);
    assert!((moved - 4. * 3. * 0.12 * (8_f64 / 15.).powi(2)).abs() < 1e-10);
    assert_eq!(n.total_water(), initial);
    let volumes: Vec<_> = n.compartments.iter().map(|c| c.volume()).collect();
    deflect(&mut n, -0.12);
    for (c, v) in n.compartments.iter().zip(volumes) {
        assert!((c.volume() + v - 2. * c.plan_area() * c.height).abs() < 1e-10);
    }
    deflect(&mut n, 0.);
    assert!(n.compartments.iter().all(|c| c.layers.is_none()));
    assert_eq!(n.total_water(), initial);
}

#[test]
fn trapped_water_stops_wall_without_overwriting_water_or_rendering_a_false_gap() {
    let mut n = wall(vec![post(1, 0, 8)]);
    for c in &mut n.compartments {
        c.water = c.volume();
    }
    let water = n.total_water();
    deflect(&mut n, 0.1);
    assert!(n.skin_pixels(0).iter().all(|v| *v == 0.));
    assert_eq!(n.total_water(), water);
    assert!(n.compartments.iter().all(|c| c.free_volume() == 0.));
    for c in &mut n.compartments {
        c.water *= 0.7;
    }
    deflect(&mut n, 0.1);
    let shape = n.skin_pixels(0);
    assert!(shape.iter().any(|v| v.abs() > 0.09));
    for c in &mut n.compartments {
        c.water = c.volume();
    }
    deflect(&mut n, 0.);
    assert_eq!(shape, n.skin_pixels(0));
    assert!(n.compartments.iter().all(|c| c.water <= c.volume()));
}

#[test]
fn wet_edge_follows_the_bowed_wall_from_either_side() {
    let mut n = wall(vec![post(1, 0, 8)]);
    for sign in [-1., 1.] {
        for c in &mut n.compartments {
            c.water = if c.center().x * sign > 0. {
                0.5 * c.plan_area() * c.height
            } else {
                0.
            };
        }
        deflect(&mut n, 0.1 * sign);
        let mesh = n.water_triangles();
        let displacement = mesh
            .iter()
            .filter(|v| v.uv[1] == 1.)
            .map(|v| -sign * v.position.x)
            .fold(0., f64::max);
        assert!(
            (displacement - 0.1).abs() < 0.002,
            "смещение {displacement}"
        );
    }
}

fn local_wall(depth: f64) -> FloodingNetwork {
    let mut n = wall(vec![post(1, 0, 8)]);
    n.flow_floor = Some(0.);
    n.floor_posts = Some(vec![]);
    n.bracing.local = true;
    n.floor_reflection = true;
    n.current_feedback = true;
    for c in &mut n.compartments {
        c.water = c.plan_area() * depth;
    }
    n.prepare_floor(1. / 120.);
    n
}

#[test]
fn floor_wall_sends_a_wave_before_water_can_reach_the_far_end() {
    for sign in [-1., 1.] {
        let mut n = local_wall(1.5);
        let wet = n.total_water();
        let k = n
            .compartments
            .iter()
            .position(|c| c.center().x * sign < 0. && c.y_center.abs() < 2.)
            .unwrap();
        let sample = |n: &FloodingNetwork, x: f64| n.floor_depth_at(k, -sign * x, 1.).unwrap();
        deflect(&mut n, sign * 0.06);
        let near = sample(&n, 0.10);
        assert!(near > 1.52, "{near}");
        assert!((sample(&n, 1.) - 1.5).abs() < 1e-12);
        assert_eq!(n.total_water(), wet);
        let mut peak: f64 = 0.;
        let mut fall: f64 = 0.;
        for j in 0..180 {
            n.advance_floor(1. / 120., 1. / 120.);
            if j == 0 {
                assert!((sample(&n, 1.) - 1.5).abs() < 1e-12);
            }
            peak = peak.max(sample(&n, 1.) - 1.5);
            fall = fall.max(near - sample(&n, 0.10));
            assert!((n.total_water() - wet).abs() < 1e-9);
        }
        assert!(peak > 0.001 && fall > 0.015, "{peak} {fall}");
        assert!(n.current_load.0.iter().all(|v| v.is_finite()));
        let mesh = n.water_triangles();
        assert!(mesh
            .iter()
            .filter(|v| v.uv[1] == 1.25)
            .any(|v| (v.position.x + sign * 0.06).abs() < 0.004));
    }
}

#[test]
fn local_storage_never_fills_a_dry_floor_or_loses_trapped_water() {
    for depth in [0., 3.] {
        let mut n = local_wall(depth);
        let wet = n.total_water();
        deflect(&mut n, 0.07);
        if depth == 0. {
            assert!(n.skin_pixels(0).iter().any(|v| v.abs() > 0.06));
        } else {
            assert!(n.skin_pixels(0).iter().all(|v| *v == 0.));
        }
        for (i, c) in n.compartments.iter().enumerate() {
            assert!(
                (n.floor_depth_at(i, c.center().x, c.center().y).unwrap() - depth).abs() < 1e-10
            );
        }
        assert_eq!(n.total_water(), wet);
    }
}

#[test]
fn shore_takes_load_off_both_posts_without_reducing_external_pressure() {
    let mut n = wall(vec![post(1, -100, 8), post(2, 0, 8), post(3, 100, 8)]);
    press(&mut n, 2000.);
    let i = n
        .panels
        .iter()
        .position(|p| {
            let xy = n.openings[p.seam].xy.unwrap();
            xy[1] > 0. && xy[1] < 1.
        })
        .unwrap();
    n.panels[i].shore = Some(true);
    press(&mut n, 2000.);
    let p = &n.panels[i];
    let load = p.shore_force_n(&n.openings[p.seam]);
    assert!(load > 0.);
    assert_eq!(p.load_pa(), 2000.);
    assert!((n.bracing.members[0].force_n - 6000.).abs() < 1e-8);
    let sum: f64 = n.bracing.members.iter().map(|m| m.force_n).sum();
    assert!((sum + load - 18000.).abs() < 1e-8);
}

fn slotted() -> FloodingNetwork {
    let mut n = wall(vec![post(1, -100, 8), post(2, 0, 8), post(3, 100, 8)]);
    assert_eq!(n.panels.len(), 4);
    let p = &mut n.panels[1];
    let w = p.weld.as_mut().unwrap();
    w.depth_m = p.gauge_m;
    w.half_m = 0.25;
    p.patched = true;
    n
}

#[test]
fn patch_stops_water_not_redistribution_and_shore_takes_its_share() {
    let mut n = slotted();
    n.validate().unwrap();
    press(&mut n, 2000.);
    let shift = |n: &FloodingNetwork| n.panels.iter().map(|p| p.transfer_pa).collect::<Vec<_>>();
    assert_eq!(shift(&n), [250., -500., 250., 0.]);
    let reaction = n.bracing.members[2].force_n;
    assert!((reaction - 6375.).abs() < 1e-8);
    n.panels[1].patched = false;
    press(&mut n, -2000.);
    assert_eq!(shift(&n), [-250., 500., -250., 0.]);
    n.panels[2].shore = Some(true);
    press(&mut n, 2000.);
    let target = &n.panels[2];
    let diverted = target.shore_force_n(&n.openings[target.seam]);
    assert!(diverted > 0.);
    assert!((n.bracing.members[2].force_n + 0.5 * diverted - reaction).abs() < 1e-9);
    press(&mut n, 0.);
    assert_eq!(shift(&n), [0.; 4]);
}

#[test]
fn coupled_breaks_preserve_force_and_moment_for_unequal_widths_and_mixed_signs() {
    let mut n = wall(vec![post(1, -130, 8), post(2, -40, 8), post(3, 80, 8)]);
    for (i, p) in n.panels.iter_mut().enumerate() {
        p.pressure_pa = [10., 2400., -2000., 300.][i];
        let o = &n.openings[p.seam];
        let w = p.weld.as_mut().unwrap();
        w.depth_m = p.gauge_m;
        w.half_m = 0.5 * o.area / o.span;
    }
    let mut copy = n.clone();
    copy.bracing.walls[0].panels.reverse();
    for net in [&mut n, &mut copy] {
        net.bracing
            .resolve(&mut net.panels, &net.openings, 0., &mut net.history);
        let mut force = 0.;
        let mut moment = 0.;
        for p in &net.panels {
            let o = &net.openings[p.seam];
            let f = p.transfer_pa * p.height_m * o.area / o.span;
            force += f;
            moment += f * o.xy.unwrap()[1];
        }
        assert!(force.abs() < 1e-9 && moment.abs() < 1e-9);
        assert!(net.panels[0].transfer_pa > 0. && net.panels[3].transfer_pa < 0.);
    }
    for (a, b) in n.panels.iter().zip(&copy.panels) {
        assert_eq!(a.transfer_pa, b.transfer_pa);
    }
}

#[test]
fn transfer_stops_at_openings_fixtures_levels_and_other_walls() {
    for case in 0..7 {
        let mut n = slotted();
        let k = n.panels[2].seam;
        match case {
            0 => n.panels[2].door = Some(0),
            1 => n.openings[k].xy.as_mut().unwrap()[1] += 0.01,
            2 => n.openings[k].z += 0.1,
            3 => n.bracing.walls[0].fixed.insert(1, 0.),
            4 => n.openings[k].xy.as_mut().unwrap()[0] += 1.,
            5 => n.openings[k].b = crate::flooding::Port::Compartment(10),
            _ => n.panels[2].height_m -= 0.5,
        }
        press(&mut n, 1500.);
        assert!(
            n.panels.iter().all(|p| p.transfer_pa == 0.),
            "случай {case}"
        );
    }
}

#[test]
fn previous_recipes_and_recompiled_runs_are_distinct() {
    let mut n = slotted();
    let mut old = serde_json::to_value(&n).unwrap();
    old["bracing"].as_object_mut().unwrap().remove("weld_paths");
    let mut old: FloodingNetwork = serde_json::from_value(old).unwrap();
    press(&mut old, 1000.);
    assert!(old.panels.iter().all(|p| p.transfer_pa == 0.));
    press(&mut n, 1000.);
    assert!(n.panels[1].transfer_pa < 0.);
    let mut restored: FloodingNetwork =
        serde_json::from_str(&serde_json::to_string(&n).unwrap()).unwrap();
    restored.validate().unwrap();
    assert!(restored.bracing.runs.is_none());
    press(&mut restored, 1000.);
    assert_eq!(n.panels, restored.panels);
    let hash = |net: &FloodingNetwork| {
        let mut values = vec![];
        net.hash_panels(|v| values.push(v));
        values
    };
    assert_eq!(hash(&n), hash(&restored));
    assert_ne!(hash(&n), hash(&old));
}

#[test]
fn new_rupture_changes_the_next_step_only_and_does_not_change_volume() {
    let mut n = slotted();
    let w = n.panels[1].weld.as_mut().unwrap();
    w.depth_m = 0.00399;
    w.half_m = 0.;
    n.panels[1].patched = false;
    for c in &mut n.compartments {
        if c.x_start >= 0. {
            c.water = c.length * c.breadth * 0.8;
        }
    }
    let water = n.total_water();
    n.step(1. / 120.);
    assert!(n.panels[1].torn());
    assert_eq!(n.panels[2].transfer_pa, 0.);
    n.step(1. / 120.);
    assert!(n.panels[2].transfer_pa.abs() > 0.);
    assert!((n.total_water() - water).abs() < 1e-10);
    assert_eq!(
        n.history
            .iter()
            .filter(|e| e.1.contains("Сквозная трещина"))
            .count(),
        1
    );
}

#[test]
fn shell_and_flexing_wall_share_capacity_without_double_counting() {
    let mut n = wall(vec![post(1, 0, 8)]);
    for c in &mut n.compartments {
        c.water = c.volume() * 0.5;
    }
    let initial = n.total_water();
    let capacity = |n: &FloodingNetwork| n.compartments.iter().map(|c| c.volume()).sum::<f64>();
    let original = capacity(&n);
    let c = &n.compartments[0];
    let mut at = c.center();
    at.z = c.base_z;
    n.displace_shell([(at, crate::hydrostatics::Vec3::z() * 0.1, 0.003)].into_iter());
    n.project_shell();
    for shift in [0.1, 0.04, -0.04, 0., 0.1] {
        deflect(&mut n, shift);
        assert!((capacity(&n) - original + 0.003).abs() < 1e-9);
        assert_eq!(n.total_water(), initial);
    }
}
