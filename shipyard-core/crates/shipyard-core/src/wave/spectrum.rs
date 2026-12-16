//! Спектры волнения PM/JONSWAP-lite → детерминированный набор компонент Герстнера.
//!
//! Один `seed` = один и тот же набор на любой платформе (целочисленный SplitMix64,
//! никаких системных часов и `rand`). Порядок суммирования фиксирован по индексу.
//!
//! Pierson–Moskowitz (полностью развитое море):
//!   S(ω) = α·g²/ω⁵ · exp(−1.25·(ω_p/ω)⁴),  ω_p = 0.879·g/U,  α = 8.1e-3.
//! JONSWAP-lite (ограниченное разгонное расстояние):
//!   S_j(ω) = S_pm(ω)·γ^r,  r = exp(−(ω−ω_p)²/(2σ²ω_p²)),  σ = 0.07/0.09,  γ = 3.3;
//!   пик из разгона: ω_p = 2π·3.5·(g/U)·(g·F/U²)^(−1/3).
//!
//! Дискретизация: A_i = √(2·S(ω_i)·Δω) → m0 = Σ A_i²/2 = Σ S(ω_i)·Δω (сохранение энергии).
//! Крутизна распределяется по бюджету: Q_i·k_i·A_i = steepness/N → Σ Q·k·A = steepness ≤ 1.

use super::{WaveComponent, WaveField};
use crate::GRAVITY;
use serde::{Deserialize, Serialize};

/// Модель спектра.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum SpectrumModel {
    /// Полностью развитое море (разгон не ограничен).
    #[default]
    PiersonMoskowitz,
    /// Ограниченное разгонное расстояние (fetch-limited), пик усилен γ=3.3.
    JonswapLite,
}

/// Параметры спектра для генерации волнового поля.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Spectrum {
    pub model: SpectrumModel,
    /// Скорость ветра U, м/с (на 10–19.5 м).
    pub wind_speed: f64,
    /// Разгонное расстояние F, м (используется JonswapLite; PM игнорирует).
    pub fetch: f64,
    /// Seed детерминированного генератора.
    pub seed: u64,
    /// Среднее направление распространения, рад (0 = вдоль +X).
    pub mean_direction: f64,
    /// Число компонент.
    pub components: usize,
    /// Суммарный бюджет крутизны Герстнера (Σ Q·k·A), 0..1.
    pub steepness: f64,
}

impl Default for Spectrum {
    fn default() -> Self {
        Self {
            model: SpectrumModel::PiersonMoskowitz,
            wind_speed: 10.0,
            fetch: 50_000.0,
            seed: 1,
            mean_direction: 0.0,
            components: 32,
            steepness: 0.7,
        }
    }
}

impl Spectrum {
    pub fn new(model: SpectrumModel, wind_speed: f64, fetch: f64, seed: u64) -> Self {
        Self {
            model,
            wind_speed,
            fetch,
            seed,
            ..Default::default()
        }
    }

    /// Пиковая круговая частота ω_p, рад/с.
    pub fn peak_omega(&self) -> f64 {
        let u = self.wind_speed.max(0.1);
        match self.model {
            SpectrumModel::PiersonMoskowitz => 0.879 * GRAVITY / u,
            SpectrumModel::JonswapLite => {
                let f_tilde = (GRAVITY * self.fetch.max(1.0) / (u * u)).max(1.0);
                std::f64::consts::TAU * 3.5 * (GRAVITY / u) * f_tilde.powf(-1.0 / 3.0)
            }
        }
    }

    /// Значение спектральной плотности S(ω), м²·с.
    pub fn density(&self, omega: f64) -> f64 {
        if omega <= 1e-9 {
            return 0.0;
        }
        let wp = self.peak_omega();
        let alpha = 8.1e-3;
        let pm = alpha * GRAVITY * GRAVITY / omega.powi(5) * (-1.25 * (wp / omega).powi(4)).exp();
        match self.model {
            SpectrumModel::PiersonMoskowitz => pm,
            SpectrumModel::JonswapLite => {
                let sigma = if omega <= wp { 0.07 } else { 0.09 };
                let r = (-((omega - wp) * (omega - wp)) / (2.0 * sigma * sigma * wp * wp)).exp();
                pm * 3.3_f64.powf(r)
            }
        }
    }

    /// Детерминированная генерация волнового поля.
    pub fn generate(&self) -> WaveField {
        let n = self.components.max(1);
        let wp = self.peak_omega();
        let w_min = 0.4 * wp;
        let w_max = 3.0 * wp;
        let dw = (w_max - w_min) / n as f64;
        let budget = self.steepness.clamp(0.0, 1.0);

        // Первый проход (без ГПСЧ): амплитуды и волновые числа; сумма Σ k·A для бюджета крутизны.
        let mut bins = Vec::with_capacity(n);
        let mut sum_ka = 0.0;
        for i in 0..n {
            let omega = w_min + (i as f64 + 0.5) * dw;
            let amplitude = (2.0 * self.density(omega) * dw).sqrt();
            let wavenumber = omega * omega / GRAVITY; // ω² = g·k
            sum_ka += wavenumber * amplitude;
            bins.push((omega, amplitude, wavenumber));
        }
        // Единая крутизна Q на все компоненты: Σ Q·k·A = budget ≤ 1 (без петель Герстнера).
        let q_global = if sum_ka > 1e-12 { budget / sum_ka } else { 0.0 };

        // Второй проход: направления и фазы из детерминированного ГПСЧ (порядок фиксирован).
        let mut rng = Rng64::new(self.seed);
        let mut components = Vec::with_capacity(n);
        for (omega, amplitude, wavenumber) in bins {
            let direction = sample_direction_cos2(&mut rng, self.mean_direction);
            let phase = rng.next_f64() * std::f64::consts::TAU;
            components.push(WaveComponent {
                direction,
                amplitude,
                steepness: q_global,
                wavenumber,
                omega,
                phase,
            });
        }
        WaveField::new(components)
    }
}

/// Детерминированный ГПСЧ SplitMix64 (целочисленный, платформо-независимый).
struct Rng64 {
    state: u64,
}

impl Rng64 {
    fn new(seed: u64) -> Self {
        Self { state: seed }
    }

    fn next_u64(&mut self) -> u64 {
        self.state = self.state.wrapping_add(0x9E3779B97F4A7C15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58476D1CE4E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D049BB133111EB);
        z ^ (z >> 31)
    }

    /// Равномерное [0, 1).
    fn next_f64(&mut self) -> f64 {
        (self.next_u64() >> 11) as f64 / (1u64 << 53) as f64
    }
}

/// Направление из cos²-рассеяния вокруг среднего (rejection sampling, детерминированно).
fn sample_direction_cos2(rng: &mut Rng64, mean: f64) -> f64 {
    for _ in 0..64 {
        let theta = (rng.next_f64() * 2.0 - 1.0) * std::f64::consts::FRAC_PI_2;
        let p = theta.cos() * theta.cos();
        if rng.next_f64() < p {
            return mean + theta;
        }
    }
    mean
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn same_seed_is_bit_identical() {
        let spec = Spectrum::new(SpectrumModel::JonswapLite, 12.0, 30_000.0, 42);
        let a = spec.generate();
        let b = spec.generate();
        assert_eq!(a.components_hash(), b.components_hash());
        assert_eq!(a.components, b.components);
    }

    #[test]
    fn different_seed_differs() {
        let a = Spectrum::new(SpectrumModel::PiersonMoskowitz, 10.0, 0.0, 1).generate();
        let b = Spectrum::new(SpectrumModel::PiersonMoskowitz, 10.0, 0.0, 2).generate();
        assert_ne!(a.components_hash(), b.components_hash());
    }

    #[test]
    fn dispersion_holds_for_all_components() {
        let f = Spectrum::new(SpectrumModel::PiersonMoskowitz, 10.0, 0.0, 7).generate();
        for c in &f.components {
            assert!(c.dispersion_residual().abs() < 1e-12, "ω²≠g·k для {:?}", c);
        }
    }

    #[test]
    fn steepness_budget_is_respected() {
        let f = Spectrum::new(SpectrumModel::JonswapLite, 14.0, 20_000.0, 3).generate();
        let total: f64 = f
            .components
            .iter()
            .map(|c| c.steepness * c.wavenumber * c.amplitude)
            .sum();
        assert!(
            (total - 0.7).abs() < 1e-9,
            "Σ Q·k·A = {total}, ожидалось 0.7"
        );
    }

    /// Эталон: H_s = 4·√m0 совпадает с измеренной по 1000 семплам η в фиксированной точке.
    #[test]
    fn significant_height_matches_measured_variance() {
        let f = Spectrum::new(SpectrumModel::PiersonMoskowitz, 10.0, 0.0, 11).generate();
        let hs_theory = f.significant_height();
        let mut sum = 0.0;
        let mut sum_sq = 0.0;
        let n = 1000;
        for i in 0..n {
            let t = i as f64 * 1.0; // 1000 с, шаг 1 с — достаточно для усреднения
            let eta = f.elevation(0.0, 0.0, t);
            sum += eta;
            sum_sq += eta * eta;
        }
        let mean = sum / n as f64;
        let var = sum_sq / n as f64 - mean * mean;
        let hs_measured = 4.0 * var.sqrt();
        let rel = (hs_measured - hs_theory).abs() / hs_theory;
        assert!(
            rel < 0.05,
            "H_s теор={hs_theory:.4} измер={hs_measured:.4} отн={rel:.4}"
        );
    }
}
