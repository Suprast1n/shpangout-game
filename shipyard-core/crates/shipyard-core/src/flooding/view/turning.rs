//! Для наклонной поверхности глубина равна расстоянию до первой
//! встреченной грани вдоль -n. Делим многоугольник только в местах,
//! где меняется эта грань. Внутри каждой части глубина линейна.
use super::{fan, Compartment, Vec3, WaterVertex};

pub(super) fn draw(out: &mut Vec<WaterVertex>, c: &Compartment, n: Vec3, level: f64) {
    let lo = Vec3::new(c.x_start, c.y_center - c.breadth / 2., c.base_z);
    let hi = lo + Vec3::new(c.length, c.breadth, c.height);
    let depth = |p: Vec3, k: usize| {
        if n[k] > 0. {
            (p[k] - lo[k]) / n[k]
        } else {
            (p[k] - hi[k]) / n[k]
        }
    };
    c.clipped_faces(n, level, |face, free| {
        if !free {
            fan(out, face, n, level, c.base_z, 0.);
            return;
        }
        for k in 0..3 {
            if n[k].abs() < 1e-10 {
                continue;
            }
            let mut poly = face.to_vec();
            for j in 0..3 {
                if k == j || n[j].abs() < 1e-10 || poly.len() < 3 {
                    continue;
                }
                let mut cut = Vec::with_capacity(poly.len() + 1);
                let mut a = poly[poly.len() - 1];
                for b in poly {
                    let da = depth(a, j) - depth(a, k);
                    let db = depth(b, j) - depth(b, k);
                    if (da >= 0.) != (db >= 0.) {
                        cut.push(a + (b - a) * (da / (da - db)));
                    }
                    if db >= 0. {
                        cut.push(b);
                    }
                    a = b;
                }
                poly = cut;
            }
            if poly.len() < 3 {
                continue;
            }
            for pair in poly[1..].windows(2) {
                if (pair[0] - poly[0])
                    .cross(&(pair[1] - poly[0]))
                    .norm_squared()
                    < 1e-26
                {
                    continue;
                }
                for position in [poly[0], pair[0], pair[1]] {
                    out.push(WaterVertex {
                        position,
                        normal: n,
                        uv: [depth(position, k).max(0.) as f32, 1.5],
                    });
                }
            }
        }
    });
}
