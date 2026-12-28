//! Отражение в закрытом канале. Уровень в последнем створе сравниваем
//! с основной модой линейных уравнений мелкой воды без трения.
use shipyard_core::flooding::{
    wall_depth, Compartment, FloodingNetwork, Opening, OpeningKind, Port,
};
use shipyard_core::GRAVITY;
use std::f64::consts::PI;

const H: f64 = 0.4;
const L: f64 = 8.;
const A: f64 = 0.01;

fn channel(count: usize, dx: f64) -> FloodingNetwork {
    let mut n = FloodingNetwork::new(0.);
    n.spatial = true;
    n.flow_floor = Some(0.);
    n.current_feedback = true;
    n.floor_reflection = true;
    for i in 0..count {
        let x = i as f64 * dx;
        let h = H + A * (PI * (x + 0.5 * dx) / L).cos();
        n.add_compartment(
            Compartment::new("Настил", dx, 1., 0., 2.)
                .at_x(x)
                .with_water(h * dx),
        );
        if i > 0 {
            let mut o = Opening::new(
                "Проход",
                Port::Compartment(i - 1),
                Port::Compartment(i),
                2.,
                1.,
                OpeningKind::Passage,
            );
            o.span = 2.;
            o.xy = Some([x, 0.]);
            n.add_opening(o);
        }
    }
    n
}

pub(super) fn check(add: &mut impl FnMut(&'static str, &str, &'static str, f64, f64, f64)) {
    let c = (GRAVITY * H).sqrt();
    // По балансу массы и импульса берём заданную высоту за скачком
    // и независимо получаем скорость перед фронтом.
    for (ratio, label) in [
        (1.01, "Слабый скачок"),
        (2., "Двойная глубина"),
        (8., "Сильный скачок"),
    ] {
        let target = H * ratio;
        let speed = (target - H) * (0.5 * GRAVITY * (1. / H + 1. / target)).sqrt();
        add(
            "Отражение",
            label,
            "м",
            wall_depth(H, speed, GRAVITY),
            target,
            1e-12,
        );
    }
    for (speed, target, label) in [
        (0., H, "Покой"),
        (-c, H / 4., "Разрежение"),
        (-2.5 * c, 0., "Отрыв от стены"),
    ] {
        add(
            "Отражение",
            label,
            "м",
            wall_depth(H, speed, GRAVITY),
            target,
            1e-12,
        );
    }

    // При дроблении канала уменьшаем допустимое затухание гребня.
    for (count, group, time_tol, level_tol) in [
        (32, "Отражение", 0.15, 0.002),
        (64, "Канал 64", 0.12, 0.001),
        (128, "Канал 128", 0.10, 0.0005),
    ] {
        let dx = L / count as f64;
        let mut n = channel(count, dx);
        let mut crest = (0., 0.);
        let mut residual = 0_f64;
        let mut returning = false;
        for tick in 1..=960 {
            n.step(1. / 120.);
            let t = tick as f64 / 120.;
            let gauge = n.compartments[count - 1].water / dx - H;
            if gauge > crest.1 {
                crest = (t, gauge);
            }
            returning |= t > L / c && n.current(count / 2)[0] < -0.01;
            residual = residual.max((n.total_water() - L * H).abs());
        }
        let peak = A * (PI * dx / (2. * L)).cos();
        add(
            group,
            "Первый гребень у торца",
            "с",
            crest.0,
            L / c,
            time_tol,
        );
        add(group, "Подъём у торца", "м", crest.1, peak, level_tol);
        add(
            group,
            "Обратный ход",
            "1",
            if returning { 1. } else { 0. },
            1.,
            1e-12,
        );
        add(group, "Баланс канала", "м³", residual, 0., 1e-10);
    }
}
