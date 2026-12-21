//! Интегрирование по станциям: трапеции и Симпсон (плюс кумулятивные интегралы
//! для эпюр срезающей силы и изгибающего момента).
//!
//! Симпсон требует равномерной сетки и чётного числа интервалов — это
//! осознанное ограничение MVP: редактор строит расчётные станции равномерно.

use crate::error::{CoreError, Result};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum IntegrationRule {
    /// Трапеции: работает на любой сетке, точна для линейных распределений.
    #[default]
    Trapezoid,
    /// Симпсон 1/3: точна до кубик включительно, нужна равномерная сетка.
    Simpson,
}

impl IntegrationRule {
    /// Preserve Simpson on compatible grids, including legacy replay recipes.
    /// Editor operations can add a station or move one off the regular grid.
    pub fn for_stations(xs: &[f64]) -> Self {
        match check(xs, xs, Self::Simpson) {
            Ok(()) => Self::Simpson,
            Err(_) => Self::Trapezoid,
        }
    }
}

fn check(xs: &[f64], ys: &[f64], rule: IntegrationRule) -> Result<()> {
    if xs.len() != ys.len() {
        return Err(CoreError::Invalid(
            "длины массивов станций и значений не совпадают",
        ));
    }
    if xs.len() < 2 {
        return Err(CoreError::TooFewPoints {
            need: 2,
            got: xs.len(),
        });
    }
    for w in xs.windows(2) {
        if !(w[1] > w[0]) {
            return Err(CoreError::StationsNotSorted);
        }
    }
    if rule == IntegrationRule::Simpson {
        let n = xs.len() - 1;
        if n % 2 != 0 {
            return Err(CoreError::OddIntervals { intervals: n });
        }
        let h = (xs[n] - xs[0]) / n as f64;
        let mut dev: f64 = 0.0;
        for i in 0..n {
            dev = dev.max((xs[i + 1] - xs[i] - h).abs());
        }
        if dev > 1e-9 * h.abs().max(1.0) {
            return Err(CoreError::NonUniformStations { max_deviation: dev });
        }
    }
    Ok(())
}

/// ∫ y dx по станциям.
pub fn integrate(xs: &[f64], ys: &[f64], rule: IntegrationRule) -> Result<f64> {
    check(xs, ys, rule)?;
    let n = xs.len();
    match rule {
        IntegrationRule::Trapezoid => {
            let mut s = 0.0;
            for (y, x) in ys.windows(2).zip(xs.windows(2)) {
                s += 0.5 * (y[0] + y[1]) * (x[1] - x[0]);
            }
            Ok(s)
        }
        IntegrationRule::Simpson => {
            let h = (xs[n - 1] - xs[0]) / (n - 1) as f64;
            let mut s = ys[0] + ys[n - 1];
            for (i, &y) in ys.iter().enumerate().take(n - 1).skip(1) {
                s += if i % 2 == 1 { 4.0 } else { 2.0 } * y;
            }
            Ok(s * h / 3.0)
        }
    }
}

/// Кумулятивный интеграл F(x_k) = ∫_{x_0}^{x_k} y dx, F(x_0) = 0.
/// Для Симпсона на нечётных узлах используется точная для параболы
/// формула ∫_{x_i}^{x_{i+1}} = h(5y_i + 8y_{i+1} − y_{i+2})/12.
pub fn cumulative(xs: &[f64], ys: &[f64], rule: IntegrationRule) -> Result<Vec<f64>> {
    check(xs, ys, rule)?;
    let n = xs.len();
    let mut out = vec![0.0; n];
    match rule {
        IntegrationRule::Trapezoid => {
            for i in 1..n {
                out[i] = out[i - 1] + 0.5 * (ys[i - 1] + ys[i]) * (xs[i] - xs[i - 1]);
            }
        }
        IntegrationRule::Simpson => {
            let h = (xs[n - 1] - xs[0]) / (n - 1) as f64;
            let mut i = 0;
            while i + 2 < n {
                out[i + 1] = out[i] + h * (5.0 * ys[i] + 8.0 * ys[i + 1] - ys[i + 2]) / 12.0;
                out[i + 2] = out[i] + h * (ys[i] + 4.0 * ys[i + 1] + ys[i + 2]) / 3.0;
                i += 2;
            }
        }
    }
    Ok(out)
}

/// Первый момент ∫ x·y dx (для центроидов распределений).
pub fn first_moment(xs: &[f64], ys: &[f64], rule: IntegrationRule) -> Result<f64> {
    let m: Vec<f64> = xs.iter().zip(ys).map(|(x, y)| x * y).collect();
    integrate(xs, &m, rule)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn grid(a: f64, b: f64, n: usize) -> Vec<f64> {
        (0..=n).map(|i| a + (b - a) * i as f64 / n as f64).collect()
    }

    /// Эталон: ∫₀¹ x² dx = 1/3. Симпсон точен, трапеции дают ровно +h²/6.
    #[test]
    fn editor_grid_selection() {
        use IntegrationRule::{Simpson, Trapezoid};
        assert_eq!(IntegrationRule::for_stations(&[-1., 0., 1.]), Simpson);
        assert_eq!(
            IntegrationRule::for_stations(&[-1., 0., 0.5, 1.]),
            Trapezoid
        );
        assert_eq!(IntegrationRule::for_stations(&[-1., 0.25, 1.]), Trapezoid);
    }

    #[test]
    fn parabola_matches_analytics_and_known_trapezoid_error() {
        let n = 10;
        let xs = grid(0.0, 1.0, n);
        let ys: Vec<f64> = xs.iter().map(|x| x * x).collect();
        let s = integrate(&xs, &ys, IntegrationRule::Simpson).unwrap();
        assert!((s - 1.0 / 3.0).abs() < 1e-14);
        let t = integrate(&xs, &ys, IntegrationRule::Trapezoid).unwrap();
        let h = 1.0 / n as f64;
        assert!((t - (1.0 / 3.0 + h * h / 6.0)).abs() < 1e-14);
    }

    /// Эталон: Симпсон точен для кубики, ∫₀² x³ = 4.
    #[test]
    fn simpson_is_exact_for_cubic() {
        let xs = grid(0.0, 2.0, 8);
        let ys: Vec<f64> = xs.iter().map(|x| x.powi(3)).collect();
        let s = integrate(&xs, &ys, IntegrationRule::Simpson).unwrap();
        assert!((s - 4.0).abs() < 1e-12);
    }

    /// Эталон: ∫₀^π sin x dx = 2, ошибка трапеций O(h²).
    #[test]
    fn trapezoid_converges_quadratically() {
        let f = |x: f64| x.sin();
        let e1: f64 = {
            let xs = grid(0.0, std::f64::consts::PI, 20);
            let ys: Vec<f64> = xs.iter().map(|x| f(*x)).collect();
            (integrate(&xs, &ys, IntegrationRule::Trapezoid).unwrap() - 2.0).abs()
        };
        let e2: f64 = {
            let xs = grid(0.0, std::f64::consts::PI, 40);
            let ys: Vec<f64> = xs.iter().map(|x| f(*x)).collect();
            (integrate(&xs, &ys, IntegrationRule::Trapezoid).unwrap() - 2.0).abs()
        };
        assert!((e1 / e2 - 4.0).abs() < 0.05, "e1={e1} e2={e2}");
    }

    /// Кумулятивный интеграл: эталон F(x) = 1 − cos x для sin.
    #[test]
    fn cumulative_matches_antiderivative() {
        let xs = grid(0.0, std::f64::consts::PI, 80);
        let ys: Vec<f64> = xs.iter().map(|x| x.sin()).collect();
        for rule in [IntegrationRule::Trapezoid, IntegrationRule::Simpson] {
            let cum = cumulative(&xs, &ys, rule).unwrap();
            for (x, f) in xs.iter().zip(&cum) {
                let exact = 1.0 - x.cos();
                let tol = if rule == IntegrationRule::Simpson {
                    1e-6
                } else {
                    1e-3
                };
                assert!((f - exact).abs() < tol, "rule={rule:?} x={x}");
            }
            // Кумулятивный интеграл в конце = полный интеграл.
            let total = integrate(&xs, &ys, rule).unwrap();
            assert!((cum.last().unwrap() - total).abs() < 1e-12);
        }
    }

    #[test]
    fn simpson_rejects_bad_grids() {
        let xs = vec![0.0, 1.0, 2.0, 3.0];
        let ys = vec![1.0; 4];
        assert!(matches!(
            integrate(&xs, &ys, IntegrationRule::Simpson),
            Err(CoreError::OddIntervals { .. })
        ));
        let xs2 = vec![0.0, 1.0, 2.5, 4.0, 5.0];
        let ys2 = vec![1.0; 5];
        assert!(matches!(
            integrate(&xs2, &ys2, IntegrationRule::Simpson),
            Err(CoreError::NonUniformStations { .. })
        ));
        // Трапеции на той же сетке работают.
        assert!(integrate(&xs2, &ys2, IntegrationRule::Trapezoid).is_ok());
    }

    #[test]
    fn constant_load_integrates_exactly() {
        let xs = grid(-10.0, 10.0, 20);
        let ys = vec![7.0; xs.len()];
        for rule in [IntegrationRule::Trapezoid, IntegrationRule::Simpson] {
            assert!((integrate(&xs, &ys, rule).unwrap() - 140.0).abs() < 1e-12);
        }
    }
}
