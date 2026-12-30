//! Консервативный перенос (V, Vu, Vv). Расход общей грани вычисляем один раз.
//! Поправка за перепад отметок дна сохраняет состояние покоя при крене.
use super::{FloodingNetwork, Floor, Vec3, Water, WALL};
use crate::GRAVITY;

// Поток на сухое дно из автомодельного решения Риттера в системе грани.
fn dry(h: f64, u: [f64; 2], axis: usize, sign: f64, g: f64) -> (f64, [f64; 2]) {
    let c = (g * h).sqrt();
    let normal = sign * u[axis];
    if normal <= -2. * c {
        return (0., [0.; 2]);
    }
    let speed = if normal >= c {
        normal
    } else {
        (normal + 2. * c) / 3.
    };
    let depth = if normal >= c { h } else { speed * speed / g };
    let q = sign * speed * depth;
    let mut p = u.map(|x| x * q);
    p[axis] = depth * (speed * speed + 0.5 * g * depth);
    (q, p)
}

pub(in crate::flooding) fn flux(l: f64, r: f64, u: [f64; 2], v: [f64; 2], axis: usize, g: f64) -> (f64, [f64; 2]) {
    if r == 0. {
        return dry(l, u, axis, 1., g);
    }
    if l == 0. {
        return dry(r, v, axis, -1., g);
    }
    // HLL. При совпадении состояний получаем адвекцию и давление gh²/2.
    let a = (g * l).sqrt();
    let b = (g * r).sqrt();
    let lo = (u[axis] - a).min(v[axis] - b).min(0.);
    let hi = (u[axis] + a).max(v[axis] + b).max(0.);
    let left = l * (u[axis] - lo) * hi / (hi - lo);
    let right = r * (hi - v[axis]) * lo / (hi - lo);
    let mut p = [0, 1].map(|j| left * u[j] + right * v[j]);
    p[axis] += 0.5 * g * (hi * l * l - lo * r * r) / (hi - lo);
    (left + right, p)
}

impl Floor {
    pub(super) fn momentum(&self) -> (Vec3, Vec3) {
        let mut p = Vec3::zeros();
        let mut l = Vec3::zeros();
        for (i, (t, w)) in self.tiles.iter().zip(&self.water).enumerate() {
            if w.v <= 0. {
                continue;
            }
            let q = Vec3::new(w.p[0], w.p[1], 0.);
            p += q;
            l += super::storage::centroid(&self.storage, i, t, w.v).cross(&q);
        }
        for f in &self.air {
            let (q, r) = f.momentum();
            p += q;
            l += r;
        }
        (p, l)
    }

    fn transport(&mut self, net: &mut FloodingNetwork, dt: f64, full_dt: f64) {
        let g = GRAVITY * net.up.z;
        let mut left = dt;
        let mut delta = vec![Water::default(); self.tiles.len()];
        let mut live = Vec::with_capacity(self.tiles.len());
        // При очередном подшаге учитываем и только что намоченную область.
        let mut steps = 0;
        while left > 0. {
            steps += 1;
            // Запредельная скорость или вырожденная геометрия: сохраняем
            // перенесённый объём и возвращаемся к штатному графу.
            if steps > 64 {
                self.stopped = true;
                break;
            }
            live.clear();
            let mut step = left;
            for (i, w) in self.water.iter().enumerate() {
                if w.v <= 0. {
                    continue;
                }
                let t = &self.tiles[i];
                let u = w.speed();
                let c = if self.storage.is_empty() {
                    (g * w.v / t.area).sqrt()
                } else {
                    (g * self.depth(i)).sqrt()
                };
                let rate = (u[0].abs() + 2. * c) / t.size[0] + (u[1].abs() + 2. * c) / t.size[1];
                // В суженном столбце тот же расход быстрее меняет высоту.
                step = step.min(0.42 * self.min_ratio(i) / rate);
                live.push(i);
            }
            if live.is_empty() && self.air.is_empty() {
                break;
            }
            for &i in &live {
                let t = self.tiles[i];
                let w = self.water[i];
                let u = w.speed();
                let h = self.depth(i);
                for (dir, &j) in t.near.iter().enumerate() {
                    let axis = dir % 2;
                    let sign = if dir < 2 { 1. } else { -1. };
                    let scale = step * t.size[1 - axis];
                    if j == WALL {
                        // Непроницаемая грань. Учитываем отражение набегающего потока.
                        let un = sign * u[axis];
                        if net.floor_reflection {
                            let (impulse, star) = net.reflect(h, un, g, scale, full_dt, false);
                            delta[i].p[axis] -= sign * impulse;
                            if net.floor_strikes && impulse != 0. {
                                self.strike(net, (i, dir), h, star, impulse);
                            }
                        } else if un > 0. {
                            delta[i].p[axis] -= sign * scale * h * un * (un + (g * h).sqrt());
                        }
                        continue;
                    }
                    if dir >= 2 && self.water[j].v > 0. {
                        continue;
                    }
                    let (a, b) = if dir < 2 { (i, j) } else { (j, i) };
                    let (ta, tb) = (&self.tiles[a], &self.tiles[b]);
                    let (wa, wb) = (self.water[a], self.water[b]);
                    let mid = (ta.center + tb.center) * 0.5;
                    let gravity = GRAVITY * net.up[axis] + net.slosh.acceleration(mid)[axis];
                    // Настоящая ступень экранирует воду ниже кромки. В отличие
                    // от наклона непрерывного пола не ускоряем её сквозь порог.
                    let bed = tb.center.z - ta.center.z;
                    let dz = bed + (tb.center[axis] - ta.center[axis]) * gravity / g;
                    // При толщине меньше перепада высот ступенчатое дно
                    // экранирует часть ускорения. На непрерывном настиле
                    // оставшийся уклон действует на воду выше по склону.
                    let (ha, hb) = if dir < 2 { (h, self.depth(b)) } else { (0., h) };
                    let drop = dz.abs() - ha.max(hb);
                    if drop > 0. && bed == 0. {
                        let top = if dz > 0. { b } else { a };
                        delta[top].p[axis] -=
                            step * gravity * (drop / dz.abs()) * self.water[top].v;
                    }
                    let l = (ha - dz.max(0.)).max(0.);
                    let r = (hb + dz.min(0.)).max(0.);
                    // О подступенок ударяется только встречный нижний слой.
                    // Отходящий поток питается сверху, разгрузка как у глухой стены тормозит сток.
                    // При подпоре выше порога эту грань обслуживает поток HLL.
                    if net.floor_reflection && bed * dz > 0. {
                        if bed > 0. && l == 0. && wa.v > 0. && wa.p[axis] > 0. {
                            delta[a].p[axis] -=
                                net.reflect(ha, wa.speed()[axis], g, scale, full_dt, true).0;
                        } else if bed < 0. && r == 0. && wb.v > 0. && wb.p[axis] < 0. {
                            delta[b].p[axis] += net
                                .reflect(hb, -wb.speed()[axis], g, scale, full_dt, true)
                                .0;
                        }
                    }
                    if l + r <= 0. {
                        continue;
                    }
                    // Скорость текущего участка уже известна. У обратной
                    // грани сосед сухой, его скорость по определению нулевая.
                    let (ua, ub) = if dir < 2 { (u, wb.speed()) } else { ([0.; 2], u) };
                    let meeting = if net.floor_meeting && ua[axis] > 0. && ub[axis] < 0. {
                        super::meeting::sample(l, r, ua, ub, axis, g)
                    } else {
                        None
                    };
                    let (q, p) = if let Some((q, p, rise)) = meeting {
                        if rise > net.meeting_peak[0] {
                            net.meeting_peak = [rise, mid.x, mid.y, mid.z];
                        }
                        (q, p)
                    } else {
                        flux(l, r, ua, ub, axis, g)
                    };
                    let dv = scale * q;
                    let (from, to) = if dv > 0. { (a, b) } else { (b, a) };
                    let falling = net.falling_streams
                        && bed * dv < 0.
                        && self.launch(from, to, axis, dv.abs(), step, g);
                    if !net.falling_streams && bed.abs() > 1e-7 && dv != 0. {
                        *self.falls.entry((a, b)).or_default() += dv / full_dt;
                    }
                    // На выпуске списываем только с донора. В приёмник объём
                    // и горизонтальный импульс попадут один раз при касании.
                    let give_a = !falling || from == a;
                    let give_b = !falling || from == b;
                    if give_a {
                        delta[a].v -= dv;
                    }
                    if give_b {
                        delta[b].v += dv;
                    }
                    for k in 0..2 {
                        let hydro = if k == axis { 0.5 * g } else { 0. };
                        if give_a {
                            delta[a].p[k] -= scale * (p[k] - hydro * l * l);
                        }
                        if give_b {
                            delta[b].p[k] += scale * (p[k] - hydro * r * r);
                        }
                    }
                    if let Some((index, direction)) = t.edge[dir] {
                        if dv != 0. {
                            net.record_flow(index, dv * sign * direction, full_dt);
                        }
                    }
                }
            }
            self.drift(step, &mut delta, net);
            for (i, (w, d)) in self.water.iter_mut().zip(&mut delta).enumerate() {
                if w.v == 0. && d.v == 0. && d.p == [0.; 2] {
                    continue;
                }
                w.v = (w.v + d.v).max(0.);
                for k in 0..2 {
                    w.p[k] += d.p[k];
                }
                *d = Water::default();
                if w.v <= 1e-14 {
                    w.p = [0.; 2];
                    continue;
                }
                // Полунеявное сопротивление Маннинга, n для гладкого настила.
                let h = super::storage::depth(&self.storage, i, w.v, self.tiles[i].area);
                let u = w.speed();
                let drag = 1. + step * g * 0.011_f64.powi(2) * u[0].hypot(u[1]) / h.powf(4. / 3.);
                w.p = w.p.map(|x| x / drag);
            }
            if self.air.len() > super::MAX_TILES {
                self.stopped = true;
                break;
            }
            left -= step;
        }
    }
}

impl FloodingNetwork {
    pub(in crate::flooding) fn advance_floor(&mut self, h: f64, dt: f64) {
        if !self.deck_flow.wet {
            return;
        }
        let mut f = std::mem::take(&mut self.deck_flow);
        let before = self.current_feedback.then(|| f.momentum());
        f.impact = 0.;
        f.transport(self, h, dt);
        self.landing_n += f.impact * self.rho / dt;
        f.collect(&self.compartments);
        if let Some(before) = before {
            let after = f.momentum();
            let scale = self.rho / dt;
            self.current_load.0 += (before.0 - after.0) * scale;
            self.current_load.1 += (before.1 - after.1) * scale;
        }
        for (i, p) in f.patches.iter().enumerate() {
            let Some(p) = p else { continue };
            self.compartments[i].water = p.volume;
        }
        self.deck_flow = f;
        if self.deck_flow.stopped {
            self.stop_floor(dt);
        }
        self.refresh_surfaces();
    }
}
