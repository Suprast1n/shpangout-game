//! Свободное падение в неинерциальной системе движущегося судна.
use super::super::{Tile, WALL};
use super::{Flight, FloodingNetwork, Floor, Vec3, Water};
use crate::GRAVITY;

#[derive(Clone, Copy, PartialEq, Debug)]
pub(super) struct Drop {
    pub point: Vec3,
    pub velocity: Vec3,
}

impl Floor {
    // Квадратура по площади отверстия. Парные точки дают точный первый
    // момент даже у единственной порции, выпущенной за короткий тик.
    pub(super) fn release(
        &mut self,
        i: usize,
        center: Vec3,
        size: [f64; 2],
        v: f64,
        dt: f64,
        g: f64,
    ) -> f64 {
        let Some(p) = &self.patches[i] else { return 0. };
        let pairs = (v / 0.00022).ceil().clamp(1., 48.) as usize;
        let mut count = 0;
        for _ in 0..pairs {
            self.sequence = self.sequence.wrapping_add(1);
            // Последовательность R2. Фаза не привязана к продольным
            // или поперечным срезам, порядок задаёт только решатель.
            let k = self.sequence as f64;
            let x = (k * 0.7548776662466927).fract() - 0.5;
            let y = (k * 0.5698402909980532).fract() - 0.5;
            for sign in [-1., 1.] {
                let mut lip = center + Vec3::new(x * size[0], y * size[1], 0.) * sign;
                // При попадании на пиллерс вода стекает вдоль его грани.
                let Some(target) = p.free_index(&self.tiles, lip) else {
                    continue;
                };
                let b = self.tiles[target];
                for axis in 0..2 {
                    let half = 0.5 * b.size[axis];
                    lip[axis] = lip[axis].clamp(b.center[axis] - half, b.center[axis] + half);
                }
                if b.center.z + self.depth(target) >= lip.z - 1e-7 {
                    continue;
                }
                self.air.push(Flight {
                    target,
                    axis: 1,
                    lip,
                    v: v / (2 * pairs) as f64,
                    speed: 0.,
                    g,
                    age: 0.,
                    duration: dt,
                    skin: 0.,
                    hatch: true,
                    drop: Some(Drop {
                        point: lip,
                        velocity: Vec3::zeros(),
                    }),
                });
                count += 1;
            }
        }
        self.wet |= count > 0;
        v * (count as f64 / (2 * pairs) as f64)
    }
}

impl Flight {
    pub(super) fn fly(
        &mut self,
        dt: f64,
        net: &FloodingNetwork,
        tiles: &[Tile],
        water: &[Water],
        storage: &super::super::storage::Columns,
        delta: &mut [Water],
        impact: &mut f64,
        spray: &mut super::spray::Batch,
    ) -> bool {
        let rising = self.is_spray() && self.age == 0.;
        let Some(d) = &mut self.drop else {
            return true;
        };
        let force = |r, v| -GRAVITY * net.up + net.slosh.relative_acceleration(r, v);
        let old = d.point;
        let u = d.velocity;
        let a = force(old + u * (0.5 * dt), u + force(old, u) * (0.5 * dt));
        d.velocity += a * dt;
        d.point += (u + d.velocity) * (0.5 * dt);
        self.age += dt;
        // Обходим все пересечённые грани в порядке времени. При контакте
        // со стеной гасим только нормальную скорость. Порция стекает вниз.
        let mut fraction = 0.;
        let mut pinned = [false; 2];
        loop {
            let b = &tiles[self.target];
            let mut end = 1.;
            let mut face = None;
            for axis in 0..2 {
                let travel = d.point[axis] - old[axis];
                if pinned[axis] || travel.abs() < 1e-14 {
                    continue;
                }
                // Пока порция не дошла до границы, время пересечения
                // вычислять незачем. Касание в конце шага остаётся в
                // прежнем участке, как при строгом сравнении t < end.
                let sign = if travel > 0. { 1. } else { -1. };
                let edge = b.center[axis] + 0.5 * b.size[axis] * sign;
                if (d.point[axis] - edge) * sign <= 0. {
                    continue;
                }
                let t = (edge - old[axis]) / travel;
                if t < end {
                    end = t.max(fraction);
                    face = Some((axis, edge, sign));
                }
            }
            let z_at = |s: f64| old.z + (u.z + 0.5 * a.z * s * dt) * s * dt;
            let bed = b.center.z
                + super::super::storage::depth(storage, self.target, water[self.target].v, b.area);
            let leaving = rising && fraction == 0. && u.z > 0.;
            if z_at(end) <= bed || (!leaving && z_at(fraction) <= bed) {
                // На последнем шаге тормозим в точке контакта.
                let speed = if z_at(fraction) <= bed {
                    (u.z + a.z * fraction * dt).abs()
                } else {
                    (u.z * u.z + 2. * a.z * (bed - old.z)).max(0.).sqrt()
                };
                *impact += self.v * speed;
                let mut retained = self.v;
                let mut tangent = d.velocity;
                if net.impact_spray && self.hatch && speed > 1.5 && u.z + a.z * end * dt < 0. {
                    // Точное время встречи с неподвижной в подшаге плоскостью.
                    let time = if z_at(fraction) <= bed {
                        fraction * dt
                    } else {
                        (2. * (old.z - bed) / (speed - u.z)).clamp(fraction * dt, end * dt)
                    };
                    let mut contact = old + (u + a * (0.5 * time)) * time;
                    contact.z = bed;
                    tangent = u + a * time;
                    tangent.z = 0.;
                    for axis in 0..2 {
                        if pinned[axis] {
                            tangent[axis] = 0.;
                        }
                        let half = b.size[axis] * 0.5;
                        contact[axis] =
                            contact[axis].clamp(b.center[axis] - half, b.center[axis] + half);
                    }
                    let (ejected, lift) = spray.eject(
                        self.target,
                        contact,
                        tangent,
                        speed,
                        self.v,
                        bed - b.center.z,
                    );
                    retained -= ejected;
                    *impact += lift;
                }
                let w = &mut delta[self.target];
                w.v += retained;
                for axis in 0..2 {
                    w.p[axis] += retained * tangent[axis];
                }
                return false;
            }
            let Some((axis, edge, sign)) = face else {
                return true;
            };
            let next = b.near[axis + if sign < 0. { 2 } else { 0 }];
            if next == WALL || tiles[next].center.z >= z_at(end) {
                pinned[axis] = true;
                d.point[axis] = edge - sign * 1e-9;
                d.velocity[axis] = 0.;
            } else {
                self.target = next;
            }
            fraction = end;
        }
    }
}
