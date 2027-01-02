use super::*;
use crate::{geometry::Hull, hydrostatics::design_float, RHO_SEAWATER};
const DT: f64 = 1. / 120.;
fn trial() -> ShipWorld {
    let h = Hull::from_json(include_str!(
        "../../../../../../shipyard-godot/blueprints/steam_trial.json"
    ))
    .unwrap();
    let (st, mp) = design_float(&h).unwrap();
    let rule = crate::hydrostatics::IntegrationRule::for_stations(&h.stations());
    let mut w = ShipWorld::from_float_state(h, mp, RHO_SEAWATER, DT, rule, st);
    w.enable_hull_resistance().unwrap();
    w.enable_installed_drives();
    w.enable_steam();
    w.controls.thrust_n = w.nominal_trial_thrust();
    w
}
fn plant(w: &ShipWorld) -> &SteamPlant {
    w.steam.as_ref().unwrap()
}
fn run(w: &mut ShipWorld, seconds: usize) {
    for _ in 0..seconds * 120 {
        w.tick_steam(DT);
    }
}

#[test]
fn heating_from_cold_and_mass_balance() {
    let mut w = trial();
    assert_eq!(plant(&w).feeds[0].sources.len(), 2);
    let initial = w.body.mass;
    let coal = plant(&w).coal();
    let origin = w.origin_world();
    assert!(w.stoke(1));
    assert!(!w.stoke(2));
    run(&mut w, 300);
    assert_eq!(plant(&w).lever(0), 0.);
    for duration in [300, 600] {
        run(&mut w, duration);
        let b = &plant(&w).boilers[0];
        println!("Прогрев +{duration} с, {:.2} °C, {:.2} бар, {:.3} кг угля с начала, {:.2} кВт на котёл",b.temp,pressure(b.temp),coal-plant(&w).coal(),b.kw);
        assert!(b.steam > 0. && b.returned > 0.);
        assert!((b.water + b.well + b.vented - b.volume * 70.).abs() < 1e-6);
    }
    assert!(plant(&w).lever(0) > 0.99);
    assert!((initial - w.body.mass - (coal - plant(&w).coal())).abs() < 1e-5);
    assert!((origin - w.origin_world()).norm() < 1e-8);
    assert!(w.body.inertia_body.min() > 0.);
}

#[test]
fn open_relief_and_last_coal() {
    let mut w = trial();
    assert!(w.stoke(2));
    assert!(!w.stoke(2));
    assert!(w.stoke(3));
    w.controls.thrust_n = 0.;
    let start = w.mass.mass;
    let coal = plant(&w).coal();
    run(&mut w, 150);
    let b = &plant(&w).boilers[0];
    println!(
        "Клапан +150 с, {:.2} бар, сброс {:.3} кг на котёл",
        pressure(b.temp),
        b.vented
    );
    assert!(b.relief && b.vented > 0. && b.temp <= RELIEF + 1e-9);
    assert!((start - w.mass.mass - (coal - plant(&w).coal()) - 2. * b.vented).abs() < 1e-5);
    for bin in &mut w.steam.as_mut().unwrap().bins {
        bin.coal = 0.0001;
    }
    run(&mut w, 1);
    assert_eq!(plant(&w).coal(), 0.);
    assert!(plant(&w).boilers.iter().all(|b| !b.lit && b.burn == 0.));
    assert!(!w.stoke(1));
}

#[test]
fn water_at_one_grate_cools_only_its_boiler() {
    let mut w = trial();
    assert!(w.stoke(2));
    let mut net = FloodingNetwork::from_design(&w.hull, w.draft()).unwrap();
    let point = plant(&w).boilers[0].grates[0];
    for c in &mut net.compartments {
        if c.contains_x(point.x)
            && (c.y_center - point.y).abs() <= c.breadth / 2.
            && c.base_z <= point.z
            && point.z < c.base_z + c.height
        {
            c.water = c.plan_area() * (point.z + 0.12 - c.base_z);
        }
    }
    assert!(immersed(&net, point));
    let total = net.total_water();
    w.flooding = Some(net);
    for seconds in [1, 9, 15, 5] {
        run(&mut w, seconds);
        let p = plant(&w);
        let [a, b] = [&p.boilers[0], &p.boilers[1]];
        println!(
            "Заливание +{seconds} с, {:.2}/{:.2} бар, задание тяги {:.3}",
            pressure(a.temp),
            pressure(b.temp),
            p.lever(0)
        );
        assert!(a.wet && !a.lit && b.lit && !b.wet);
        if seconds == 15 {
            assert!(p.lever(0) < 1. && a.kw > 0.);
        }
        if seconds == 1 {
            assert!(a.kw > 0.);
        }
    }
    assert_eq!(plant(&w).boilers[0].kw, 0.);
    assert!((plant(&w).lever(0) - 0.5_f64.powf(2. / 3.)).abs() < 1e-8);
    assert_eq!(total, w.flooding.as_ref().unwrap().total_water());
    for c in &mut w.flooding.as_mut().unwrap().compartments {
        c.water = 0.;
    }
    run(&mut w, 1);
    assert!(!plant(&w).boilers[0].lit);
    assert!(w.stoke(1));
    assert!(plant(&w).boilers[0].lit);
}

#[test]
fn shared_plant_does_not_duplicate_power_between_shafts() {
    let mut one = trial();
    let mut two = one.clone();
    let d = two.installed_drives.as_ref().unwrap()[0];
    two.installed_drives.as_mut().unwrap().push(d);
    let feed = plant(&two).feeds[0].clone();
    two.steam.as_mut().unwrap().feeds.push(feed);
    for w in [&mut one, &mut two] {
        assert!(w.stoke(2));
        for b in &mut w.steam.as_mut().unwrap().boilers {
            b.temp = 112.;
        }
        w.tick_steam(DT);
    }
    assert!(plant(&one).lever(0) > 0.);
    assert!((plant(&one).lever(0).powf(1.5) - 2. * plant(&two).lever(0).powf(1.5)).abs() < 1e-9);
}

#[test]
fn breach_floods_one_furnace_under_way() {
    use crate::{
        geometry::{Part, Stock, Tool},
        hydrostatics::MassProperties,
    };
    // Гружёный вариант пробы с отдельной выгородкой у первого котла.
    let mut h = trial().hull;
    for (a, b) in [
        ([-1.35, -4.2, 0.75], [-1.35, 0., 4.6]),
        ([3.1, -4.2, 0.75], [3.1, 0., 4.6]),
        ([-1.35, 0., 0.75], [3.1, 0., 4.6]),
    ] {
        h.parts.push(Part {
            seam_rows: 0,
            gauge_mm: None,
            kind: Tool::Wall,
            a,
            b,
            material: Stock::Steel,
        });
    }
    let rule = crate::hydrostatics::IntegrationRule::for_stations(&h.stations());
    let mut w = ShipWorld::at_equilibrium(
        h,
        MassProperties::new(380000., 1.45),
        RHO_SEAWATER,
        DT,
        rule,
    )
    .unwrap();
    w.enable_hull_resistance().unwrap();
    w.enable_installed_drives();
    w.enable_steam();
    w.controls.thrust_n = w.nominal_trial_thrust();
    let mut net = FloodingNetwork::from_design(&w.hull, w.draft()).unwrap();
    let i = net
        .compartments
        .iter()
        .position(|c| {
            c.contains_x(0.) && c.y_center < 0. && c.base_z <= 1. && c.base_z + c.height > 1.
        })
        .unwrap();
    let mut dry = w.clone();
    dry.flooding = Some(net.clone());
    assert!(dry.stoke(2));
    net.breach(i, 0.25, 0.95);
    w.flooding = Some(net);
    assert!(w.stoke(2));
    let mut quenched = false;
    for i in 1..=120 * 65 {
        w.step();
        dry.step();
        let p = plant(&w);
        let a = &p.boilers[0];
        let b = &p.boilers[1];
        let rpm = w.installed_drives.as_ref().unwrap()[0].propeller.rps * 60.;
        if i % 600 == 0 || (!quenched && a.wet) {
            println!(
                "t={:.2}, осадка {:.3}, вода {:.3}, топка {}, давление {:.2}/{:.2}, об/мин {:.2}",
                i as f64 * DT,
                w.draft(),
                w.flooding.as_ref().unwrap().total_water(),
                a.wet,
                pressure(a.temp),
                pressure(b.temp),
                rpm
            );
        }
        if !quenched && a.wet {
            assert!(a.kw > 0. && !a.lit);
            quenched = true;
        }
        assert!(b.lit && !b.wet);
    }
    assert!(quenched);
    assert!(plant(&w).plume().any(|p| p.0 == 39 && p.5 > 0.));
    assert!(plant(&w).plume().all(|p| p.0 != 36));
    assert!(plant(&dry).plume().any(|p| p.0 == 36));
    assert_eq!(plant(&w).boilers[0].kw, 0.);
    assert!(plant(&w).boilers[1].kw > 0.);
    let rpm = |world: &ShipWorld| world.installed_drives.as_ref().unwrap()[0].propeller.rps * 60.;
    println!(
        "Контроль без пробоины {:.2} об/мин, с пробоиной {:.2} об/мин",
        rpm(&dry),
        rpm(&w)
    );
    assert_eq!(dry.flooding.as_ref().unwrap().total_water(), 0.);
    assert!(plant(&dry).boilers.iter().all(|b| b.lit && b.kw > 0.));
    assert!(rpm(&w) > 0. && rpm(&w) < 0.9 * rpm(&dry));
}

#[test]
fn separate_exhaust_sources_and_valve_mass() {
    let mut w = trial();
    assert!(w.stoke(2));
    w.controls.thrust_n = 0.;
    let mut broken = w.clone();
    broken.steam = None;
    // Отодвигаем одну трубу на сантиметр по высоте. Вторая остаётся на месте.
    let blocks = &mut broken.hull.workbench.as_mut().unwrap().blocks;
    blocks.iter_mut().find(|b| b.id == 36).unwrap().at[2] += 1;
    broken.enable_steam();
    assert!(broken.stoke(2));
    for _ in 0..4 {
        broken.step();
        w.step();
    }
    let fresh = plant(&w).plume().collect::<Vec<_>>();
    assert_eq!(fresh.len(), 2);
    assert_eq!(
        plant(&broken).plume().map(|p| p.0).collect::<Vec<_>>(),
        [39]
    );
    for (i, p) in fresh.iter().enumerate() {
        let local = Vec3::new(1., [-1.4, 1.4][i], 10.85);
        let lip = w.origin_world() + w.body.orientation.transform_vector(&local);
        assert!((lip - p.3).norm() < 1e-8 && p.5 > 0.);
    }
    assert!(w.stoke(3));
    for _ in 0..150 * 120 {
        w.step();
    }
    let start = w.clock.time();
    let initial = plant(&w).boilers.iter().map(|b| b.vented).sum::<f64>();
    for _ in 0..120 {
        w.step();
    }
    let vent = plant(&w).boilers.iter().map(|b| b.vented).sum::<f64>() - initial;
    let shown = plant(&w)
        .plume()
        .filter(|p| p.5 < 0. && p.1 > start)
        .map(|p| -p.5 / 30.)
        .sum::<f64>();
    println!("Клапаны за секунду {vent:.8} кг, в шлейфе {shown:.8} кг");
    assert!(vent > 0. && (vent - shown).abs() < 1e-9);
    assert!(w.stoke(0));
    for _ in 0..120 * 9 {
        w.step();
    }
    assert!(plant(&w).plume().next().is_none());
}

#[test]
fn plume_follows_world_wind_after_ship_turns() {
    let mut w = trial();
    assert!(w.stoke(2));
    for _ in 0..4 {
        w.step();
    }
    let mut turned = w.clone();
    let mut gust = w.clone();
    turned.body.orientation = nalgebra::UnitQuaternion::from_axis_angle(&Vec3::z_axis(), 1.);
    turned.body.position.x += 10.;
    gust.wind_world = Vec3::new(-8., 0., 0.);
    for world in [&mut w, &mut turned, &mut gust] {
        for _ in 0..120 {
            world.step();
        }
    }
    let first = |w: &ShipWorld| plant(w).plume().next().unwrap().3;
    assert!((first(&w) - first(&turned)).norm() < 1e-8);
    assert!((first(&gust).x - first(&w).x + 8. * (1. - entrainment(1.))).abs() < 1e-8);
    assert!(
        (plant(&w).plume().last().unwrap().3 - plant(&turned).plume().last().unwrap().3).norm()
            > 5.
    );
}

#[test]
fn isolate_broken_branch_and_recover() {
    let mut w = trial();
    assert!(w.stoke(2));
    let initial = w.body.mass;
    let coal = plant(&w).coal();
    run(&mut w, 5);
    assert!(plant(&w).lever(0) > 0.99);
    assert!(w.pipe_order(3, 1, 2));
    assert!(!w.pipe_order(3, 1, 3));
    run(&mut w, 10);
    let p = plant(&w);
    let b = &p.boilers[0];
    let lost = p.lines[0].escaped;
    println!("Разрыв за 10 с: {lost:.4} кг, тяга {:.4}", p.lever(0));
    assert!(lost > 0. && b.steam == 0. && p.boilers[1].steam > 0.);
    assert!((p.lever(0) - 0.5_f64.powf(2. / 3.)).abs() < 1e-8);
    assert!((b.water + b.well + b.vented + lost - b.volume * 70.).abs() < 1e-6);
    let relief = p.boilers.iter().map(|b| b.vented).sum::<f64>();
    assert!((initial - w.body.mass - (coal - p.coal()) - lost - relief).abs() < 1e-5);
    assert!(w.pipe_order(3, 1, 0));
    run(&mut w, 1);
    assert_eq!(plant(&w).lines[0].escaped, lost);
    assert!(w.pipe_order(3, 1, 3));
    assert!(w.pipe_order(4, 1, 0));
    run(&mut w, 1);
    assert_eq!(plant(&w).lever(0), 0.);
    assert!(w.pipe_order(3, 1, 1));
    assert!(w.pipe_order(4, 1, 1));
    run(&mut w, 1);
    assert!(plant(&w).lever(0) > 0.99);
}

#[test]
fn narrow_line_and_invalid_route() {
    let mut w = trial();
    w.steam = None;
    let yard = w.hull.workbench.as_mut().unwrap();
    // При короткой трассе хватает и 15 мм. Сравниваем два одинаковых обхода.
    for pipe in yard.links.iter_mut().filter_map(|l| l.pipe.as_mut()) {
        let y = pipe.via_cm[0][1];
        pipe.via_cm.insert(2, [-140, y, 450]);
        pipe.via_cm.insert(3, [650, y, 450]);
    }
    yard.validate().unwrap();
    yard.links
        .iter_mut()
        .find_map(|l| l.pipe.as_mut())
        .unwrap()
        .diameter_mm = 15;
    w.enable_steam();
    assert!(w.stoke(2));
    run(&mut w, 2);
    let lines = plant(&w).line_report();
    let flow = |i: usize| lines[i]["flow"].as_f64().unwrap();
    assert!(flow(0) > 0. && flow(0) < flow(1));
    assert!(lines[0]["bar"].as_f64().unwrap() < lines[1]["bar"].as_f64().unwrap());
    let mut yard = w.hull.workbench.clone().unwrap();
    let pipe = yard.links.iter_mut().find_map(|l| l.pipe.as_mut()).unwrap();
    pipe.via_cm.push(*pipe.via_cm.last().unwrap());
    assert!(yard.validate().is_err());
}

fn with_header() -> ShipWorld {
    let mut w = trial();
    w.steam = None;
    for pipe in w
        .hull
        .workbench
        .as_mut()
        .unwrap()
        .links
        .iter_mut()
        .filter_map(|l| l.pipe.as_mut())
    {
        pipe.header = true;
    }
    w.enable_steam();
    assert!(w.stoke(2));
    w
}

#[test]
fn header_takes_over_only_available_power_and_keeps_mass_balance() {
    let mut w = with_header();
    let initial = w.body.mass;
    let coal = plant(&w).coal();
    run(&mut w, 4);
    let p = plant(&w);
    let full = p.boilers.iter().map(|b| b.kw).sum::<f64>();
    assert!(p.lines.iter().all(|l| l.flow > 0.));
    assert!(full > 0. && p.lever(0) > 0.999);
    assert!(w.pipe_order(3, 1, 2));
    run(&mut w, 10);
    let p = plant(&w);
    let lost = p.lines[0].escaped;
    println!(
        "Коллектор {:.5} бар, до разрыва {full:.4} кВт, после {:.4} кВт, потери {lost:.5} кг",
        p.headers[0].bar, p.boilers[1].kw
    );
    assert!(lost > 0. && p.lines[0].flow == 0.);
    assert!((full - p.boilers[1].kw).abs() < 1e-8);
    assert_eq!(p.boilers[1].steam, p.lines[1].flow);
    assert!(p.lever(0) > 0.999);
    assert!(!w.header_order(99, false));
    assert!(w.header_order(1, false));
    assert!(!w.header_order(1, false));
    run(&mut w, 1);
    let p = plant(&w);
    assert_eq!(p.lever(0), 0.);
    assert!(p.headers[0].bar > 0. && p.lines[0].escaped > lost);
    assert!(!w.pipe_order(3, 1, 3));
    assert!(w.pipe_order(3, 1, 0));
    let lost = plant(&w).lines[0].escaped;
    assert!(w.header_order(1, true));
    run(&mut w, 1);
    let p = plant(&w);
    assert!((p.lever(0) - 1.).abs() < 1e-9);
    assert_eq!(p.lines[0].escaped, lost);
    let relief = p.boilers.iter().map(|b| b.vented).sum::<f64>();
    assert!((initial - w.body.mass - (coal - p.coal()) - lost - relief).abs() < 1e-5);
    for b in &p.boilers {
        assert!((b.water + b.well + b.vented + b.escaped - b.volume * 70.).abs() < 1e-6);
    }
    assert!(w.pipe_order(4, 1, 0));
    run(&mut w, 1);
    assert_eq!(plant(&w).headers[0].bar, 0.);
    assert_eq!(plant(&w).lever(0), 0.);
}

#[test]
fn header_check_valve_and_cold_boiler() {
    let mut w = with_header();
    w.steam.as_mut().unwrap().boilers[0].temp = 150.;
    run(&mut w, 1);
    let p = plant(&w);
    assert!(p.headers[0].bar > pressure(p.boilers[0].temp));
    assert!(p.lines[0].flow == 0. && p.lines[1].flow > 0.);
    assert_eq!(p.boilers[0].water, p.boilers[0].volume * 70.);
    assert!(w.pipe_order(4, 1, 0));
    w.steam.as_mut().unwrap().boilers[0].temp = 112.;
    run(&mut w, 1);
    let p = plant(&w);
    assert!(p.lever(0) > 0. && p.lever(0) < 0.9);
    assert!(p.lines[0].flow > 0. && p.lines[1].flow == 0.);
}

#[test]
fn header_between_two_shafts_does_not_duplicate_capacity() {
    let mut one = with_header();
    one.pipe_order(3, 1, 0);
    one.steam.as_mut().unwrap().boilers[1].temp = 112.;
    let mut two = one.clone();
    let d = two.installed_drives.as_ref().unwrap()[0];
    two.installed_drives.as_mut().unwrap().push(d);
    let feed = plant(&two).feeds[0].clone();
    two.steam.as_mut().unwrap().feeds.push(feed);
    for w in [&mut one, &mut two] {
        w.tick_steam(DT);
    }
    assert!(plant(&one).lever(0) > 0.);
    assert!((plant(&one).lever(0).powf(1.5) - 2. * plant(&two).lever(0).powf(1.5)).abs() < 1e-9);
}

fn bilge_trial(z: i32) -> ShipWorld {
    use crate::geometry::{BilgePipe, Channel, Link};
    let mut w = trial();
    let yard = w.hull.workbench.as_mut().unwrap();
    let mut spare = yard.blocks.iter().find(|b| b.id == 5).unwrap().clone();
    spare.id = 40;
    spare.at = [-280, -195, 75];
    yard.blocks.push(spare);
    yard.links.push(Link {
        a: 40,
        b: 3,
        channel: Channel::Steam,
        pipe: None,
        bilge: Some(BilgePipe {
            manifold: None,
            via_cm: vec![[-250, -250, 110], [-250, -250, z]],
            diameter_mm: 120,
            open: true,
        }),
    });
    let net = FloodingNetwork::from_design(&w.hull, w.draft()).unwrap();
    assert_eq!(net.pumps.len(), 1);
    w.flooding = Some(net);
    w
}

#[test]
fn separate_bilge_uses_only_spent_steam_and_retains_water_below_intake() {
    use crate::flooding::steam_per_m3;
    let mut w = bilge_trial(80);
    // Эталон A·h относится к горизонтальному настилу и изолированному объёму.
    w.body.orientation = nalgebra::UnitQuaternion::identity();
    let net = w.flooding.as_mut().unwrap();
    net.clear_openings();
    net.inertial = false;
    let id = net.pumps[0].from;
    let c = &mut net.compartments[id];
    let expected = (0.80 - c.base_z) * c.plan_area();
    assert!(expected > 0.);
    c.water = expected + 0.01;
    net.power_budget_w = 0.;
    let start = net.total_water();
    w.tick_damage(DT);
    assert_eq!(w.flooding.as_ref().unwrap().balance.pumped, 0.);
    assert!(w.stoke(2));
    let mass = w.mass.mass;
    let coal = plant(&w).coal();
    for _ in 0..120 {
        w.tick_damage(DT);
        w.tick_steam(DT);
        let n = w.flooding.as_ref().unwrap();
        assert!(n.balance.residual().abs() < 1e-10);
    }
    let net = w.flooding.as_ref().unwrap();
    let d = net.pumps[0].bilge.unwrap();
    println!(
        "Осушение {start:.6} → {:.6}, остаток {expected:.6}, пар {:.7}",
        net.total_water(),
        d.consumed
    );
    assert!((d.total - 0.01).abs() < 1e-7);
    assert!((net.total_water() - expected).abs() < 1e-7);
    assert!((d.consumed - d.total * steam_per_m3(net.rho)).abs() < 1e-10);
    assert!((mass - w.mass.mass - (coal - plant(&w).coal()) - d.consumed).abs() < 1e-6);
    let b = &plant(&w).boilers[0];
    assert!((b.water + b.well + b.vented + d.consumed - b.volume * 70.).abs() < 1e-6);
    assert_eq!(net.energy_j, 0.);
}

#[test]
fn bilge_pressure_limit_is_shared_and_does_not_duplicate_propulsion() {
    let mut w = bilge_trial(76);
    assert!(w.stoke(2));
    let mut net = w.flooding.take().unwrap();
    let id = net.pumps[0].from;
    let a = net.compartments[id].plan_area();
    net.compartments[id].water = 0.15 * a;
    for _ in 0..5 {
        net.pumps.push(net.pumps[0].clone());
    }
    w.flooding = Some(net);
    w.tick_damage(DT);
    let n = w.flooding.as_ref().unwrap();
    let b = &plant(&w).boilers[0];
    let max = b.volume * 0.014;
    let spent = n
        .pumps
        .iter()
        .map(|p| p.bilge.unwrap().consumed)
        .sum::<f64>();
    assert!(spent > 0. && (spent / DT - max).abs() < 1e-9);
    w.tick_steam(DT);
    assert!(plant(&w).boilers[0].steam < 1e-10 && plant(&w).boilers[1].steam > 0.);
}

#[test]
fn bilge_follows_local_low_side_and_rejects_pickup_outside_hull() {
    let mut w = bilge_trial(80);
    assert!(w.stoke(2));
    for sign in [-1., 1.] {
        let mut net = w.flooding.clone().unwrap();
        let id = net.pumps[0].from;
        net.compartments[id].water = net.compartments[id].plan_area() * 0.06;
        net.up = Vec3::new(0., sign * 0.08, 1.).normalize();
        net.inertial = false;
        plant(&w).supply_bilges(&mut net, DT);
        net.step(DT);
        assert_eq!(net.balance.pumped > 0., sign > 0.);
    }
    let pump = |w: &mut ShipWorld, active| {
        let yard = w.hull.workbench.as_mut().unwrap();
        yard.blocks.iter_mut().find(|p| p.id == 40).unwrap().active = active;
    };
    pump(&mut w, false);
    let net = FloodingNetwork::from_design(&w.hull, w.draft()).unwrap();
    assert!(net.pumps.is_empty());
    pump(&mut w, true);
    let link = w.hull.workbench.as_mut().unwrap().links.last_mut().unwrap();
    link.bilge.as_mut().unwrap().via_cm[1][1] = 520;
    assert!(FloodingNetwork::from_design(&w.hull, w.draft()).is_err());
}

#[test]
fn flooded_boiler_runs_bilge_on_residual_pressure_then_stops() {
    let mut w = bilge_trial(76);
    assert!(w.stoke(2));
    w.body.orientation = nalgebra::UnitQuaternion::identity();
    let grate = plant(&w).boilers[0].grates[0];
    let net = w.flooding.as_mut().unwrap();
    net.clear_openings();
    net.inertial = false;
    for c in &mut net.compartments {
        if c.base_z <= grate.z && grate.z < c.base_z + c.height {
            c.water = c.plan_area() * (grate.z + 0.30 - c.base_z).min(c.height);
        }
    }
    let report = |w: &ShipWorld| w.flooding.as_ref().unwrap().pumps[0].bilge.unwrap();
    for second in 1..=35 {
        for _ in 0..120 {
            w.tick_damage(DT);
            w.tick_steam(DT);
        }
        let b = &plant(&w).boilers[0];
        let d = report(&w);
        assert!(b.wet && !b.lit && d.wet);
        if second == 1 {
            assert!(d.rate > 0. && d.consumed > 0.);
        }
    }
    let end = report(&w);
    assert_eq!(end.bar, 0.);
    assert_eq!(end.rate, 0.);
    w.tick_damage(DT);
    w.tick_steam(DT);
    assert_eq!(report(&w).consumed, end.consumed);
    assert_eq!(report(&w).total, end.total);
}

fn manifold_trial() -> ShipWorld {
    let h = Hull::from_json(include_str!(
        "../../../../../../shipyard-godot/blueprints/bilge_main.json"
    ))
    .unwrap();
    let (st, mp) = design_float(&h).unwrap();
    let rule = crate::hydrostatics::IntegrationRule::for_stations(&h.stations());
    let mut w = ShipWorld::from_float_state(h, mp, RHO_SEAWATER, DT, rule, st);
    w.enable_installed_drives();
    w.enable_steam();
    w.body.orientation = nalgebra::UnitQuaternion::identity();
    let mut net = FloodingNetwork::from_design(&w.hull, w.draft()).unwrap();
    assert_eq!(net.pumps.len(), 2);
    assert_ne!(net.pumps[0].from, net.pumps[1].from);
    net.inertial = false;
    net.clear_openings();
    for p in &net.pumps {
        let c = &mut net.compartments[p.from];
        c.water = c.plan_area() * 0.16;
    }
    w.flooding = Some(net);
    assert!(w.stoke(2));
    w
}

#[test]
fn manifold_reserve_draws_through_idle_pump_branch() {
    use crate::simulation::Order;
    let mut w = manifold_trial();
    let switch = |index, open| Order::SetIntake {
        index,
        branch: 0,
        open,
    };
    assert!(w.queue_order(switch(2, true), 1.).is_err());
    assert_eq!(switch(0, true).default_delay_s(), 5.);
    for stage in 0..5 {
        let n = w.flooding.as_mut().unwrap();
        switch(0, stage == 0 || stage >= 3).apply(n).unwrap();
        switch(1, stage == 1 || stage == 4).apply(n).unwrap();
        n.pumps[1].on = stage >= 3;
        if stage == 3 {
            w.steam.as_mut().unwrap().boilers[0].temp = 80.;
        }
        let start = n.total_water();
        w.tick_damage(DT);
        w.tick_steam(DT);
        let n = w.flooding.as_ref().unwrap();
        let a = n.pumps[0].intakes[0];
        let b = n.pumps[1].intakes[0];
        let x = n.pumps[0].bilge.unwrap();
        let y = n.pumps[1].bilge.unwrap();
        assert_eq!(a.rate > 0., a.open);
        assert_eq!(b.rate > 0., b.open);
        assert_eq!(x.rate > 0., stage < 2);
        assert_eq!(y.rate > 0., stage >= 3);
        assert!((x.rate + y.rate - a.rate - b.rate).abs() < 1e-10);
        assert!((x.total + y.total - a.total - b.total).abs() < 1e-10);
        assert!((start - n.total_water() - (x.rate + y.rate) * DT).abs() < 1e-10);
        assert!(n.balance.residual().abs() < 1e-10);
        assert!(
            (x.consumed + y.consumed - (a.total + b.total) * crate::flooding::steam_per_m3(n.rho))
                .abs()
                < 1e-10
        );
    }
}

#[test]
fn manifold_many_intakes_one_pump_no_crossflow_or_shared_power_gain() {
    use crate::geometry::SuctionBranch;
    let mut w = manifold_trial();
    let yard = w.hull.workbench.as_mut().unwrap();
    let source = yard
        .links
        .iter_mut()
        .find_map(|l| l.bilge.as_mut())
        .unwrap();
    let m = source.manifold.as_mut().unwrap();
    m.branches.push(SuctionBranch {
        via_cm: vec![[-120, 250, 76]],
        diameter_mm: 120,
        open: true,
    });
    let mut n = FloodingNetwork::from_design(&w.hull, w.draft()).unwrap();
    n.clear_openings();
    n.inertial = false;
    let j = n.pumps[1].from;
    let i = n.pumps[0].from;
    n.compartments[j].water = n.compartments[j].plan_area() * 0.13;
    n.pumps[0].on = false;
    w.flooding = Some(n);
    for stage in 0..3 {
        let n = w.flooding.as_mut().unwrap();
        n.pumps[0].on = stage > 0;
        n.pumps[1].on = stage == 2;
        w.tick_damage(DT);
        w.tick_steam(DT);
        let n = w.flooding.as_ref().unwrap();
        assert_eq!(n.compartments[i].water, 0.);
        assert_eq!(n.pumps[0].intakes[0].total, 0.);
        assert_eq!(n.pumps[0].intakes[1].rate > 0., stage > 0);
        assert_eq!(n.pumps[1].bilge.unwrap().rate > 0., stage == 2);
        let sum: f64 = n.pumps.iter().map(|p| p.bilge.unwrap().rate).sum();
        assert!((sum - n.pumps[0].intakes[1].rate).abs() < 1e-10);
    }
}

#[test]
fn coupling_air_displaces_water_consumes_steam_and_isolates() {
    use crate::flooding::steam_per_m3;
    let mut w = manifold_trial();
    let n = w.flooding.as_mut().unwrap();
    // Левый приёмник сухой, правый погружён.
    n.compartments[n.pumps[0].from].water = 0.;
    n.pumps[1].intakes[0].open = true;
    let mut sound = w.clone();
    sound.tick_damage(DT);
    let nominal = sound.flooding.as_ref().unwrap().balance.pumped;
    let n = w.flooding.as_mut().unwrap();
    n.pumps[0].intakes[0].damaged = true;
    let mut isolated = w.clone();
    isolated.flooding.as_mut().unwrap().pumps[0].intakes[0].open = false;
    isolated.tick_damage(DT);
    assert_eq!(isolated.flooding.as_ref().unwrap().balance.pumped, nominal);
    w.tick_damage(DT);
    let n = w.flooding.as_ref().unwrap();
    let v = n.balance.pumped;
    let b = n.pumps[0].bilge.unwrap();
    let left = n.pumps[0].intakes[0];
    println!(
        "Вода {:.2} → {:.2} л/с, воздух {:.2} л/с",
        nominal * 1000. / DT,
        b.rate * 1000.,
        b.air_rate * 1000.
    );
    assert!(v > 0. && v < nominal && left.air_rate > 0.);
    assert_eq!(left.total, 0.);
    assert_eq!(n.pumps[1].intakes[0].total, v);
    assert!((b.consumed - (v + left.air_rate * DT) * steam_per_m3(n.rho)).abs() < 1e-10);
    assert!(n.balance.residual().abs() < 1e-10);
    w.tick_steam(DT);
    w.flooding.as_mut().unwrap().pumps[1].intakes[0].open = false;
    w.tick_damage(DT);
    let n = w.flooding.as_ref().unwrap();
    let dry = n.pumps[0].bilge.unwrap();
    assert!(dry.air_rate > 0. && dry.consumed > b.consumed);
    assert_eq!(n.balance.pumped, 0.);
    assert_eq!(dry.total, b.total);
    w.tick_steam(DT);
    w.flooding.as_mut().unwrap().pumps[0].on = false;
    w.tick_damage(DT);
    let off = w.flooding.as_ref().unwrap().pumps[0].bilge.unwrap();
    assert_eq!(off.air_rate, 0.);
    assert_eq!(off.consumed, dry.consumed);
}

#[test]
fn coupling_covered_by_rising_water_changes_medium() {
    let mut w = manifold_trial();
    for depth in [0.07, 0.25, 0.07] {
        let n = w.flooding.as_mut().unwrap();
        n.pumps[0].intakes[0].damaged = true;
        let t = n.pumps[0].intakes[0];
        let c = &mut n.compartments[t.joint_cell];
        c.water = c.plan_area() * depth;
        w.tick_damage(DT);
        let n = w.flooding.as_ref().unwrap();
        let t = n.pumps[0].intakes[0];
        assert_eq!(t.air_rate > 0., depth < 0.15);
        assert_eq!(t.leak_rate > 0., depth > 0.15);
        assert_eq!(t.submerged, depth > 0.15);
        assert!(t.leak_rate <= t.rate && n.balance.residual().abs() < 1e-10);
        assert!((n.balance.pumped - t.rate * DT).abs() < 1e-10);
        w.tick_steam(DT);
    }
}

#[test]
fn coupling_impact_is_local_and_repair_needs_closed_valve() {
    use crate::{
        flooding::{ImpactEvent, ImpactShape},
        simulation::Order,
    };
    let mut w = manifold_trial();
    let left = |w: &ShipWorld| w.flooding.as_ref().unwrap().pumps[0].intakes[0];
    let event = ImpactEvent {
        position: Vec3::from(left(&w).joint),
        normal: Vec3::new(0., -1., 0.),
        velocity_ms: Vec3::new(0., 300., 0.),
        mass_kg: 20.,
        shape: ImpactShape::Shell,
        timestamp_s: 2. * DT,
    };
    assert!(!w.queue_impact(event).unwrap().breaches.is_empty());
    w.step();
    assert!(!left(&w).damaged);
    w.step();
    w.step();
    assert!(left(&w).damaged);
    assert!(!w.flooding.as_ref().unwrap().pumps[1].intakes[0].damaged);
    let repair = Order::Coupling {
        index: 0,
        branch: 0,
        damaged: false,
    };
    let valve = |open| Order::SetIntake {
        index: 0,
        branch: 0,
        open,
    };
    assert_eq!(repair.default_delay_s(), 30.);
    assert!(w.queue_order(repair, 0.).is_err());
    w.queue_order(valve(false), 0.).unwrap();
    w.step();
    w.queue_order(repair, DT).unwrap();
    assert!(w.queue_order(valve(true), 0.).is_err());
    w.step();
    assert!(left(&w).damaged);
    w.step();
    assert!(!left(&w).damaged && !left(&w).open);
}
