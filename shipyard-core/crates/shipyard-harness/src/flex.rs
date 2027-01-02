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
    // Панель 4×2,4 м под треугольником давления высотой 1 м.
    // Два параллельных пути передачи силы. Жёсткость листа по прогибу
    // заделанной полосы EI, второе слагаемое — распорка с прокладками.
    use shipyard_core::simulation::Order;
    let mut supported = wall(1., 0., 0.6, 0.004);
    let shore = Order::PanelWork {
        index: 0,
        patch: false,
        install: true,
    };
    shore.apply(&mut supported);
    supported.step(1. / 120.);
    let p = &supported.panels[0];
    let inertia = 0.004_f64.powi(3) / 12.;
    let stiffness = 384. * 210e9 * inertia * 4. * 2.4 / 0.6_f64.powi(4);
    let force = RHO_SEAWATER * GRAVITY * 4. / 2.;
    let deflection = force / (stiffness + 1.4e6);
    let reaction = p.shore_force_n(&supported.openings[0]);
    add(
        "Ремонт",
        "Совместность прогиба у упора",
        "м",
        p.bow_m,
        deflection,
        1e-14,
    );
    add(
        "Ремонт",
        "Реакция распорки",
        "Н",
        reaction,
        1.4e6 * deflection,
        1e-8,
    );
    let sheet = p.stress_pa * 2. * (0.004_f64 / 0.6).powi(2) * 4. * 2.4;
    add(
        "Ремонт",
        "Распорка и набор вместе",
        "Н",
        sheet + reaction,
        force,
        1e-8,
    );
    // По обе стороны предела накладки на шве оставляем 1 Па запаса.
    for sign in [-1., 1.] {
        let d = (30_000. + sign) / (RHO_SEAWATER * GRAVITY);
        let mut n = wall(d, 0., 0.6, 0.004);
        n.panels[0].peak_set_m = 0.009;
        Order::PanelWork {
            index: 0,
            patch: true,
            install: true,
        }
        .apply(&mut n);
        n.step(1. / 120.);
        let (label, area) = if sign < 0. {
            ("Пластырь держит напор", 0.)
        } else {
            ("Срыв открывает прежний шов", 4. * 0.003 * 0.2)
        };
        add(
            "Ремонт",
            label,
            "м²",
            n.openings[0].effective_area(),
            area,
            1e-14,
        );
    }

    // Полоса SE(B) с надрезом на половину толщины. При a/t=1/2
    // K = 1,775 σ √(2a). Точки 120→20→120 дают один замкнутый
    // размах 100 МПа, крайний участок 0→120 пока не завершается.
    let mut weld = shipyard_core::flooding::Weld::new(0.001);
    for s in [0., 120., 20., 120.] {
        weld.observe(s * 1e6, 0.002, 0.6);
    }
    let dk = 177.5 * 0.002_f64.sqrt();
    add(
        "Шов",
        "Прирост за вложенный цикл",
        "м",
        weld.depth_m - 0.001,
        3e-11 * dk.powi(3),
        1e-16,
    );
    add(
        "Шов",
        "Циклы без висящего размаха",
        "шт",
        weld.cycles(),
        1.,
        0.,
    );
    // Определяем предел нестабильного роста по двум соседним
    // отсчётам без накопления усталости, a/t=1/2, a=20 мм.
    let critical = 80e6 / (1.775 * 0.2);
    let mut deep = shipyard_core::flooding::Weld::new(0.02);
    deep.observe(critical - 1., 0.04, 0.6);
    add(
        "Шов",
        "До критической интенсивности",
        "м",
        deep.depth_m,
        0.02,
        1e-15,
    );
    deep.observe(critical + 1., 0.04, 0.6);
    add(
        "Шов",
        "Сквозной разрыв перемычки",
        "м",
        deep.depth_m,
        0.04,
        1e-15,
    );
    // Независимое интегрирование раскрытия по отрезку длиной 20 мм.
    let mut slot = shipyard_core::flooding::Weld::new(0.002);
    slot.half_m = 0.01;
    let dx = 0.02 / 10000.;
    let area: f64 = (0..10000)
        .map(|i| {
            let x = (f64::from(i) + 0.5) * dx - 0.01;
            4. * 100e6 / 210e9 * (1e-4 - x * x).sqrt() * dx
        })
        .sum();
    add(
        "Шов",
        "Раскрытие при 100 МПа",
        "м²",
        slot.area_m2(100e6),
        area,
        1e-12,
    );
    // Независимая свёртка прямоугольного импульса с функцией Грина
    // критически затухающей полосы. Середины 10000 интервалов.
    let mut sample = SteelPanel::new(0, None, 0, 3., 0.6, 0.004);
    let wave_number = 4.730040744862704_f64 / 0.6;
    let mass = 7850. * 0.004 + RHO_SEAWATER / wave_number;
    let omega = (210e9 * 0.004_f64.powi(3) / 12. * wave_number.powi(4) / mass).sqrt();
    let pulse = 0.01;
    let dt = pulse / 10000.;
    let expected = |end: f64| {
        (0..10000)
            .map(|i| {
                let t = end - dt * (f64::from(i) + 0.5);
                8000. * omega.powi(2) * t * (-omega * t).exp() * dt
            })
            .sum::<f64>()
    };
    add(
        "Удар",
        "Конец импульса 10 мс",
        "Па",
        sample.respond_to_strike(8000., RHO_SEAWATER, pulse),
        expected(pulse),
        1e-4,
    );
    let mut tail = 0.;
    for _ in 0..6 {
        tail = sample.respond_to_strike(0., RHO_SEAWATER, 0.005);
    }
    add(
        "Удар",
        "Свободный отклик через 30 мс",
        "Па",
        tail,
        expected(0.04),
        1e-4,
    );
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
        seam_rows: 0,
        gauge_mm: Some(8.),
    };
    let door = Part {
        kind: Tool::Door,
        a: [0., -0.4, 0.2],
        b: [0., 0.4, 2.2],
        seam_rows: 0,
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

/// Три стойки поперёк четырёхметровой стены. Изгиб от воды и передача
/// нагрузки при выпадении средней. Эталоны вручную по двум полкам и стенке.
pub(super) fn check_braces(add: &mut impl FnMut(&'static str, &str, &'static str, f64, f64, f64)) {
    use shipyard_core::geometry::{Block, Component, Hull, Part, Stock, Tool, Workbench};
    let mut h = Hull::barge("Реакции", 10., 4., 3., 5);
    h.parts.push(Part {
        kind: Tool::Wall,
        material: Stock::Steel,
        a: [0., -2., 0.],
        b: [0., 2., 3.],
        seam_rows: 0,
        gauge_mm: Some(8.),
    });
    let blocks = (0..3)
        .map(|i| Block {
            id: i as u32 + 1,
            kind: Component::Webframe,
            material: Stock::Steel,
            at: [-6, 100 * i - 108, 0],
            size: [12, 16, 300],
            axes: if i == 1 { [3, 2, -1] } else { [3, 1, 2] },
            gauge_mm: if i == 1 { 2 } else { 8 },
            tip: [0; 2],
            door_gap_mm: 0,
            colors: std::array::from_fn(|_| "83949f".into()),
            glow: [false; 6],
            name: "Стойка".into(),
            active: true,
            limit: 90.,
            coal_pct: None,
            decor_profile: None,
            drive: None,
        })
        .collect();
    h.workbench = Some(Workbench {
        blocks,
        bounds: [1200, 600, 400],
        step_cm: 1,
        links: vec![],
        spans: vec![],
    });
    let trial = |depth: f64| {
        let mut n = FloodingNetwork::from_design(&h, 0.).unwrap();
        for c in &mut n.compartments {
            if c.x_start >= 0. {
                c.water = c.length * c.breadth * depth;
            }
        }
        n.step(1. / 120.);
        n
    };
    let n = trial(0.8);
    let b = &n.bracing.members;
    let force = RHO_SEAWATER * GRAVITY * 0.8 * 0.8 / 2.;
    // Четыре равные полосы, две внутренние потеряли половину
    // длины нижнего шва. В каждую сторону уходит 1/8 силы.
    // G=F+G/8, то есть G=8F/7. На двух средних полосах остаётся
    // 6F/7, на каждой торцевой получается 8F/7.
    let mut broken = FloodingNetwork::from_design(&h, 0.).unwrap();
    for room in &mut broken.compartments {
        if room.x_start >= 0. {
            room.water = room.length * room.breadth * 0.8;
        }
    }
    for p in &mut broken.panels {
        let o = &broken.openings[p.seam];
        if o.xy.unwrap()[1].abs() < 1. {
            let w = p.weld.as_mut().unwrap();
            w.depth_m = p.gauge_m;
            w.half_m = 0.25;
            p.patched = true;
        }
    }
    broken.step(1. / 120.);
    let mut total = 0.;
    let mut moment = 0.;
    let mut error = 0_f64;
    for p in &broken.panels {
        let x = broken.openings[p.seam].xy.unwrap()[1];
        let f = p.distributed_pa().abs() * 3.;
        total += f;
        moment += f * x;
        let expected = if x.abs() < 1. { 6. } else { 8. } * force / 7.;
        error = error.max((f - expected).abs());
    }
    add("Кромка", "Два соседних разрыва", "Н", error, 0., 1e-8);
    add("Кромка", "Сумма сил", "Н", total, 4. * force, 1e-8);
    add(
        "Кромка",
        "Момент относительно середины",
        "Н·м",
        moment,
        0.,
        1e-8,
    );
    add(
        "Кромка",
        "Средняя стойка",
        "Н",
        broken.bracing.members[1].force_n.abs(),
        6. * force / 7.,
        1e-8,
    );
    add(
        "Кромка",
        "Распределение без потери воды",
        "м³",
        broken.total_water(),
        4. * 5. * 0.8,
        1e-10,
    );
    let i = 2. * (0.16 * 0.002_f64.powi(3) / 12. + 0.16 * 0.002 * 0.059_f64.powi(2))
        + 0.002 * 0.116_f64.powi(3) / 12.;
    let q = force / 3.;
    let buckle = std::f64::consts::PI.powi(2) * 210e9 * 0.43 / (12. * 0.91) * (2_f64 / 79.).powi(2);
    let z_pl = 2. * (0.008 * 0.06 * 0.03 * 2. + 0.144 * 0.004 * 0.002);
    add(
        "Опора",
        "Реакция с полосы шириной 1 м",
        "Н",
        b[1].force_n,
        force,
        1e-8,
    );
    add(
        "Опора",
        "Момент инерции двутавра",
        "м⁴",
        b[1].inertia,
        i,
        1e-15,
    );
    add(
        "Опора",
        "Стрела изгиба",
        "м",
        b[1].deflection_m(),
        5. * q * 81. / (384. * 210e9 * i),
        1e-12,
    );
    add(
        "Опора",
        "Предельная сила по полке",
        "Н",
        b[1].capacity_n(),
        buckle * i / 0.06 * 8. / 3.,
        1e-7,
    );
    add(
        "Опора",
        "Предельная сила по шарниру",
        "Н",
        b[0].capacity_n(),
        250e6 * z_pl * 8. / 3.,
        1e-7,
    );
    // Интеграл формы заделанной полосы равен 8/15. Для шарнирной
    // балки средний прогиб составляет 16/25 от наибольшего.
    let plate = q / (32. * 210e9 * 0.008_f64.powi(3));
    let swept = 12. * plate * (8_f64 / 15.).powi(2)
        + 3. * (16. / 25.) * b.iter().map(|m| m.deflection_m()).sum::<f64>();
    for (name, side) in [("Прирост вместимости", 1.), ("Убыль вместимости", -1.)]
    {
        let change: f64 = n
            .compartments
            .iter()
            .filter(|c| c.center().x * side > 0.)
            .map(|c| c.volume() - c.plan_area() * c.height)
            .sum();
        add("Прогиб", name, "м³", change, swept * side, 1e-10);
    }
    add(
        "Прогиб",
        "Вода при смещении закрытой стены",
        "м³",
        n.total_water(),
        5. * 4. * 0.8,
        1e-10,
    );
    let n = trial(1.4);
    let expected = RHO_SEAWATER * GRAVITY * 1.4 * 1.4 / 2.;
    let b = &n.bracing.members;
    add(
        "Опора",
        "Передача соседу после отказа",
        "Н",
        b[0].force_n,
        1.5 * expected,
        1e-8,
    );
    add(
        "Опора",
        "Доля наружных кромок по балансу",
        "Н",
        4. * expected - b.iter().map(|m| m.force_n).sum::<f64>(),
        expected,
        1e-8,
    );
    // Детальный настил. Мгновенная нагрузка, без времени на перетекание.
    // Первый столб на мокрой стороне занимает 5/16 м по X и 0..0,25 м по Y.
    // Отметка воды до изгиба совпадает с границей четвёртого слоя.
    let mut deck = h.clone();
    deck.parts[0].a[2] = 0.25;
    for block in &mut deck.workbench.as_mut().unwrap().blocks {
        block.at[2] = 25;
        block.size[2] = 275;
    }
    for (kind, a, end) in [
        (Tool::Floor, [-5., -2., 0.25], [5., 2., 0.25]),
        (Tool::Wall, [-2.5, -2., 0.25], [-2.5, 2., 3.]),
        (Tool::Door, [-2.5, -0.5, 0.25], [-2.5, 0.5, 2.5]),
    ] {
        deck.parts.push(Part {
            kind,
            a,
            b: end,
            material: Stock::Steel,
            seam_rows: 0,
            gauge_mm: None,
        });
    }
    let mut net = FloodingNetwork::from_design(&deck, 0.).unwrap();
    let height = 2.75;
    let depth = height / 4.;
    for c in &mut net.compartments {
        if c.base_z == 0.25 && c.x_start >= 0. {
            c.water = c.plan_area() * depth;
        }
    }
    net.step(1e-10);
    let room = net
        .compartments
        .iter()
        .position(|c| c.base_z == 0.25 && c.x_start == 0. && c.y_center.abs() < 1e-7)
        .unwrap();
    let plate =
        RHO_SEAWATER * GRAVITY * depth * depth / (2. * height * 32. * 210e9 * 0.008_f64.powi(3));
    // Первообразные формы заделанной полосы и шарнирно опёртой стойки.
    let fixed = |x: f64| 16. * (x.powi(3) / 3. - x.powi(4) / 2. + x.powi(5) / 5.);
    let pinned = |x: f64| 3.2 * (x.powi(2) / 2. - x.powi(4) / 2. + x.powi(5) / 5.);
    let w = 0.25_f64;
    let a = w.powi(3) - w.powi(4) * 0.5;
    let posts = &net.bracing.members;
    let frame = (w - a) * posts[1].deflection_m() + a * posts[2].deflection_m();
    let gain = |x: f64| height * (frame * pinned(x) + plate * fixed(w) * fixed(x));
    let area = w * 5. / 16. + (gain(0.25) - gain(3. / 16.)) * 16. / height;
    let expected_depth = depth - gain(0.25) / area;
    add(
        "Настил",
        "Глубина у отступившего листа",
        "м",
        net.floor_depth_at(room, 0.1, 0.125).unwrap_or(-1.),
        expected_depth,
        1e-9,
    );
    add(
        "Настил",
        "До прихода волны",
        "м",
        net.floor_depth_at(room, 2., 0.125).unwrap_or(-1.),
        depth,
        1e-10,
    );
    add(
        "Настил",
        "Объём при изгибе",
        "м³",
        net.total_water(),
        5. * 4. * depth,
        1e-10,
    );
}
