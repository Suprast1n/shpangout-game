//! Плоская накладка на борту квадратного короба с ребром 2 м.
use shipyard_core::flooding::{
    Compartment, DoorSeal, FloodingNetwork, ImpactEvent, ImpactMaterials, ImpactShape, Opening,
    OpeningKind, Port,
};
use shipyard_core::geometry::{Hull, Point2D, Rivets};
use shipyard_core::hydrostatics::{IntegrationRule, SeaSurface, WaterPlane};
use shipyard_core::hydrostatics::{MassProperties, Vec3};
use shipyard_core::simulation::ShipWorld;
use shipyard_core::structure::BeamModel;
use shipyard_core::{GRAVITY, RHO_SEAWATER};
use std::f64::consts::PI;

pub(super) fn check(add: &mut impl FnMut(&'static str, &str, &'static str, f64, f64, f64)) {
    // У трёх равных участков нижнего шва интегралы параболы равны
    // 7/27, 13/27, 7/27. После потери среднего две крайние опоры
    // получают по половине реакции. Сталь 400 МПа, стержень 12 мм.
    use shipyard_core::flooding::SeamRivets;
    let mut row = SeamRivets::new(1);
    let mut pair = SeamRivets::new(2);
    add(
        "Клёпка",
        "Срез стержня",
        "Н",
        SeamRivets::limit_n(0.04),
        8640. * PI,
        1e-8,
    );
    add(
        "Клёпка",
        "Смятие листа 2 мм",
        "Н",
        SeamRivets::limit_n(0.002),
        9600.,
        1e-8,
    );
    for _ in 0..2 {
        row.advance(225000., 0.6, 0.04, 0.006);
        pair.advance(225000., 0.6, 0.04, 0.006);
    }
    let peak = 112500. * 13. / 27.;
    add("Клёпка", "Середина шва", "Н", row.peak_n, peak, 1e-8);
    add("Клёпка", "В два ряда", "Н", pair.peak_n, peak / 2., 1e-8);
    add("Клёпка", "Срыв за 12 мс", "шт", row.lost() as f64, 1., 0.);
    add(
        "Клёпка",
        "Площадь щели",
        "м²",
        0.6 * row.gap(0.01, 0.008),
        0.2 * 0.0045,
        1e-12,
    );
    seam_jet(add, row.clone());
    row.advance(225000., 0.6, 0.04, 0.006);
    add(
        "Клёпка",
        "После срыва в центре",
        "Н",
        row.peak_n,
        56250.,
        1e-8,
    );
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
    let joint = &world.structure.as_ref().unwrap().joints[0];
    add(
        "Клёпка",
        "Остаток после местного среза",
        "шт",
        joint.grips.as_ref().unwrap().remaining as f64,
        3.,
        0.,
    );
    add(
        "Клёпка",
        "После среза одного из двух",
        "Н",
        joint.limit_n,
        pin * 240e6,
        1e-8,
    );
    add(
        "Клёпка",
        "Относительная жёсткость",
        "доля",
        joint.engagement(),
        2. / 3.,
        1e-12,
    );

    // Испытание без движения корпуса, под швом с z=0.5 м напор ровно 0.5 м.
    let mut shape = h.clone();
    let mut near = shape.rivets.remove(&15).unwrap();
    near.v = 0.;
    shape.rivets.insert(14, near);
    let mut hold = FloodingNetwork::new(1.);
    hold.spatial = true;
    hold.add_compartment(Compartment::new("Трюм", 4., 2., 0., 2.).at_x(-2.));
    let dt = 1. / 120.;
    let mut slit = ShipWorld::at_equilibrium(
        shape,
        MassProperties::new(8200., 0.4),
        RHO_SEAWATER,
        dt,
        rule,
    )
    .unwrap()
    .with_flooding(hold, ImpactMaterials::default())
    .with_structure(vec![])
    .unwrap();
    let tap = ImpactEvent {
        position: Vec3::new(-0.62, 1., 0.54),
        mass_kg: 10.,
        ..hit
    };
    slit.queue_impact(tap).unwrap();
    slit.tick_structure();
    slit.tick_damage(dt);
    let net = slit.flooding.as_ref().unwrap();
    let p = RHO_SEAWATER * GRAVITY * 0.5;
    let inertia = 0.01_f64.powi(3) / 12.;
    let width = 0.0016 + p * 0.24_f64.powi(4) / (120. * 210e9 * inertia);
    let flow = 0.7 * 0.24 * width * GRAVITY.sqrt();
    add(
        "Кромка",
        "Длина снятого шага",
        "м",
        net.openings[0].slit_length,
        0.24,
        1e-10,
    );
    add(
        "Кромка",
        "Раскрытие полосы",
        "м²",
        net.openings[0].area,
        0.24 * width,
        1e-10,
    );
    add(
        "Кромка",
        "Реакция одной опоры",
        "Н",
        slit.structure.as_ref().unwrap().joints[0]
            .grips
            .as_ref()
            .unwrap()
            .pins[0]
            .peel_n,
        0.5 * p * 0.08 * 0.24,
        1e-5,
    );
    add(
        "Кромка",
        "Объём одного шага",
        "м³",
        net.compartments[0].water,
        flow * dt,
        1e-10,
    );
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
    // Обратная задача. Подбираем работу на остаточный ход 40 мм, затем
    // сверяем состояние и пробой при превышении запаса на 10 кДж.
    let mut box_hull = h.clone();
    box_hull.rivets.clear();
    let mut tank = FloodingNetwork::new(1.);
    tank.add_compartment(Compartment::new("Трюм", 4., 2., 0., 2.).at_x(-2.));
    let mut crush = ShipWorld::at_equilibrium(
        box_hull,
        MassProperties::new(8200., 0.4),
        RHO_SEAWATER,
        1. / 120.,
        rule,
    )
    .unwrap()
    .with_flooding(tank, ImpactMaterials::default())
    .with_structure(vec![])
    .unwrap();
    let load = PI * 12500. + 16000.;
    let spring = 250e6 * 0.25 / (2. * 210e9 * 0.01);
    let work = |z: f64| load * (0.5 * spring + z) + PI * 625000. * z * z;
    let press = ImpactEvent {
        shape: ImpactShape::Ice,
        position: Vec3::new(0., 1., 1.),
        mass_kg: work(0.04) / 50.,
        ..hit
    };
    // Интеграл квадратичной по r² вмятины на плоском борту.
    // ∫dA·d(r) = πR²d/3. Центр объёма отстоит от листа на 3d/10.
    let mut wet = crush.clone();
    let mut rib = crush.clone();
    let pressure_point = Vec3::new(0., 1., 0.5);
    // В обратной задаче задаём давление. Борт плоский, объём вмятины
    // известен аналитически, при наличии клапана интегрируем p dV.
    for (area, p) in [(0., 750_000.0_f64), (0.005, 300_000.)] {
        let compliance = 16. / 2.2e9;
        let release = 0.62 * area * (2. * p / RHO_SEAWATER).sqrt() / 120.;
        let change = compliance * p + release;
        let depth = change * 3. / (PI * 0.25);
        let fluid = p * (0.5 * compliance * p + release / 3.);
        let mut locked = crush.clone();
        let n = locked.flooding.as_mut().unwrap();
        n.spatial = true;
        n.compartments[0].water = 16.;
        if area > 0. {
            n.add_opening(
                Opening::new(
                    "Сброс",
                    Port::Compartment(0),
                    Port::Sea,
                    area,
                    0.5,
                    OpeningKind::Valve,
                )
                .with_cd(0.62),
            );
        }
        let event = ImpactEvent {
            position: pressure_point,
            mass_kg: (work(depth) + fluid) / 50.,
            ..press
        };
        locked.queue_impact(event).unwrap();
        locked.tick_damage(1. / 120.);
        let n = locked.flooding.as_ref().unwrap();
        let group = if area > 0. {
            "Выпуск"
        } else {
            "Подпор"
        };
        add(
            group,
            "Остаточный ход",
            "м",
            locked.shell_damage.dents[0].depth,
            depth,
            3e-6,
        );
        add(group, "Противодавление", "Па", n.lock_report().1, p, 40.);
        add(
            group,
            "Работа против воды",
            "Дж",
            event.normal_energy() - work(locked.shell_damage.dents[0].depth),
            fluid,
            0.15,
        );
        add(
            group,
            "Водный баланс",
            "м³",
            n.balance.residual(),
            0.,
            1e-12,
        );
    }
    wet.queue_impact(ImpactEvent {
        position: pressure_point,
        ..press
    })
    .unwrap();
    wet.tick_damage(1. / 120.);
    let lost = PI * 0.25 * 0.04 / 3.;
    let (force, torque, hydro) = wet.buoyancy_force_torque();
    add(
        "Прогиб",
        "Потеря погружённого объёма",
        "м³",
        wet.dent_volume(),
        lost,
        2e-5,
    );
    add(
        "Прогиб",
        "Плавучесть с вмятиной",
        "Н",
        force.z,
        (8. - lost) * RHO_SEAWATER * GRAVITY,
        0.2,
    );
    add(
        "Прогиб",
        "Кренящий момент",
        "Н·м",
        torque.x,
        -lost * (1. - 0.3 * 0.04) * RHO_SEAWATER * GRAVITY,
        0.2,
    );
    add(
        "Прогиб",
        "Смещение центра величины",
        "м",
        hydro.cb.y,
        -lost * (1. - 0.3 * 0.04) / (8. - lost),
        3e-6,
    );
    // Вода в трюме и осадка независимы. Та же вмятина остаётся
    // при смене уровня моря. Площадь дна 8 м², воды ровно 8 м³.
    let mut inside = wet.clone();
    let n = inside.flooding.as_mut().unwrap();
    n.spatial = true;
    n.compartments[0].water = 8.;
    let mut dry = Compartment::new("Сухой", 2., 2., 0., 2.).at_x(2.);
    dry.water = 0.;
    n.add_compartment(dry);
    let mut seam = Opening::new(
        "Стык",
        Port::Compartment(0),
        Port::Compartment(1),
        0.008,
        0.004,
        OpeningKind::BulkheadRupture,
    )
    .closed();
    seam.xy = Some([2., 0.]);
    seam.patch_factor = 0.;
    seam.span = 0.008;
    let k = n.add_opening(seam);
    n.panels.push(shipyard_core::flooding::SteelPanel::new(
        k, None, 0, 2., 0.5, 0.012,
    ));
    n.step(1. / 120.);
    let height = 1. + lost / 8.;
    let room = &n.compartments[0];
    add(
        "Трюм",
        "Вместимость после смятия",
        "м³",
        room.volume(),
        16. - lost,
        2e-5,
    );
    add(
        "Трюм",
        "Подъём зеркала",
        "м",
        n.surface(0).elevation - 1.,
        lost / 8.,
        3e-6,
    );
    add(
        "Трюм",
        "Поперечное смещение воды",
        "м",
        n.surface(0).centroid.y,
        -lost * (1. - 0.3 * 0.04) / 8.,
        3e-6,
    );
    add(
        "Трюм",
        "Объём воздуха",
        "м³",
        room.air_volume(),
        8. - lost,
        2e-5,
    );
    add(
        "Трюм",
        "Средняя нагрузка на стенку",
        "Па",
        n.panels[0].pressure_pa,
        RHO_SEAWATER * GRAVITY * height.powi(2) / 4.,
        0.02,
    );
    add("Трюм", "Сохранение воды", "м³", n.total_water(), 8., 1e-12);
    n.compartments[0].water = 0.5 * 8. - 0.5 * lost;
    n.step(1. / 120.);
    add(
        "Трюм",
        "Вода до середины вмятины",
        "м",
        n.surface(0).elevation,
        0.5,
        3e-6,
    );
    n.compartments[0].water = 0.;
    n.step(1. / 120.);
    add(
        "Трюм",
        "Осушение без остатка",
        "м³",
        n.total_water(),
        0.,
        1e-12,
    );
    wet.water_level -= 0.5;
    add(
        "Прогиб",
        "Ватерлиния через центр",
        "м³",
        wet.dent_volume(),
        lost / 2.,
        1e-5,
    );
    wet.water_level -= 0.5;
    add(
        "Прогиб",
        "Вмятина над водой",
        "м³",
        wet.dent_volume(),
        0.,
        1e-12,
    );
    rib.queue_impact(ImpactEvent {
        position: pressure_point,
        mass_kg: work(0.08) / 50.,
        ..press
    })
    .unwrap();
    rib.tick_damage(1. / 120.);
    add(
        "Излом",
        "Утрата одной опоры",
        "шт",
        rib.shell_damage.breaks.len() as f64,
        1.,
        0.,
    );
    add(
        "Излом",
        "Новый пролёт",
        "м",
        rib.shell_damage.plates[0].span,
        2.,
        1e-10,
    );
    add(
        "Излом",
        "Предел листа 10 мм",
        "Па",
        rib.shell_damage.plates[0].limit_pa(),
        12500.,
        1e-8,
    );
    // На высоте 0,5 м при осадке 3 м за 0,1 с действует напор 2,5 м.
    rib.water_level += 2.;
    rib.tick_damage(0.1);
    add(
        "Излом",
        "Перегрузка за 0,1 с",
        "доля",
        rib.shell_damage.plates[0].damage,
        0.2 * (2.5 * RHO_SEAWATER * GRAVITY / 12500. - 1.),
        1e-8,
    );
    rib.tick_damage(0.5);
    let net = rib.flooding.as_ref().unwrap();
    let k = rib.shell_damage.plates[0].opening.unwrap();
    add(
        "Излом",
        "Площадь щели в листе",
        "м²",
        net.openings[k].area,
        0.2 * 0.0025,
        1e-12,
    );
    let mut strong = crush.clone();
    let mut quay = crush.clone();
    // Короб подходит торцом со скоростью 5 м/с, в контакте две точки.
    // Работа на одну точку 0,10 × 8200 × (25 − 2,25) / 4 Дж.
    assert!(quay.set_free_quay(&[[2.35, -3.], [2.35, 3.]]));
    quay.body.velocity.x = 5.;
    quay.step();
    quay.step();
    add(
        "Вмятина",
        "Работа при навале на причал",
        "Дж",
        work(quay.shell_damage.dents[0].depth),
        4663.75,
        1e-8,
    );
    // Середина наружной стойки находится под центром удара. Вторая
    // стойка неподвижна. Из разности 40 мм уплотнение выбирает 3 мм.
    let mut door = Opening::new(
        "Дверь",
        Port::Compartment(0),
        Port::Compartment(1),
        2.,
        1.,
        OpeningKind::Door,
    )
    .closed();
    door.span = 2.;
    door.xy = Some([0., 0.5]);
    door.door_seal = Some(DoorSeal::new(false, 1, [0., 1., 0., 2.]));
    let net = crush.flooding.as_mut().unwrap();
    net.compartments[0] = Compartment::new("А", 2., 2., 0., 2.).at_x(-2.);
    net.add_compartment(Compartment::new("Б", 2., 2., 0., 2.).at_x(0.));
    net.add_opening(door);
    crush.queue_impact(press).unwrap();
    crush.step();
    add(
        "Вмятина",
        "Остаточная щель у двери",
        "м",
        crush.flooding.as_ref().unwrap().openings[0]
            .door_seal
            .unwrap()
            .jam_m,
        0.00925,
        1e-10,
    );
    let dent = crush.shell_damage.dents[0];
    add(
        "Вмятина",
        "Остаточная стрелка",
        "м",
        dent.depth,
        0.04,
        1e-10,
    );
    add("Вмятина", "Прогиб рамы", "м", dent.rib_depth, 0.04, 1e-10);
    let midway = crush.shell_damage.displacement(Vec3::new(0., 1., 1.25));
    add(
        "Вмятина",
        "Смещение на половине радиуса",
        "м",
        -midway.y,
        0.0225,
        1e-10,
    );
    add(
        "Вмятина",
        "Остаточный предел станции",
        "Па",
        crush.structure.as_ref().unwrap().beam.stations[2]
            .material
            .yield_strength,
        250e6 * (1. - 0.3 * 4. / 9.),
        1e-5,
    );
    let pierced = strong
        .queue_impact(ImpactEvent {
            mass_kg: (work(0.09) + 10000.) / 50.,
            ..press
        })
        .unwrap();
    add(
        "Вмятина",
        "Пробой по оставшейся энергии",
        "м²",
        pierced.breaches.iter().find(|x| x.primary).unwrap().area_m2,
        6500. / (1.4 * 400e6 * 0.01),
        1e-12,
    );
}

fn seam_jet(
    add: &mut impl FnMut(&'static str, &str, &'static str, f64, f64, f64),
    row: shipyard_core::flooding::SeamRivets,
) {
    // Открыта только средняя треть. Горизонтальная струя выходит
    // на полувысоте щели. Получатель с плоским дном имеет площадь 8 м².
    let mut n = FloodingNetwork::new(0.);
    n.spatial = true;
    for (x, v) in [(-2., 19.2), (0., 0.)] {
        n.add_compartment(
            Compartment::new("Трюм", 2., 4., 0., 3.)
                .at_x(x)
                .with_water(v),
        );
    }
    let mut o = Opening::new(
        "Шов",
        Port::Compartment(0),
        Port::Compartment(1),
        0.0048,
        0.004,
        OpeningKind::BulkheadRupture,
    )
    .closed();
    o.xy = Some([0., 0.]);
    o.span = 0.008;
    o.patch_factor = 0.;
    let index = n.add_opening(o);
    let mut panel = shipyard_core::flooding::SteelPanel::new(index, None, 0, 2.4, 0.6, 0.04);
    panel.rivets = Some(row);
    n.panels.push(panel);
    n.step(1. / 120.);
    let gap = 0.0015 + 0.3 * n.panels[0].bow_m.abs();
    let rate = n.openings[index].moved;
    let speed = rate / (0.2 * gap);
    let flight = ((gap - 2. * n.compartments[1].water / 8.) / GRAVITY).sqrt();
    let mut jets = vec![];
    n.visit_streams(|_, j| jets.extend(j));
    add("Течь", "Число струй", "шт", jets.len() as f64, 1., 0.);
    if let Some(j) = jets.first() {
        add("Течь", "Высота выхода", "м", j.lip.z, gap / 2., 1e-10);
        add("Течь", "Расход через разрыв", "м³/с", j.flow, rate, 1e-12);
        add("Течь", "Скорость струи", "м/с", j.velocity.x, speed, 1e-8);
        add(
            "Течь",
            "Дальность до воды",
            "м",
            j.landing().x,
            speed * flight,
            2e-6,
        );
    }
}
