//! Порция перелива между кромкой и соседней проступью.
//! До касания она не создаёт напора и недоступна насосам.
use super::{FloodingNetwork, Floor, Vec3, Water};
use crate::flooding::WaterVertex;

#[derive(Clone, Copy, Debug, PartialEq)]
pub(super) struct Flight {
    target: usize,
    axis: usize,
    lip: Vec3,
    v: f64,
    speed: f64,
    g: f64,
    age: f64,
    duration: f64,
    skin: f64,
}

impl Flight {
    fn position(&self, t: f64) -> Vec3 {
        let mut p = self.lip;
        p[self.axis] += self.speed * t;
        p.z -= 0.5 * self.g * t * t;
        p
    }

    pub(super) fn momentum(&self) -> (Vec3, Vec3) {
        let mut p = -Vec3::z() * (self.g * self.age * self.v);
        p[self.axis] = self.v * self.speed;
        (p, self.position(self.age).cross(&p))
    }

    pub(super) fn hash(&self, mut mix: impl FnMut(u64)) {
        mix(self.target as u64);
        mix(self.axis as u64);
        for value in [
            self.lip.x,
            self.lip.y,
            self.lip.z,
            self.v,
            self.speed,
            self.g,
            self.age,
            self.duration,
        ] {
            mix(value.to_bits());
        }
    }
}

impl Floor {
    // Только свободный слив. При подпоре выше кромки работает прежний
    // двусторонний поток, без второго переноса через воздух.
    pub(super) fn launch(
        &mut self,
        from: usize,
        target: usize,
        axis: usize,
        v: f64,
        dt: f64,
        g: f64,
    ) -> bool {
        let (a, b) = (self.tiles[from], self.tiles[target]);
        let drop = a.center.z - b.center.z - self.water[target].v / b.area;
        if drop <= 1e-7 || v <= 0. {
            return false;
        }
        let sign = (b.center[axis] - a.center[axis]).signum();
        let mut lip = a.center;
        lip[axis] += sign * 0.5 * a.size[axis];
        let q = v / (dt * a.size[1 - axis]);
        let time = (2. * drop / g).sqrt();
        // По одной принимающей полосе на кромку. Струя не перелетает
        // следующий подступенок даже при большом расходе.
        let speed = sign * (q * g).cbrt().min(0.85 * b.size[axis] / time);
        self.air.push(Flight {
            target,
            axis,
            lip,
            v,
            speed,
            g,
            age: 0.,
            duration: dt,
            skin: self.water[from].v / a.area,
        });
        true
    }

    pub(super) fn drift(&mut self, dt: f64, delta: &mut [Water]) {
        self.air.retain_mut(|f| {
            let b = self.tiles[f.target];
            let bottom = b.center.z + self.water[f.target].v / b.area;
            let hit = (2. * (f.lip.z - bottom).max(0.) / f.g).sqrt();
            f.age += dt;
            if f.age < hit {
                return true;
            }
            // Изменение импульса уже учтено в momentum() до/после.
            // Это показание датчика, второй раз к силе его не добавляем.
            self.impact += f.v * f.g * hit.max(f.age - dt);
            let d = &mut delta[f.target];
            d.v += f.v;
            d.p[f.axis] += f.v * f.speed;
            false
        });
    }

    pub(super) fn air_volume(&self) -> f64 {
        self.air.iter().map(|f| f.v).sum()
    }

    // Каждая полоска занимает пройденный ею отрезок дуги. После закрытия
    // двери хвост уже выпущенной струи остаётся виден до касания.
    pub(super) fn draw_air(&self, out: &mut Vec<WaterVertex>) {
        for f in &self.air {
            let cross = 1 - f.axis;
            let target = self.tiles[f.target];
            let width = target.size[cross];
            // Как и у плёнки на настиле, не рисуем численный хвост тоньше
            // 0,05 мм сплошной завесой. В балансе остаётся весь расход.
            let speed = f.speed.hypot(f.g * (f.age - 0.5 * f.duration));
            if f.v < 0.00005 * width * speed * f.duration {
                continue;
            }
            let bottom = target.center.z + self.water[f.target].v / target.area;
            let drop = (f.lip.z - bottom).max(1e-7);
            // Участок расчётной траектории идёт от самой кромки. Видна
            // верхняя сторона потока, плавно сходящая к зеркалу приёмника.
            let slope = 1. + f.skin / drop;
            let vertex = |t: f64, side: f64| {
                let mut position = f.position(t);
                position.z = (f.lip.z + f.skin - 0.5 * f.g * t * t * slope).max(bottom);
                position[cross] += width * (side - 0.5);
                let mut normal = Vec3::z() * f.speed.abs();
                normal[f.axis] = f.speed.signum() * f.g * t * slope;
                WaterVertex {
                    position,
                    normal: normal.normalize(),
                    uv: [t as f32, 18. + side as f32],
                }
            };
            let (a, b) = ((f.age - f.duration).max(0.), f.age);
            for (t, s) in [(a, 0.), (a, 1.), (b, 0.), (b, 0.), (a, 1.), (b, 1.)] {
                out.push(vertex(t, s));
            }
        }
    }
}

impl FloodingNetwork {
    /// Объём между уровнями, м³. Уже входит в total_water().
    pub fn airborne_volume(&self) -> f64 {
        self.deck_flow.air_volume()
    }

    /// Средняя за тик сила торможения потока по нормали к настилу, Н.
    pub fn landing_force(&self) -> f64 {
        self.landing_n
    }

    pub(crate) fn falling_water(&self) -> impl Iterator<Item = (Vec3, f64)> + '_ {
        self.deck_flow.air.iter().map(|f| (f.position(f.age), f.v))
    }

    // Тот же переход на граф, что при предельном крене или переполнении.
    // Досаживаем оставшиеся порции и гасим их относительный импульс.
    pub(super) fn stop_floor(&mut self, dt: f64) {
        let floor = std::mem::take(&mut self.deck_flow);
        for f in &floor.air {
            self.compartments[floor.tiles[f.target].owner].water += f.v;
            if self.current_feedback {
                let (p, l) = f.momentum();
                self.current_load.0 += p * (self.rho / dt);
                self.current_load.1 += l * (self.rho / dt);
            }
        }
        self.deck_flow.stopped = true;
        self.invalidate_surface_keys();
    }
}
