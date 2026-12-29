//! Покой на борту и подволоке, момент инерции и замкнутый баланс
//! импульса. Аналитические эталоны не используют отсечение плоскостью.
use shipyard_core::flooding::{Compartment, FloodingNetwork};
use shipyard_core::hydrostatics::Vec3;
use shipyard_core::{GRAVITY, RHO_SEAWATER};

fn tank(up: Vec3) -> FloodingNetwork {
    let mut net = FloodingNetwork::new(0.);
    net.spatial = true;
    net.inertial = true;
    net.current_feedback = true;
    net.flow_floor = Some(0.);
    net.large_angles = true;
    net.wall_contact = true;
    net.up = up;
    net.add_compartment(
        Compartment::new("Трюм", 4., 2., 0., 3.)
            .at_x(-2.)
            .with_water(6.),
    );
    net.step(1. / 120.);
    net
}

pub(super) fn check(add: &mut impl FnMut(&'static str, &str, &'static str, f64, f64, f64)) {
    check_contact(add);
    let mut net = tank(Vec3::y());
    let mass = 6. * RHO_SEAWATER;
    // Ширина слоя у левого борта 6/(4*3) = 0,5 м.
    let center = Vec3::new(0., -0.75, 1.5);
    add(
        "Переворот",
        "ЦТ на борту",
        "м",
        (net.surface(0).centroid - center).norm(),
        0.,
        1e-10,
    );
    add(
        "Переворот",
        "Инерция на борту",
        "кг·м²",
        net.floor_inertia_at(0, center).map_or(f64::NAN, |x| x.x),
        mass * (0.25 + 9.) / 12.,
        1e-7,
    );
    let inverted = tank(-Vec3::z());
    let top = Vec3::new(0., 0., 3. - 0.75 / 2.);
    add(
        "Переворот",
        "ЦТ под подволоком",
        "м",
        (inverted.surface(0).centroid - top).norm(),
        0.,
        1e-10,
    );
    add(
        "Переворот",
        "Инерция при 180°",
        "кг·м²",
        inverted.floor_inertia_at(0, top).map_or(f64::NAN, |x| x.x),
        mass * (4. + 0.75 * 0.75) / 12.,
        1e-7,
    );
    // В начале наклоняем вектор тяжести на 0,01 рад. Начальное ускорение
    // вдоль свободной поверхности равно касательной составляющей тяжести.
    let a = 0.01_f64;
    net.up = Vec3::new(0., a.cos(), -a.sin());
    net.step(0.001);
    let (force, _) = net.current_load_at(Vec3::zeros());
    add(
        "Переворот",
        "Начальное ускорение",
        "м/с²",
        -force.z / mass,
        GRAVITY * a.sin(),
        0.0002,
    );

    let mut net = tank(Vec3::y());
    let dt = 1. / 120.;
    let pivot = Vec3::new(0.3, 1.2, 0.7);
    let mut impulse = Vec3::zeros();
    let mut angular = Vec3::zeros();
    let mut max_p = 0_f64;
    let mut max_l = 0_f64;
    for i in 1..=600 {
        let angle = std::f64::consts::FRAC_PI_2 * (i as f64 / 600.);
        net.up = Vec3::new(0., angle.cos(), -angle.sin());
        net.step(dt);
        let (f, m) = net.current_load_at(pivot);
        impulse += f * dt;
        angular += m * dt;
        let (p, l) = net
            .turning_momentum(0)
            .unwrap_or((Vec3::repeat(f64::INFINITY), Vec3::zeros()));
        max_p = max_p.max((impulse + p).norm());
        max_l = max_l.max((angular + l - pivot.cross(&p)).norm());
    }
    add("Переворот", "Баланс импульса", "Н·с", max_p, 0., 1e-7);
    add("Переворот", "Баланс момента", "Н·м·с", max_l, 0., 1e-7);
    net.up = -Vec3::z();
    net.run(35., dt);
    add(
        "Переворот",
        "После успокоения",
        "м",
        (net.surface(0).centroid - top).norm(),
        0.,
        1e-4,
    );
}

/// Ранний контакт слоя при внезапном отклонении вектора тяжести.
/// При h → 0 скорость g sin(α) h и добавка к давлению ρ (g sin(α) h)².
fn check_contact(add: &mut impl FnMut(&'static str, &str, &'static str, f64, f64, f64)) {
    let a = 0.25_f64;
    let h = 1e-5;
    let pressure = RHO_SEAWATER * (GRAVITY * a.sin() * h).powi(2);
    for (name, up, toward, face, area, point) in [
        (
            "Подволок",
            Vec3::y(),
            Vec3::z(),
            5,
            2.,
            Vec3::new(0., -0.75, 3.),
        ),
        (
            "Настил",
            Vec3::y(),
            -Vec3::z(),
            4,
            2.,
            Vec3::new(0., -0.75, 0.),
        ),
        (
            "Правая стенка",
            -Vec3::z(),
            Vec3::y(),
            3,
            3.,
            Vec3::new(0., 1., 2.625),
        ),
        (
            "Левая стенка",
            -Vec3::z(),
            -Vec3::y(),
            2,
            3.,
            Vec3::new(0., -1., 2.625),
        ),
    ] {
        let mut net = tank(up);
        net.up = up * a.cos() - toward * a.sin();
        net.step(h);
        let x = net.turning_contacts().iter().find(|x| x.face == face);
        add(
            "Набег",
            &format!("{name}, площадь"),
            "м²",
            x.map_or(f64::NAN, |x| x.area),
            area,
            1e-10,
        );
        add(
            "Набег",
            &format!("{name}, центр"),
            "м",
            x.map_or(f64::NAN, |x| (x.point - point).norm()),
            0.,
            1e-10,
        );
        add(
            "Набег",
            &format!("{name}, p/(ρu²)"),
            "1",
            x.map_or(f64::NAN, |x| x.pressure / pressure),
            1.,
            2e-5,
        );
    }
}
