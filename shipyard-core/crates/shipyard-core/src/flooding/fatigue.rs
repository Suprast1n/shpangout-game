//! Усталость у корня шва. Вход — знакопеременное напряжение изгиба,
//! выход — площадь просвета на существующем ребре гидравлической сети.
use crate::materials::Material;
use serde::{Deserialize, Serialize};
use std::f64::consts::PI;

// Шаг регистрации поворотов 0,5 МПа. Выше текучести линейная механика
// разрушения неприменима, дальнейший перегруз остаётся в модели пластики.
const BIN: f64 = 0.5e6;
const THRESHOLD: f64 = 2e6; // Па √м
const CRITICAL: f64 = 80e6; // Па √м
const PARIS: f64 = 3e-29; // м за цикл при ΔK в Па √м, показатель 3

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Weld {
    /// Глубина краевого дефекта в металле, м.
    pub depth_m: f64,
    /// Полудлина сквозного участка по шву, м. До прорыва равна нулю.
    #[serde(default)]
    pub half_m: f64,
    #[serde(default)]
    growing_halves: u64,
    // Остаток rainflow, включая текущий экстремум. После свёртки
    // диапазоны строго убывают, стек ограничен числом уровней.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    turns: Vec<i16>,
}

impl Weld {
    pub fn new(depth_m: f64) -> Self {
        Self {
            depth_m,
            half_m: 0.,
            growing_halves: 0,
            turns: Vec::new(),
        }
    }

    pub(super) fn valid(&self, t: f64, width: f64) -> bool {
        let max_bin = (Material::STEEL.yield_strength / BIN) as i16;
        (0. ..=t).contains(&self.depth_m)
            && (0. ..=0.5 * width).contains(&self.half_m)
            && (self.depth_m == t) == (self.half_m > 0.)
            && self.turns.len() <= 2 * max_bin as usize + 1
            && self.turns.iter().all(|v| (-max_bin..=max_bin).contains(v))
            && self.turns.windows(2).all(|s| s[0] != s[1])
            && self.turns.windows(3).all(|s| {
                let (a, b) = (s[1] - s[0], s[2] - s[1]);
                a.signum() != b.signum() && a.abs() > b.abs()
            })
    }

    pub(super) fn hash(&self, mut mix: impl FnMut(u64)) {
        mix(0x77656c643031);
        mix(self.depth_m.to_bits());
        mix(self.half_m.to_bits());
        mix(self.growing_halves);
        mix(self.turns.len() as u64);
        for &v in &self.turns {
            mix(v as u64);
        }
    }

    /// Эквивалентное число циклов выше порога роста, включая полуциклы.
    pub fn cycles(&self) -> f64 {
        self.growing_halves as f64 * 0.5
    }

    // K/σ в √м. До прорыва — приближение полосой с краевым надрезом
    // при изгибе (SE(B)), после прорыва — центральная трещина в пластине.
    fn geometry(&self, t: f64) -> f64 {
        if self.half_m > 0. {
            return (PI * self.half_m).sqrt();
        }
        let x = self.depth_m / t;
        let y = 1. - x;
        let numerator = 1.99 - x * y * (2.15 - 3.93 * x + 2.7 * x * x);
        self.depth_m.sqrt() * numerator / ((1. + 2. * x) * y * y.sqrt())
    }

    fn extend(&mut self, range: f64, halves: u64, t: f64, width: f64) {
        let dk = range * self.geometry(t);
        if dk <= THRESHOLD {
            return;
        }
        self.growing_halves = self.growing_halves.saturating_add(halves);
        let da = 0.5 * halves as f64 * PARIS * dk.powi(3);
        if self.half_m > 0. {
            self.half_m = (self.half_m + da).min(0.5 * width);
        } else {
            self.depth_m = (self.depth_m + da).min(t);
        }
    }

    /// Продолжить историю на один отсчёт. Возвращает true только при
    /// первом сквозном разрушении. Само течение сюда не входит.
    pub fn observe(&mut self, stress_pa: f64, t: f64, width: f64) -> bool {
        let limit = Material::STEEL.yield_strength;
        let stress = stress_pa.clamp(-limit, limit);
        let value = (stress / BIN).round() as i16;
        let n = self.turns.len();
        if self.turns.last() != Some(&value) {
            if n > 1 && (self.turns[n - 1] > self.turns[n - 2]) == (value > self.turns[n - 1]) {
                self.turns[n - 1] = value;
            } else {
                self.turns.push(value);
            }
            // Трёхточечный подсчёт. Вложенный размах замыкается при
            // возврате к его началу. На границе записи есть лишь полцикла.
            while self.turns.len() >= 3 {
                let i = self.turns.len() - 3;
                let b = self.turns[i + 1];
                let range = (self.turns[i] - b).abs();
                if (value - b).abs() < range {
                    break;
                }
                let halves = if i == 0 {
                    self.turns.remove(0);
                    1
                } else {
                    self.turns.truncate(i);
                    self.turns.push(value);
                    2
                };
                self.extend(f64::from(range) * BIN, halves, t, width);
                if self.half_m == 0. && self.depth_m >= t {
                    break;
                }
            }
        }
        // Проверяем также первый максимум и монотонный рост между
        // соседними уровнями регистрации, не дожидаясь смены знака.
        if self.half_m == 0. && (self.depth_m >= t || stress.abs() * self.geometry(t) >= CRITICAL) {
            self.depth_m = t;
            self.half_m = (5. * t).min(0.5 * width);
            // Новый фронт растёт уже вдоль шва. Незавершённые размахи
            // надреза по толщине к нему не относятся.
            self.turns.clear();
            self.turns.push(value);
            return true;
        }
        false
    }

    /// Интеграл раскрытия 4 |σ| √(c²−x²)/E по отрезку [−c,c].
    /// При разгрузке кромки могут сомкнуться. Длина трещины сохраняется.
    pub fn area_m2(&self, stress_pa: f64) -> f64 {
        let steel = Material::STEEL;
        2. * PI * self.half_m.powi(2) * stress_pa.abs().min(steel.yield_strength) / steel.young
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const T: f64 = 0.002;
    const W: f64 = 0.60;

    fn run(w: &mut Weld, trace: &[f64]) {
        for &s in trace {
            w.observe(s * 1e6, T, W);
            assert!(w.valid(T, W));
        }
    }

    #[test]
    fn plateau_and_subthreshold_reversals_do_not_grow() {
        let mut w = Weld::new(0.0001);
        run(&mut w, &[130.; 20000]);
        run(&mut w, &[130., 80., 130., 80., 130.]);
        assert_eq!(w.depth_m, 0.0001);
        assert_eq!(w.cycles(), 0.);
        assert_eq!(w.area_m2(130e6), 0.);
    }

    #[test]
    fn nested_range_closes_once_and_ignores_sampling_rate() {
        let mut w = Weld::new(0.001);
        run(&mut w, &[0., 140., 60., 140.]);
        assert_eq!(w.turns, [0, 280]);
        assert_eq!(w.cycles(), 1.);
        let mut slow = Weld::new(0.001);
        run(
            &mut slow,
            &[0., 20., 80., 140., 140., 80., 60., 60., 75., 125., 140.],
        );
        assert_eq!(slow, w);
        run(&mut w, &[0.]);
        assert_eq!(w.cycles(), 1.5);
    }

    #[test]
    fn opposite_signs_and_unfinished_ranges_survive_roundtrip() {
        let mut w = Weld::new(0.001);
        run(&mut w, &[-120., 120., -60., 40.]);
        assert_eq!(w.cycles(), 0.);
        let mut copy: Weld = serde_json::from_str(&serde_json::to_string(&w).unwrap()).unwrap();
        run(&mut w, &[-120.]);
        run(&mut copy, &[-120.]);
        assert_eq!(w, copy);
        assert_eq!(w.cycles(), 1.5);
        assert!(w.depth_m > 0.001);
        let mut same_side = Weld::new(0.001);
        run(&mut same_side, &[120., 120., 60., 40., 120.]);
        assert!(w.depth_m > same_side.depth_m);
    }

    #[test]
    fn cycles_break_ligament_then_lengthen_slot_even_after_unloading() {
        let mut w = Weld::new(0.00169);
        run(&mut w, &[140.; 5000]);
        assert_eq!(w.half_m, 0.);
        let mut splits = 0;
        for _ in 0..50 {
            for s in [65e6, 140e6] {
                splits += usize::from(w.observe(s, T, W));
            }
        }
        assert_eq!(splits, 1);
        assert_eq!(w.depth_m, T);
        assert!(w.half_m > 5. * T);
        // При разгрузке через 65 МПа замыкается оставшийся размах 75 МПа.
        // Кромки сомкнутся уже на немного более длинном участке.
        let before = w.half_m;
        let cycles = w.cycles();
        run(&mut w, &[0.]);
        let extension = 0.5 * 3e-11 * (75. * (PI * before).sqrt()).powi(3);
        assert_eq!(w.cycles(), cycles + 0.5);
        assert!((w.half_m - before - extension).abs() < 1e-16);
        assert_eq!(w.area_m2(0.), 0.);
        assert_eq!(w.area_m2(-100e6), w.area_m2(100e6));
        let mut new = Weld::new(0.0001);
        for _ in 0..50 {
            run(&mut new, &[65., 140.]);
        }
        assert_eq!(new.depth_m, 0.0001);
    }

    #[test]
    fn reject_invalid_depth_length_or_cycle_stack() {
        let mut w = Weld::new(0.0021);
        assert!(!w.valid(T, W));
        w.depth_m = T;
        w.half_m = W;
        assert!(!w.valid(T, W));
        w.half_m = 0.01;
        for turns in [vec![0, 20, 40], vec![0, 20, 0], vec![1, 1], vec![i16::MIN]] {
            w.turns = turns;
            assert!(!w.valid(T, W));
        }
    }
}
