//! Перенос нормального импульса на смоченные части стенок при большом крене.
//! Реакция на судно по-прежнему только по изменению импульса и его момента.
use super::{tangent_solve, Compartment, FloodingNetwork, Pool, Vec3, GRAVITY};
use crate::flooding::{slosh::Slosh, Opening, Port};

/// Добавочная нагрузка от движения слоя за последний шаг. Без статического напора.
#[derive(Clone, Debug, PartialEq)]
pub struct Contact {
    pub room: usize,
    /// Номер грани в порядке −X, +X, −Y, +Y, −Z, +Z.
    pub face: usize,
    /// Центр приложения в системе координат корпуса, м.
    pub point: Vec3,
    /// Средняя за шаг площадь контакта, м².
    pub area: f64,
    /// Импульс на стенке за шаг, Н·с.
    pub impulse: f64,
    /// Среднее по площади и времени добавочное давление, Па.
    pub pressure: f64,
}

impl FloodingNetwork {
    pub fn turning_contacts(&self) -> &[Contact] {
        &self.contacts
    }
}

#[derive(Default, Clone, Copy)]
struct Patch {
    area: f64,
    first: Vec3,
}

// Отсечь прямоугольник стены двумя параллельными плоскостями слоя.
// До шести вершин, в том числе когда зеркало проходит через угол.
fn strip(lo: Vec3, hi: Vec3, axis: usize, n: Vec3, low: f64, high: f64) -> Patch {
    let a = (axis + 1) % 3;
    let b = (axis + 2) % 3;
    if lo[a] >= hi[a] || lo[b] >= hi[b] {
        return Patch::default();
    }
    let mut pts = [lo; 8];
    pts[1][a] = hi[a];
    pts[2] = hi;
    pts[3][b] = hi[b];
    let mut len = 4;
    for (level, sign) in [(high, 1.), (low, -1.)] {
        let prev = pts;
        let mut last = prev[len - 1];
        let mut d = sign * (level - n.dot(&last));
        let end = len;
        len = 0;
        for &p in &prev[..end] {
            let e = sign * (level - n.dot(&p));
            if (d >= 0.) != (e >= 0.) {
                pts[len] = last + (p - last) * (d / (d - e));
                len += 1;
            }
            if e >= 0. {
                pts[len] = p;
                len += 1;
            }
            d = e;
            last = p;
        }
        if len < 3 {
            return Patch::default();
        }
    }
    let mut patch = Patch::default();
    for pair in pts[1..len].windows(2) {
        let area = (pair[0] - pts[0]).cross(&(pair[1] - pts[0]))[axis].abs() * 0.5;
        patch.area += area;
        patch.first += (pts[0] + pair[0] + pair[1]) * (area / 3.);
    }
    patch
}

#[derive(Default, Clone, Copy)]
struct Sum {
    area_time: f64,
    j: f64,
    first: Vec3,
}

pub(super) struct Walls {
    room: usize,
    lo: Vec3,
    hi: Vec3,
    holes: Vec<(usize, Vec3, Vec3, f64)>,
    sums: [Sum; 6],
}

impl Walls {
    pub(super) fn new(room: usize, c: &Compartment, openings: &[Opening]) -> Self {
        let lo = Vec3::new(c.x_start, c.y_center - 0.5 * c.breadth, c.base_z);
        let hi = lo + Vec3::new(c.length, c.breadth, c.height);
        let mut holes = Vec::new();
        for o in openings {
            if (o.a != Port::Compartment(room) && o.b != Port::Compartment(room))
                || (!o.open && !o.cracked && !o.has_door_seal())
                || o.span <= 0.
                || o.area <= 0.
            {
                continue;
            }
            let Some([x, y]) = o.xy else { continue };
            let center = Vec3::new(x, y, o.z);
            for k in 0..4 {
                let axis = k / 2;
                let wall = if k % 2 == 0 { lo[axis] } else { hi[axis] };
                if (center[axis] - wall).abs() > 1e-6 {
                    continue;
                }
                let mut size = Vec3::zeros();
                size[1 - axis] = o.area / o.span;
                size.z = o.span;
                holes.push((
                    k,
                    (center - size * 0.5).sup(&lo),
                    (center + size * 0.5).inf(&hi),
                    (o.effective_area() / o.area).clamp(0., 1.),
                ));
                break;
            }
        }
        Self {
            room,
            lo,
            hi,
            holes,
            sums: [Sum::default(); 6],
        }
    }

    fn patch(&self, k: usize, n: Vec3, low: f64, high: f64) -> Patch {
        let axis = k / 2;
        let (mut lo, mut hi) = (self.lo, self.hi);
        if k % 2 == 0 {
            hi[axis] = lo[axis];
        } else {
            lo[axis] = hi[axis];
        }
        let mut patch = strip(lo, hi, axis, n, low, high);
        for &(face, mut a, mut b, share) in &self.holes {
            if face != k {
                continue;
            }
            a[axis] = lo[axis];
            b[axis] = lo[axis];
            let h = strip(a, b, axis, n, low, high);
            patch.area -= h.area * share;
            patch.first -= h.first * share;
        }
        patch
    }

    // За время h набегает объём A |u| h. Точное решение V du/dt = −A u |u|
    // при фиксированных площади и объёме не меняет знак скорости.
    // Плотность сократилась. Здесь импульсы и моменты делятся на ρ.
    fn transfer(
        &mut self,
        u: Vec3,
        volume: f64,
        n: Vec3,
        levels: [f64; 2],
        h: f64,
    ) -> (Vec3, Vec3) {
        let mut impulse = Vec3::zeros();
        let mut moment = Vec3::zeros();
        for axis in 0..3 {
            let speed = u[axis].abs();
            if speed < 1e-12 {
                continue;
            }
            let k = 2 * axis + usize::from(u[axis] > 0.);
            let patch = self.patch(k, n, levels[0], levels[1]);
            if patch.area <= 1e-12 {
                continue;
            }
            let center = patch.first / patch.area;
            let j = patch.area * speed * speed * h / (1. + patch.area * speed * h / volume);
            let sum = &mut self.sums[k];
            sum.j += j;
            sum.first += center * j;
            sum.area_time += h * patch.area;
            let mut delta = Vec3::zeros();
            delta[axis] = j.copysign(u[axis]);
            impulse += delta;
            moment += center.cross(&delta);
        }
        (impulse, moment)
    }

    pub(super) fn report(self, rho: f64, dt: f64, out: &mut Vec<Contact>) {
        for (face, s) in self.sums.iter().enumerate() {
            if s.j > 0. {
                out.push(Contact {
                    room: self.room,
                    face,
                    point: s.first / s.j,
                    area: s.area_time / dt,
                    impulse: rho * s.j,
                    pressure: rho * s.j / s.area_time,
                });
            }
        }
    }
}

impl Pool {
    pub(super) fn advance_with_contact(
        &mut self,
        c: &Compartment,
        up: Vec3,
        drive: &Slosh,
        dt: f64,
        walls: &mut Walls,
    ) {
        let v = c.water;
        let old = self.volume;
        self.volume = v;
        // При почти полном трюме центр воды смещается только за счёт
        // незаполненной части. Полный прямоугольник имеет постоянный ЦТ.
        let moving = |water: f64| water.min(c.volume() - water);
        let m = moving(v);
        if m <= 1e-9 || moving(old) <= 1e-9 {
            self.n = up;
            self.p = Vec3::zeros();
            self.l = Vec3::zeros();
            return;
        }
        let scale = (m / moving(old)).min(1.);
        self.p *= scale;
        self.l *= scale;
        // Уточняем только плескание. Внешние ускорения, объём и
        // состояние дверей фиксированы до следующего шага графа.
        let steps = (dt * 960.).ceil().clamp(1., 32.) as usize;
        let h = dt / steps as f64;
        let omega = (GRAVITY / c.length.max(c.breadth).max(c.height)).sqrt();
        let decay = (-0.48 * omega * h).exp();
        let relax = (-4. * omega * h).exp();
        let mut s = c.water_surface(self.n);
        for _ in 0..steps {
            let n = self.n;
            let normal = n * n.dot(&self.p);
            let u = (self.p - normal) / m;
            let g = -up * GRAVITY + drive.relative_acceleration(s.centroid, u);
            let low = if v > m {
                c.surface_for(n, (v - m) / c.volume()).elevation
            } else {
                f64::NEG_INFINITY
            };
            let free = (u + (g - n * n.dot(&g)) * h) * decay;
            let (j, l) = walls.transfer(free, m, n, [low, s.elevation], h);
            let b = c.mobility(n, s.elevation) * (v / m);
            let Some(dn) = tangent_solve(n, b, (free - j / m) * (-h), GRAVITY * h * h) else {
                break;
            };
            let next = (n + dn / (dn.norm() / 0.2).max(1.)).normalize();
            let after = c.water_surface(next);
            // Перенос касательной скорости к следующей нормали без разгона
            // при смене площади зеркала. Остаточное вращение затухает отдельно.
            let tangential = -(b * dn) * (m / h);
            let rotated = tangential - (n + next) * (next.dot(&tangential) / (1. + n.dot(&next)));
            let carried = self.l - s.centroid.cross(&self.p);
            self.p = rotated + next * (n.dot(&normal) * relax);
            self.l = after.centroid.cross(&self.p) + (carried + s.centroid.cross(&j) - l) * relax;
            self.n = next;
            s = after;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::OpeningKind;

    #[test]
    fn exact_triangle_and_slab_on_a_wall() {
        let c = Compartment::new("Трюм", 4., 2., 0., 3.).at_x(-2.);
        let w = Walls::new(0, &c, &[]);
        // На торце x=2, y+z<=1. Катеты по 2 м.
        let a = w.patch(1, Vec3::new(0., 1., 1.), -10., 1.);
        assert!((a.area - 2.).abs() < 1e-12);
        assert!((a.first / a.area - Vec3::new(2., -1. / 3., 2. / 3.)).norm() < 1e-12);
        let b = w.patch(1, Vec3::new(0., 1., 1.), 0., 1.);
        assert!((b.area - 1.5).abs() < 1e-12);
        assert_eq!(w.patch(5, Vec3::z(), 0., 1.).area, 0.);
    }

    #[test]
    fn window_only_removes_the_wet_part_and_moves_the_pressure_center() {
        let c = Compartment::new("Трюм", 4., 2., 0., 3.).at_x(-2.);
        let mut o = Opening::new(
            "Окно",
            Port::Compartment(0),
            Port::Sea,
            1.,
            1.,
            OpeningKind::Window,
        );
        o.span = 1.;
        o.xy = Some([1., -1.]);
        for (open, patch, cut) in [(true, 1., 0.5), (true, 0.5, 0.25), (false, 1., 0.)] {
            o.open = open;
            o.patch_factor = patch;
            let w = Walls::new(0, &c, std::slice::from_ref(&o));
            let a = w.patch(2, Vec3::z(), -10., 1.);
            assert!((a.area - 4. + cut).abs() < 1e-12);
            assert!((a.first - Vec3::new(-cut, -4. + cut, 2. - 0.75 * cut)).norm() < 1e-12);
            assert_eq!(w.patch(3, Vec3::z(), -10., 1.).area, 4.);
        }
    }

    #[test]
    fn normal_impact_matches_impulse_and_torque_at_any_step() {
        let c = Compartment::new("Трюм", 4., 2., 0., 3.).at_x(-2.);
        // 6 м³ со скоростью 3 м/с попадают на 2 м² подволока в течение 0,5 с.
        // u(0,5) = 2 м/с. Точка приложения (0,−0,75,3).
        for steps in [1, 3, 120, 960] {
            let mut u = 3. * Vec3::z();
            let mut w = Walls::new(0, &c, &[]);
            let mut torque = Vec3::zeros();
            for _ in 0..steps {
                let (j, l) = w.transfer(u, 6., Vec3::y(), [-10., -0.5], 0.5 / steps as f64);
                torque += l;
                u -= j / 6.;
            }
            assert!((u - 2. * Vec3::z()).norm() < 1e-12);
            assert!((torque + 4.5 * Vec3::x()).norm() < 1e-11);
            let mut out = vec![];
            w.report(1025., 0.5, &mut out);
            assert_eq!(out.len(), 1);
            let x = &out[0];
            assert_eq!(x.face, 5);
            assert!((x.point - Vec3::new(0., -0.75, 3.)).norm() < 1e-12);
            assert!((x.pressure - 6150.).abs() < 1e-8);
            assert!((x.impulse - 6150.).abs() < 1e-8);
        }
    }
}
