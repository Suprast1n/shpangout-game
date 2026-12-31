//! Плоская накладка на борту квадратного короба с ребром 2 м.
use shipyard_core::flooding::{
    Compartment, FloodingNetwork, ImpactEvent, ImpactMaterials, ImpactShape,
};
use shipyard_core::geometry::{Hull, Point2D, Rivets};
use shipyard_core::hydrostatics::{IntegrationRule, SeaSurface, WaterPlane};
use shipyard_core::hydrostatics::{MassProperties, Vec3};
use shipyard_core::simulation::ShipWorld;
use shipyard_core::structure::BeamModel;
use shipyard_core::{GRAVITY, RHO_SEAWATER};
use std::f64::consts::PI;

pub(super) fn check(add: &mut impl FnMut(&'static str, &str, &'static str, f64, f64, f64)) {
    let mut h = Hull::barge("Клёпка", 4., 2., 2., 5);
    h.lofted_shell = Some(true);
    for f in &mut h.frames {
        f.section = [
            (0., 0.),
            (0.5, 0.),
            (1., 0.),
            (1., 0.5),
            (1., 1.),
            (1., 2.),
            (-1., 2.),
            (-1., 1.),
            (-1., 0.5),
            (-1., 0.),
            (-0.5, 0.),
        ]
        .map(|(x, y)| Point2D::new(x, y))
        .to_vec();
    }
    let initial = h.lofted_shell_load().0;
    let beam = |h: &Hull, rule| {
        BeamModel::from_hull(
            h,
            &WaterPlane::upright(1.),
            &SeaSurface::Calm,
            &[],
            RHO_SEAWATER,
            rule,
        )
        .unwrap()
    };
    let rule = IntegrationRule::Trapezoid;
    let dry = beam(&h, rule);
    // Ширина 80 мм, один ряд из четырёх стержней, по два на конце.
    h.rivets.insert(
        15,
        Rivets {
            diameter_mm: 20,
            pitch_mm: 240,
            rows: 1,
            strap_mm: 10,
            v: 0.5,
            spots: vec![],
        },
    );
    let j = &h.rivet_layout().unwrap()[0];
    let load = beam(&h, rule);
    let pin = PI * 0.01_f64.powi(2);
    let dm = 7850. * (0.08 * 0.010 + 4. * 1.6 * pin * 0.02);
    add(
        "Клёпка",
        "Число заклёпок",
        "шт",
        j.pins.len() as f64,
        4.,
        0.,
    );
    add(
        "Клёпка",
        "Срез двух стержней",
        "Н",
        j.limit_n,
        2. * pin * 240e6,
        1e-8,
    );
    add(
        "Клёпка",
        "Добавочная масса",
        "кг",
        h.lofted_shell_load().0 - initial,
        dm,
        1e-9,
    );
    add(
        "Клёпка",
        "Абсцисса центра массы",
        "м",
        j.center[0],
        -0.5,
        1e-10,
    );
    add(
        "Клёпка",
        "Вес по балке",
        "Н",
        load.total_weight_n(rule).unwrap() - dry.total_weight_n(rule).unwrap(),
        dm * GRAVITY,
        1e-8,
    );
    // В средней станции половина нетто-площади. I короба = 16t/3.
    let a = 0.5 * 0.06 * 0.01;
    let expected = 0.01 * 16. / 3. + 0.08 * a / (0.08 + a) * 0.25;
    let s = load.stations[2].structural;
    add(
        "Клёпка",
        "Изгибная инерция",
        "м⁴",
        s.i_about_x,
        expected,
        1e-10,
    );
    add(
        "Клёпка",
        "Нейтральная ось",
        "м",
        s.centroid.y,
        1. + a * 0.5 / (0.08 + a),
        1e-10,
    );
    // В пятно радиусом 100 мм попадает ровно один стержень.
    let mut net = FloodingNetwork::new(1.);
    net.add_compartment(Compartment::new("Трюм", 4., 2., 0., 2.).at_x(-2.));
    let mut world = ShipWorld::at_equilibrium(
        h.clone(),
        MassProperties::new(8200., 0.4),
        RHO_SEAWATER,
        1. / 120.,
        rule,
    )
    .unwrap()
    .with_flooding(net, ImpactMaterials::default())
    .with_structure(vec![])
    .unwrap();
    let hit = ImpactEvent {
        position: Vec3::new(-0.86, 1., 1.5),
        normal: Vec3::new(0., 1., 0.),
        velocity_ms: Vec3::new(0., -10., 0.),
        mass_kg: 2000.,
        shape: ImpactShape::Rock,
        timestamp_s: 0.,
    };
    let q = world.queue_impact(hit).unwrap();
    let hole = q.breaches.iter().find(|b| b.primary).unwrap();
    add(
        "Клёпка",
        "Пробоина под накладкой",
        "м²",
        hole.area_m2,
        (100_000. - 240e6 * pin * 0.005) * 0.65 / (400e6 * 0.022),
        1e-12,
    );
    world.step();
    let again = world.queue_impact(hit).unwrap();
    add(
        "Клёпка",
        "Пробоина после срыва",
        "м²",
        again.breaches.iter().find(|b| b.primary).unwrap().area_m2,
        100_000. * 0.65 / (400e6 * 0.012),
        1e-12,
    );
    h.edit_sheet(1, 4, 1, 3.).unwrap();
    add(
        "Клёпка",
        "Смятие листа 3 мм",
        "Н",
        h.rivet_layout().unwrap()[0].limit_n,
        2. * 0.003 * 0.02 * 400e6,
        1e-8,
    );
    h.edit_sheet(1, 4, 1, 10.).unwrap();
    h.rivets.get_mut(&15).unwrap().pitch_mm = 100;
    add(
        "Клёпка",
        "Разрыв накладки нетто",
        "Н",
        h.rivet_layout().unwrap()[0].limit_n,
        0.06 * 0.01 * 400e6,
        1e-8,
    );
}
