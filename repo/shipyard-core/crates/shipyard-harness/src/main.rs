//! Differential harness «Шпангоут»: ядро против аналитических эталонов.
//!
//! Философия проекта: физике верим только там, где есть автосверка с эталоном.
//! Печатает таблицу «численно / эталон / ошибка / допуск» и возвращает код 1,
//! если хотя бы одна проверка вышла за допуск (пригодно для CI).
//!
//! Запуск: `cargo run -p shipyard-harness`

use shipyard_core::flooding::{Compartment, FloodingNetwork, Opening, OpeningKind, Port, Pump};
use shipyard_core::geometry::{
    clip_half_plane, section_properties, HalfPlane, Hull, Point2D,
};
use shipyard_core::hydrostatics::{
    self, compute, gz, solve_float, solve_heel, solve_sinkage, solve_trim, IntegrationRule,
    MassProperties, SeaSurface, WaterPlane,
};
use shipyard_core::simulation::{Damping, ShipWorld};
use shipyard_core::structure::{thin_wall_uniform, BeamModel, PointLoad};
use shipyard_core::wave::WaveField;
use shipyard_core::{AIR_GAMMA, GRAVITY, P_ATM, RHO_SEAWATER};

const L: f64 = 20.0;
const B: f64 = 6.0;
const D: f64 = 3.0;
const T: f64 = 1.0;
const KG: f64 = 1.5;
const RULE: IntegrationRule = IntegrationRule::Trapezoid;

struct Case {
    group: &'static str,
    name: String,
    unit: &'static str,
    numeric: f64,
    analytic: f64,
    /// Абсолютный допуск.
    tol: f64,
}

impl Case {
    fn ok(&self) -> bool {
        (self.numeric - self.analytic).abs() <= self.tol
    }
    fn err(&self) -> f64 {
        (self.numeric - self.analytic).abs()
    }
}

fn barge() -> Hull {
    Hull::barge("Эталонная баржа", L, B, D, 11)
}

fn mass() -> f64 {
    RHO_SEAWATER * L * B * T
}

fn main() {
    let mut cases: Vec<Case> = Vec::new();
    let mut add = |group: &'static str, name: &str, unit: &'static str, numeric: f64, analytic: f64, tol: f64| {
        cases.push(Case { group, name: name.to_string(), unit, numeric, analytic, tol });
    };

    // ---------- ГЕОМЕТРИЯ ----------
    let rect = vec![
        Point2D::new(-3.0, 0.0),
        Point2D::new(3.0, 0.0),
        Point2D::new(3.0, 3.0),
        Point2D::new(-3.0, 3.0),
    ];
    let s = section_properties(&rect);
    add("геометрия", "площадь прямоугольника 6×3", "м²", s.area, 18.0, 1e-12);
    add("геометрия", "I_x прямоугольника = b·h³/12", "м⁴", s.i_about_x, 6.0 * 27.0 / 12.0, 1e-12);
    let tri = vec![Point2D::new(0.0, 0.0), Point2D::new(4.0, 0.0), Point2D::new(0.0, 3.0)];
    let st = section_properties(&tri);
    add("геометрия", "площадь треугольника = b·h/2", "м²", st.area, 6.0, 1e-12);
    add("геометрия", "I_x треугольника = b·h³/36", "м⁴", st.i_about_x, 4.0 * 27.0 / 36.0, 1e-12);
    let trap = vec![
        Point2D::new(-3.0, 0.0),
        Point2D::new(3.0, 0.0),
        Point2D::new(1.0, 4.0),
        Point2D::new(-1.0, 4.0),
    ];
    add("геометрия", "площадь трапеции = (a+b)h/2", "м²", section_properties(&trap).area, (6.0 + 2.0) * 4.0 / 2.0, 1e-12);
    let heel = 0.2_f64;
    let heeled = section_properties(&clip_half_plane(&rect, &HalfPlane::heeled(heel, 1.0)));
    add("клиппинг", "накренённое сечение A = B·d/cos φ", "м²", heeled.area, 6.0 / heel.cos(), 1e-10);
    add("клиппинг", "погружённый + надводный = полный", "м²",
        section_properties(&clip_half_plane(&rect, &HalfPlane::upright(1.3))).area
            + section_properties(&clip_half_plane(&rect, &HalfPlane::upright(1.3).flipped())).area,
        18.0, 1e-9);

    // ---------- ГИДРОСТАТИКА ----------
    let hull = barge();
    let m = mass();
    let mp = MassProperties::new(m, KG);
    let h = compute(&hull, &WaterPlane::upright(T), RULE).unwrap();
    add("гидростатика", "объём V = L·B·T", "м³", h.volume, L * B * T, 1e-9);
    add("гидростатика", "ЦВ: KB = T/2", "м", h.kb, T / 2.0, 1e-12);
    add("гидростатика", "площадь ватерлинии = L·B", "м²", h.awp, L * B, 1e-9);
    add("гидростатика", "I_T = L·B³/12", "м⁴", h.i_t, L * B.powi(3) / 12.0, 1e-8);
    add("гидростатика", "I_L = B·L³/12", "м⁴", h.i_l, B * L.powi(3) / 12.0, 1e-7);
    add("гидростатика", "BM = B²/(12T)", "м", h.bm_t, B * B / (12.0 * T), 1e-12);
    let draft = solve_sinkage(&hull, 0.0, 0.0, m, RHO_SEAWATER, RULE).unwrap();
    add("гидростатика", "осадка T = m/(ρ·L·B)", "м", draft, m / (RHO_SEAWATER * L * B), 1e-9);
    let float = solve_float(&hull, &mp, RHO_SEAWATER, RULE).unwrap();
    let gm_an = T / 2.0 + B * B / (12.0 * T) - KG;
    add("остойчивость", "GM = KB + BM − KG", "м", float.gm, gm_an, 1e-9);

    let bm = B * B / (12.0 * T);
    for deg in [10.0_f64, 15.0] {
        let a = deg.to_radians();
        let num = gz(&hull, &mp, RHO_SEAWATER, a, 0.0, RULE).unwrap();
        let exact = a.sin() * (gm_an + 0.5 * bm * a.tan().powi(2));
        add("остойчивость", &format!("GZ wall-sided при {deg:.0}°"), "м", num, exact, 1e-8);
    }

    let (w_cargo, dy) = (10_000.0_f64, 3.0_f64);
    let shifted = mp.shift_cargo_transverse(w_cargo, dy);
    let tcg = w_cargo * dy / m;
    let heel_num = solve_heel(&hull, &shifted, RHO_SEAWATER, 0.0, RULE).unwrap();
    // Эталон: tan φ·(GM + ½BM tan²φ) = TCG (независимая бисекция).
    let f = |x: f64| x * (gm_an + 0.5 * bm * x * x) - tcg;
    let (mut lo, mut hi) = (0.0, 1.0);
    for _ in 0..200 {
        let mid = 0.5 * (lo + hi);
        if f(mid) > 0.0 { hi = mid } else { lo = mid }
    }
    add("остойчивость", "крен от груза 10 т × 3 м", "рад", heel_num, (0.5 * (lo + hi)).atan(), 1e-7);

    let (w_l, dx) = (10_000.0_f64, 5.0_f64);
    let shifted_l = mp.shift_cargo_longitudinal(w_l, dx);
    let bm_l = L * L / (12.0 * T);
    let gm_l = T / 2.0 + bm_l - KG;
    let lcg = w_l * dx / m;
    // tan θ·(GM_L + ½·BM_L·tan²θ) = LCG — полный wall-sided эталон.
    let mut tan_t = lcg / gm_l;
    for _ in 0..8 {
        tan_t = lcg / (gm_l + 0.5 * bm_l * tan_t * tan_t);
    }
    // Симпсон: ∫A·x dx квадратичен, трапеции на 11 станциях дают ~2% ошибки LCF.
    let trim_num = solve_trim(&hull, &shifted_l, RHO_SEAWATER, 0.0, IntegrationRule::Simpson).unwrap();
    add("остойчивость", "дифферент: tan θ·(GM_L+½BM_L tan²θ)=LCG", "рад", trim_num, tan_t.atan(), 1e-9);
    let trim_trap = solve_trim(&hull, &shifted_l, RHO_SEAWATER, 0.0, RULE).unwrap();
    add("остойчивость", "дифферент на трапециях (11 станций)", "рад", trim_trap, tan_t.atan(), 5e-4);

    let (tl, tb) = (6.0_f64, 4.0_f64);
    let fs = hydrostatics::rect_free_surface_inertia(tl, tb);
    add("остойчивость", "ΔGM свободной поверхности = i/V", "м",
        hydrostatics::free_surface_correction(fs, L * B * T), (tl * tb.powi(3) / 12.0) / (L * B * T), 1e-14);

    // ---------- ПРОЧНОСТЬ ----------
    let t_plate = 0.01;
    let shell = thin_wall_uniform(&rect, t_plate).unwrap();
    let i_an = t_plate * B * D * D / 2.0 + t_plate * D.powi(3) / 6.0;
    add("прочность", "тонкостенный I = t·b·h²/2 + t·h³/6", "м⁴", shell.i_about_x, i_an, 1e-12);
    add("прочность", "Z = I/(h/2)", "м³", shell.z_deck, i_an / (D / 2.0), 1e-12);

    let q0 = 1e5_f64;
    let k = std::f64::consts::TAU / L;
    let xs: Vec<f64> = (0..=200).map(|i| L * i as f64 / 200.0).collect();
    let u: Vec<f64> = xs.iter().map(|x| q0 * (k * x).cos()).collect();
    let (_, mom) = shipyard_core::structure::shear_moment(&xs, &u, IntegrationRule::Simpson).unwrap();
    let m_mid_exact = 2.0 * q0 / (k * k);
    // Ошибка ~1.6e-8 отн. — это двойное кумулятивное интегрирование Симпсоном.
    add("прочность", "M на миделе = 2q₀/k² (эпюра)", "Н·м", mom[100], m_mid_exact, 1e-7 * m_mid_exact);

    let hull21 = Hull::barge("Баржа-21", L, B, D, 21);
    let loads = vec![
        PointLoad::from_mass(-L / 2.0, m * 0.45),
        PointLoad::from_mass(L / 2.0, m * 0.45),
    ];
    let model = BeamModel::from_hull(&hull21, &WaterPlane::upright(T), &SeaSurface::Calm, &loads, RHO_SEAWATER, RULE).unwrap();
    let rep = model.analyze(RULE).unwrap();
    let mid = rep.x.len() / 2;
    add("прочность", "σ = M/Z на миделе", "Па", rep.sigma_deck[mid], -rep.moment[mid] / shell.z_deck, 1e-3);

    // ---------- ЗАТОПЛЕНИЕ ----------
    let (tl2, tb2, h0) = (4.0_f64, 3.0_f64, 2.0_f64);
    let (cd, hole) = (0.7_f64, 0.02_f64);
    let mut net = FloodingNetwork::new(0.0);
    let tank = net.add_compartment(Compartment::new("Танк", tl2, tb2, 0.0, 3.0).with_water(tl2 * tb2 * h0));
    net.add_opening(Opening::new("Дно", Port::Compartment(tank), Port::Sea, hole, 0.0, OpeningKind::Valve).with_cd(cd));
    let t_an = 2.0 * tl2 * tb2 * h0.sqrt() / (cd * hole * (2.0 * GRAVITY).sqrt());
    let dt = 0.02;
    let mut t_num = 0.0;
    while net.compartments[tank].water > 1e-4 && t_num < 2.0 * t_an {
        net.step(dt);
        t_num += dt;
    }
    add("затопление", "время слива (Торричелли)", "с", t_num, t_an, 0.01 * t_an);

    let (cl, cb, ch, sea) = (4.0_f64, 5.0_f64, 3.0_f64, 3.0_f64);
    let mut sealed = FloodingNetwork::new(sea);
    let sc = sealed.add_compartment(Compartment::new("Герметичный", cl, cb, 0.0, ch).sealed());
    sealed.breach(sc, 0.05, 0.0);
    sealed.run(600.0, 0.05);
    let v = cl * cb * ch;
    let fe = |w: f64| w / (cl * cb) + (P_ATM * (v / (v - w)).powf(AIR_GAMMA) - P_ATM) / (RHO_SEAWATER * GRAVITY) - sea;
    let (mut a, mut b) = (0.0, v * 0.999);
    for _ in 0..200 {
        let mid = 0.5 * (a + b);
        if fe(mid) > 0.0 { b = mid } else { a = mid }
    }
    add("затопление", "воздушный карман: объём воды", "м³", sealed.compartments[sc].water, 0.5 * (a + b), 1e-3 * v);

    let (cd2, area2, qp, sea2) = (0.7_f64, 0.03_f64, 0.05_f64, 2.0_f64);
    let mut pumped = FloodingNetwork::new(sea2);
    let pc = pumped.add_compartment(Compartment::new("Машинное", 6.0, 6.0, 0.0, 3.0));
    pumped.breach(pc, area2, 0.0);
    pumped.openings[0].cd = cd2;
    pumped.add_pump(Pump::new("Насос", pc, Port::Sea, qp, 5_000.0));
    pumped.set_pump_on("Насос", true);
    pumped.run(4800.0, 0.1);
    let dh2 = (qp / (cd2 * area2)).powi(2) / (2.0 * GRAVITY);
    add("затопление", "насос держит уровень = z_моря − Δh", "м",
        pumped.compartments[pc].level(), sea2 - dh2, 0.02 * dh2);

    // ---------- СИМУЛЯЦИЯ ----------
    let mut world = ShipWorld::at_equilibrium(barge(), mp, RHO_SEAWATER, 1.0 / 240.0, RULE).unwrap();
    add("симуляция", "равновесная осадка = m/(ρLB)", "м", world.draft(), m / (RHO_SEAWATER * L * B), 1e-8);
    let t_heave = std::f64::consts::TAU * (m / (RHO_SEAWATER * GRAVITY * L * B)).sqrt();
    world.body.position.z += 0.15;
    let z_eq = -T + KG;
    let dts = world.clock.dt;
    let mut prev = world.body.position.z - z_eq;
    let mut cross: Vec<f64> = Vec::new();
    for i in 0..(20.0 / dts) as usize {
        world.step();
        let z = world.body.position.z - z_eq;
        if prev < 0.0 && z >= 0.0 {
            cross.push((i as f64 + (-prev / (z - prev))) * dts);
        }
        prev = z;
    }
    let periods: Vec<f64> = cross.windows(2).map(|w| w[1] - w[0]).collect();
    let t_num = periods.iter().sum::<f64>() / periods.len().max(1) as f64;
    add("симуляция", "период качки 2π√(m/ρgA)", "с", t_num, t_heave, 0.02 * t_heave);

    let mut damped = ShipWorld::at_equilibrium(barge(), mp, RHO_SEAWATER, 1.0 / 240.0, RULE).unwrap();
    damped.damping.linear.z = Damping::heave_fraction(m, RHO_SEAWATER, L * B, 0.5);
    damped.body.position.z += 0.3;
    damped.run(60.0);
    add("симуляция", "затухание к аналитической осадке", "м", damped.draft(), T, 1e-3);

    // ---------- ВОЛНЕНИЕ (Герстнер) ----------
    // Золотые значения вычислены независимо (Python, замкнутые формулы) для одной
    // монохроматической компоненты: λ=12 м, θ=0, A=0.5 м, Q=0.6, φ=0; ω=√(g·k).
    let wf = WaveField::monochromatic(12.0, 0.0, 0.5, 0.6, 0.0);
    add("волнение", "η(2,0,0) = A·cos(k·x)", "м", wf.elevation(2.0, 0.0, 0.0), 0.25000000000000006, 1e-12);
    add("волнение", "displacement_x(2,0,0) Герстнер", "м", wf.displacement(2.0, 0.0, 0.0)[0], 2.2598076211353315, 1e-12);
    add("волнение", "normal_z(2,0,0) аналитическая", "—", wf.normal(2.0, 0.0, 0.0)[2], 0.9786112175129585, 1e-12);
    add("волнение", "орбитальная v_z(2,0,0) = ∂η/t", "м/с", wf.orbital_velocity(2.0, 0.0, 0.0)[2], 0.9812062027857336, 1e-12);
    add("волнение", "η(0,0,1) = A·cos(−ω)", "м", wf.elevation(0.0, 0.0, 1.0), -0.32027041506887327, 1e-12);

    // ---------- ОТЧЁТ ----------
    println!("DIFFERENTIAL HARNESS «Шпангоут»: ядро против аналитических эталонов");
    println!("{:<14} {:<42} {:>14} {:>14} {:>11} {:>10}  {}", "группа", "проверка", "численно", "эталон", "ошибка", "допуск", "статус");
    println!("{}", "-".repeat(122));
    let mut failed = 0;
    let mut group = "";
    for c in &cases {
        if c.group != group {
            group = c.group;
        }
        let status = if c.ok() { "OK" } else { failed += 1; "ПРОВАЛ" };
        println!(
            "{:<14} {:<42} {:>14.6} {:>14.6} {:>11.2e} {:>10.1e}  {} {}",
            c.group, c.name, c.numeric, c.analytic, c.err(), c.tol, status, c.unit
        );
    }
    println!("{}", "-".repeat(122));
    println!("Проверок: {}, провалено: {}", cases.len(), failed);
    if failed > 0 {
        std::process::exit(1);
    }
    println!("Все эталоны сошлись. Физике можно верить.");
}
