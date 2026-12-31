//! Продольная прочность по приведённому сечению и отдельная локальная
//! проба набора. Пробная нагрузка не добавляется к весу судна.
use super::StructuralProperties;
use crate::{
    geometry::{Binding, Block, Component, Hull, Profile, Route, GRID},
    CoreError, Result,
};
use serde::Serialize;

#[derive(Debug, Serialize)]
pub struct MemberCheck {
    pub id: u32,
    pub mass_kg: f64,
    pub role: &'static str,
    pub span_m: f64,
    pub stress_mpa: f64,
    pub deflection_mm: f64,
    pub support_count: usize,
    pub utilization: f64,
    pub support_utilization: f64,
    pub axial_capacity_kn: f64,
    pub coupled: bool,
}

fn face_contact(a: &Block, b: &Block, axis: usize) -> bool {
    a.end()[axis] == b.at[axis]
        && (0..3)
            .filter(|k| *k != axis)
            .all(|k| a.at[k] < b.end()[k] && b.at[k] < a.end()[k])
}
fn seated(hull: &Hull, p: &Block) -> bool {
    hull.bindings.iter().any(|link| match link {
        Binding::Rail { id, route: Route::Prop { .. } } => *id == p.id,
        Binding::Foot { id, deck } if *id == p.id => hull.decks.get(*deck).is_some_and(|d| {
            let [x, y, _] = p.center();
            d.span(Some(hull), x).is_some_and(|(lo, hi)| y >= lo && y <= hi)
                && !d.openings().any(|h| x >= h.x[0] && x <= h.x[1] && y >= h.y[0] && y <= h.y[1])
                && (d.height_on(hull, x, y) - p.at[2] as f64 * GRID).abs() <= 0.005001
        }),
        _ => false,
    }) || (!hull.block_hull && (p.at[2] as f64 * GRID - hull.min_y()).abs() < 1e-8)
        || hull.workbench.as_ref().is_some_and(|w| {
            w.blocks
                .iter()
                .any(|b| b.kind.is_solid() && face_contact(b, p, 2))
        })
        || hull.parts.iter().any(|f| {
            f.kind == crate::geometry::Tool::Floor
                && (f.a[2] - p.at[2] as f64 * GRID).abs() < 1e-8
                && f.covers(0, p.center()[0])
                && f.covers(1, p.center()[1])
        })
}

fn capacity(b: &Block, p: &Profile) -> f64 {
    let m = b.material.properties();
    (std::f64::consts::PI.powi(2) * m.young * p.iw.min(p.ih) / p.length.powi(2))
        .min(m.yield_strength * p.area)
}

/// Приближение жёсткого крепления при контакте с корпусом или набором.
fn touches_shell(hull: &Hull, b: &Block) -> bool {
    let low = b.at.map(|v| v as f64 * GRID);
    let high = b.end().map(|v| v as f64 * GRID);
    !hull.block_hull
        && hull.frames.iter().any(|f| {
            let bounds = crate::geometry::bounds(&f.section);
            f.station >= low[0] - 1e-8
                && f.station <= high[0] + 1e-8
                && low[1] >= bounds.min.x - 1e-8
                && high[1] <= bounds.max.x + 1e-8
                && low[2] >= bounds.min.y - 1e-8
                && high[2] <= bounds.max.y + 1e-8
                && [
                    low[1] - bounds.min.x,
                    high[1] - bounds.max.x,
                    low[2] - bounds.min.y,
                    high[2] - bounds.max.y,
                ]
                .iter()
                .any(|d| d.abs() < 1e-8)
        })
}

// Передаём связь с обшивкой через набор. Две висящие в воздухе
// балки не должны усиливать корпус только потому, что касаются друг друга.
fn connected_members(hull: &Hull, blocks: &[Block]) -> std::collections::BTreeSet<u32> {
    let mut attached = std::collections::BTreeSet::new();
    let mut pending = Vec::new();
    let mut loose = Vec::new();
    // Опоры продольного набора проверены при посадке на корпус и бимсы.
    let bound: std::collections::BTreeSet<_> = hull.bindings.iter().filter_map(|link| match *link {
        Binding::Rail { id, route } if !matches!(route, Route::Prop { .. }) => Some(id),
        _ => None,
    }).collect();
    for b in blocks
        .iter()
        .filter(|b| b.kind.is_member() || b.kind.is_solid())
    {
        if bound.contains(&b.id) || (hull.block_hull && b.kind.is_solid()) || touches_shell(hull, b) {
            attached.insert(b.id);
            pending.push(b);
        } else {
            loose.push(b);
        }
    }
    while let Some(b) = pending.pop() {
        loose.retain(|&c| {
            if (0..3).any(|axis| face_contact(c, b, axis) || face_contact(b, c, axis)) {
                attached.insert(c.id);
                pending.push(c);
                false
            } else {
                true
            }
        });
    }
    attached
}

impl Hull {
    pub fn check_member(&self, id: u32, line_load_n_m: f64) -> Result<MemberCheck> {
        let missing = CoreError::Invalid("выберите балку или опору");
        let Some(w) = &self.workbench else {
            return Err(missing);
        };
        let Some(b) = w.blocks.iter().find(|b| b.id == id) else {
            return Err(missing);
        };
        let Some(mut p) = b.profile()? else {
            return Err(missing);
        };
        if !line_load_n_m.is_finite() || line_load_n_m < 0. {
            return Err(CoreError::Invalid("неверная пробная нагрузка"));
        }
        let beams = self.deck_beams()?;
        let bent = beams.get(&id).filter(|path| path.horizontal);
        if let Some(path) = bent { p.length = path.length; }
        let [axis, _, depth] = p.axes;
        let material = b.material.properties();
        let mut supports = vec![(0., 0.), (p.length, 0.)];
        if axis != 2 && bent.is_none() {
            for post in &w.blocks {
                if post.kind != Component::Pillar
                    || !face_contact(post, b, 2)
                    || !seated(self, post)
                {
                    continue;
                }
                if let Some(column) = post.profile()? {
                    if column.axes[0] == 2 {
                        let x = post.center()[axis] - b.at[axis] as f64 * GRID;
                        if x > 0. && x < p.length {
                            supports.push((x, capacity(post, &column)));
                        }
                    }
                }
            }
        }
        supports.sort_by(|a, b| a.0.total_cmp(&b.0));
        supports.dedup_by(|a, b| {
            if a.0 == b.0 {
                b.1 += a.1;
                true
            } else {
                false
            }
        });
        let span = supports
            .windows(2)
            .map(|p| p[1].0 - p[0].0)
            .fold(0., f64::max);
        let q = line_load_n_m;
        let support_utilization = supports
            .windows(3)
            .map(|p| q * (p[2].0 - p[0].0) / (2. * p[1].1))
            .fold(0., f64::max);
        let (inertia, h) = if depth == 2 || axis == 2 {
            (p.iw, p.height)
        } else {
            (p.ih, p.width)
        };
        let stress = q * span.powi(2) * h / (16. * inertia);
        let bound_role = self.bindings.iter().find_map(|link| match *link {
            Binding::Rail { id: key, route } if key == id => Some(route.name()),
            _ => None,
        });
        let role = match axis {
            _ if b.kind == Component::Keel => "Киль",
            0 if b.center()[2] < self.min_y() + (self.depth() - self.min_y()) * 0.25 => "Кильсон",
            0 if b.center()[2] > self.min_y() + (self.depth() - self.min_y()) * 0.75 => "Карлингс",
            0 if self.frames.iter().any(|f| {
                let box2 = crate::geometry::bounds(&f.section);
                let half = (box2.max.x - box2.min.x) * 0.5;
                f.station >= b.at[0] as f64 * GRID
                    && f.station <= b.end()[0] as f64 * GRID
                    && (b.center()[1] - box2.min.x - half).abs() >= 0.8 * half
            }) =>
            {
                "Бортовой стрингер"
            }
            0 => "Продольная балка",
            1 => "Бимс",
            _ if b.kind == Component::Pillar => "Пиллерс",
            _ => "Стойка рамы",
        };
        Ok(MemberCheck {
            id,
            mass_kg: beams.get(&id).map_or_else(|| b.mass(), |q| q.mass),
            role: bound_role.unwrap_or(role),
            span_m: span,
            stress_mpa: stress / 1e6,
            deflection_mm: 1000. * 5. * q * span.powi(4) / (384. * material.young * inertia),
            support_count: supports.len() - 2,
            utilization: stress / material.yield_strength,
            support_utilization,
            axial_capacity_kn: capacity(b, &p) / 1000.,
            coupled: axis == 0 && connected_members(self, &w.blocks).contains(&id),
        })
    }
}

impl StructuralProperties {
    /// Перенос нейтральной оси по Штейнеру. Площадь здесь приведена
    /// к материалу обшивки. Фактический вес вычисляется отдельно.
    pub(super) fn include(&mut self, center: [f64; 3], area: f64, ix: f64, iy: f64, half: f64) {
        let dy = center[1] - self.centroid.x;
        let dz = center[2] - self.centroid.y;
        let total = self.area + area;
        let reduced = self.area * area / total;
        self.i_about_x += ix + reduced * dz * dz;
        self.i_about_y += iy + reduced * dy * dy;
        self.centroid.x += dy * area / total;
        self.centroid.y += dz * area / total;
        if self.area == 0. {
            self.y_min = center[2] - half;
            self.y_max = center[2] + half;
        }
        self.area = total;
        self.y_min = self.y_min.min(center[2] - half);
        self.y_max = self.y_max.max(center[2] + half);
        self.z_deck = self.i_about_x / (self.y_max - self.centroid.y).max(1e-9);
        self.z_keel = self.i_about_x / (self.centroid.y - self.y_min).max(1e-9);
    }
}

/// Добавка от сухого набора. Приведение по E/E₀ влияет только на изгиб.
/// Вес распределяется по фактической длине каждой детали с сохранением
/// массы и первого момента для обоих правил квадратуры.
pub(super) fn reinforce(
    hull: &Hull,
    stations: &mut [super::BeamStation],
    rule: crate::hydrostatics::IntegrationRule,
    joints: &[crate::geometry::Joint],
) -> Result<()> {
    if hull.workbench.is_none() && joints.is_empty() {
        return Ok(());
    }
    let n = stations.len();
    let mut weights = vec![0.; n];
    for (i, pair) in stations.windows(2).enumerate() {
        let half = (pair[1].x - pair[0].x) * 0.5;
        weights[i] += half;
        weights[i + 1] += half;
    }
    if rule == crate::hydrostatics::IntegrationRule::Simpson {
        let h = (stations[n - 1].x - stations[0].x) / (n - 1) as f64;
        for (i, v) in weights.iter_mut().enumerate() {
            *v = h / 3.
                * if i == 0 || i == n - 1 {
                    1.
                } else if i % 2 == 1 {
                    4.
                } else {
                    2.
                };
        }
    }
    for joint in joints {
        let i = joint.key / 11;
        let u = (joint.center[0] - stations[i].x) / (stations[i + 1].x - stations[i].x);
        for (k, fraction) in [(i, 1. - u), (i + 1, u)] {
            stations[k].weight_per_m += joint.mass * crate::GRAVITY * fraction / weights[k];
        }
        joint.stiffen(stations);
    }
    let Some(w) = &hull.workbench else {
        return Ok(());
    };
    let distribute = |lo: f64, hi: f64, stations: &[super::BeamStation]| {
        let mut shares = vec![0.; n];
        shares[0] = (hi.min(stations[0].x) - lo).max(0.);
        shares[n - 1] = (hi - lo.max(stations[n - 1].x)).max(0.);
        for (i, pair) in stations.windows(2).enumerate() {
            let (x, y) = (pair[0].x, pair[1].x);
            let (a, c) = (lo.max(x), hi.min(y));
            if c > a {
                let t = ((a + c) * 0.5 - x) / (y - x);
                shares[i] += (c - a) * (1. - t);
                shares[i + 1] += (c - a) * t;
            }
        }
        shares
    };
    for span in w.span_boxes()? {
        let (lo, hi) = span.x_limits();
        let load = span.mass * crate::GRAVITY / (hi - lo);
        let shares = distribute(lo, hi, stations);
        for (i, s) in stations.iter_mut().enumerate() {
            s.weight_per_m += load * shares[i] / weights[i];
        }
    }
    let beams = hull.deck_beams()?;
    let attached = connected_members(hull, &w.blocks);
    for b in &w.blocks {
        let lo = GRID * b.at[0] as f64;
        let hi = GRID * b.end()[0] as f64;
        let load = beams.get(&b.id).map_or_else(|| b.mass(), |q| q.mass) * crate::GRAVITY / (hi - lo);
        let bent = beams.get(&b.id).filter(|q| q.horizontal);
        let shares = if let Some(q) = bent {
            let mut sum = vec![0.; n];
            for pair in q.top.windows(2) {
                let [[a, u], [c, v]] = [pair[0], pair[1]];
                let factor = (hi - lo) * (c - a).hypot(v - u) / ((c - a) * q.length);
                for (total, part) in sum.iter_mut().zip(distribute(a, c, stations)) {
                    *total += part * factor;
                }
            }
            sum
        } else {
            distribute(lo, hi, stations)
        };
        let [_, width, height] = b.dimensions();
        let profile = b
            .profile()?
            .filter(|p| p.axes[0] == 0 && attached.contains(&b.id));
        let material = b.material.properties();
        for (i, s) in stations.iter_mut().enumerate() {
            s.weight_per_m += load * shares[i] / weights[i];
            // Одна сторона стыка принадлежит следующей детали.
            if s.x < lo - 1e-8 || (s.x >= hi - 1e-8 && !(i == n - 1 && s.x <= hi + 1e-8)) {
                continue;
            }
            let ratio = material.young / s.material.young;
            if let Some(p) = profile {
                let (ix, iy) = if p.axes[2] == 2 {
                    (p.iw, p.ih)
                } else {
                    (p.ih, p.iw)
                };
                let mut center = b.center();
                if let Some(q) = bent {
                    let k = q
                        .top
                        .partition_point(|pt| pt[0] < s.x)
                        .clamp(1, q.top.len() - 1);
                    let [[a, u], [c, v]] = [q.top[k - 1], q.top[k]];
                    center[1] = u + (v - u) * (s.x - a) / (c - a);
                }
                s.structural
                    .include(center, ratio * p.area, ratio * ix, ratio * iy, height / 2.);
            } else if hull.block_hull && b.kind.is_solid() {
                let a = ratio * b.mass() / material.density / (hi - lo);
                s.structural.include(
                    b.center(),
                    a,
                    a * height.powi(2) / 12.,
                    a * width.powi(2) / 12.,
                    height / 2.,
                );
            }
        }
    }
    Ok(())
}
