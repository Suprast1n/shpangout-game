//! Волновое поле `WaveField` — единый источник истины η(x,y,t) для физики и шейдера.
//!
//! Принцип (v5/v6): сумма компонент Герстнера с параметрами из спектра (PM/JONSWAP-lite).
//! Rust-ядро опрашивает поле на станциях судна (`profile_along_hull`), GPU-шейдер смещает
//! вершины тем же массивом компонент (`to_f32_arrays`). Расхождение визуала и физики
//! невозможно по построению: один и тот же набор компонент, один и тот же порядок суммирования.
//!
//! Конвенции (ADR-0001): мир — правая СК, `Z` вверх. Горизонтальная плоскость `(x, y)`.
//! Компонента распространяется в направлении `D = (cos θ, sin θ)`.
//! Фаза `ψ = k·(x·cos θ + y·sin θ) − ω·t + φ`, дисперсия глубокой воды `ω² = g·k`.
//!
//! Вертикаль (уровень воды): `η = Σ A·cos ψ` (согласовано с эталоном PACKAGE-002).
//! Горизонтальное смещение Герстнера: `Q·A·D·sin ψ` (в гребне ψ=0 смещение = 0).
//!
//! Детерминизм: никакого `rand` без seed; порядок суммирования фиксирован (по индексу).

mod spectrum;

pub use spectrum::{Spectrum, SpectrumModel};

use crate::GRAVITY;
use serde::{Deserialize, Serialize};

/// Одна компонента Герстнера. Все величины в СИ (м, рад, рад/м, рад/с).
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct WaveComponent {
    /// Направление распространения θ, рад (D = (cos θ, sin θ)).
    pub direction: f64,
    /// Амплитуда A, м.
    pub amplitude: f64,
    /// Крутизна Герстнера Q (0 = синусоида; Σ Q·k·A ≤ 1 во избежание петель).
    pub steepness: f64,
    /// Волновое число k = 2π/λ, рад/м.
    pub wavenumber: f64,
    /// Круговая частота ω = √(g·k), рад/с (глубокая вода).
    pub omega: f64,
    /// Начальная фаза φ, рад.
    pub phase: f64,
}

impl WaveComponent {
    /// Компонента из длины волны и направления; ω по дисперсии глубокой воды.
    pub fn from_wavelength(
        length: f64,
        direction: f64,
        amplitude: f64,
        steepness: f64,
        phase: f64,
    ) -> Self {
        let wavenumber = std::f64::consts::TAU / length;
        Self {
            direction,
            amplitude,
            steepness,
            wavenumber,
            omega: (GRAVITY * wavenumber).sqrt(),
            phase,
        }
    }

    /// Фаза ψ в точке (x, y) в момент t.
    #[inline]
    pub fn phase_at(&self, x: f64, y: f64, t: f64) -> f64 {
        self.wavenumber * (x * self.direction.cos() + y * self.direction.sin()) - self.omega * t
            + self.phase
    }

    /// Дисперсия глубокой воды: ω² = g·k (эталон для тестов).
    #[inline]
    pub fn dispersion_residual(&self) -> f64 {
        self.omega * self.omega - GRAVITY * self.wavenumber
    }
}

/// Волновое поле: упорядоченный набор компонент Герстнера.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WaveField {
    pub components: Vec<WaveComponent>,
}

impl WaveField {
    pub fn new(components: Vec<WaveComponent>) -> Self {
        Self { components }
    }

    /// Одна монохроматическая компонента (удобно для эталонных тестов).
    pub fn monochromatic(
        length: f64,
        direction: f64,
        amplitude: f64,
        steepness: f64,
        phase: f64,
    ) -> Self {
        Self::new(vec![WaveComponent::from_wavelength(
            length, direction, amplitude, steepness, phase,
        )])
    }

    /// Уровень воды η(x, y, t) = Σ A·cos ψ. Физика MVP берёт только это.
    pub fn elevation(&self, x: f64, y: f64, t: f64) -> f64 {
        self.components
            .iter()
            .fold(0.0, |acc, c| acc + c.amplitude * c.phase_at(x, y, t).cos())
    }

    /// Полное смещение Герстнера: возвращает СМЕЩЁННУЮ позицию (x+dx, y+dy, η)
    /// для вершин шейдера. Горизонталь dx = Σ Q·A·cos θ·sin ψ, dy = Σ Q·A·sin θ·sin ψ.
    pub fn displacement(&self, x: f64, y: f64, t: f64) -> [f64; 3] {
        let mut dx = 0.0;
        let mut dy = 0.0;
        let mut dz = 0.0;
        for c in &self.components {
            let psi = c.phase_at(x, y, t);
            let (s, co) = psi.sin_cos();
            dx += c.steepness * c.amplitude * c.direction.cos() * s;
            dy += c.steepness * c.amplitude * c.direction.sin() * s;
            dz += c.amplitude * co;
        }
        [x + dx, y + dy, dz]
    }

    /// Аналитическая нормаль (не конечные разности), нормализованная, вверх.
    /// N = (Σ w·D.x·sin ψ, Σ w·D.y·sin ψ, 1 + Σ Q·w·cos ψ), w = k·A.
    /// При Q=0 совпадает с нормалью синусоидальной поверхности z = η(x,y).
    pub fn normal(&self, x: f64, y: f64, t: f64) -> [f64; 3] {
        let mut nx = 0.0;
        let mut ny = 0.0;
        let mut nz = 1.0;
        for c in &self.components {
            let psi = c.phase_at(x, y, t);
            let (s, co) = psi.sin_cos();
            let w = c.wavenumber * c.amplitude;
            nx += w * c.direction.cos() * s;
            ny += w * c.direction.sin() * s;
            nz += c.steepness * w * co;
        }
        let inv = 1.0 / (nx * nx + ny * ny + nz * nz).sqrt();
        [nx * inv, ny * inv, nz * inv]
    }

    /// Орбитальная скорость воды на поверхности (линейная теория, глубокая вода).
    /// v = (Σ A·ω·D.x·cos ψ, Σ A·ω·D.y·cos ψ, Σ A·ω·sin ψ).
    /// Вертикальная составляющая = ∂η/∂t (проверяется тестом). Для Фруд–Крылова (уровень 2).
    pub fn orbital_velocity(&self, x: f64, y: f64, t: f64) -> [f64; 3] {
        let mut vx = 0.0;
        let mut vy = 0.0;
        let mut vz = 0.0;
        for c in &self.components {
            let psi = c.phase_at(x, y, t);
            let (s, co) = psi.sin_cos();
            let aw = c.amplitude * c.omega;
            vx += aw * c.direction.cos() * co;
            vy += aw * c.direction.sin() * co;
            vz += aw * s;
        }
        [vx, vy, vz]
    }

    /// Local surface elevation and deep-water horizontal orbital velocity.
    /// The new force model uses the analytic decay below mean water level.
    pub fn horizontal_orbit_at(&self, x: f64, y: f64, t: f64, depth: f64) -> (f64, [f64; 2]) {
        let mut height = 0.0;
        let mut vx = 0.0;
        let mut vy = 0.0;
        for c in &self.components {
            let p = c.amplitude * c.phase_at(x, y, t).cos();
            let a = p * c.omega * (-c.wavenumber * depth.max(0.0)).exp();
            let (sin, cos) = c.direction.sin_cos();
            height += p;
            vx += a * cos;
            vy += a * sin;
        }
        (height, [vx, vy])
    }

    /// Выборка η на станциях судна — это то, чем кормится физика (hogging/sagging).
    /// `heading` — курс (рад, yaw вокруг мировой Z), `position` — начало корабельной СК
    /// в мире [x,y,z]. Станция s → мировая горизонтальная точка (pos.x + s·cos h, pos.y + s·sin h).
    pub fn profile_along_hull(
        &self,
        stations: &[f64],
        heading: f64,
        position: [f64; 3],
        t: f64,
    ) -> Vec<f64> {
        let (sh, ch) = heading.sin_cos();
        stations
            .iter()
            .map(|&s| self.elevation(position[0] + s * ch, position[1] + s * sh, t))
            .collect()
    }

    /// Нулевой момент спектра m0 = Σ A²/2 (дисперсия уровня).
    pub fn m0(&self) -> f64 {
        self.components
            .iter()
            .fold(0.0, |acc, c| acc + 0.5 * c.amplitude * c.amplitude)
    }

    /// Значимая высота волны H_s = 4·√m0, м.
    pub fn significant_height(&self) -> f64 {
        4.0 * self.m0().sqrt()
    }

    /// Детерминированный хеш компонент (FNV-1a по байтам f64) — для реплея и тестов.
    pub fn components_hash(&self) -> u64 {
        let mut h: u64 = 0xcbf29ce484222325;
        for c in &self.components {
            for v in [
                c.direction,
                c.amplitude,
                c.steepness,
                c.wavenumber,
                c.omega,
                c.phase,
            ] {
                for b in v.to_le_bytes() {
                    h ^= b as u64;
                    h = h.wrapping_mul(0x100000001b3);
                }
            }
        }
        h
    }

    /// Плоские массивы f32 для шейдера (контракт v6 §9.7): `(waves_a, waves_b)`,
    /// по 4 floats на компоненту. `waves_a = (dir.x, dir.y, A, Q)`, `waves_b = (k, ω, φ, 0)`.
    /// Число компонент = `waves_a.len() / 4`. Порядок — по индексу (детерминизм).
    pub fn to_f32_arrays(&self) -> (Vec<f32>, Vec<f32>) {
        let mut waves_a = Vec::with_capacity(self.components.len() * 4);
        let mut waves_b = Vec::with_capacity(self.components.len() * 4);
        for c in &self.components {
            waves_a.push(c.direction.cos() as f32);
            waves_a.push(c.direction.sin() as f32);
            waves_a.push(c.amplitude as f32);
            waves_a.push(c.steepness as f32);
            waves_b.push(c.wavenumber as f32);
            waves_b.push(c.omega as f32);
            waves_b.push(c.phase as f32);
            waves_b.push(0.0f32);
        }
        (waves_a, waves_b)
    }

    /// Юниформы по контракту v6 §9.7: структурированная обёртка над `to_f32_arrays`.
    pub fn to_uniforms(&self) -> WaveUniforms {
        let (waves_a, waves_b) = self.to_f32_arrays();
        WaveUniforms {
            wave_count: self.components.len(),
            waves_a,
            waves_b,
        }
    }

    /// JSON-контракт юниформов (для моста/отладки).
    pub fn to_json(&self) -> String {
        serde_json::to_string(&self.to_uniforms()).unwrap_or_else(|_| "{}".into())
    }
}

/// Юниформы шейдера (контракт v6 §9.7). `waves_a`/`waves_b` — по 4 f32 на компоненту.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WaveUniforms {
    pub wave_count: usize,
    /// (dir.x, dir.y, A, Q) на компоненту.
    pub waves_a: Vec<f32>,
    /// (k, ω, φ, 0) на компоненту.
    pub waves_b: Vec<f32>,
}

#[cfg(test)]
mod tests;
pub mod local;
