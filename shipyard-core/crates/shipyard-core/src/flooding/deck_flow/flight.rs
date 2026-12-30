//! Порция перелива между кромкой и соседней проступью.
//! До касания она не создаёт напора и недоступна насосам.
use super::{FloodingNetwork, Floor, Port, Vec3, Water};
mod ballistic;
mod breakup;
mod spray;
use crate::flooding::WaterVertex;
use ballistic::Drop;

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
    hatch: bool,
    drop: Option<Drop>,
}

impl Flight {
    fn position(&self, t: f64) -> Vec3 {
        if let Some(drop) = self.drop {
            return drop.point;
        }
        let mut p = self.lip;
        p[self.axis] += self.speed * t;
        p.z -= 0.5 * self.g * t * t;
        p
    }

    // У высокой кромки боковой слив со ступеней соединяется с водой
    // из люка. Для короткого перелива на следующую ступень важнее
    // точно сохранить форму тонкой плёнки непосредственно на кромке.
    fn in_plume(&self, bed: f64) -> bool {
        self.hatch || (self.drop.is_none() && self.lip.z - bed > 0.35)
    }

    fn is_spray(&self) -> bool {
        !self.hatch && self.drop.is_some()
    }

    #[inline(always)]
    pub(super) fn momentum(&self) -> (Vec3, Vec3) {
        if let Some(drop) = self.drop {
            let p = self.v * drop.velocity;
            return (p, drop.point.cross(&p));
        }
        let mut p = -Vec3::z() * (self.g * self.age * self.v);
        p[self.axis] = self.v * self.speed;
        (p, self.position(self.age).cross(&p))
    }

    pub(super) fn hash(&self, mut mix: impl FnMut(u64)) {
        if let Some(drop) = self.drop {
            for x in drop.point.iter().chain(drop.velocity.iter()) {
                mix(x.to_bits());
            }
        }
        if self.is_spray() {
            mix(0x5350524159);
        }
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
        let drop = a.center.z - b.center.z - self.depth(target);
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
            skin: self.depth(from),
            hatch: false,
            drop: None,
        });
        true
    }

    // Вода из горизонтального люка свободно падает до местного зеркала
    // либо до проступи. Доля над затопленным приёмником поступает сразу.
    pub(in crate::flooding) fn hatch_drop(
        &mut self,
        port: Port,
        center: Vec3,
        size: [f64; 2],
        v: f64,
        dt: f64,
        g: f64,
        // Время отрыва и скорость по фактически прошедшему расходу.
        inlet: Option<(f64, f64)>,
    ) -> f64 {
        let Port::Compartment(i) = port else {
            return 0.;
        };
        let Some(p) = self.patches.get(i).and_then(Option::as_ref) else {
            return 0.;
        };
        if self.ballistic {
            let start = self.air.len();
            let emitted = self.release(i, center, size, v, dt, g);
            if let Some((time, speed)) = inlet {
                breakup::disperse(&mut self.air[start..], time, speed);
            }
            return emitted;
        }
        // Только для повторов со старой дискретизацией.
        // На длинной стороне отбираем воду с шагом настила, чтобы струя
        // не перескакивала через несколько соседних проступей.
        let cross = usize::from(size[1] > size[0]);
        let mut bands = size.map(|s| (s / 1.5).ceil().clamp(1., 8.) as usize);
        bands[cross] = (size[cross] / super::SPACING).ceil().clamp(1., 16.) as usize;
        let [nx, ny] = bands;
        let count = nx * ny;
        let mut emitted = 0;
        for j in 0..count {
            let mut lip = center;
            lip.x += size[0] * ((j % nx) as f64 + 0.5) / nx as f64 - size[0] * 0.5;
            lip.y += size[1] * ((j / nx) as f64 + 0.5) / ny as f64 - size[1] * 0.5;
            let Some(target) = p.free_index(&self.tiles, lip) else {
                continue;
            };
            let b = self.tiles[target];
            if b.center.z + self.depth(target) >= lip.z - 1e-7 {
                continue;
            }
            self.air.push(Flight {
                target,
                axis: 1 - cross,
                lip,
                v: v / count as f64,
                speed: 0.,
                g,
                age: 0.,
                duration: dt,
                skin: 0.,
                hatch: true,
                drop: None,
            });
            emitted += 1;
        }
        self.wet |= emitted != 0;
        if emitted == count {
            v
        } else {
            v * (emitted as f64 / count as f64)
        }
    }

    pub(super) fn drift(&mut self, dt: f64, delta: &mut [Water], net: &FloodingNetwork) {
        // Вторичные порции попадают в общий список после текущего
        // подшага. Не даём им пройти один и тот же интервал дважды.
        let mut spray = spray::Batch::new(self.air.len());
        let mut volume = 0.;
        self.air.retain_mut(|f| {
            if f.drop.is_some() {
                let flying = f.fly(
                    dt,
                    net,
                    &self.tiles,
                    &self.water,
                    &self.storage,
                    delta,
                    &mut self.impact,
                    &mut spray,
                );
                if flying {
                    volume += f.v;
                }
                return flying;
            }
            let b = &self.tiles[f.target];
            let bottom = b.center.z
                + super::storage::depth(&self.storage, f.target, self.water[f.target].v, b.area);
            let hit = (2. * (f.lip.z - bottom).max(0.) / f.g).sqrt();
            f.age += dt;
            if f.age < hit {
                volume += f.v;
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
        self.air_prefix = (self.air.len(), volume);
        self.air.extend(spray.drops);
    }

    pub(super) fn air_volume(&self) -> f64 {
        // Продолжаем сложение в исходном порядке, чтобы повтор совпадал
        // побитно даже при частичном приземлении и новом выпуске из люка.
        let (count, volume) = self.air_prefix;
        let tail = self.air[count..].iter().map(|f| f.v);
        if count == 0 {
            // Включая знак нуля при пустой струе, как в полном обходе.
            tail.sum()
        } else {
            tail.fold(volume, |v, dv| v + dv)
        }
    }

    pub(super) fn cloud_sample(
        &self,
    ) -> impl Iterator<Item = (Vec3, f64, f64, f64, f64, usize)> + '_ {
        self.air
            .iter()
            .filter(|f| f.in_plume(self.tiles[f.target].center.z))
            .flat_map(|f| {
                let b = self.tiles[f.target];
                let bottom = b.center.z
                    + super::storage::depth(
                        &self.storage,
                        f.target,
                        self.water[f.target].v,
                        b.area,
                    );
                let cross = 1 - f.axis;
                let width = if f.hatch { 0. } else { b.size[cross] };
                let n = (width / 0.08).ceil().clamp(1., 16.) as usize;
                (0..n).map(move |i| {
                    let mut pos = f.position(f.age);
                    pos[cross] += width * ((i as f64 + 0.5) / n as f64 - 0.5);
                    (
                        pos,
                        f.v / n as f64,
                        f.age,
                        bottom,
                        f.lip.z + f.skin,
                        f.target,
                    )
                })
            })
    }

    // Короткий перелив занимает пройденный им отрезок дуги. После закрытия
    // двери хвост уже выпущенной струи остаётся виден до касания.
    pub(super) fn draw_air(&self, out: &mut Vec<WaterVertex>) {
        super::plume::draw(self, out);
        for f in &self.air {
            if f.is_spray() {
                f.draw_spray(out, &self.tiles[f.target]);
                continue;
            }
            if f.in_plume(self.tiles[f.target].center.z) {
                continue;
            }
            let cross = 1 - f.axis;
            let target = self.tiles[f.target];
            let width = target.size[cross];
            // Как и у плёнки на настиле, не рисуем численный хвост тоньше
            // 0,05 мм сплошной завесой. В балансе остаётся весь расход.
            let speed = f.speed.hypot(f.g * (f.age - 0.5 * f.duration));
            if f.v < 0.00005 * width * speed * f.duration {
                continue;
            }
            let bottom = target.center.z + self.depth(f.target);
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

    /// Объём брызг в воздухе, м³. Часть airborne_volume().
    pub fn spray_volume(&self) -> f64 {
        self.deck_flow
            .air
            .iter()
            .filter(|f| f.is_spray())
            .map(|f| f.v)
            .sum()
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
        if self.large_angles && self.inertial {
            self.turning = super::super::rollover::Turning::take_over(self, &floor);
        }
        self.deck_flow.stopped = true;
        self.invalidate_surface_keys();
    }
}

impl FloodingNetwork {
    /// Среднее перемещение порций, ещё летящих из люка, от точек отрыва.
    /// В осях корпуса, в метрах. Перелив со ступеней в выборку не входит.
    pub fn hatch_displacement(&self) -> Vec3 {
        let mut volume = 0.;
        let mut moment = Vec3::zeros();
        for f in self.deck_flow.air.iter().filter(|f| f.hatch) {
            volume += f.v;
            moment += (f.position(f.age) - f.lip) * f.v;
        }
        if volume > 0. {
            moment / volume
        } else {
            Vec3::zeros()
        }
    }
}
