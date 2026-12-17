//! Свободный дифферент, штиль, одна пробоина. Вывод — CSV.
//! Запуск из shipyard-core: cargo run --release -p shipyard-core --example cascade
use shipyard_core::{
    flooding::{FloodingNetwork, ImpactMaterials, OpeningKind, Port},
    geometry::{Component, Hull, Stock},
    hydrostatics::{design_float, IntegrationRule, Vec3},
    simulation::{Damping, ShipWorld},
    Spectrum, SpectrumModel, RHO_SEAWATER,
};
fn main() -> Result<(), Box<dyn std::error::Error>> {
    let path = std::env::args()
        .nth(1)
        .unwrap_or_else(|| "../shipyard-godot/blueprints/cascade.json".into());
    let mut hull = Hull::from_json(&std::fs::read_to_string(path)?)?;
    let mode = std::env::args().nth(2).unwrap_or_default();
    let w = hull.workbench.as_mut().ok_or("нужен стапель")?;
    let serial = w.blocks.iter().map(|b| b.id).max().ok_or("нет блоков")? + 1;
    let base = w
        .blocks
        .iter_mut()
        .find(|b| b.at[2] == 0 && matches!(b.size, [1824, 620, 12] | [3624, 620, 12]))
        .ok_or("ожидалось днище примера «Три отсека»")?;
    let bay_cm = (base.size[0] - 24) / 3;
    let half = bay_cm as f64 / 200.;
    let hz = if mode.ends_with("fine") { 240 } else { 120 };
    match mode.as_str() {
        "light" => base.kind = Component::Block,
        "trim" => {
            // Облегчаем корму до первой переборки, не меняя габаритов.
            let mut rest = base.clone();
            rest.id = serial;
            rest.at[0] = -bay_cm / 2 - 2;
            rest.size[0] -= bay_cm + 10;
            base.size[0] = bay_cm + 10;
            base.material = Stock::Aluminum;
            w.blocks.push(rest);
        }
        "" | "fine" | "storm" | "storm-fine" => (),
        _ => return Err("режим light, trim, fine, storm, storm-fine или без параметра".into()),
    }
    hull.rebuild_blocks()?;
    let (_, mass) = design_float(&hull)?;
    let rule = IntegrationRule::for_stations(&hull.stations());
    let mut w = ShipWorld::at_equilibrium(hull, mass, RHO_SEAWATER, 1. / hz as f64, rule)?;
    let m = w.mass.mass;
    let awp = w.hull.length() * w.hull.breadth();
    w.damping.linear.z = Damping::heave_fraction(m, RHO_SEAWATER, awp, 0.25);
    w.damping.linear.x = m * 0.15;
    w.damping.linear.y = m * 0.5;
    w.damping.angular = Vec3::new(m * 25., m * 25., m * 10.);
    let mut net = FloodingNetwork::from_design(&w.hull, w.draft())?;
    let inlet = net
        .compartments
        .iter()
        .position(|c| {
            c.contains_x(-2. * half - 0.02) && c.y_center.abs() <= c.breadth * 0.5 && c.base_z < 0.2
        })
        .ok_or("нет ячейки для пробоины")?;
    let hole = net.breach(inlet, 0.02, 0.2);
    eprintln!(
        "масса {m} кг, осадка {} м, ячейка {inlet}, пробоина {hole}",
        w.draft()
    );
    w = w
        .with_flooding(net, ImpactMaterials::default())
        .with_structure(vec![])?;
    let mut logged = hole + 1;
    let mut started = [false; 6];
    let mut balance = 0.;
    let mut max_err: f64 = 0.;
    println!("seconds,stern_m3,middle_m3,bow_m3,over_walls_m3,draft_m,trim_deg,heel_deg,breach_m3s,other_sea_m3s,into_middle_m3s,into_bow_m3s,direct_bow_m3s");
    let storm = mode.starts_with("storm");
    let seconds = if storm {
        1210
    } else if mode == "light" {
        120
    } else {
        5400
    };
    for tick in 1..=seconds * hz {
        if storm && tick == 1200 * hz + 1 {
            let mut field = Spectrum::new(SpectrumModel::JonswapLite, 18., 125000., 42);
            field.mean_direction = std::f64::consts::FRAC_PI_2;
            w.set_wave_field(field.generate());
        }
        w.step();
        let n = w.flooding.as_ref().unwrap();
        // В шторм приток через разрыв нельзя приписывать переливу через переборку.
        for o in n.openings.iter().skip(logged) {
            if o.kind == OpeningKind::Breach {
                eprintln!(
                    "t={:.4} {}  площадь {:.3} м²  {:?} → {:?}",
                    tick as f64 / hz as f64,
                    o.name,
                    o.area,
                    o.a,
                    o.b
                );
            }
        }
        logged = n.openings.len();
        let (heel, trim) = w.attitude();
        let mut v = [0.; 4];
        let mut q = [0.; 5];
        let bay = |idx: usize| {
            let x = n.compartments[idx].center().x;
            if x < -half - 0.02 {
                0
            } else if x.abs() < half {
                1
            } else if x > half + 0.02 {
                2
            } else {
                3
            }
        };
        for (i, c) in n.compartments.iter().enumerate() {
            v[bay(i)] += c.water;
        }
        for o in &n.openings {
            // Независимая сверка притока с моря прямо в нос или на вторую стенку.
            for (p, r, rate) in [(o.a, o.b, o.moved), (o.b, o.a, -o.moved)] {
                if let (Port::Sea, Port::Compartment(j)) = (p, r) {
                    if n.compartments[j].center().x > half {
                        q[4] += rate.max(0.);
                    }
                }
            }
            match (o.a, o.b) {
                (Port::Sea, _) => q[usize::from(o.kind != OpeningKind::Breach)] += o.moved,
                (_, Port::Sea) => q[1] -= o.moved,
                (Port::Compartment(a), Port::Compartment(b)) => {
                    for (i, j, rate) in [(a, b, o.moved), (b, a, -o.moved)] {
                        if bay(i) == 3 && bay(j) == 1 && n.compartments[i].center().x < 0. {
                            q[2] += rate;
                        }
                        if bay(i) == 3 && bay(j) == 2 {
                            q[3] += rate;
                        }
                    }
                }
            }
        }
        balance += (q[0] + q[1]) / hz as f64;
        max_err = max_err.max((balance - n.total_water()).abs());
        let t = tick as f64 / hz as f64;
        let trim = trim.to_degrees();
        let heel = heel.to_degrees();
        let mut print = tick == 1 || tick % (5 * hz) == 0 || (q[1] > 0.1 && tick % (hz / 10) == 0);
        for (i, test) in [
            q[2] > 1e-8,
            q[3] > 1e-8,
            q[1] > 1e-8,
            v[1] > 0.001,
            v[2] > 0.001,
            q[4] > 1e-8,
        ]
        .into_iter()
        .enumerate()
        {
            if test && !started[i] {
                started[i] = true;
                print = true;
                eprintln!(
                    "t={t:.4} {} V={v:?} Q={q:?}",
                    [
                        "I → II",
                        "II → III",
                        "море через борт",
                        "литр во II",
                        "литр в III",
                        "море в носовой части"
                    ][i]
                );
            }
        }
        if storm && tick >= 1200 * hz {
            print |= tick % (hz / 8) == 0;
            if tick == 1200 * hz + 39 * (hz / 8) {
                for (i, c) in n.compartments.iter().enumerate() {
                    if bay(i) == 1 {
                        eprintln!(
                            "II №{} x={:.3} y={:.3} V={:.6} h={:.6}",
                            i + 1,
                            c.center().x,
                            c.y_center,
                            c.water,
                            c.water / c.plan_area()
                        );
                    }
                }
            }
        }
        if print {
            println!(
                "{t:.5},{:.8},{:.8},{:.8},{:.8},{:.6},{trim:.6},{heel:.6},{:.8},{:.8},{:.8},{:.8},{:.8}",
                v[0],
                v[1],
                v[2],
                v[3],
                w.draft(),
                q[0],
                q[1],
                q[2],
                q[3], q[4]
            );
        }
        if !storm && (w.draft() > 5.0 || heel.abs() > 45. || trim.abs() > 45.) {
            break;
        }
    }
    eprintln!(
        "баланс {max_err} м³, тик {}, хеш {:016x}",
        w.clock.tick,
        w.state_hash()
    );
    if max_err > 1e-7 || !max_err.is_finite() {
        return Err("нарушен баланс воды".into());
    }
    Ok(())
}
