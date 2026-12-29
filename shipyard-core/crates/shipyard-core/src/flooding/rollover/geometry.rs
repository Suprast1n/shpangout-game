//! Геометрия клина в осях корпуса. Решатель и отрисовка работают с
//! одинаковым отсечением. В физике нет зависимости от графического меша.
use super::{Compartment, Mat, Vec3};

impl Compartment {
    pub(in crate::flooding) fn clipped_faces(
        &self,
        up: Vec3,
        head: f64,
        mut visit: impl FnMut(&[Vec3], bool),
    ) {
        let c = self;
        let lo = Vec3::new(c.x_start, c.y_center - c.breadth * 0.5, c.base_z);
        let hi = lo + Vec3::new(c.length, c.breadth, c.height);
        let points: [Vec3; 8] = std::array::from_fn(|i| {
            Vec3::from_fn(|k, _| if i & (1 << k) == 0 { lo[k] } else { hi[k] })
        });
        let depths = points.map(|v| head - up.dot(&v));
        let mut lid = Vec::<Vec3>::with_capacity(6);
        let mut face = Vec::with_capacity(5);
        for ids in [
            [0, 4, 6, 2],
            [1, 3, 7, 5],
            [0, 1, 5, 4],
            [2, 6, 7, 3],
            [0, 2, 3, 1],
            [4, 5, 7, 6],
        ] {
            face.clear();
            let mut a = ids[3];
            for b in ids {
                let (da, db) = (depths[a], depths[b]);
                if (da >= 0.) != (db >= 0.) {
                    let p = points[a] + (points[b] - points[a]) * (da / (da - db));
                    face.push(p);
                    if !lid.iter().any(|q| (q - p).norm_squared() < 1e-22) {
                        lid.push(p);
                    }
                }
                if db >= 0. {
                    face.push(points[b]);
                }
                a = b;
            }
            visit(&face, false);
        }
        if lid.len() >= 3 {
            let center = lid.iter().sum::<Vec3>() / lid.len() as f64;
            let u = (lid[0] - center).normalize();
            let v = up.normalize().cross(&u);
            lid.sort_by(|p, q| {
                let angle = |r: &Vec3| (r - center).dot(&v).atan2((r - center).dot(&u));
                angle(p).total_cmp(&angle(q))
            });
            visit(&lid, true);
        }
    }
}

impl Compartment {
    /// При постоянном объёме d(ЦТ) = -B dn. Смещение уровня автоматически
    /// вычитается переходом к центру площади свободной поверхности.
    pub(super) fn mobility(&self, n: Vec3, level: f64) -> Mat {
        let mut b = Mat::zeros();
        self.clipped_faces(n, level, |face, free| {
            if !free || face.len() < 3 {
                return;
            }
            let mut first = Vec3::zeros();
            let mut area = 0.;
            for pair in face[1..].windows(2) {
                let x = pair[0] - face[0];
                let y = pair[1] - face[0];
                let da = 0.5 * x.cross(&y).norm();
                let sum = x + y;
                area += da;
                first += sum * (da / 3.);
                b += (x * x.transpose() + y * y.transpose() + sum * sum.transpose()) * (da / 12.);
            }
            if area > 0. {
                b -= first * first.transpose() / area;
            }
        });
        b / self.water.max(1e-12)
    }

    /// Диагональ тензора на единицу плотности. Каждый треугольник границы
    /// образует с внутренней точкой тетраэдр, вторые моменты интегрируются точно.
    pub(in crate::flooding) fn clipped_inertia(&self, n: Vec3, level: f64, origin: Vec3) -> Vec3 {
        if self.water <= 0. {
            return Vec3::zeros();
        }
        let pole = self.water_surface(n).centroid;
        let mut second = Vec3::zeros();
        self.clipped_faces(n, level, |face, _| {
            if face.len() < 3 {
                return;
            }
            for pair in face[1..].windows(2) {
                let v =
                    ((face[0] - pole).dot(&(pair[0] - pole).cross(&(pair[1] - pole)))).abs() / 6.;
                let mut sum = Vec3::zeros();
                let mut squares = Vec3::zeros();
                for r in [pole, face[0], pair[0], pair[1]] {
                    let x = r - origin;
                    sum += x;
                    squares += x.component_mul(&x);
                }
                second += (squares + sum.component_mul(&sum)) * (v / 20.);
            }
        });
        Vec3::new(
            second.y + second.z,
            second.x + second.z,
            second.x + second.y,
        )
    }
}
