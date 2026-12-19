//! Бортовой коридор. Один исходный чертёж, одинаковые условия для всех течей.
//! Группировка по проходам нужна только для журнала, решатель её не видит.
use shipyard_core::{
    flooding::{FloodingNetwork, ImpactMaterials, OpeningKind, Port},
    geometry::{Component, Hull},
    hydrostatics::{design_float, IntegrationRule, Vec3},
    simulation::{Damping, Order, ShipWorld},
    Spectrum, SpectrumModel, RHO_SEAWATER,
};
type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

fn launch(high: bool, hz: usize) -> Result<ShipWorld> {
    let mut hull = Hull::from_json(include_str!(
        "../../../../shipyard-godot/blueprints/corridors.json"
    ))?;
    if high {
        // Меняем местами сплошную сталь и панель в поясах одинакового размера.
        for b in &mut hull.workbench.as_mut().ok_or("нет сборки")?.blocks {
            match b.id {
                2 | 5 => b.kind = Component::Block,
                4 | 7 => b.kind = Component::Solid,
                _ => (),
            }
        }
        hull.rebuild_blocks()?;
    }
    let (_, mass) = design_float(&hull)?;
    let rule = IntegrationRule::for_stations(&hull.stations());
    let mut w = ShipWorld::at_equilibrium(hull, mass, RHO_SEAWATER, 1. / hz as f64, rule)?;
    let m = w.mass.mass;
    w.damping.linear = Vec3::new(
        m * 0.15,
        m * 0.5,
        Damping::heave_fraction(m, RHO_SEAWATER, w.hull.length() * w.hull.breadth(), 0.25),
    );
    w.damping.angular = Vec3::new(m * 25., m * 25., m * 10.);
    Ok(w)
}

fn main() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let case = args.next().unwrap_or_else(|| "port".into());
    let hz: usize = args.next().map(|x| x.parse()).transpose()?.unwrap_or(120);
    if !matches!(hz, 120 | 240) || args.next().is_some() {
        return Err("ожидается вариант и частота 120 или 240 Гц".into());
    }
    let lane = match case.as_str() {
        "port" | "close" | "high" | "storm" | "high-storm" => -1.,
        "center" => 0.,
        "starboard" => 1.,
        _ => return Err("варианты port, center, starboard, close, high, storm, high-storm".into()),
    };
    let storm = matches!(case.as_str(), "storm" | "high-storm");
    let mut w = launch(matches!(case.as_str(), "high" | "high-storm"), hz)?;
    let mut net = FloodingNetwork::from_design(&w.hull, w.draft())?;
    let inlet = net
        .compartments
        .iter()
        .position(|c| (c.center().x + 10.5).abs() < 0.01 && (c.y_center - lane * 2.02).abs() < 0.01)
        .ok_or("не найдена ячейка пробоины")?;
    let hole = net.breach(inlet, 0.2, net.compartments[inlet].base_z + 0.08);
    let gate = net
        .openings
        .iter()
        .position(|o| {
            o.kind == OpeningKind::Door && (net.opening_center(o).y - lane * 2.02).abs() < 0.01
        })
        .ok_or("нет двери в выбранном проходе")?;
    eprintln!(
        "масса {} кг, KG {} м, осадка {} м, ячейка №{}, дверь {gate}, ячеек {}, открыта {}, GM {} м",
        w.mass.mass,
        w.mass.kg,
        w.draft(),
        inlet + 1,
        net.compartments.len(),
        net.openings[gate].open,
        w.last_hydro.gm(w.mass.kg)
    );
    w = w
        .with_flooding(net, ImpactMaterials::default())
        .with_structure(vec![])?;
    if case == "close" {
        let close = Order::SetOpening {
            index: gate,
            open: false,
        };
        w.queue_order(close, close.default_delay_s())?;
    }
    let mut balance = 0.;
    let mut maxerr = 0.0_f64;
    let mut events = [false; 6];
    println!("time_s,port_lane_m3,center_lane_m3,starboard_lane_m3,fore_m3,water_y_m,heel_deg,trim_deg,draft_m,breach_m3s,other_m3s,gate_m3s,port_m3,starboard_m3,port_clearance_m,starboard_clearance_m");
    for tick in 1..=450 * hz {
        if storm && tick == 360 * hz + 1 {
            let mut field = Spectrum::new(SpectrumModel::JonswapLite, 18., 125000., 42);
            field.mean_direction = std::f64::consts::FRAC_PI_2;
            w.set_wave_field(field.generate());
        }
        w.step();
        let n = w.flooding.as_ref().ok_or("нет графа")?;
        let (heel, trim) = w.attitude();
        let heel = heel.to_degrees();
        let trim = trim.to_degrees();
        let mut v = [0.; 3];
        let mut fore = 0.;
        let mut bow = 0.;
        for c in &n.compartments {
            let range = if c.y_center < -1. {
                0
            } else if c.y_center > 1. {
                2
            } else {
                1
            };
            v[range] += c.water;
            if c.center().x > 0. {
                fore += c.water;
            }
            if c.center().x > 15. {
                bow += c.water;
            }
        }
        let mut other = 0.;
        for (i, o) in n.openings.iter().enumerate() {
            if i != hole {
                if o.a == Port::Sea {
                    other += o.moved;
                } else if o.b == Port::Sea {
                    other -= o.moved;
                }
            }
        }
        let q = n.openings[hole].moved;
        balance += (q + other) / hz as f64;
        maxerr = maxerr.max((n.total_water() - balance).abs());
        let t = tick as f64 / hz as f64;
        let stop = heel.abs() >= 90. || trim.abs() >= 60. || w.draft() > w.hull.depth() * 2.;
        let mut print =
            stop || tick % (hz * 5) == 0 || (storm && tick > 360 * hz && tick % (hz / 4) == 0);
        for (i, trigger) in [
            fore > 0.001,
            bow > 0.001,
            heel.abs() >= 10.,
            other > 1e-6,
            heel.abs() >= 30.,
            heel.abs() >= 90.,
        ]
        .iter()
        .enumerate()
        {
            if *trigger && !events[i] {
                events[i] = true;
                print = true;
                eprintln!(
                    "{t:.4} {} {:?}",
                    [
                        "литр за дверью",
                        "литр в носу",
                        "10°",
                        "заливание",
                        "30°",
                        "90°"
                    ][i],
                    v
                );
            }
        }
        if print {
            let [port, starboard] = n.water_by_side();
            let [left, right] = n
                .gunwale_clearance()
                .map(|gap| gap.ok_or("нет кромки борта"));
            println!(
                concat!(
                    "{:.5},{:.6},{:.6},{:.6},{:.6},{:.6},{:.5},{:.5},{:.6},",
                    "{:.6},{:.6},{:.6},{:.6},{:.6},{:.6},{:.6}"
                ),
                t,
                v[0],
                v[1],
                v[2],
                fore,
                n.water_center().unwrap_or_default().y,
                heel,
                trim,
                w.draft(),
                q,
                other,
                -n.openings[gate].moved,
                port,
                starboard,
                left?,
                right?
            );
        }
        if stop {
            break;
        }
    }
    eprintln!("невязка {maxerr} м³, хеш {:016x}", w.state_hash());
    if !maxerr.is_finite() || maxerr > 1e-7 {
        return Err("нарушен баланс воды".into());
    }
    Ok(())
}
