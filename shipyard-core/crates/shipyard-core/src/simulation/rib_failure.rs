//! Локальная потеря опоры. Разрушение участка шпангоута оставляет
//! обшивку на месте. Лист рвётся только при перегрузке водой.
use super::{
    crush::{stations, steel},
    joints, ShellDamage,
};
use crate::{
    flooding::{FloodingNetwork, Opening, OpeningKind, Port},
    geometry::Hull,
    hydrostatics::Vec3,
    materials::Material,
    GRAVITY,
};

#[derive(Clone, Debug, PartialEq)]
pub struct RibBreak {
    pub point: Vec3,
    pub radius: f64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct UnsupportedPlate {
    pub point: Vec3,
    pub span: f64,
    pub tangent: Vec3,
    pub torn: bool,
    normal: Vec3,
    pub gauge: f64,
    pub damage: f64,
    pub opening: Option<usize>,
    pub pressure: f64,
    cell: usize,
}

impl UnsupportedPlate {
    /// Пластический момент на метр ширины равен σ t²/4, максимум
    /// изгибающего момента при равномерном давлении — p L²/8.
    pub fn limit_pa(&self) -> f64 {
        2. * Material::STEEL.yield_strength * (self.gauge / self.span).powi(2)
    }
}

// Ближайшая точка поверхности реального сечения, включая диагонали
// между контрольными станциями.
fn closest(h: &Hull, x: f64, at: Vec3) -> Option<Vec3> {
    let path = h.contour(x);
    let point = |i: usize| {
        let q = path[i % path.len()];
        Vec3::new(x, q.x, q.y)
    };
    (0..path.len())
        .map(|i| {
            let a = point(i);
            let edge = point(i + 1) - a;
            a + edge * ((at - a).dot(&edge) / edge.norm_squared().max(1e-16)).clamp(0., 1.)
        })
        .min_by(|a, b| (a - at).norm_squared().total_cmp(&(b - at).norm_squared()))
}

impl ShellDamage {
    pub(super) fn missing(&self, p: Vec3) -> bool {
        self.breaks
            .iter()
            .any(|b| (b.point.x - p.x).abs() < 1e-6 && (b.point - p).norm() <= b.radius)
    }

    pub(super) fn rebuild_supports(&mut self, h: &Hull, net: &FloodingNetwork) {
        let ribs = stations(h);
        let mut added = vec![];
        for d in &self.dents {
            let at = ribs.partition_point(|x| *x < d.center.x - d.radius);
            for (i, &x) in ribs.iter().enumerate().skip(at) {
                if x > d.center.x + d.radius {
                    break;
                }
                let Some(p) = closest(h, x, d.center) else {
                    continue;
                };
                // Предельный остаточный ход 15% от радиуса пятна.
                if self.missing(p)
                    || -self.displacement(p).dot(&d.outward) < 0.15 * d.radius
                    || steel(h, p, d.outward).is_none()
                {
                    continue;
                }
                let b = RibBreak {
                    point: p,
                    radius: 0.22 * d.radius,
                };
                added.push((i, p, d.outward, b.radius));
                self.breaks.push(b);
            }
        }
        for (i, p, normal, r) in added {
            // До ближайших оставшихся опор на той же стороне корпуса.
            let intact = |k: usize| closest(h, ribs[k], p).is_some_and(|q| !self.missing(q));
            let (Some(a), Some(b)) = (
                (0..i).rev().find(|&k| intact(k)),
                (i + 1..ribs.len()).find(|&k| intact(k)),
            ) else {
                continue;
            };
            let span = ribs[b] - ribs[a];
            for j in a..b {
                let x = (ribs[j] + ribs[j + 1]) * 0.5;
                let Some(q) = closest(h, x, p) else { continue };
                let Some((out, gauge)) = steel(h, q, normal) else {
                    continue;
                };
                let Some(cell) = joints::nearest(net, q.into()) else {
                    continue;
                };
                if let Some(old) = self
                    .plates
                    .iter_mut()
                    .find(|s| (s.point.x - x).abs() < 1e-6 && (s.point - q).norm() <= r)
                {
                    old.span = old.span.max(span);
                } else {
                    self.plates.push(UnsupportedPlate {
                        point: q,
                        normal: out,
                        tangent: (Vec3::x() - out * out.x)
                            .try_normalize(1e-8)
                            .unwrap_or_else(Vec3::z),
                        torn: false,
                        span,
                        gauge,
                        damage: 0.,
                        opening: None,
                        pressure: 0.,
                        cell,
                    });
                }
            }
        }
    }

    pub(super) fn load_plates(
        &mut self,
        net: &mut FloodingNetwork,
        dt: f64,
        wave: impl Fn(Vec3) -> f64,
    ) -> bool {
        let mut changed = false;
        for plate in &mut self.plates {
            if plate.opening.is_some() {
                continue;
            }
            let p = plate.point;
            // Пробный проём не добавляется в граф и не переносит воду.
            let mut probe = Opening::new(
                "",
                Port::Sea,
                Port::Compartment(plate.cell),
                0.,
                p.z,
                OpeningKind::Breach,
            );
            probe.xy = Some([p.x, p.y]);
            if net.spatial {
                probe.wave = wave(p);
            }
            let [(a, pa), (b, pb)] = net.opening_heads(&probe);
            plate.pressure = net.rho * GRAVITY * (a + pa - b - pb).abs();
            let overload = (plate.pressure / plate.limit_pa() - 1.).max(0.);
            plate.damage = (plate.damage + dt * overload / 0.5).min(1.);
            if plate.damage < 1. {
                continue;
            }
            // Уже пробитое место не открываем вторично, в том числе
            // после установки пластыря.
            if let Some(k) = net.openings.iter().position(|o| {
                o.kind == OpeningKind::Breach
                    && o.xy.is_some()
                    && (net.opening_center(o) - p).norm() <= (o.area / std::f64::consts::PI).sqrt()
            }) {
                plate.opening = Some(k);
                continue;
            }
            let length = (0.1 * plate.span).min(0.25);
            let k = net.breach(plate.cell, length * plate.gauge * 0.25, p.z);
            let o = &mut net.openings[k];
            o.xy = probe.xy;
            o.wave = probe.wave;
            o.slit_length = length;
            o.slit_frame = Some(Box::new([plate.normal, plate.tangent]));
            plate.torn = true;
            o.name = format!("Разрыв листа у шпангоута · x={:.2} м", p.x);
            plate.opening = Some(k);
            changed = true;
        }
        changed
    }

    pub(super) fn hash_supports(&self, mut mix: impl FnMut(u64)) {
        for b in &self.breaks {
            for x in b.point.iter() {
                mix(x.to_bits());
            }
            mix(b.radius.to_bits());
        }
        for p in &self.plates {
            for x in p.point.iter() {
                mix(x.to_bits());
            }
            mix(p.span.to_bits());
            mix(p.damage.to_bits());
            mix(p.opening.map_or(0, |k| k as u64 + 1));
        }
    }
}
