//! Последние семь секунд аварии «Высокий груз» с разными шагами.
//! Вход — снимок ROLLOVER_SNAPSHOT из acceptance_baffles.gd.
//! Состояние до 87-й секунды и все его хеши проверяются на штатных 120 Гц.
use shipyard_core::flooding::{FloodingNetwork, ImpactMaterials};
use shipyard_core::geometry::Hull;
use shipyard_core::hydrostatics::{IntegrationRule, MassProperties, Vec3};
use shipyard_core::simulation::{Damping, ShipWorld, TrialSave};
use shipyard_core::RHO_SEAWATER;
use std::error::Error;

fn main() -> Result<(), Box<dyn Error>> {
    let path = std::env::args_os()
        .nth(1)
        .ok_or("Укажи путь к снимку на 87-й секунде")?;
    let save = TrialSave::decode(&std::fs::read_to_string(path)?)?;
    let r = &save.recipe;
    let hull = Hull::from_json(&r.blueprint_json)?;
    hull.validate()?;
    let rule = IntegrationRule::for_stations(&hull.stations());
    let mass = r.mass_kg;
    let mut world = ShipWorld::at_equilibrium(
        hull,
        MassProperties::new(mass, r.kg),
        RHO_SEAWATER,
        1. / 120.,
        rule,
    )?;
    // Те же коэффициенты демонстрационной баржи, что в ShipSim::build_world.
    let awp = world.hull.length() * world.hull.breadth();
    world.damping.linear = Vec3::new(
        mass * 0.15,
        mass * 0.5,
        Damping::heave_fraction(mass, RHO_SEAWATER, awp, 0.25),
    );
    world.damping.angular = Vec3::new(mass * 25., mass * 25., mass * 10.);
    let net: FloodingNetwork =
        serde_json::from_str(r.flooding_json.as_deref().ok_or("Нет схемы трюма")?)?;
    net.validate()?;
    if !net.large_angles || save.log.hashes.len() != 92 * 120 {
        return Err("Нужен снимок нового опыта на 87-й секунде после включения волнения".into());
    }
    let (base, _) = save.restore(world.with_flooding(net, ImpactMaterials::default()))?;
    println!(
        "Гц   Крен 90°, с   Мин. кН·м   Макс. кН·м   Интеграл 90–110°, кН·м·с   Вода на 94 с, м³"
    );
    for hz in [120, 240, 480, 960] {
        let mut w = base.clone();
        w.clock.dt = 1. / hz as f64;
        // Первые 5 с — успокоение. При смене dt сохраняем фазу внешней волны.
        w.clock.tick = 92 * hz;
        let mut t90 = None;
        let (mut low, mut high, mut integral) = (f64::INFINITY, f64::NEG_INFINITY, 0.);
        for tick in 1..=7 * hz {
            w.step();
            let heel = w.attitude().0.abs().to_degrees();
            if heel >= 90. && t90.is_none() {
                t90 = Some(87. + tick as f64 * w.clock.dt);
            }
            let net = w.flooding.as_ref().ok_or("Нет данных затопления")?;
            let torque = net.current_load_at(w.mass.cg()).1.x * 0.001;
            if !heel.is_finite() || !torque.is_finite() || net.balance.residual().abs() > 1e-8 {
                return Err(
                    format!("Нарушение баланса или нечисловое значение при {hz} Гц").into(),
                );
            }
            low = low.min(torque);
            high = high.max(torque);
            if heel > 90. && heel < 110. {
                integral += torque * w.clock.dt;
            }
        }
        let time = t90.ok_or("Крен не достиг 90°")?;
        let water = w.flooding.as_ref().ok_or("Нет объёма воды")?.total_water();
        println!("{hz:3} {time:12.6} {low:11.3} {high:12.3} {integral:25.4} {water:17.5}");
    }
    Ok(())
}
