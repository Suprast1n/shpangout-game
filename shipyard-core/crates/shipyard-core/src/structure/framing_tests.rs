use crate::{
    flooding::{FloodingNetwork, Port},
    geometry::{Component, Hull, Stock, Workbench},
    hydrostatics::{design_float, IntegrationRule, SeaSurface, WaterPlane},
    structure::BeamModel,
    GRAVITY, RHO_SEAWATER,
};
use Component::*;

fn part(id: u32, kind: Component, at: [i32; 3], size: [i32; 3]) -> crate::geometry::Block {
    crate::geometry::Block {
        coal_pct: None,
        decor_profile: None,
        drive: None,
        id,
        kind,
        at,
        size,
        material: Stock::Steel,
        axes: match kind {
            Beam => [2, -1, 3],
            Pillar => [3, 2, -1],
            _ => [1, 2, 3],
        },
        gauge_mm: 8,
        tip: [0; 2],
        door_gap_mm: 0,
        limit: 0.,
        active: false,
        name: String::new(),
        colors: std::array::from_fn(|_| "dedede".into()),
        glow: [false; 6],
    }
}
fn bench(blocks: Vec<crate::geometry::Block>) -> Workbench {
    Workbench {
        spans: vec![],
        blocks,
        links: vec![],
        step_cm: 25,
        bounds: [4000, 2000, 1000],
    }
}
fn model(h: &Hull, rule: IntegrationRule) -> BeamModel {
    BeamModel::from_hull(
        h,
        &WaterPlane::upright(1.),
        &SeaSurface::Calm,
        &[],
        RHO_SEAWATER,
        rule,
    )
    .unwrap()
}

#[test]
fn pillar_only_supports_a_beam_it_actually_touches() {
    let mut h = Hull::barge("тест", 20., 6., 3., 11);
    let beam = part(1, Beam, [-10, -300, 270], [20, 600, 30]);
    let post = part(2, Pillar, [-5, -5, 0], [10, 10, 270]);
    h.workbench = Some(bench(vec![beam.clone(), post.clone()]));
    let supported = h.check_member(1, 10000.).unwrap();
    assert_eq!(supported.support_count, 1);
    assert_eq!(supported.span_m, 3.);
    assert!(supported.support_utilization > 0.);
    for (z, l, x) in [(0, 269, -5), (1, 269, -5), (0, 270, 11)] {
        let mut moved = post.clone();
        moved.at = [x, -5, z];
        moved.size[2] = l;
        h.workbench = Some(bench(vec![beam.clone(), moved]));
        let free = h.check_member(1, 10000.).unwrap();
        assert_eq!(free.support_count, 0);
        assert!((free.deflection_mm / supported.deflection_mm - 16.).abs() < 1e-10);
        assert!((free.stress_mpa / supported.stress_mpa - 4.).abs() < 1e-10);
        println!(
            "Прогиб {:.4} → {:.4} мм, напряжение {:.4} → {:.4} МПа",
            free.deflection_mm, supported.deflection_mm, free.stress_mpa, supported.stress_mpa
        );
    }
}
#[test]
fn only_attached_longitudinals_change_section_and_weight_is_not_duplicated() {
    let mut h = Hull::barge("тест", 20., 6., 3., 11);
    for rule in [IntegrationRule::Trapezoid, IntegrationRule::Simpson] {
        h.workbench = None;
        let base = model(&h, rule);
        let bottom = part(1, Girder, [-500, -10, 0], [1000, 20, 30]);
        let deck = part(2, Girder, [-500, -10, 270], [1000, 20, 30]);
        let mass = bottom.mass() + deck.mass();
        h.workbench = Some(bench(vec![bottom, deck]));
        let reinforced = model(&h, rule);
        let s = &reinforced.stations[5].structural;
        let bare = &base.stations[5].structural;
        assert!(s.z_keel > bare.z_keel && s.z_deck > bare.z_deck);
        assert_eq!(
            base.stations[1].structural,
            reinforced.stations[1].structural
        );
        assert!(
            ((reinforced.total_weight_n(rule).unwrap() - base.total_weight_n(rule).unwrap())
                / GRAVITY
                - mass)
                .abs()
                < 1e-8
        );
        println!(
            "Z {:.6} → {:.6}, масса +{:.2} кг",
            bare.z_deck, s.z_deck, mass
        );
        h.workbench = Some(bench(vec![part(
            1,
            Girder,
            [-500, -10, 100],
            [1000, 20, 30],
        )]));
        assert_eq!(&model(&h, rule).stations[5].structural, bare);
    }
}

fn boat() -> Workbench {
    bench(vec![
        part(1, Block, [-400, -150, 0], [800, 300, 20]),
        part(2, Block, [-400, -150, 20], [800, 10, 130]),
        part(3, Block, [-400, 140, 20], [800, 10, 130]),
        part(4, Block, [-400, -140, 20], [10, 280, 130]),
        part(5, Block, [390, -140, 20], [10, 280, 130]),
    ])
}
#[test]
fn launch_from_empty_slip_and_remove_a_side() {
    let w = boat();
    let h = Hull::from_blocks(w.clone()).unwrap();
    let (state, m) = design_float(&h).unwrap();
    let expected = (8. * 3. * 0.2 + 2. * 8. * 0.1 * 1.3 + 2. * 2.8 * 0.1 * 1.3) * 125.6;
    assert!((m.mass - expected).abs() < 1e-8);
    assert!((state.sinkage - expected / 24. / 1025.).abs() < 1e-8);
    let mut n = FloodingNetwork::from_design(&h, 0.8).unwrap();
    n.step(0.01);
    assert_eq!(n.total_water(), 0.);
    let space: f64 = n.compartments.iter().map(|c| c.volume()).sum();
    assert!((space - 7.8 * 2.8 * 1.3).abs() < 1e-8);
    assert!(n
        .openings
        .iter()
        .any(|o| o.a != Port::Sea && o.b != Port::Sea));
    let mut gap = w;
    gap.blocks.remove(1);
    let h = Hull::from_blocks(gap).unwrap();
    let mut n = FloodingNetwork::from_design(&h, 0.8).unwrap();
    n.step(0.01);
    assert!(n.total_water() > 0.);
}
#[test]
fn unfinished_builds_can_be_saved_but_not_launched() {
    let h = Hull::from_blocks(bench(vec![])).unwrap();
    assert!(h.validate_draft().is_ok());
    assert!(design_float(&h).is_err());
    let mut w = boat();
    w.blocks.push(part(6, Block, [500, 0, 0], [25, 25, 25]));
    let h = Hull::from_blocks(w).unwrap();
    assert!(h.validate_draft().is_ok());
    assert!(design_float(&h).is_err());
}

#[test]
fn wave_on_one_rim_moves_water_mass_to_that_side_before_spreading() {
    use crate::hydrostatics::Vec3;
    let h = Hull::from_blocks(boat()).unwrap();
    let mut weights = vec![];
    for side in [-1., 1.] {
        let mut n = FloodingNetwork::from_design(&h, 0.8).unwrap();
        n.sample_sea(Vec3::new(0., 0., 1.), |p| {
            if p.y * side > 1.49 {
                0.9
            } else {
                0.
            }
        });
        n.step(1. / 120.);
        let first = n.water_center().unwrap().y * side;
        assert!(first > 0.6);
        weights.push(n.total_water());
        n.sample_sea(Vec3::new(0., 0., 1.), |_| 0.);
        for _ in 0..120 {
            n.step(1. / 120.);
        }
        assert!(n.water_center().unwrap().y * side < first);
        assert!((n.total_water() - weights[weights.len() - 1]).abs() < 1e-10);
    }
    assert!((weights[0] - weights[1]).abs() < 1e-10);
}

#[test]
fn loose_members_couple_only_when_the_chain_reaches_the_shell() {
    let mut h = Hull::barge("тест", 20., 6., 3., 11);
    let girder = part(1, Girder, [-500, 260, 100], [1000, 20, 30]);
    let mut brace = part(2, Webframe, [-10, 280, 100], [20, 19, 30]);
    brace.axes = [3, 1, 2];
    h.workbench = Some(bench(vec![girder.clone(), brace.clone()]));
    assert!(!h.check_member(1, 0.).unwrap().coupled);
    brace.size[1] = 20;
    h.workbench = Some(bench(vec![girder, brace]));
    let r = h.check_member(1, 0.).unwrap();
    assert!(r.coupled);
    assert_eq!(r.role, "Бортовой стрингер");
}

#[test]
fn gauge_rotation_and_material_change_the_actual_profile() {
    let mut h = Hull::barge("тест", 20., 6., 3., 11);
    let mut b = part(1, Beam, [-10, -300, 100], [20, 600, 30]);
    let report = |h: &mut Hull, b: &crate::geometry::Block| {
        h.workbench = Some(bench(vec![b.clone()]));
        h.check_member(1, 10000.).unwrap()
    };
    let strong = report(&mut h, &b);
    b.axes = [2, 3, 1];
    b.size.swap(0, 2);
    let weak = report(&mut h, &b);
    assert_eq!(strong.mass_kg, weak.mass_kg);
    assert!(weak.deflection_mm > strong.deflection_mm);
    b.gauge_mm = 12;
    let thick = report(&mut h, &b);
    assert!(thick.mass_kg > weak.mass_kg && thick.deflection_mm < weak.deflection_mm);
    b.gauge_mm = 150;
    assert!(b.profile().is_err());
    b.material = Stock::Wood;
    assert!((b.profile().unwrap().unwrap().area - 0.06).abs() < 1e-10);
}

#[test]
fn half_height_bulkheads_route_water_in_order_and_full_height_stops_it() {
    // Те же размеры, что у понтона. На неподвижном корпусе изолируем
    // сам механизм перелива от дифферента и заливания через борт.
    for height in [123, 258] {
        let w = bench(vec![
            part(1, Solid, [-912, -310, 0], [1824, 620, 12]),
            part(2, Block, [-912, -310, 12], [1824, 10, 258]),
            part(3, Block, [-912, 300, 12], [1824, 10, 258]),
            part(4, Block, [-912, -300, 12], [10, 600, 258]),
            part(5, Block, [902, -300, 12], [10, 600, 258]),
            part(6, Solid, [-302, -300, 12], [2, 600, height]),
            part(7, Solid, [300, -300, 12], [2, 600, height]),
        ]);
        let hull = Hull::from_blocks(w).unwrap();
        let mut n = FloodingNetwork::from_design(&hull, 1.9).unwrap();
        let inlet = n
            .compartments
            .iter()
            .position(|c| (c.center().x + 6.02).abs() < 0.01 && c.y_center.abs() < 0.01)
            .unwrap();
        let k = n.breach(inlet, 0.02, 0.2);
        // Два отсека уже почти у кромки, но перетока через сухую стенку нет.
        for c in &mut n.compartments {
            if c.center().x < 3. && c.base_z < 1.35 {
                c.water = (1.349 - c.base_z) * c.plan_area();
            }
        }
        let start = n.total_water();
        let mut incoming = 0.;
        let mut first = None;
        let mut second = None;
        for i in 0..7200 {
            n.step(1. / 120.);
            incoming += n.openings[k].moved / 120.;
            let wet = |x: f64| {
                n.compartments
                    .iter()
                    .any(|c| c.center().x > x && c.water > 1e-10)
            };
            if n.compartments
                .iter()
                .any(|c| c.center().x < -3. && c.center().x > -3.02 && c.water > 1e-10)
            {
                first.get_or_insert(i);
            }
            if wet(3.02) {
                second.get_or_insert(i);
            }
        }
        assert!((n.total_water() - start - incoming).abs() < 1e-8);
        if height == 123 {
            println!("первый перелив {first:?}, второй {second:?}");
            assert!(matches!((first, second), (Some(a), Some(b)) if a > 0 && a < b));
        } else {
            assert!(first.is_none() && second.is_none());
        }
    }
}

#[test]
fn keel_is_a_distinct_longitudinal_member() {
    let mut hull = Hull::barge("Киль", 10., 4., 2., 11);
    let keel = part(1, Keel, [-500, -10, 0], [1000, 20, 30]);
    let girder = part(2, Girder, keel.at, keel.size);
    assert_eq!(
        keel.profile().unwrap().unwrap().area,
        girder.profile().unwrap().unwrap().area
    );
    hull.workbench = Some(bench(vec![keel]));
    let saved = serde_json::to_string(&hull).unwrap();
    let loaded = Hull::from_json(&saved).unwrap();
    assert_eq!(loaded.check_member(1, 0.).unwrap().role, "Киль");
}

#[test]
fn angled_bay_follows_the_posts_and_preserves_mass() {
    use crate::geometry::Span;
    let mut w = bench(vec![
        part(1, Pillar, [-5, -5, 300], [10, 10, 240]),
        part(2, Pillar, [295, 395, 300], [10, 10, 240]),
    ]);
    let sheet = Span {
        finish: None,
        a: 1,
        b: 2,
        beam: false,
        material: Stock::Steel,
        mm: 6,
    };
    w.spans = vec![
        sheet.clone(),
        Span {
            beam: true,
            mm: 4,
            ..sheet.clone()
        },
    ];
    w.validate().unwrap();
    let spans = w.span_boxes().unwrap();
    let length = 5. - 0.1 / 0.8;
    let mass = length * 2.3 * 0.006 * 7850.;
    let beam = length * (0.08 * 0.1 - 0.072 * 0.092) * 7850.;
    assert!((spans[0].mass - mass).abs() < 1e-8);
    assert!((spans[1].mass - beam).abs() < 1e-8);
    assert!((spans[0].center[2] - 4.15).abs() < 1e-9);
    assert!((spans[0].angle.sin() - 0.8).abs() < 1e-9);
    let mut hull = Hull::from_blocks(w.clone()).unwrap();
    let (total, first) = hull.equipment_load();
    hull.workbench.as_mut().unwrap().spans.clear();
    let (base, old) = hull.equipment_load();
    assert!((total - base - mass - beam).abs() < 1e-8);
    assert!((first[0] - old[0] - 1.5 * (mass + beam)).abs() < 1e-8);
    w.spans.push(Span {
        a: 2,
        b: 1,
        ..sheet
    });
    assert!(w.validate().is_err());
    w.spans.pop();
    w.blocks.push(part(3, Block, [145, 195, 350], [10, 10, 40]));
    assert!(w.validate().is_err());
    w.blocks.pop();
    w.blocks.pop();
    assert!(w.validate().is_err());
}

#[test]
fn tilted_span_and_trim_follow_true_surface_area() {
    use crate::geometry::{Finish, Span};
    let mut w = bench(vec![
        part(1, Pillar, [-5, -5, 300], [10, 10, 250]),
        part(2, Pillar, [295, -5, 300], [10, 10, 250]),
    ]);
    w.spans.push(Span {
        a: 1,
        b: 2,
        beam: false,
        material: Stock::Steel,
        mm: 6,
        finish: None,
    });
    let bare = w.span_boxes().unwrap()[0].mass;
    let upright = w.blocks[0].mass();
    for p in &mut w.blocks {
        p.tip = [0, 50];
    }
    let factor = 1.04_f64.sqrt();
    assert!((w.blocks[0].mass() - upright * factor).abs() < 1e-8);
    assert!((w.blocks[0].center()[1] - 0.25).abs() < 1e-8);
    let raked = w.span_boxes().unwrap()[0].mass;
    assert!((raked - bare * factor).abs() < 1e-8);
    let finish = Finish {
        kind: 3,
        width: 100,
        height: 200,
        sill: 0,
        lining: 1,
        offset: 0,
    };
    w.spans[0].finish = Some(finish);
    let lined = w.span_boxes().unwrap();
    let area = (2.9 * 2.4 - 2.) * factor;
    assert!((lined[0].mass - area * (7850. * 0.006 + 650. * 0.012)).abs() < 1e-8);
    w.spans[0].finish.as_mut().unwrap().kind = 2;
    assert!(
        (w.span_boxes().unwrap()[0].mass - lined[0].mass - 2. * factor * 650. * 0.035).abs() < 1e-8
    );
    w.blocks[1].tip = [-250, 50];
    assert!(w.validate().is_err());
    w.blocks[1].tip = [-400, 50];
    assert!(w.validate().is_err());
}

#[test]
fn weather_deck_leaf_and_crest() {
    use crate::geometry::{Finish, Span};
    let mut h = Hull::barge("рубка", 10., 4., 3., 5);
    let mut w = bench(vec![
        part(1, Block, [-300, -200, 300], [600, 400, 8]),
        part(2, Pillar, [-5, -205, 308], [10, 10, 240]),
        part(3, Pillar, [-5, 195, 308], [10, 10, 240]),
    ]);
    w.spans.push(Span {
        a: 2,
        b: 3,
        beam: false,
        material: Stock::Steel,
        mm: 6,
        finish: Some(Finish {
            kind: 1,
            width: 100,
            height: 90,
            sill: 40,
            offset: 0,
            lining: 0,
        }),
    });
    h.workbench = Some(w);
    let mut wave = FloodingNetwork::from_design(&h, 0.).unwrap();
    wave.sample_sea(crate::hydrostatics::Vec3::z(), |p| {
        if p.x < -2.95 {
            3.8
        } else {
            0.
        }
    });
    wave.step(1. / 120.);
    assert!(wave
        .compartments
        .iter()
        .any(|c| c.base_z > 3. && c.water > 0.));
    let mut results = vec![];
    for kind in [1, 2] {
        let f = h.workbench.as_mut().unwrap().spans[0]
            .finish
            .as_mut()
            .unwrap();
        f.kind = kind;
        if kind == 2 {
            f.sill = 0;
            f.height = 200;
        }
        for open in [false, true] {
            let mut n = FloodingNetwork::from_design(&h, 0.).unwrap();
            n.openings.retain(|o| o.a != Port::Sea && o.b != Port::Sea);
            n.openings
                .iter_mut()
                .find(|o| o.span_index == Some(0))
                .unwrap()
                .open = open;
            for c in &mut n.compartments {
                if c.base_z > 3. && c.x_start < 0. {
                    c.water = c.plan_area() * 0.6;
                }
            }
            let initial = n.total_water();
            for _ in 0..120 {
                n.step(1. / 120.);
            }
            assert!((n.total_water() - initial).abs() < 1e-8);
            let received: f64 = n
                .compartments
                .iter()
                .filter(|c| c.base_z > 3. && c.x_start >= 0.)
                .map(|c| c.water)
                .sum();
            results.push(received);
        }
    }
    println!("received in 1s {results:?}");
    assert!(results[0] == 0. && results[1] > 0. && results[2] > 0. && results[2] < results[3]);
}

#[test]
fn weather_deck_stairs_lower_water_center() {
    let mut h = Hull::barge("трап", 10., 4., 3., 5);
    h.workbench = Some(bench(vec![
        part(1, Block, [-300, -100, 300], [600, 200, 8]),
        part(2, Block, [-300, -100, 540], [200, 200, 8]),
        part(3, Block, [0, -100, 540], [300, 200, 8]),
        part(4, Stairs, [-100, -100, 308], [100, 200, 240]),
    ]));
    let mut n = FloodingNetwork::from_design(&h, 0.).unwrap();
    n.openings.retain(|o| o.a != Port::Sea && o.b != Port::Sea);
    assert!(n.openings.iter().any(|o| o.name == "Лестница"));
    for c in &mut n.compartments {
        if c.base_z > 5. {
            c.water = c.plan_area() * 0.1;
        }
    }
    let initial = n.total_water();
    let loaded = |net: &FloodingNetwork| {
        crate::simulation::ShipWorld::at_equilibrium(
            h.clone(),
            crate::hydrostatics::MassProperties::new(41000., 1.5),
            RHO_SEAWATER,
            1. / 120.,
            IntegrationRule::Trapezoid,
        )
        .unwrap()
        .with_flooding(net.clone(), Default::default())
        .loaded_mass()
    };
    let before = loaded(&n);
    let z = n.water_center().unwrap().z;
    for _ in 0..120 {
        n.step(1. / 120.);
    }
    let end = n.water_center().unwrap().z;
    let after = loaded(&n);
    assert!((before.mass - after.mass).abs() < 1e-8 && after.kg < before.kg);
    println!(
        "stairs {initial} m3 z {z} -> {end}, KG {} -> {}",
        before.kg, after.kg
    );
    assert!(end < z && (n.total_water() - initial).abs() < 1e-8);
}
