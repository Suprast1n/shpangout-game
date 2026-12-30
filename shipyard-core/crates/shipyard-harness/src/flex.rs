//! Две стороны листа. Эталон прогиба по E I и равномерной нагрузке,
//! независимо от способа задания жёсткости в решателе.
use shipyard_core::flooding::{
    Compartment, FloodingNetwork, Opening, OpeningKind, Port, SteelPanel,
};
use shipyard_core::{GRAVITY, RHO_SEAWATER};

fn wall(a: f64, b: f64, l: f64, t: f64) -> FloodingNetwork {
    let mut n = FloodingNetwork::new(0.);
    n.spatial = true;
    for (x, d) in [(-2., a), (0., b)] {
        n.add_compartment(
            Compartment::new("Трюм", 2., 4., 0., 3.)
                .at_x(x)
                .with_water(d * 8.),
        );
    }
    let mut o = Opening::new(
        "Шов",
        Port::Compartment(0),
        Port::Compartment(1),
        0.032,
        0.004,
        OpeningKind::BulkheadRupture,
    )
    .closed();
    o.span = 0.008;
    o.xy = Some([0., 0.]);
    o.patch_factor = 0.;
    n.add_opening(o);
    n.panels.push(SteelPanel::new(0, None, 0, 2.4, l, t));
    n
}

pub(super) fn check(add: &mut impl FnMut(&'static str, &str, &'static str, f64, f64, f64)) {
    let mut n = wall(2.4, 1.2, 0.6, 0.004);
    n.step(1. / 120.);
    let p = &n.panels[0];
    let load = RHO_SEAWATER * GRAVITY * (2.4 * 2.4 - 1.2 * 1.2) / (2. * 2.4);
    let inertia = 0.004_f64.powi(3) / 12.;
    let sag = load * 0.6_f64.powi(4) / (384. * 210e9 * inertia);
    let moment = load * 0.6 * 0.6 / 12.;
    add(
        "Переборка",
        "Разность двух эпюр",
        "Па",
        p.pressure_pa,
        load,
        1e-8,
    );
    add(
        "Переборка",
        "Прогиб между стойками",
        "м",
        p.bow_m,
        sag,
        1e-12,
    );
    add(
        "Переборка",
        "Напряжение в заделке",
        "Па",
        p.stress_pa,
        moment * 0.002 / inertia,
        1e-6,
    );
    for (name, l, t, expected) in [
        ("Удвоение толщины", 0.6, 0.008, 0.125),
        ("Половина пролёта", 0.3, 0.004, 0.0625),
    ] {
        let mut stiffer = wall(2.4, 1.2, l, t);
        stiffer.step(1. / 120.);
        add(
            "Переборка",
            name,
            "1",
            stiffer.panels[0].bow_m / sag,
            expected,
            1e-10,
        );
    }

    // Напор 1,2 м. При L=1 м и t=4 мм первое течение стали
    // при 8000 Па, касательный модуль упрочнения 215040 Па/м.
    // Держим нагрузку 0,5 с, до раскрытия шва.
    let set = (RHO_SEAWATER * GRAVITY * 1.2 - 8000.) / 215040. * (1. - (-0.2_f64).exp());
    for hz in [30, 120, 480] {
        let mut n = wall(2.4, 0., 1., 0.004);
        for _ in 0..hz / 2 {
            n.step(1. / hz as f64);
        }
        n.compartments[0].water = 0.;
        n.step(1. / hz as f64);
        add(
            "Переборка",
            &format!("Остаток после разгрузки, {hz} Гц"),
            "м",
            n.panels[0].bow_m,
            set,
            1e-11,
        );
    }
}

/// Лист 2 × 3 м с дверью 0,8 × 2 м. Независимые эталоны массы
/// и начала текучести при изгибе полосы высотой в один метр.
pub(super) fn check_build(add: &mut impl FnMut(&'static str, &str, &'static str, f64, f64, f64)) {
    use shipyard_core::geometry::{panel_load, Hull, Part, Stock, Tool};
    let mut hull = Hull::barge("Стена", 10., 2., 3., 5);
    let mut wall = Part {
        kind: Tool::Wall,
        a: [0., -1., 0.],
        b: [0., 1., 3.],
        material: Stock::Steel,
        gauge_mm: Some(8.),
    };
    let door = Part {
        kind: Tool::Door,
        a: [0., -0.4, 0.2],
        b: [0., 0.4, 2.2],
        gauge_mm: None,
        ..wall
    };
    hull.parts = vec![wall, door];
    add(
        "Лист",
        "Вычет двери из массы",
        "кг",
        panel_load(&hull.parts).0,
        4.4 * 0.008 * 7850.,
        1e-9,
    );
    let limits = |h: &Hull| {
        h.wall_layouts(&h.parts)[0]
            .as_ref()
            .map_or(0., |l| l.bays[0].yield_pa)
    };
    let pressure = limits(&hull);
    // M = p L² / 12, W = t² / 6, σ = M / W.
    add(
        "Лист",
        "Предел по моменту заделки",
        "Па",
        pressure,
        250e6 * 0.008 * 0.008 / 6. * 12. / 4.,
        1e-8,
    );
    wall.gauge_mm = Some(4.);
    hull.parts[0] = wall;
    add(
        "Лист",
        "Половина толщины, порог",
        "1",
        limits(&hull) / pressure,
        0.25,
        1e-12,
    );
    let result = FloodingNetwork::from_design(&hull, 0.);
    let length = result.map_or(0., |n| {
        n.panels
            .iter()
            .map(|p| n.openings[p.seam].area / 0.008)
            .sum()
    });
    add(
        "Лист",
        "Сумма длин шва под дверью и стеной",
        "м",
        length,
        2.,
        1e-10,
    );
}
