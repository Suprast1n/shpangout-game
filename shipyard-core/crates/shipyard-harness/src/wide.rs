//! Поперечная качка в прямоугольном трюме. В испытании задан сам крен,
//! чтобы отделить первую моду воды от собственной качки корпуса.
use shipyard_core::flooding::{Compartment, FloodingNetwork};
use shipyard_core::hydrostatics::Vec3;
use shipyard_core::{GRAVITY, RHO_SEAWATER};
use std::f64::consts::{PI, TAU};

fn tank(parts: usize) -> FloodingNetwork {
    let mut n = FloodingNetwork::new(0.);
    n.spatial = true;
    n.flow_floor = Some(0.);
    n.floor_reflection = true;
    n.floor_meeting = true;
    n.distributed_inertia = true;
    n.current_feedback = true;
    let b = 6. / parts as f64;
    for i in 0..parts {
        // Один продольный ряд при одинаковом по длине возбуждении.
        let mut c = Compartment::new("Трюм", 0.3, b, 0., 3.)
            .at_x(-0.15)
            .with_water(b * 0.3 * 0.4);
        c.y_center = -3. + b * (i as f64 + 0.5);
        n.add_compartment(c);
    }
    n
}

pub(super) fn check(add: &mut impl FnMut(&'static str, &str, &'static str, f64, f64, f64)) {
    let dt = 1. / 120.;
    let mut n = tank(1);
    n.step(dt);
    let pivot = Vec3::new(0., 0., 0.2);
    let inertia = n.floor_inertia_at(0, pivot).unwrap_or_default();
    let mass = RHO_SEAWATER * 0.72;
    add(
        "Широкий трюм",
        "Инерция крена",
        "кг·м²",
        inertia.x,
        mass * (36. + 0.16) / 12.,
        1e-9,
    );
    for parts in [1, 3] {
        let mut n = tank(parts);
        let b = 6. / parts as f64;
        n.up = Vec3::new(0., -0.005, 1.).normalize();
        n.run(90., dt);
        // Линейный клин, вся площадь смочена. Сдвиг получен интегрированием y·h(y).
        let shift = n.water_center().unwrap_or_default().y;
        add(
            "Клин",
            &format!("Сдвиг ЦТ при B = {b} м"),
            "м",
            shift,
            b * b * 0.005 / (12. * 0.4),
            0.00025,
        );
        let [left, right] = n.water_by_side();
        add(
            "Клин",
            &format!("Разность объёмов, B = {b} м"),
            "м³",
            right - left,
            0.3 * 0.005 * b * b / 4.,
            0.00015,
        );
        add(
            "Клин",
            &format!("Баланс, B = {b} м"),
            "м³",
            left + right,
            0.72,
            1e-10,
        );
    }

    let k = PI / 6.;
    let theory = TAU / (GRAVITY * k * (k * 0.4).tanh()).sqrt();
    let mut peak = (0., 0.);
    for i in 0..=14 {
        let period = 4.5 + 0.2 * i as f64;
        let mut n = tank(1);
        for tick in 1..=7200 {
            let angle = 0.005 * (tick as f64 * dt * TAU / period).sin();
            n.up = Vec3::new(0., -angle.sin(), angle.cos());
            n.step(dt);
            if tick > 4800 {
                let y = n.water_center().unwrap_or_default().y.abs();
                if y > peak.1 {
                    peak = (period, y);
                }
            }
        }
    }
    add(
        "Широкий трюм",
        "Период резонанса",
        "с",
        peak.0,
        theory,
        0.25,
    );
}
