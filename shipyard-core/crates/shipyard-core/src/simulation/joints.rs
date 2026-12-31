//! От удара защищает только металл в пятне контакта.
use crate::{
    flooding::{FloodingNetwork, ImpactEvent, ImpactMaterials},
    geometry::Joint,
    hydrostatics::Vec3,
};

pub(super) fn nearest(net: &FloodingNetwork, [x, y, z]: [f64; 3]) -> Option<usize> {
    let distance = |c: &crate::flooding::Compartment| {
        let dx = x - x.clamp(c.x_start, c.x_start + c.length);
        let dy = ((y - c.y_center).abs() - c.breadth * 0.5).max(0.);
        let dz = z - z.clamp(c.base_z, c.base_z + c.height);
        dx * dx + dy * dy + dz * dz
    };
    net.compartments
        .iter()
        .enumerate()
        .min_by(|(_, a), (_, b)| distance(a).total_cmp(&distance(b)))
        .map(|(i, _)| i)
}

fn over_strap(p: Vec3, j: &Joint) -> bool {
    j.faces.iter().any(|tri| {
        let [a, b, c] = tri.map(Vec3::from);
        let n = (b - a).cross(&(c - a)).normalize();
        (p - a).dot(&n).abs() <= j.thickness + 0.02
            && [(a, b), (b, c), (c, a)]
                .into_iter()
                .all(|(x, y)| (y - x).cross(&(p - x)).dot(&n) >= -1e-8)
    })
}

/// Радиус зоны совместной работы крепежа — пять диаметров стержня.
/// Энергия расходуется на сдвиг крепежа, затем на пробой толщины в точке удара.
pub(super) fn shield(
    joints: &mut [Joint],
    event: &mut ImpactEvent,
    materials: &mut ImpactMaterials,
) -> bool {
    let e = event.normal_energy();
    if e <= 0. {
        return false;
    }
    let p = event.position;
    let mut best = None;
    let mut distance = f64::INFINITY;
    let mut contact = false;
    for (i, j) in joints.iter().enumerate() {
        let r = 5. * j.diameter;
        let mut count = 0;
        let mut nearest = f64::INFINITY;
        for pin in &j.pins {
            let d = (p - Vec3::from(pin[0])).norm();
            if d <= r {
                count += 1;
            }
            nearest = nearest.min(d);
        }
        let belt = over_strap(p, j);
        if count == 0 && !belt {
            continue;
        }
        // После срыва защита исчезает, но удар по тому же месту не
        // должен «перепрыгнуть» в другой трюм из-за выбора только по X.
        contact = true;
        if j.failed_at.is_some() || j.impact_at.is_some_and(|t| t <= event.timestamp_s) {
            continue;
        }
        if nearest < distance {
            best = Some((i, count, belt));
            distance = nearest;
        }
    }
    let Some((i, count, belt)) = best else {
        return contact;
    };
    let j = &mut joints[i];
    let work = (j.pin_n * count as f64).min(j.limit_n) * j.diameter * 0.25;
    // Базовый пакет тот же, что при попадании рядом. Толщина самого
    // листа уже ограничивает смятие стержня в расчёте pin_n.
    if belt {
        materials.hull_thickness_m += j.thickness;
    }
    event.mass_kg *= (1. - work / e).max(0.);
    // При срезе всей группы связь в пролёте прекращается. Отверстие
    // создаст штатный расчёт пробития, второй дыры от среза здесь нет.
    if e >= j.limit_n * j.diameter * 0.25 && count > 0 {
        j.impact_at = Some(event.timestamp_s);
    }
    true
}
