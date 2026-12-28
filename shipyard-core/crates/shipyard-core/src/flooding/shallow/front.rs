//! Восстановление глубины и скорости у кромок открытой палубы.
use super::{Face, FloodingNetwork, Flux, Opening, GRAVITY};
use crate::flooding::deck_flow::transport;

#[derive(Clone, Copy, Default)]
struct Difference {
    distance: f64,
    depth: f64,
    normal: f64,
}

// Для каждой оси разности слева и справа. Отсутствие соседа, например
// за дверью, обнуляет наклон. Через стену значения не экстраполируются.
#[derive(Clone, Copy, Default)]
pub(super) struct Stencil([[Difference; 2]; 2]);

// Ограничитель MC на неодинаковых шагах. Значение у грани остаётся
// между значениями в центре и у соседнего участка.
fn limited(a: f64, b: f64, da: f64, db: f64, span: f64) -> f64 {
    if a * b <= 0. {
        return 0.;
    }
    let centered = (a + b) / (da + db);
    let slope = centered.abs().min(2. * a.abs() / da).min(2. * b.abs() / db);
    a.signum() * (0.5 * span * slope).min(a.abs()).min(b.abs())
}

impl Stencil {
    pub(super) fn collect(
        n: &FloodingNetwork,
        faces: impl Iterator<Item = (usize, Face)>,
    ) -> Vec<Self> {
        if !n.weather_front
            || !n
                .compartments
                .iter()
                .any(|c| c.weather_deck && c.water > 0.)
        {
            return vec![];
        }
        let mut stencil = vec![Self::default(); n.compartments.len()];
        for (index, f) in faces {
            let o = &n.openings[index];
            let (a, b) = (&n.compartments[f.left], &n.compartments[f.right]);
            if !a.weather_deck || !b.weather_deck || (a.water == 0. && b.water == 0.) {
                continue;
            }
            let k = f.axis;
            let l = n.face_depth(f.left, o, f);
            let r = n.face_depth(f.right, o, f);
            let d = Difference {
                distance: (b.center()[k] - a.center()[k]).abs(),
                depth: r - l,
                normal: if l > 0. && r > 0. {
                    n.current(f.right)[k] - n.current(f.left)[k]
                } else {
                    0.
                },
            };
            stencil[f.left].0[k][1] = d;
            stencil[f.right].0[k][0] = d;
        }
        stencil
    }
}

impl FloodingNetwork {
    pub(super) fn front_flux(&self, o: &Opening, f: Face, stencil: &[Stencil]) -> Flux {
        let k = f.axis;
        let g = GRAVITY * self.up.z;
        let state = |i: usize, side: f64| {
            let c = &self.compartments[i];
            let h = self.face_depth(i, o, f);
            let mut u = self.current(i);
            let mut depth = h;
            if h > 0. {
                if let Some(s) = stencil.get(i) {
                    let [a, b] = s.0[k];
                    let span = [c.length, c.breadth][k];
                    let delta = |x, y| side * limited(x, y, a.distance, b.distance, span);
                    // Половина поправки глубины на каждую из двух осей.
                    // У сухой грани и у порога не создаём мнимый слой.
                    depth = (h + 0.5 * delta(a.depth, b.depth)).clamp(0., c.height);
                    u[k] += delta(a.normal, b.normal);
                }
            }
            (depth, u, 0.5 * g * h * h)
        };
        let (l, u, pl) = state(f.left, 1.);
        let (r, v, pr) = state(f.right, -1.);
        if l + r == 0. {
            return Flux::default();
        }
        let (volume, impulse) = transport::flux(l, r, u, v, k, g);
        // Носик волны на сухом дне распространяется со скоростью u+2c.
        let factor = if l == 0. || r == 0. { 2. } else { 1. };
        let speed =
            (u[k].abs() + factor * (g * l).sqrt()).max(v[k].abs() + factor * (g * r).sqrt());
        Flux {
            speed,
            volume,
            impulse,
            pressure: [pl, pr],
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn mc_preserves_linear_gradient_and_stays_inside_extrema() {
        // Участок шириной 0,4 м, расстояния между центрами 0,3 и 0,9 м.
        assert!((limited(0.06, 0.18, 0.3, 0.9, 0.4) - 0.04).abs() < 1e-14);
        assert_eq!(limited(-0.2, 0.1, 0.3, 0.9, 0.4), 0.);
        assert_eq!(limited(0., 0.4, 0., 0.9, 0.4), 0.);
        assert!(limited(-0.01, -0.5, 0.3, 0.9, 0.4) >= -0.01);
    }
}
