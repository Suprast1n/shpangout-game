//! Задаём фронты независимо по законам баланса на движущихся разрывах.
use shipyard_core::{flooding::meeting_state, GRAVITY};

pub(super) fn check(add: &mut impl FnMut(&'static str, &str, &'static str, f64, f64, f64)) {
    let h = 0.8;
    let approach = |d: f64| {
        let mass_flux = (0.5 * GRAVITY * d * h * (h + d)).sqrt();
        mass_flux * (1. / d - 1. / h)
    };
    for (r, speed, name) in [(0.4, 0., "Лобовая встреча"), (0.2, 0.3, "Снос фронта")]
    {
        let u = speed + approach(0.4);
        let v = speed - approach(r);
        let (depth, drift) = meeting_state(0.4, r, u, v, GRAVITY).unwrap_or((-1., -1.));
        add(name, "Глубина за скачками", "м", depth, h, 1e-11);
        add(name, "Скорость между скачками", "м/с", drift, speed, 1e-11);
    }
}
