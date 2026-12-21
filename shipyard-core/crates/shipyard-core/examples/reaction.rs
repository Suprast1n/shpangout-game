//! Свободная качка баржи с поперечным проходом. В паре меняется только реакция течения.
use nalgebra::UnitQuaternion;
use shipyard_core::{
    flooding::{Compartment, FloodingNetwork, ImpactMaterials, Opening, OpeningKind, Port},
    geometry::Hull,
    hydrostatics::{IntegrationRule, MassProperties, Vec3},
    simulation::{Damping, ShipWorld},
    RHO_SEAWATER,
};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    println!("hz,feedback,time_s,heel_deg,sway_kn,roll_knm,water_m3,flow_m3s");
    for hz in [120, 240] {
        for feedback in [false, true] {
            let mut n = FloodingNetwork::new(1.);
            n.spatial = true;
            n.inertial = true;
            n.shallow_water = true;
            n.current_feedback = feedback;
            for i in 0..12 {
                let mut c = Compartment::new("Проход", 4., 0.5, 0.1, 2.8)
                    .at_x(-2.)
                    .with_water(1.);
                c.y_center = (i as f64 - 5.5) * 0.5;
                n.add_compartment(c);
                if i > 0 {
                    let mut o = Opening::new(
                        "Проход",
                        Port::Compartment(i - 1),
                        Port::Compartment(i),
                        11.2,
                        1.5,
                        OpeningKind::Passage,
                    );
                    o.span = 2.8;
                    o.xy = Some([0., (i as f64 - 6.) * 0.5]);
                    n.add_opening(o);
                }
            }
            let m = RHO_SEAWATER * 120.;
            let mut w = ShipWorld::at_equilibrium(
                Hull::barge("Баржа", 20., 6., 3., 11),
                MassProperties::new(m, 1.5),
                RHO_SEAWATER,
                1. / hz as f64,
                IntegrationRule::Trapezoid,
            )?
            .with_flooding(n, ImpactMaterials::default());
            w.damping.linear = Vec3::new(
                m * 0.15,
                m * 0.5,
                Damping::heave_fraction(m, RHO_SEAWATER, 120., 0.25),
            );
            w.damping.angular = Vec3::new(m * 2., m * 25., m * 10.);
            w.body.orientation =
                UnitQuaternion::from_axis_angle(&Vec3::x_axis(), -5_f64.to_radians());
            w.body.position.z -= 0.1;
            for tick in 1..=12 * hz {
                w.step();
                let n = w.flooding.as_ref().ok_or("нет воды")?;
                let (force, torque) = n.current_load_at(w.loaded_mass().cg());
                println!(
                    "{hz},{feedback},{:.6},{:.8},{:.8},{:.8},{:.10},{:.8}",
                    tick as f64 / hz as f64,
                    w.attitude().0.to_degrees(),
                    force.y / 1000.,
                    -torque.x / 1000.,
                    n.total_water(),
                    n.openings[5].moved
                );
            }
        }
    }
    Ok(())
}
