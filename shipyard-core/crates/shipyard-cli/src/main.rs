//! Консольный прототип «Шпангоут» (Фаза 0): вся физика без движка.
//!
//! Запуск: `cargo run -p shipyard-cli -- barge|beam|flood|sim|all`

use shipyard_core::flooding::{
    Bulkhead, Compartment, FloodingNetwork, Opening, OpeningKind, Port, Pump,
};
use shipyard_core::hydrostatics::{
    self, compute, design_float, gz_curve, solve_float, stability_warnings, FloatState,
    Hydrostatics, IntegrationRule, MassProperties, SeaSurface, WaterPlane,
};
use shipyard_core::simulation::{Damping, ShipWorld};
use shipyard_core::structure::{BeamModel, PointLoad};
use shipyard_core::{Hull, GRAVITY, RHO_SEAWATER};

const L: f64 = 20.0;
const B: f64 = 6.0;
const D: f64 = 3.0;
/// Расчётная осадка демо-баржи, м.
const T: f64 = 1.0;
const RULE: IntegrationRule = IntegrationRule::Trapezoid;

fn main() {
    let arg = std::env::args().nth(1).unwrap_or_else(|| "all".into());
    match arg.as_str() {
        "barge" => barge(),
        "beam" => beam(),
        "flood" => flood(),
        "sim" => sim(),
        "all" => {
            barge();
            beam();
            flood();
            sim();
        }
        "presets" => presets(),
        "json" => {
            let path = std::env::args()
                .nth(2)
                .expect("usage: json <путь к чертежу>");
            from_json(&path);
        }
        other => {
            eprintln!("Неизвестная команда: {other}. Доступно: barge | beam | flood | sim | all | json <file> | presets");
            std::process::exit(2);
        }
    }
}

fn header(s: &str) {
    println!("\n=== {s} ===");
}

fn barge() {
    header("ГИДРОСТАТИКА: прямоугольная баржа 20×6×3 м");
    let hull = Hull::barge("Баржа-1", L, B, D, 11);
    let mass = RHO_SEAWATER * L * B * T; // осадка 1 м
    let mp = MassProperties::new(mass, 1.5);
    let st = solve_float(&hull, &mp, RHO_SEAWATER, RULE).unwrap();
    print_hydro(&st, &mp);

    println!("\nЭталон (аналитика):");
    println!(
        "  T = m/(ρ·L·B) = {:.4} м | KB = T/2 = {:.4} м | BM = B²/(12T) = {:.4} м | GM = {:.4} м",
        mass / (RHO_SEAWATER * L * B),
        0.5,
        B * B / 12.0,
        0.5 + B * B / 12.0 - 1.5
    );

    header("КРЕН ОТ СМЕЩЕНИЯ ГРУЗА: 10 т на 3 м в правый борт");
    let shifted = mp.shift_cargo_transverse(10_000.0, 3.0);
    let st2 = solve_float(&hull, &shifted, RHO_SEAWATER, RULE).unwrap();
    let gm = st.hydro.gm(mp.kg);
    let tcg = shifted.tcg;
    println!(
        "  TCG = {:.4} м → крен {:.3}° (малые углы: atan(TCG/GM) = {:.3}°)",
        tcg,
        st2.heel.to_degrees(),
        (tcg / gm).atan().to_degrees()
    );
    println!(
        "  Человеческое объяснение: груз сдвинул ЦТ вправо на {:.0} см, судно накреняется, пока ЦВ не встанет под ЦТ.",
        tcg * 100.0
    );

    header("КРИВАЯ GZ (плечо остойчивости)");
    let angles: Vec<f64> = (0..=40)
        .step_by(5)
        .map(|d| (d as f64).to_radians())
        .collect();
    let curve = gz_curve(&hull, &mp, RHO_SEAWATER, &angles, RULE).unwrap();
    let bm = st.hydro.bm_t;
    let limit = (T.min(D - 1.0) / (B / 2.0)).atan().to_degrees();
    println!("  угол°   GZ числ., м   GZ wall-sided, м");
    println!("  (wall-sided точна до {limit:.1}° — дальше киль выходит из воды,");
    println!("   и формула завышает плечо: это честно видно в расхождении строк)");
    for (a, g) in curve {
        let exact = a.sin() * (gm + 0.5 * bm * a.tan().powi(2));
        println!("  {:5.1}   {:11.4}   {:16.4}", a.to_degrees(), g, exact);
    }

    header("ПАНЕЛЬ ЖИЗНЕСПОСОБНОСТИ");
    for w in stability_warnings(&hull, &st.hydro, &mp, 0.0) {
        println!("  [{:?}] {}", w.level, w.message);
    }
}

fn print_hydro(st: &FloatState, mp: &MassProperties) {
    let h: &Hydrostatics = &st.hydro;
    println!("  Осадка на миделе:      {:.4} м", st.draft_midship());
    println!(
        "  Водоизмещение:         {:.1} т ({:.0} кН)",
        h.displacement_kg(RHO_SEAWATER) / 1000.0,
        h.displacement_n(RHO_SEAWATER) / 1e3
    );
    println!("  Объём погружённый:     {:.3} м³", h.volume);
    println!(
        "  ЦВ (x, y, z):          ({:.3}, {:.3}, {:.3}) м",
        h.cb.x, h.cb.y, h.cb.z
    );
    println!(
        "  Площадь ватерлинии:    {:.3} м² (Cwp = {:.3})",
        h.awp, h.cwp
    );
    println!(
        "  KB / BM / KM:          {:.3} / {:.3} / {:.3} м",
        h.kb, h.bm_t, h.km_t
    );
    println!("  GM = KB + BM − KG:     {:.3} м", h.gm(mp.kg));
    println!("  GM_L (дифферент):      {:.2} м", h.gm_longitudinal(mp.kg));
    println!(
        "  Крен / дифферент:      {:.3}° / {:.3}°",
        st.heel.to_degrees(),
        st.trim.to_degrees()
    );
}

fn beam() {
    header("КОРПУСНАЯ БАЛКА: груз по концам → перегиб");
    let hull = Hull::barge("Баржа-1", L, B, D, 21);
    let mass = RHO_SEAWATER * L * B * T;
    let loads = vec![
        PointLoad::from_mass(-L / 2.0, mass * 0.45),
        PointLoad::from_mass(L / 2.0, mass * 0.45),
    ];
    let model = BeamModel::from_hull(
        &hull,
        &WaterPlane::upright(T),
        &SeaSurface::Calm,
        &loads,
        RHO_SEAWATER,
        RULE,
    )
    .unwrap();
    let rep = model.analyze(RULE).unwrap();
    println!("   x, м     V, кН      M, кН·м    σ_палуба, МПа   использ.");
    for i in (0..rep.x.len()).step_by(2) {
        println!(
            "  {:6.2}  {:9.1}  {:10.1}  {:13.2}  {:8.1}%",
            rep.x[i],
            rep.shear[i] / 1e3,
            rep.moment[i] / 1e3,
            rep.sigma_deck[i] / 1e6,
            rep.utilization[i] * 100.0
        );
    }
    println!("  {}", rep.explain());

    header("ТО ЖЕ СУДНО НА ВОЛНЕ (гребень на миделе, a=0.6 м, λ=L)");
    let uniform: Vec<PointLoad> = hull
        .stations()
        .iter()
        .map(|&x| PointLoad::from_mass(x, mass / hull.frames.len() as f64))
        .collect();
    let sea = SeaSurface::Sine {
        amplitude: 0.6,
        length: L,
        phase: 0.0,
    };
    let wave = BeamModel::from_hull(
        &hull,
        &WaterPlane::upright(T),
        &sea,
        &uniform,
        RHO_SEAWATER,
        RULE,
    )
    .unwrap();
    let rep2 = wave.analyze(RULE).unwrap();
    println!("  {}", rep2.explain());
}

fn flood() {
    header("ЗАТОПЛЕНИЕ: пробоина в носу, переборка, насос");
    let mut net = FloodingNetwork::new(2.0);
    let nose = net.add_compartment(Compartment::new("Носовой", 4.0, 6.0, 0.0, 3.0));
    let mid = net.add_compartment(Compartment::new("Средний", 6.0, 6.0, 0.0, 3.0));
    let aft = net.add_compartment(Compartment::new("Кормовой", 6.0, 6.0, 0.0, 3.0).sealed());
    net.add_bulkhead(Bulkhead::new("ПБ-1", nose, mid, 1.5, 0.0));
    net.add_opening(
        Opening::new(
            "Дверь в корму",
            Port::Compartment(mid),
            Port::Compartment(aft),
            0.4,
            0.1,
            OpeningKind::Door,
        )
        .closed(),
    );
    net.add_pump(Pump::new("Носовой насос", nose, Port::Sea, 0.08, 6_000.0));
    net.breach(nose, 0.06, 0.0);
    println!("  Пробоина 0.06 м² на днище, уровень моря 2.0 м, ПБ-1 предел 1.5 м");

    let dt = 0.1;
    let mut printed = 0;
    for step in 0..3600 {
        let events = net.step(dt);
        for e in events {
            println!("  t={:6.1} с  {}", e.time, e.detail);
        }
        if step % 600 == 0 {
            printed += 1;
            let _ = printed;
            let st = net.status();
            println!(
                "  t={:6.1} с  нос {:.2} м ({:+.3} м³/с) | средний {:.2} м | корма {:.2} м | ПБ {:.0}% предела",
                net.time, st[nose].level, st[nose].net_flow, st[mid].level, st[aft].level,
                net.max_bulkhead_head_ratio(nose) * 100.0
            );
        }
        if step == 1200 {
            net.set_pump_on("Носовой насос", true);
            println!(
                "  t={:6.1} с  ПРИКАЗ: включить носовой насос (0.08 м³/с)",
                net.time
            );
        }
    }
    println!(
        "  Свободные поверхности: Σi = {:.2} м⁴",
        net.free_surface_moment_sum()
    );
    let hull = Hull::barge("Баржа-1", L, B, D, 11);
    let h = compute(&hull, &WaterPlane::upright(T), RULE).unwrap();
    println!(
        "  Потеря GM на свободных поверхностях: {:.3} м (было {:.2} м)",
        hydrostatics::free_surface_correction(net.free_surface_moment_sum(), h.volume),
        h.gm(1.5)
    );
    println!("  Энергия насосов: {:.2} кВт·ч", net.energy_j / 3.6e6);
}

fn sim() {
    header("ПЛАВАНИЕ 6DOF: вертикальная качка и затухание");
    let hull = Hull::barge("Баржа-1", L, B, D, 11);
    let mass = RHO_SEAWATER * L * B * T;
    let mp = MassProperties::new(mass, 1.5);
    let mut w = ShipWorld::at_equilibrium(hull, mp, RHO_SEAWATER, 1.0 / 240.0, RULE).unwrap();
    w.damping.linear.z = Damping::heave_fraction(mass, RHO_SEAWATER, L * B, 0.15);
    w.damping.angular.x = 2e6;
    w.body.position.z += 0.3;
    let t_theory = std::f64::consts::TAU * (mass / (RHO_SEAWATER * GRAVITY * L * B)).sqrt();
    println!("  Теоретический период качки T = 2π√(m/(ρgA)) = {t_theory:.3} с");
    println!("   t, с    осадка, м    крен°   дифферент°   F_z, кН");
    for i in 0..40 {
        let r = w.run(0.5);
        if i % 4 == 0 {
            println!(
                "  {:6.2}   {:10.4}  {:7.3}  {:11.3}  {:9.1}",
                r.time,
                r.draft,
                r.heel.to_degrees(),
                r.trim.to_degrees(),
                r.force_z / 1e3
            );
        }
    }
    println!(
        "  Итог: судно село на аналитическую осадку 1.0000 м (ошибка {:.2e} м)",
        (w.draft() - 1.0).abs()
    );
}

fn from_json(path: &str) {
    let text = std::fs::read_to_string(path).expect("не удалось прочитать чертёж");
    let hull = Hull::from_json(&text).expect("невалидный JSON чертежа");
    // Проектная проба — единый источник с панелью жизнеспособности редактора
    // (design_float): масса 0.35·ρ·V, KG = D/2, трапеции. Предупреждения совпадают.
    let (st, mp) = design_float(&hull).expect("проектная проба чертежа");
    header(&format!(
        "ЧЕРТЁЖ: {} ({} шпангоутов)",
        hull.name,
        hull.frames.len()
    ));
    print_hydro(&st, &mp);
    for w in stability_warnings(&hull, &st.hydro, &mp, 0.0) {
        println!("  [{:?}] {}", w.level, w.message);
    }
}

/// Пресеты редактора (Фаза 3): проектная проба каждого + предупреждения.
fn presets() {
    for name in shipyard_core::geometry::preset_names() {
        let hull = shipyard_core::geometry::preset(name).expect("пресет должен существовать");
        let (st, mp) = design_float(&hull).expect("проектная проба пресета");
        header(&format!(
            "ПРЕСЕТ: {} ({} шпангоутов)",
            hull.name,
            hull.frames.len()
        ));
        print_hydro(&st, &mp);
        for w in stability_warnings(&hull, &st.hydro, &mp, 0.0) {
            println!("  [{:?}] {}", w.level, w.message);
        }
    }
}
