//! Вскрытие существующей продольной кромки, когда срезана вся колонка крепежа.
use crate::structure::{Fasteners, Slit};
use crate::{
    flooding::FloodingNetwork, geometry::Joint, hydrostatics::Vec3, materials::Material, GRAVITY,
};

fn width(d: f64, t: f64, length: f64, pa: f64) -> f64 {
    // Средний прогиб полосы единичной ширины на двух опорах при
    // равномерном давлении q: qL⁴/(120EI), I = t³/12. Остаточный зазор.
    (0.08 * d + pa * length.powi(4) / (10. * Material::STEEL.young * t.powi(3))).min(2. * d)
}

// Оставляем оба конца кромки, когда пробоина попала в середину шага.
// Удалённый участок уже участвует в расходе через круглую пробоину.
fn trim(a: Vec3, b: Vec3, net: &FloodingNetwork, skip: Option<usize>) -> Vec<(Vec3, Vec3)> {
    let l = (b - a).norm();
    if l < 1e-8 {
        return vec![];
    }
    let dir = (b - a) / l;
    let mut pieces = vec![(0., l)];
    for (k, o) in net.openings.iter().enumerate() {
        if Some(k) == skip
            || o.xy.is_none()
            || o.area <= 0.
            || o.kind != crate::flooding::OpeningKind::Breach
        {
            continue;
        }
        let delta = net.opening_center(o) - a;
        let x = dir.dot(&delta);
        let y = (delta - dir * x).norm();
        let half = if o.slit_length > 0. {
            if y > 1e-5 {
                continue;
            }
            o.slit_length * 0.5
        } else {
            (o.area / std::f64::consts::PI - y * y).max(0.).sqrt()
        };
        if half <= 0. || x + half <= 0. || x - half >= l {
            continue;
        }
        let mut next = Vec::new();
        for (lo, hi) in pieces {
            if x - half > lo + 1e-6 {
                next.push((lo, hi.min(x - half)));
            }
            if x + half < hi - 1e-6 {
                next.push((lo.max(x + half), hi));
            }
        }
        pieces = next;
    }
    pieces
        .into_iter()
        .map(|(lo, hi)| (a + dir * lo, a + dir * hi))
        .collect()
}

fn locate(net: &mut FloodingNetwork, k: usize, a: Vec3, b: Vec3) -> Slit {
    let p = (a + b) * 0.5;
    let o = &mut net.openings[k];
    o.xy = Some([p.x, p.y]);
    o.z = p.z;
    o.slit_length = (b - a).norm();
    Slit {
        a: a.into(),
        b: b.into(),
        opening: k,
    }
}

pub(super) fn release(joints: &mut [Joint], net: &mut FloodingNetwork) {
    for j in joints {
        let Some(g) = j.grips.as_mut() else { continue };
        if g.remaining == g.pins.len() {
            continue;
        }
        for col in 0..g.lips.len() {
            if g.lips[col].released || !g.released(col) {
                continue;
            }
            let edge = &mut g.lips[col];
            edge.released = true;
            for (a, b) in trim(edge.a.into(), edge.b.into(), net, None) {
                let p = (a + b) * 0.5;
                if let Some(cell) = super::joints::nearest(net, p.into()) {
                    let length = (b - a).norm();
                    let area = length * width(j.diameter, g.edge_t, length, 0.);
                    let k = net.breach(cell, area, p.z);
                    net.openings[k].name =
                        format!("Кромка обшивки · шп. {} · x={:.2}", j.key / 11, p.x);
                    let tangent = (b - a) / length;
                    let normal = Vec3::from(j.pins[col][1]);
                    // Убираем продольную составляющую нормали на косом листе.
                    let outward = (normal - tangent * normal.dot(&tangent))
                        .try_normalize(1e-8)
                        .unwrap_or(normal);
                    net.openings[k].slit_frame = Some(Box::new([outward, tangent]));
                    edge.parts.push(locate(net, k, a, b));
                }
            }
        }
    }
}

/// Если пробой произошёл позднее, сохраняем номера проёмов для приказов
/// живучести. Оба остатка получают тот же коэффициент пластыря.
pub(super) fn retrim(joints: &mut [Joint], net: &mut FloodingNetwork) {
    for g in joints.iter_mut().filter_map(|j| j.grips.as_mut()) {
        for edge in g.lips.iter_mut().filter(|e| !e.parts.is_empty()) {
            for part in std::mem::take(&mut edge.parts) {
                let k = part.opening;
                let pieces = trim(part.a.into(), part.b.into(), net, Some(k));
                if pieces.is_empty() {
                    net.openings[k].area = 0.;
                    net.openings[k].slit_length = 0.;
                    net.openings[k].slit_frame = None;
                    continue;
                }
                for (n, (a, b)) in pieces.into_iter().enumerate() {
                    let id = if n == 0 {
                        k
                    } else {
                        net.add_opening(net.openings[k].clone())
                    };
                    edge.parts.push(locate(net, id, a, b));
                }
            }
        }
    }
}

fn support(g: &mut Fasteners, col: usize, reaction: f64) {
    let live = (0..g.rows)
        .filter(|r| !g.pins[*r * g.columns + col].cut)
        .count();
    if live > 0 {
        for r in 0..g.rows {
            let p = &mut g.pins[r * g.columns + col];
            if !p.cut {
                p.peel_n += reaction / live as f64;
            }
        }
    }
}

/// После выборки волны, до обычного шага расхода. Пластырь уменьшает
/// проходное сечение у решателя, а геометрия разрыва остаётся в металле.
pub(super) fn pressure(joints: &mut [Joint], net: &mut FloodingNetwork) {
    for j in joints {
        let Some(g) = j.grips.as_mut() else { continue };
        if g.lips.is_empty() || g.remaining == g.pins.len() {
            continue;
        }
        for p in &mut g.pins {
            p.peel_n = 0.;
        }
        let mut i = 0;
        while i < g.lips.len() {
            if !g.released(i) {
                i += 1;
                continue;
            }
            let start = i;
            while i < g.lips.len() && g.released(i) {
                i += 1;
            }
            let span = (Vec3::from(g.lips[i - 1].b) - Vec3::from(g.lips[start].a)).norm();
            let mut reaction = [0.; 2];
            for part in g.lips[start..i].iter().flat_map(|edge| &edge.parts) {
                let k = part.opening;
                let o = &net.openings[k];
                let [(a, pa), (b, pb)] = net.opening_heads(o);
                let pressure = net.rho * GRAVITY * (a + pa - b - pb).abs();
                let fraction = if span > 1e-8 {
                    ((net.opening_center(o) - Vec3::from(g.lips[start].a)).norm() / span).min(1.)
                } else {
                    0.5
                };
                let load = pressure * o.slit_length * j.width;
                reaction[0] += load * (1. - fraction);
                reaction[1] += load * fraction;
                net.openings[k].area = o.slit_length * width(j.diameter, g.edge_t, span, pressure);
            }
            if start > 0 {
                support(g, start - 1, reaction[0]);
            }
            if i < g.columns {
                support(g, i, reaction[1]);
            }
        }
    }
}

// Проекция полосы стыка на живые колонки. Нагрузка от свободной
// кромки уже передана опорам в pressure(), второй раз её не добавляем.
pub(super) fn lock_load(joints: &mut [Joint], net: &FloodingNetwork) {
    for j in joints {
        let Some(g) = j.grips.as_mut() else { continue };
        if g.lips.is_empty() || g.remaining == g.pins.len() {
            for pin in &mut g.pins {
                pin.peel_n = 0.;
            }
        }
        if g.columns == 0 || j.width <= 0. {
            continue;
        }
        let [a, b] = j.ends.map(Vec3::from);
        let step = (b - a) / g.columns as f64;
        for i in 0..g.columns {
            if g.released(i) {
                continue;
            }
            let p = a + step * (i as f64 + 0.5);
            let load = net.lock_at(p) * step.norm() * j.width;
            support(g, i, load);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::Compartment;

    #[test]
    fn puncture_in_the_middle_leaves_two_shorter_lips() {
        let mut net = FloodingNetwork::new(1.);
        net.add_compartment(Compartment::new("Трюм", 4., 2., 0., 2.));
        let a = Vec3::new(0., 1., 0.5);
        let b = Vec3::new(0.24, 1., 0.5);
        let slot = net.breach(0, 0.24 * 0.0016, 0.5);
        locate(&mut net, slot, a, b);
        assert!(trim(a, b, &net, None).is_empty());
        let hole = net.breach(0, std::f64::consts::PI * 0.04 * 0.04, 0.5);
        net.openings[hole].xy = Some([0.12, 1.]);
        let parts = trim(a, b, &net, Some(slot));
        assert_eq!(parts.len(), 2);
        for (start, end) in parts {
            assert!(((end - start).norm() - 0.08).abs() < 1e-10);
        }
    }
}
