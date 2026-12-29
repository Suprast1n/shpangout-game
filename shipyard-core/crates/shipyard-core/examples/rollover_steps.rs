//! Секунды 87–94 аварии «Высокий груз» с разными шагами.
//! --compare дополнительно меняет только модель контакта в копии снимка.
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
    let contact = net.wall_contact;
    let (base, _) = save.restore(world.with_flooding(net, ImpactMaterials::default()))?;
    sweep(&base, contact)?;
    if std::env::args_os().nth(2).is_some_and(|x| x == "--compare") {
        println!("Тот же снимок с переключением модели на 87-й секунде");
        sweep(&base, !contact)?;
    }
    Ok(())
}

fn sweep(base: &ShipWorld, contact: bool) -> Result<(), Box<dyn Error>> {
    println!(
        "{}",
        if contact {
            "Набег на стенки"
        } else {
            "Прежняя модель 9ca8631"
        }
    );
    println!(
        "Гц   Крен 90°, с   Мин. кН·м   Макс. кН·м   Интеграл 90–110°, кН·м·с   Вода на 94 с, м³   Макс. сила на одной грани подволока, Н"
    );
    let mut peaks = Vec::new();
    for hz in [120, 240, 480, 960, 1920, 3840] {
        let mut w = base.clone();
        w.flooding.as_mut().ok_or("Нет схемы трюма")?.wall_contact = contact;
        w.clock.dt = 1. / hz as f64;
        // Первые 5 с — успокоение. При смене dt сохраняем фазу внешней волны.
        w.clock.tick = 92 * hz;
        let mut t90 = None;
        let mut ceiling = 0_f64;
        let (mut low, mut high, mut integral) = (f64::INFINITY, f64::NEG_INFINITY, 0.);
        for tick in 1..=7 * hz {
            w.step();
            let heel = w.attitude().0.abs().to_degrees();
            if heel >= 90. && t90.is_none() {
                t90 = Some(87. + tick as f64 * w.clock.dt);
            }
            let net = w.flooding.as_ref().ok_or("Нет данных затопления")?;
            for hit in net.turning_contacts() {
                let force = hit.impulse / w.clock.dt;
                if !force.is_finite()
                    || !hit.pressure.is_finite()
                    || !hit.area.is_finite()
                    || (hit.pressure * hit.area - force).abs() > 1e-6
                {
                    return Err(format!("Невязка силы в помещении {} при {hz} Гц", hit.room).into());
                }
                if hit.face == 5 {
                    ceiling = ceiling.max(force);
                }
            }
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
        let load = if contact {
            format!("{ceiling:.2}")
        } else {
            "—".to_string()
        };
        println!(
            "{hz:3} {time:12.6} {low:11.3} {high:12.3} {integral:25.4} {water:17.5} {load:>16}"
        );
        peaks.push((-low, high, ceiling));
    }
    // Только для условий «Высокого груза» с открытым окном. Смотрим
    // весь диапазон шагов, включая два шага короче внутреннего шага контакта.
    if contact {
        for k in 0..3 {
            let values = peaks.iter().map(|&(a, b, c)| [a, b, c][k]);
            let min = values.clone().fold(f64::INFINITY, f64::min);
            let max = values.fold(f64::NEG_INFINITY, f64::max);
            if min <= 0. || max > 1.02 * min {
                return Err("Разброс пиков момента или силы больше 2%".into());
            }
        }
    }
    Ok(())
}
