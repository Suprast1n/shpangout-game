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
