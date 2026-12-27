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
