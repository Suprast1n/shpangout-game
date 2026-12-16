//! Приёмка PACKAGE-002: детерминизм, эталонные формулы, нормали, юниформы, связь с балкой.

use super::*;
use crate::geometry::Hull;
use crate::hydrostatics::{IntegrationRule, WaterPlane};
use crate::structure::{BeamModel, PointLoad};
use crate::{GRAVITY, RHO_SEAWATER};

fn approx(a: f64, b: f64, tol: f64, ctx: &str) {
    assert!((a - b).abs() < tol, "{ctx}: {a} vs {b} (допуск {tol})");
}

/// Один seed → побайтово одинаковый хеш компонент и η на сетке t=0…10 с шагом 1/60.
#[test]
fn determinism_hash_and_eta_grid() {
    let spec = Spectrum::new(SpectrumModel::JonswapLite, 11.0, 25_000.0, 123);
    let a = spec.generate();
    let b = spec.generate();
    assert_eq!(
        a.components_hash(),
        b.components_hash(),
        "хеш компонент обязан совпадать"
    );
    for i in 0..=600 {
        let t = i as f64 / 60.0;
        approx(
            a.elevation(3.0, -2.0, t),
            b.elevation(3.0, -2.0, t),
            1e-15,
            "η grid",
        );
    }
}

/// Одна монохроматическая компонента: η = A·cos(k(x cosθ + y sinθ) − ωt + φ) до 1e-12; ω²=g·k.
#[test]
fn monochromatic_matches_analytic() {
    let (a_amp, length, theta, phi) = (0.8, 14.0, 0.6_f64, 0.3_f64);
    let f = WaveField::monochromatic(length, theta, a_amp, 0.0, phi);
    let c = &f.components[0];
    let k = std::f64::consts::TAU / length;
    approx(c.omega * c.omega, GRAVITY * k, 1e-12, "дисперсия ω²=g·k");
    for i in 0..40 {
        let x = -7.0 + i as f64 * 0.4;
        let y = 3.0 - i as f64 * 0.2;
        let t = i as f64 * 0.13;
        let psi = k * (x * theta.cos() + y * theta.sin()) - c.omega * t + phi;
        approx(f.elevation(x, y, t), a_amp * psi.cos(), 1e-12, "η монохром");
    }
}

/// Аналитическая нормаль совпадает с нормалью поверхности, полученной конечными разностями
/// смещения (независимая проверка), в 5 точках для компоненты с Q≠0.
#[test]
fn normal_matches_finite_difference_of_displacement() {
    let f = WaveField::monochromatic(12.0, 0.4, 0.7, 0.6, 0.2);
    let eps = 1e-5;
    for &(x, y, t) in &[
        (0.0, 0.0, 0.0),
        (3.0, 1.0, 0.5),
        (-4.0, 2.0, 1.3),
        (6.0, -3.0, 2.1),
        (1.5, 4.0, 0.7),
    ] {
        let px = f.displacement(x + eps, y, t);
        let mx = f.displacement(x - eps, y, t);
        let py = f.displacement(x, y + eps, t);
        let my = f.displacement(x, y - eps, t);
        let tx = [px[0] - mx[0], px[1] - mx[1], px[2] - mx[2]];
        let ty = [py[0] - my[0], py[1] - my[1], py[2] - my[2]];
        let n = [
            tx[1] * ty[2] - tx[2] * ty[1],
            tx[2] * ty[0] - tx[0] * ty[2],
            tx[0] * ty[1] - tx[1] * ty[0],
        ];
        let inv = 1.0 / (n[0] * n[0] + n[1] * n[1] + n[2] * n[2]).sqrt();
        let fd = [n[0] * inv, n[1] * inv, n[2] * inv];
        let an = f.normal(x, y, t);
        for j in 0..3 {
            approx(an[j], fd[j], 1e-6, "нормаль аналит vs конечные разности");
        }
    }
}

/// При Q=0 нормаль Герстнера == нормаль синусоидальной поверхности z = η(x,y).
#[test]
fn normal_q0_equals_sine_normal() {
    let (amp, length, theta) = (0.5, 10.0, 0.9_f64);
    let f = WaveField::monochromatic(length, theta, amp, 0.0, 0.0);
    let c = &f.components[0];
    let k = c.wavenumber;
    for i in 0..5 {
        let (x, y, t) = (i as f64 * 1.3, -i as f64 * 0.7, i as f64 * 0.21);
        let psi = c.phase_at(x, y, t);
        // Нормаль синусоиды вверх: (−∂η/∂x, −∂η/y, 1); η/∂x = −A·sinψ·k·cosθ.
        let nx = amp * psi.sin() * k * theta.cos();
        let ny = amp * psi.sin() * k * theta.sin();
        let inv = 1.0 / (nx * nx + ny * ny + 1.0).sqrt();
        let sine = [nx * inv, ny * inv, inv];
        let an = f.normal(x, y, t);
        for j in 0..3 {
            approx(an[j], sine[j], 1e-12, "Q=0 нормаль == синус");
        }
    }
}

/// Вертикальная орбитальная скорость = ∂η/t (независимая проверка конечной разностью).
#[test]
fn orbital_vertical_equals_deta_dt() {
    let f = Spectrum::new(SpectrumModel::PiersonMoskowitz, 9.0, 0.0, 5).generate();
    let eps = 1e-6;
    for &(x, y, t) in &[(0.0, 0.0, 0.0), (2.0, -1.0, 1.0), (-3.0, 4.0, 2.5)] {
        let deta = (f.elevation(x, y, t + eps) - f.elevation(x, y, t - eps)) / (2.0 * eps);
        let vz = f.orbital_velocity(x, y, t)[2];
        approx(vz, deta, 1e-6, "орбитальная vz = ∂η/∂t");
    }
}

/// В гребне (ψ=0) горизонтальное смещение = 0, вертикаль = A.
#[test]
fn displacement_at_crest() {
    let f = WaveField::monochromatic(10.0, 0.0, 0.6, 0.8, 0.0);
    let p = f.displacement(0.0, 0.0, 0.0); // ψ=0 → гребень
    approx(p[0], 0.0, 1e-12, "dx в гребне");
    approx(p[1], 0.0, 1e-12, "dy в гребне");
    approx(p[2], 0.6, 1e-12, "η в гребне = A");
}

/// profile_along_hull согласован с elevation в мировых точках станций.
#[test]
fn profile_along_hull_matches_elevation() {
    let f = Spectrum::new(SpectrumModel::JonswapLite, 10.0, 40_000.0, 9).generate();
    let stations: Vec<f64> = (-5..=5).map(|i| i as f64 * 2.0).collect();
    let heading = 0.5_f64;
    let pos = [100.0, -50.0, 0.0];
    let t = 1.7;
    let prof = f.profile_along_hull(&stations, heading, pos, t);
    for (i, &s) in stations.iter().enumerate() {
        let wx = pos[0] + s * heading.cos();
        let wy = pos[1] + s * heading.sin();
        approx(prof[i], f.elevation(wx, wy, t), 1e-12, "профиль на станции");
    }
}

/// Контракт юниформов v6 §9.7: wave_count и раскладка waves_a/waves_b (по 4 f32 на компоненту).
#[test]
fn uniforms_contract() {
    let f = Spectrum::new(SpectrumModel::PiersonMoskowitz, 10.0, 0.0, 1).generate();
    let u = f.to_uniforms();
    assert_eq!(u.wave_count, f.components.len());
    assert_eq!(u.waves_a.len(), 4 * u.wave_count);
    assert_eq!(u.waves_b.len(), 4 * u.wave_count);
    let c = &f.components[0];
    approx(
        u.waves_a[0] as f64,
        c.direction.cos(),
        1e-6,
        "waves_a dir.x",
    );
    approx(
        u.waves_a[1] as f64,
        c.direction.sin(),
        1e-6,
        "waves_a dir.y",
    );
    approx(u.waves_a[2] as f64, c.amplitude, 1e-6, "waves_a A");
    approx(u.waves_a[3] as f64, c.steepness, 1e-6, "waves_a Q");
    approx(u.waves_b[0] as f64, c.wavenumber, 1e-6, "waves_b k");
    approx(u.waves_b[1] as f64, c.omega, 1e-6, "waves_b ω");
    approx(u.waves_b[2] as f64, c.phase, 1e-6, "waves_b φ");
    // to_f32_arrays даёт те же плоские массивы, что и to_uniforms.
    let (fa, fb) = f.to_f32_arrays();
    assert_eq!(fa, u.waves_a);
    assert_eq!(fb, u.waves_b);
    // JSON содержит все три ключа контракта.
    let json = f.to_json();
    assert!(json.contains("wave_count") && json.contains("waves_a") && json.contains("waves_b"));
}

/// Связь с балкой (ADR-0002): гребень на миделе → перегиб (M<0), подошва → провис (M>0).
#[test]
fn wave_crest_amidships_hogging_trough_sagging() {
    let (l, b, d) = (20.0, 6.0, 3.0);
    let hull = Hull::barge("Баржа", l, b, d, 21);
    let mass = RHO_SEAWATER * l * b * 1.0;
    let loads: Vec<PointLoad> = hull
        .stations()
        .iter()
        .map(|&x| PointLoad::from_mass(x, mass / hull.frames.len() as f64))
        .collect();
    // Монохроматическая волна вдоль +X, λ = длине корпуса, Q=0 (чистый синус).
    let crest = WaveField::monochromatic(l, 0.0, 0.6, 0.0, 0.0);
    let trough = WaveField::monochromatic(l, 0.0, 0.6, 0.0, std::f64::consts::PI);
    let stations = hull.stations();
    let mid = hull.frames.len() / 2;
    let plane = WaterPlane::upright(1.0);
    let pos = [0.0, 0.0, 0.0];
    let pc = crest.profile_along_hull(&stations, 0.0, pos, 0.0);
    let pt = trough.profile_along_hull(&stations, 0.0, pos, 0.0);
    let a = BeamModel::from_hull_profile(
        &hull,
        &plane,
        &pc,
        &loads,
        RHO_SEAWATER,
        IntegrationRule::Trapezoid,
    )
    .unwrap()
    .analyze(IntegrationRule::Trapezoid)
    .unwrap();
    let b_rep = BeamModel::from_hull_profile(
        &hull,
        &plane,
        &pt,
        &loads,
        RHO_SEAWATER,
        IntegrationRule::Trapezoid,
    )
    .unwrap()
    .analyze(IntegrationRule::Trapezoid)
    .unwrap();
    assert!(
        a.moment[mid] < 0.0,
        "гребень → перегиб, M={}",
        a.moment[mid]
    );
    assert!(
        b_rep.moment[mid] > 0.0,
        "подошва → провис, M={}",
        b_rep.moment[mid]
    );
}
