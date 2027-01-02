//! Нижняя кромка клёпаной переборки. Разрыв открывает часть существующего
//! ребра графа затопления. Число рядов задано в чертеже, история — в рейсе.
use crate::materials::Material;
use serde::{Deserialize, Serialize};
use std::f64::consts::PI;

const DIAMETER: f64 = 0.012;
const PITCH: f64 = 0.2;
const OVERLOAD_S: f64 = 0.010;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct SeamRivets {
    pub rows: u8,
    /// Доля исчерпанного запаса пластического хода в каждой колонке.
    #[serde(skip)]
    damage: Vec<f64>,
    #[serde(skip)]
    pub peak_n: f64,
}

impl SeamRivets {
    pub fn new(rows: u8) -> Self {
        Self {
            rows,
            damage: Vec::new(),
            peak_n: 0.,
        }
    }

    pub fn columns(width: f64) -> usize {
        ((width / PITCH - 1e-9).ceil() as usize).clamp(1, 10000)
    }

    pub fn lost(&self) -> usize {
        self.damage.iter().filter(|&&d| d >= 1.).count() * self.rows as usize
    }

    pub fn released(&self, column: usize) -> bool {
        self.damage.get(column).is_some_and(|&d| d >= 1.)
    }

    pub fn limit_n(gauge: f64) -> f64 {
        // Те же пределы среза и смятия листа, что у крепежа обшивки.
        Material::STEEL.ultimate_strength
            * (0.6 * PI * DIAMETER * DIAMETER / 4.).min(DIAMETER * gauge)
    }

    // Интеграл симметричного распределения реакции 6u(1-u) на [0, x].
    fn fraction(x: f64) -> f64 {
        x * x * (3. - 2. * x)
    }

    /// Нижняя кромка получает половину результирующей на листе.
    /// На шаге все колонки видят одно состояние до разрушения.
    pub fn advance(&mut self, force_n: f64, width: f64, gauge: f64, dt: f64) -> usize {
        if !(1..=2).contains(&self.rows) || gauge <= 0. || dt <= 0. {
            return 0;
        }
        let count = Self::columns(width);
        self.damage.resize(count, 0.);
        let scale = 0.5 * force_n.abs() / f64::from(self.rows);
        let limit = Self::limit_n(gauge);
        let mut start = 0.;
        let mut last: Option<usize> = None;
        let mut lost = 0;
        // Границы зоны ответственности лежат посередине между живыми
        // колонками. Концевые принимают нагрузку до края листа.
        for next in 0..=count {
            if self.released(next) {
                continue;
            }
            if let Some(i) = last {
                let end = if next == count {
                    1.
                } else {
                    Self::fraction((i + next + 1) as f64 / (2. * count as f64))
                };
                let force = scale * (end - start);
                self.peak_n = self.peak_n.max(force);
                if force > limit {
                    let excess = (force / limit - 1.) * dt / OVERLOAD_S;
                    self.damage[i] = (self.damage[i] + excess).min(1.);
                    if self.released(i) {
                        lost += self.rows as usize;
                    }
                }
                start = end;
            }
            last = Some(next);
        }
        lost
    }

    /// Просвет одной освобождённой зоны, м. Замятые кромки сохраняют
    /// часть раскрытия и после падения перепада давления.
    pub fn local_gap(bow_m: f64) -> f64 {
        DIAMETER / 8. + 0.3 * bow_m.abs()
    }

    pub fn gap(&self, bow_m: f64, span: f64) -> f64 {
        let total = self.damage.len() * self.rows as usize;
        if total == 0 {
            return 0.;
        }
        Self::local_gap(bow_m).min(span) * self.lost() as f64 / total as f64
    }

    pub(super) fn hash(&self, mut mix: impl FnMut(u64)) {
        mix(0x72697665747331);
        mix(self.rows as u64);
        mix(self.peak_n.to_bits());
        mix(self.damage.len() as u64);
        for d in &self.damage {
            mix(d.to_bits());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn redistributed_overload_stops_when_pressure_falls() {
        let mut r = SeamRivets::new(1);
        assert_eq!(r.advance(225000., 0.6, 0.04, 0.006), 0);
        assert_eq!(r.advance(-225000., 0.6, 0.04, 0.006), 1);
        assert!(r.released(1) && !r.released(0) && !r.released(2));
        for _ in 0..500 {
            assert_eq!(r.advance(30000., 0.6, 0.04, 0.006), 0);
        }
        assert_eq!(r.lost(), 1);
        assert!(r.gap(0., 0.008) > 0.);
        r.advance(225000., 0.6, 0.04, 0.006);
        assert_eq!(r.advance(225000., 0.6, 0.04, 0.006), 2);
        assert_eq!(r.lost(), 3);
    }

    #[test]
    fn two_rows_split_shear_and_still_have_a_limit() {
        let mut r = SeamRivets::new(2);
        for _ in 0..500 {
            assert_eq!(r.advance(225000., 0.6, 0.04, 0.006), 0);
        }
        assert_eq!(r.gap(0.04, 0.008), 0.);
        assert_eq!(r.advance(1e7, 0.6, 0.04, 0.01), 6);
        assert_eq!(r.gap(0.04, 0.008), 0.008);
    }
}
