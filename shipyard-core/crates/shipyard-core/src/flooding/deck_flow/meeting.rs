//! Два встречных гидравлических скачка на общей мокрой грани.
use super::FloodingNetwork;

/// Глубина и нормальная скорость между скачками, м и м/с.
/// Если более высокий слой разгружается, пара скачков не образуется.
pub fn meeting_state(l: f64, r: f64, u: f64, v: f64, g: f64) -> Option<(f64, f64)> {
    if !(l > 0. && r > 0. && u > 0. && v < 0. && g > 0.) {
        return None;
    }
    let curve = |h: f64, d: f64| {
        let k = (0.5 * g * (1. / h + 1. / d)).sqrt();
        let f = (h - d) * k;
        (f, k - 0.5 * f * (d / (h + d)) / h)
    };
    // Сумма потерь скорости монотонна. Начинаем с нижней границы
    // общей глубины. При отрицательной прибавке остаётся обычный HLL.
    let mut h = l.max(r);
    for _ in 0..6 {
        let (a, da) = curve(h, l);
        let (b, db) = curve(h, r);
        let error = (u - v) - (a + b);
        if error.abs() <= 1e-12 * (u - v) {
            return (h > l.max(r)).then_some((h, 0.5 * ((u - a) + (v + b))));
        }
        h += error / (da + db);
        if h <= l.max(r) {
            return None;
        }
    }
    None
}

impl FloodingNetwork {
    /// Максимальный за шаг подпор над более высоким входным слоем и
    /// координаты середины грани в системе судна (Δh, X, Y, Z), м.
    pub fn meeting_peak(&self) -> [f64; 4] {
        self.meeting_peak
    }
}

// На неподвижной грани берём состояние между фронтами, только если они
// расходятся от неё. Иначе обе волны сносит в сторону слабого потока.
pub(super) fn sample(
    l: f64,
    r: f64,
    u: [f64; 2],
    v: [f64; 2],
    axis: usize,
    g: f64,
) -> Option<(f64, [f64; 2], f64)> {
    let (h, speed) = meeting_state(l, r, u[axis], v[axis], g)?;
    let q = h * speed;
    let (depth, normal, rise) = if q >= l * u[axis] {
        (l, u[axis], 0.)
    } else if q <= r * v[axis] {
        (r, v[axis], 0.)
    } else {
        (h, speed, h - l.max(r))
    };
    let flow = depth * normal;
    let mut p = if flow >= 0. { u } else { v }.map(|s| s * flow);
    p[axis] = flow * normal + 0.5 * g * depth * depth;
    Some((flow, p, rise))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::GRAVITY as G;

    #[test]
    fn symmetric_front_agrees_with_a_reflecting_wall_without_shear_transfer() {
        let h = 0.4;
        let u = (0.75 * G * h).sqrt();
        let (q, p, rise) = sample(h, h, [u, 2.], [-u, -4.], 0, G).unwrap();
        assert_eq!((q, p[1]), (0., 0.));
        assert!((rise - h).abs() < 1e-12);
        assert!((p[0] - 0.5 * G * (2. * h).powi(2)).abs() < 1e-11);
    }

    #[test]
    fn drifting_jump_selects_the_upstream_tangent_and_mirrors() {
        let h = 0.4;
        let u = (0.75 * G * h).sqrt();
        let (q, p, rise) = sample(h, h, [2., u + 0.3], [-4., 0.3 - u], 1, G).unwrap();
        let (qr, pr, rr) = sample(h, h, [-4., u - 0.3], [2., -0.3 - u], 1, G).unwrap();
        assert!((q - 0.24).abs() < 1e-12);
        assert_eq!(p[0], 2. * q);
        assert_eq!((qr, pr, rr), (-q, [-p[0], p[1]], rise));
    }

    #[test]
    fn advected_pair_and_fallbacks() {
        assert!(meeting_state(1., 0.01, 8., -1., G).is_none());
        let (q, p, rise) = sample(1., 0.1, [8., 2.], [-1., 3.], 0, G).unwrap();
        assert_eq!((q, p, rise), (8., [64. + 0.5 * G, 16.], 0.));
        assert!(meeting_state(1., 0., 1., -1., G).is_none());
        assert!(meeting_state(1., 0.1, 0.1, -0.1, G).is_none());
        assert!(meeting_state(1., 1., -1., 1., G).is_none());
    }
}
