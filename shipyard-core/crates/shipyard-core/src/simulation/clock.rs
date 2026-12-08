//! Детерминированные часы фиксированного шага.
//!
//! Игровой цикл: `advance(frame_dt)` возвращает число физических тиков, которые
//! нужно просчитать. Остаток (`alpha`) идёт в рендер для интерполяции — физика
//! от него не зависит, поэтому replay воспроизводится тик-в-тик.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct FixedClock {
    /// Фиксированный шаг, с (MVP: 1/120).
    pub dt: f64,
    /// Номер тика.
    pub tick: u64,
    /// Накопленный, но не просчитанный остаток, с.
    pub accumulator: f64,
    /// Предохранитель от «спирали смерти» на слабом железе.
    pub max_steps_per_frame: u32,
}

impl FixedClock {
    pub fn new(dt: f64) -> Self {
        assert!(dt > 0.0);
        Self {
            dt,
            tick: 0,
            accumulator: 0.0,
            max_steps_per_frame: 8,
        }
    }

    /// Сколько тиков нужно просчитать за прошедшее реальное время.
    pub fn advance(&mut self, elapsed: f64) -> u32 {
        self.accumulator += elapsed.max(0.0);
        let mut steps = 0u32;
        while self.accumulator >= self.dt && steps < self.max_steps_per_frame {
            self.accumulator -= self.dt;
            self.tick += 1;
            steps += 1;
        }
        if self.accumulator > self.dt * self.max_steps_per_frame as f64 {
            // Отстаём безнадёжно — сбрасываем долг, но детерминированно.
            self.accumulator = 0.0;
        }
        steps
    }

    /// Модельное время, с (только из тиков — никакого системного времени).
    #[inline]
    pub fn time(&self) -> f64 {
        self.tick as f64 * self.dt
    }

    /// Доля шага для интерполяции рендера.
    #[inline]
    pub fn alpha(&self) -> f64 {
        (self.accumulator / self.dt).clamp(0.0, 1.0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fixed_step_slices_real_time() {
        let mut c = FixedClock::new(1.0 / 60.0);
        assert_eq!(c.advance(0.05), 3);
        assert_eq!(c.tick, 3);
        assert!(c.alpha() >= 0.0 && c.alpha() < 1.0);
        assert_eq!(c.advance(0.0), 0);
    }

    /// Тики не зависят от нарезки кадров: 100 кадров по 10 мс = 10 кадров по 100 мс.
    #[test]
    fn tick_count_is_frame_rate_independent() {
        let mut a = FixedClock::new(1.0 / 120.0);
        let mut b = FixedClock::new(1.0 / 120.0);
        a.max_steps_per_frame = 1000;
        b.max_steps_per_frame = 1000;
        for _ in 0..100 {
            a.advance(0.01);
        }
        for _ in 0..10 {
            b.advance(0.1);
        }
        assert_eq!(a.tick, b.tick);
        assert!((a.time() - b.time()).abs() < 1e-12);
    }

    #[test]
    fn spiral_of_death_is_capped() {
        let mut c = FixedClock::new(1.0 / 120.0);
        let n = c.advance(10.0);
        assert_eq!(n, c.max_steps_per_frame);
        assert_eq!(c.accumulator, 0.0);
    }
}
