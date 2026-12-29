//! Два узких трюма, по одному столбу с каждой стороны переборки.
//! Высоты в центре заданы заранее, отметка у проёма известна аналитически.
use shipyard_core::flooding::{Compartment, FloodingNetwork, Opening, OpeningKind, Port};
use shipyard_core::hydrostatics::Vec3;
use shipyard_core::GRAVITY;

fn pair(s: f64, depths: [f64; 2]) -> FloodingNetwork {
    let mut n = FloodingNetwork::new(0.);
    n.spatial = true;
    n.flow_floor = Some(0.);
    n.local_heads = true;
    n.up = Vec3::new(0., -s, 1.).normalize();
    for (y, h) in [-0.15, 0.15].into_iter().zip(depths) {
        let mut c = Compartment::new("Трюм", 0.3, 0.3, 0., 1.)
            .at_x(-0.15)
            .with_water(0.09 * (h + y * s));
        c.y_center = y;
        n.add_compartment(c);
    }
    let mut port = Opening::new(
        "Вырез",
        Port::Compartment(0),
        Port::Compartment(1),
        0.24 * 0.22,
        0.16,
        OpeningKind::Door,
    )
    .with_cd(0.62);
    port.xy = Some([0., 0.]);
    port.span = 0.22;
    n.add_opening(port);
    n
}

pub(super) fn check(add: &mut impl FnMut(&'static str, &str, &'static str, f64, f64, f64)) {
    let s = 0.05_f64;
    let c = 1. / (1. + s * s).sqrt();
    let mut still = pair(s, [0.4; 2]);
    let dt = 1. / 120.;
    let mut peak = 0_f64;
    for _ in 0..240 {
        still.step(dt);
        peak = peak.max(still.openings[0].moved.abs());
    }
    add("Вырез", "Покой при крене", "м³/с", peak, 0., 1e-12);
    let factor = 0.62 * 0.24 * 0.22;
    let q = factor * (2. * GRAVITY * 0.10 * c).sqrt();
    for (depths, expected, label) in [
        ([0.50, 0.40], q, "Под водой"),
        ([0.40, 0.50], -q, "Обратное течение"),
        (
            [0.16, 0.02],
            factor / 3. * (2. * GRAVITY * 0.11 * c).sqrt(),
            "Полпроёма над водой",
        ),
    ] {
        let mut n = pair(s, depths);
        n.step(dt);
        add("Вырез", label, "м³/с", n.openings[0].moved, expected, 1e-11);
    }
    // При малых перепадах предельный перенос равен половине
    // объёма между уровнями. На следующем шаге вода остаётся в покое.
    let mut n = pair(s, [0.40001, 0.4]);
    n.step(dt);
    add(
        "Вырез",
        "До равенства напоров",
        "м³",
        n.openings[0].moved * dt,
        0.09 * 0.00001 / 2.,
        1e-12,
    );
    n.step(dt);
    add(
        "Вырез",
        "Покой после выравнивания",
        "м³/с",
        n.openings[0].moved,
        0.,
        1e-12,
    );
}
