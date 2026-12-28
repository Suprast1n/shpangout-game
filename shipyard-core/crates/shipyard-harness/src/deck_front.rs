//! Распад разрыва на горизонтальной открытой палубе.
//! Сравниваем объём за неподвижным створом, чтобы при изменении шага
//! не смещать датчик к центру ближайшего расчётного участка.
use shipyard_core::flooding::{Compartment, FloodingNetwork, Opening, OpeningKind, Port};
use shipyard_core::GRAVITY;

const DEPTH: f64 = 0.4;
const GAUGE: f64 = 4.;
const END: f64 = 2.;
const MARK: f64 = 0.01;

// Интеграл h=(2c-x/t)²/(9g) по ширине 1 м от створа до носика волны.
fn ritter(x: f64, t: f64) -> f64 {
    let c = (GRAVITY * DEPTH).sqrt();
    (2. * c * t - x).max(0.).powi(3) / (27. * GRAVITY * t * t)
}

fn crossing() -> f64 {
    let (mut lo, mut hi) = (0., END);
    for _ in 0..52 {
        let t = 0.5 * (lo + hi);
        if ritter(GAUGE, t) < MARK {
            lo = t;
        } else {
            hi = t;
        }
    }
    hi
}

fn trial(per_m: usize, hz: usize, front: bool) -> [f64; 4] {
    let dx = 1. / per_m as f64;
    let dt = 1. / hz as f64;
    let mut n = FloodingNetwork::new(0.);
    n.spatial = true;
    n.weather_flow = true;
    n.weather_front = front;
    let origin = 8 * per_m;
    let sensor = origin + 4 * per_m;
    for i in 0..20 * per_m {
        let x = i as f64 * dx - 8.;
        let mut c = Compartment::new("Палуба", dx, 1., 0., 2.).at_x(x);
        c.weather_deck = true;
        if i < origin {
            c.water = dx * DEPTH;
        }
        n.add_compartment(c);
        if i == 0 {
            continue;
        }
        let mut o = Opening::new(
            "Настил",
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
    let initial = n.total_water();
    let (mut arrival, mut last, mut gate, mut balance) = (f64::INFINITY, 0., 0., 0_f64);
    for tick in 0..(END * hz as f64) as usize {
        n.step(dt);
        let volume = n.compartments[sensor..]
            .iter()
            .map(|c| c.water)
            .sum::<f64>();
        gate += n.openings[sensor - 1].moved * dt;
        balance = balance
            .max((initial - n.total_water()).abs())
            .max((gate - volume).abs());
        if last < MARK && volume >= MARK {
            arrival = (tick as f64 + (MARK - last) / (volume - last)) * dt;
        }
        last = volume;
    }
    let passed = n.compartments[origin..]
        .iter()
        .map(|c| c.water)
        .sum::<f64>();
    [arrival, last, passed, balance]
}

pub(super) fn check(mut add: impl FnMut(&'static str, &str, &'static str, f64, f64, f64)) {
    transverse_bands(&mut add);
    // Четыре столба с равномерным уклоном. У центральной грани
    // глубины 0,225 и 0,275 м с учётом половины линейной поправки.
    // При симметричных скоростях сигнала ±√(g h_max) расход HLL
    // сводится к (h_L−h_R)√(g h_max)/2.
    let mut lane = FloodingNetwork::new(0.);
    lane.spatial = true;
    lane.weather_flow = true;
    lane.weather_front = true;
    for i in 0..4 {
        let mut c = Compartment::new("Настил", 1., 1., 0., 2.).at_x(i as f64);
        c.water = 0.1 * (i + 1) as f64;
        c.weather_deck = true;
        lane.add_compartment(c);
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
            o.xy = Some([i as f64, 0.]);
            lane.add_opening(o);
        }
    }
    let q = -0.025 * (GRAVITY * 0.275).sqrt();
    add(
        "Фронт",
        "Линейный уклон, до шага",
        "м³/с",
        lane.opening_flow(&lane.openings[1]),
        q,
        1e-12,
    );
    lane.step(1. / 120.);
    add(
        "Фронт",
        "Линейный уклон, расход",
        "м³/с",
        lane.openings[1].moved,
        q,
        1e-12,
    );

    let exact = [crossing(), ritter(GAUGE, END), ritter(0., END)];
    // На крупном шаге контролируем порядок величины и баланс. На мелком
    // дополнительно требуем сходимости объёмов к интегралу Риттера.
    let mut previous = [f64::INFINITY; 2];
    let mut converges = true;
    let compare = std::env::args().any(|a| a == "--deck-front");
    for k in [1, 2, 4, 8, 16] {
        let dx = 1. / k as f64;
        let [arrival, downstream, passed, error] = trial(k, 120, true);
        if compare {
            let old = trial(k, 120, false);
            println!("Δx {dx} м   10 л, с  {:.5} → {arrival:.5}   за 4 м, л  {:.3} → {:.3}   через створ, л  {:.3} → {:.3}",
                old[0],1000.*old[1],1000.*downstream,1000.*old[2],1000.*passed);
        }
        let diff = [(downstream - exact[1]).abs(), (passed - exact[2]).abs()];
        converges &= diff[0] < previous[0] && diff[1] < previous[1];
        previous = diff;
        add(
            "Фронт",
            &format!("Баланс Δx={dx} м"),
            "м³",
            error,
            0.,
            1e-10,
        );
        add(
            "Фронт",
            &format!("Прошло 10 л, Δx={dx} м"),
            "с",
            arrival,
            exact[0],
            0.125 * dx,
        );
        add(
            "Фронт",
            &format!("За 4 м, Δx={dx} м"),
            "м³",
            downstream,
            exact[1],
            0.02 * dx,
        );
        add(
            "Фронт",
            &format!("Через створ, Δx={dx} м"),
            "м³",
            passed,
            exact[2],
            0.04 * dx,
        );
    }
    add(
        "Фронт",
        "Сходимость обоих объёмов",
        "",
        f64::from(converges),
        1.,
        0.,
    );
    let fine = trial(16, 240, true);
    add("Фронт", "Прошло 10 л, 240 Гц", "с", fine[0], exact[0], 0.02);
    add("Фронт", "За 4 м, 240 Гц", "м³", fine[1], exact[1], 0.002);
}

// Геометрический эталон. Две полосы длиной 6,87 м на расстоянии
// 3,75…5,40 м от диаметральной плоскости у грузового люка.
fn transverse_bands(add: &mut impl FnMut(&'static str, &str, &'static str, f64, f64, f64)) {
    use shipyard_core::geometry::Hull;
    let hull = Hull::from_json(include_str!(
        "../../../../shipyard-godot/blueprints/cargo_steamer.json"
    ))
    .expect("чертёж парохода");
    let net = FloodingNetwork::from_design(&hull, 4.5).expect("сборка настила");
    let mut surface = 0.;
    let mut first = 0.;
    let mut second = 0.;
    let mut width = 0_f64;
    for c in net.compartments.iter().filter(|c| {
        c.weather_deck && c.x_start == 26. && c.y_center.abs() > 3.75 && c.y_center.abs() < 5.4
    }) {
        let area = c.plan_area();
        surface += area;
        first += area * c.y_center;
        second += area * (c.y_center.powi(2) + c.breadth.powi(2) / 12.);
        width = width.max(c.breadth);
    }
    let hatch: f64 = net
        .openings
        .iter()
        .filter(|o| o.profile_hatch == Some(0))
        .map(|o| o.area)
        .sum();
    add(
        "Настил",
        "Ширина после деления",
        "м",
        width,
        1.65 / 4.,
        1e-10,
    );
    add(
        "Настил",
        "Площадь обоих проходов",
        "м²",
        surface,
        2. * 6.87 * 1.65,
        1e-10,
    );
    add(
        "Настил",
        "Первый момент относительно ДП",
        "м³",
        first,
        0.,
        1e-10,
    );
    add(
        "Настил",
        "Второй момент относительно ДП",
        "м⁴",
        second,
        2. * 6.87 * (5.4_f64.powi(3) - 3.75_f64.powi(3)) / 3.,
        1e-9,
    );
    add(
        "Настил",
        "Вырез грузового люка",
        "м²",
        hatch,
        9. * 7.2,
        1e-10,
    );
}
