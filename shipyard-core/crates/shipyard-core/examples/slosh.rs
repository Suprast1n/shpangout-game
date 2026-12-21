//! Один корпус, одинаковые волны и объём воды. Меняется только инерция поверхности.
use shipyard_core::{
    flooding::{Compartment, FloodingNetwork, ImpactMaterials},
    geometry::Hull,
    hydrostatics::{IntegrationRule, MassProperties, Vec3},
    simulation::{Damping, ShipWorld},
    wave::{Spectrum, SpectrumModel, WaveField},
    GRAVITY, RHO_SEAWATER,
};
use std::f64::consts::{FRAC_PI_2, TAU};
fn trial(hz: usize, inertial: bool, waves: WaveField) -> shipyard_core::Result<ShipWorld> {
    let hull = Hull::barge("Баржа", 20., 6., 3., 11);
    let m = 123000.;
    let mut w = ShipWorld::at_equilibrium(
        hull,
        MassProperties::new(m, 1.5),
        RHO_SEAWATER,
        1. / hz as f64,
        IntegrationRule::Trapezoid,
    )?;
    w.damping.linear = Vec3::new(
        m * 0.15,
        m * 0.5,
        Damping::heave_fraction(m, RHO_SEAWATER, 120., 0.25),
    );
    w.damping.angular = Vec3::new(m * 25., m * 25., m * 10.);
    let mut n = FloodingNetwork::new(1.);
    n.spatial = true;
    n.inertial = inertial;
    n.add_compartment(
        Compartment::new("Трюм", 6., 5.6, 0.1, 2.7)
            .at_x(-3.)
            .with_water(23.52),
    );
    w.set_wave_field(waves);
    Ok(w.with_flooding(n, ImpactMaterials::default()))
}
fn main() -> Result<(), Box<dyn std::error::Error>> {
    let hz = std::env::args()
        .nth(1)
        .map(|v| v.parse())
        .transpose()?
        .unwrap_or(120usize);
    if !(30..=960).contains(&hz) {
        return Err("частота 30–960 Гц".into());
    }
    let fetch = std::env::args()
        .nth(2)
        .map(|v| v.parse())
        .transpose()?
        .unwrap_or(125000_f64);
    if !(1000.0..=500000.).contains(&fetch) {
        return Err("разгон волн 1–500 км в метрах".into());
    }
    let mut spec = Spectrum::new(SpectrumModel::JonswapLite, 18., fetch, 42);
    spec.mean_direction = FRAC_PI_2;
    println!("period_s,time_s,static_deg,dynamic_deg,static_y_m,dynamic_y_m");
    for period in [0., 2.5, 3., 3.5, 4., 4.5, 5., 6., 8.] {
        let waves = if period == 0. {
            spec.generate()
        } else {
            WaveField::monochromatic(GRAVITY * period * period / TAU, FRAC_PI_2, 0.3, 0., 0.)
        };
        let mut runs = [
            trial(hz, false, waves.clone())?,
            trial(hz, true, waves.clone())?,
        ];
        let mut peak = [0.0_f64; 2];
        let mut sum = [0.; 2];
        let mut count = 0;
        for tick in 1..=90 * hz {
            let mut roll = [0.; 2];
            let mut y = [0.; 2];
            for (i, w) in runs.iter_mut().enumerate() {
                w.step();
                let n = w.flooding.as_ref().unwrap();
                assert_eq!(n.total_water(), 23.52);
                roll[i] = w.attitude().0.to_degrees();
                y[i] = n.water_center().unwrap().y;
                if tick > 30 * hz {
                    peak[i] = peak[i].max(roll[i].abs());
                    sum[i] += roll[i].powi(2);
                }
            }
            if tick > 30 * hz {
                count += 1;
            }
            if tick % (hz / 10) == 0 {
                println!(
                    "{period},{:.3},{:.6},{:.6},{:.6},{:.6}",
                    tick as f64 / hz as f64,
                    roll[0],
                    roll[1],
                    y[0],
                    y[1]
                );
            }
        }
        eprintln!(
            "T={period} Hs={:.3} пик {:.5?} СКЗ {:.5?}",
            waves.significant_height(),
            peak,
            sum.map(|v| (v / count as f64).sqrt())
        );
    }
    Ok(())
}
