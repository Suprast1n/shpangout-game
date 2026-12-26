//! Поперечный бимс под настилом и две бортовые кницы.
//! В чертеже храним выбор опоры. Ломаная в плоскости YZ общая для массы и вида.
use super::{Binding, Block, Hull, Route, Stock, GRID};
use crate::{CoreError, Result};
use serde::Serialize;
use std::collections::BTreeMap;

type Point = [f64; 2];

#[derive(Debug, Serialize)]
pub struct DeckBeam {
    /// Для стрингера — ось в XY, для бимса — верхняя полка в YZ.
    pub horizontal: bool,
    pub top: Vec<Point>,
    pub knees: Vec<[Point; 3]>,
    pub thickness: f64,
    pub length: f64,
    pub mass: f64,
    pub center: [f64; 3],
    pub inertia: [f64; 3],
}

impl Hull {
    pub(super) fn has_arch(&self) -> bool {
        self.bindings.iter().any(|b| {
            matches!(
                b,
                Binding::Arch { .. }
                    | Binding::Rail {
                        route: Route::Half { .. },
                        ..
                    }
            )
        })
    }

    /// Привязка относится к конкретному настилу и полосе по X.
    pub(super) fn arch_seats(&self) -> BTreeMap<usize, Vec<[f64; 2]>> {
        let mut seats = BTreeMap::<usize, Vec<[f64; 2]>>::new();
        if !self.has_arch() {
            return seats;
        }
        let by_id: BTreeMap<_, _> = self
            .workbench
            .iter()
            .flat_map(|w| &w.blocks)
            .map(|p| (p.id, p))
            .collect();
        for link in &self.bindings {
            if let Binding::Arch { id, deck, .. }
            | Binding::Rail {
                id,
                route: Route::Half { deck, .. },
            } = link
            {
                if let Some(b) = by_id.get(id) {
                    seats
                        .entry(*deck)
                        .or_default()
                        .push([f64::from(b.at[0]) * GRID, f64::from(b.end()[0]) * GRID]);
                }
            }
        }
        seats
    }

    pub(super) fn crown_ribs(&self, lines: &mut Vec<[[f64; 3]; 2]>) {
        let seats = self.arch_seats();
        if seats.is_empty() {
            return;
        }
        for (i, seat) in seats {
            let Some(d) = self.decks.get(i) else { continue };
            let mut out = Vec::with_capacity(lines.len());
            for [a, b] in lines.drain(..) {
                let x = a[0];
                if x < d.x[0]
                    || x > d.x[1]
                    || (a[2] - b[2]).abs() > 1e-8
                    || (a[2] - d.edge_height(x)).abs() > 1e-7
                {
                    out.push([a, b]);
                    continue;
                }
                // Штатную перемычку в полосе бимса заменяет сам профиль.
                if seat.iter().any(|[lo, hi]| x >= lo - 1e-8 && x <= hi + 1e-8) {
                    continue;
                }
                let Some(span) = d.span(Some(self), x) else {
                    out.push([a, b]);
                    continue;
                };
                let n = if d.camber > 0. { 16 } else { 1 };
                // У люка оба остатка перемычки заканчиваются на кромках выреза.
                let mut segment = |lo: f64, hi: f64| {
                    let mut last = [x, lo, d.height_with_span(x, lo, span)];
                    for j in 1..=n {
                        let y = lo + (hi - lo) * f64::from(j) / f64::from(n);
                        let end = [x, y, d.height_with_span(x, y, span)];
                        out.push([last, end]);
                        last = end;
                    }
                };
                let (mut lo, hi) = (a[1].min(b[1]), a[1].max(b[1]));
                let mut holes: Vec<_> = d
                    .openings()
                    .filter(|h| x >= h.x[0] && x <= h.x[1])
                    .collect();
                if holes.is_empty() {
                    segment(a[1], b[1]);
                    continue;
                }
                // Порядок обхода перемычки должен совпасть с соседним участком рамы.
                let mut pieces = Vec::new();
                holes.sort_by(|a, b| a.y[0].total_cmp(&b.y[0]));
                for h in holes {
                    if lo < h.y[0] && lo < hi {
                        pieces.push((lo, hi.min(h.y[0])));
                    }
                    lo = lo.max(h.y[1]);
                }
                if lo < hi {
                    pieces.push((lo, hi));
                }
                if a[1] > b[1] {
                    for (l, r) in pieces.into_iter().rev() {
                        segment(r, l);
                    }
                } else {
                    for (l, r) in pieces {
                        segment(l, r);
                    }
                }
            }
            *lines = out;
        }
    }

    pub fn deck_beams(&self) -> Result<BTreeMap<u32, DeckBeam>> {
        let mut beams = BTreeMap::new();
        if !self.has_arch()
            && !self.bindings.iter().any(|b| {
                matches!(
                    b,
                    Binding::Rail {
                        route: Route::Bent { .. },
                        ..
                    }
                )
            })
        {
            return Ok(beams);
        }
        let blocks: BTreeMap<_, _> = self
            .workbench
            .iter()
            .flat_map(|w| &w.blocks)
            .map(|p| (p.id, p))
            .collect();
        for link in &self.bindings {
            if let Binding::Rail {
                id,
                route: Route::Bent { right },
            } = *link
            {
                let b = blocks.get(&id).ok_or(CoreError::Invalid("Нет стрингера"))?;
                beams.insert(id, self.bent_path(b, right)?);
            } else if let Binding::Arch { id, deck, knee_cm }
            | Binding::Rail {
                id,
                route: Route::Half { deck, knee_cm, .. },
            } = *link
            {
                let b = blocks.get(&id).ok_or(CoreError::Invalid("Нет бимса"))?;
                beams.insert(id, self.deck_beam(b, deck, knee_cm)?);
            }
        }
        Ok(beams)
    }

    pub(super) fn deck_beam(&self, b: &Block, deck: usize, knee_cm: u16) -> Result<DeckBeam> {
        let d = self
            .decks
            .get(deck)
            .ok_or(CoreError::Invalid("Нет опорной палубы"))?;
        let p = b
            .profile()?
            .ok_or(CoreError::Invalid("Нет профиля бимса"))?;
        let x = b.center()[0];
        let (a, c) = d
            .span(Some(self), x)
            .ok_or(CoreError::Invalid("Нет настила над бимсом"))?;
        let (lo, hi) = (f64::from(b.at[1]) * GRID, f64::from(b.end()[1]) * GRID);
        if !d.follow_hull || lo < a - 1e-6 || hi > c + 1e-6 || hi <= lo {
            return Err(CoreError::Invalid(
                "Для погиби нужен настил от борта до борта",
            ));
        }
        if d.openings().any(|h| {
            h.x[0] < x + p.width / 2. && h.x[1] > x - p.width / 2. && h.y[0] < hi && h.y[1] > lo
        }) {
            return Err(CoreError::Invalid("Бимс проходит поперёк люка"));
        }
        let half = self.bindings.iter().find_map(|link| match *link {
            Binding::Rail {
                id,
                route: Route::Half { right, .. },
            } if id == b.id => Some(right),
            _ => None,
        });
        let leg = f64::from(knee_cm) * GRID;
        if leg > 0.
            && (leg * (if half.is_some() { 1. } else { 2. }) >= hi - lo
                || leg < 0.05
                || b.material == Stock::Wood)
        {
            return Err(CoreError::Invalid(
                "Для книц нужен металлический бимс и место у обоих бортов",
            ));
        }
        let t = f64::from(b.gauge_mm) * 0.001;
        let rho = b.material.properties().density;
        let mut ys: Vec<_> = (0..=32)
            .map(|i| lo + (hi - lo) * f64::from(i) / 32.)
            .collect();
        if knee_cm > 0 {
            ys.extend([lo + leg, hi - leg]);
        }
        ys.sort_by(f64::total_cmp);
        ys.dedup_by(|a, b| (*a - *b).abs() < 1e-9);
        let top: Vec<Point> = ys
            .into_iter()
            .map(|y| [y, d.height_with_span(x, y, (a, c)) - d.thickness])
            .collect();
        let mut knees = vec![];
        if knee_cm > 0 {
            for (end, side) in [(top[0], 1.), (top[top.len() - 1], -1.)] {
                if half == Some(side > 0.) {
                    continue;
                }
                let z = end[1] - p.height - leg;
                let (l, r) = self
                    .deck_horizontal_span(x, z)
                    .ok_or(CoreError::Invalid("Уменьшите кницы по высоте борта"))?;
                let toe = [if side > 0. { l } else { r }, z];
                if (toe[0] - end[0]) * side >= leg {
                    return Err(CoreError::Invalid("Уменьшите кницы у скулы"));
                }
                for w in top.windows(2) {
                    let mid = (w[0][0] + w[1][0]) * 0.5;
                    if (mid - end[0]) * side < leg {
                        let lower = |[y, z]: Point| [y, z - p.height];
                        knees.push([toe, lower(w[0]), lower(w[1])]);
                    }
                }
            }
        }
        // Масса и центральные моменты участков. Смещение учитываем ровно один раз.
        let mut pieces = vec![];
        let mut length = 0.;
        for w in top.windows(2) {
            let [[y, z], [v, h]] = [w[0], w[1]];
            let dy = v - y;
            let dz = h - z;
            let ds = dy.hypot(dz);
            length += ds;
            let m = rho * p.area * ds;
            let mut segment = p;
            segment.length = ds;
            let mut inertia = segment.inertia(m);
            let delta = (inertia[2] - inertia[1]) * (dz / ds).powi(2);
            inertia[1] += delta;
            inertia[2] -= delta;
            pieces.push((m, (y + v) / 2., (z + h - p.height) / 2., inertia));
        }
        for tri in &knees {
            let [[y, z], [u, v], [r, s]] = *tri;
            let m = ((u - y) * (s - z) - (v - z) * (r - y)).abs() * 0.5 * t * rho;
            let cy = (y + u + r) / 3.;
            let cz = (z + v + s) / 3.;
            let variance =
                |k: usize, mean: f64| tri.iter().map(|q| (q[k] - mean).powi(2)).sum::<f64>() / 12.;
            let (xx, yy, zz) = (t * t / 12., variance(0, cy), variance(1, cz));
            pieces.push((m, cy, cz, [m * (yy + zz), m * (xx + zz), m * (xx + yy)]));
        }
        let mass = pieces.iter().map(|q| q.0).sum::<f64>();
        let cy = pieces.iter().map(|q| q.0 * q.1).sum::<f64>() / mass;
        let cz = pieces.iter().map(|q| q.0 * q.2).sum::<f64>() / mass;
        let mut inertia = [0.; 3];
        for (m, y, z, i) in pieces {
            let (yy, zz) = (m * (y - cy).powi(2), m * (z - cz).powi(2));
            inertia[0] += i[0] + yy + zz;
            inertia[1] += i[1] + zz;
            inertia[2] += i[2] + yy;
        }
        Ok(DeckBeam {
            horizontal: false,
            top,
            knees,
            thickness: t,
            length,
            mass,
            center: [x, cy, cz],
            inertia,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::{DeckHatch, Line, LinesEdit};

    fn sample(camber: f64, knee_cm: u16) -> Hull {
        let mut h = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/ladoga.json"
        ))
        .unwrap();
        h.decks[1].camber = camber;
        h.bindings.push(Binding::Arch {
            id: 17,
            deck: 1,
            knee_cm,
        });
        h.refit_bound().unwrap();
        h
    }

    #[test]
    fn level_material_mass_and_inertia_are_not_doubled() {
        let mut h = sample(0., 0);
        let q = &h.deck_beams().unwrap()[&17];
        let b = h
            .workbench
            .as_ref()
            .unwrap()
            .blocks
            .iter()
            .find(|p| p.id == 17)
            .unwrap();
        assert!((q.mass - b.mass()).abs() < 1e-8);
        let inertia = b.profile().unwrap().unwrap().inertia(b.mass());
        for (i, j) in inertia.iter().zip(q.inertia) {
            assert!((i - j).abs() < 1e-7);
        }
        let total = h.equipment_load().0;
        h.bindings.clear();
        // На X=9 м пропадает одна штатная перемычка сечением 40 × 40 мм.
        let removed = 2. * 3.5516578125 * 0.04 * 0.04 * 7850.;
        assert!((total + removed - h.equipment_load().0).abs() < 1e-7);
        let k = sample(0., 50);
        let beam = &k.deck_beams().unwrap()[&17];
        let pair = 0.5 * 0.5 * 0.006 * Stock::Steel.properties().density;
        assert!((beam.mass - q.mass - pair).abs() < 1e-8);
        assert!((k.equipment_load().0 - total - pair).abs() < 1e-7);
        assert!((k.check_member(17, 1000.).unwrap().mass_kg - beam.mass).abs() < 1e-9);
    }

    #[test]
    fn crown_follows_deck_and_rebuilds_after_reopening() {
        let h = sample(0.16, 60);
        let q = &h.deck_beams().unwrap()[&17];
        assert!(!q.knees.is_empty() && q.length > 7.08 && q.center[2] > 4.47);
        let lines = h.rib_lines();
        // Диагональ пояса разбивает перемычку между станциями на две части.
        // Внутренние концы обеих частей должны оказаться в одной точке дуги.
        for pair in lines.windows(2) {
            let (end, start) = (pair[0][1], pair[1][0]);
            if (end[0] - 8.25).abs() < 1e-8 && end[0] == start[0] && end[2] > 4.61 {
                assert!((end[1] - start[1]).abs() < 1e-8 && (end[2] - start[2]).abs() < 1e-8);
            }
        }
        assert!(!lines
            .iter()
            .any(|[a, b]| (a[0] - 9.).abs() < 1e-7 && a[2] >= 4.6 && b[2] >= 4.6));
        assert!(lines
            .iter()
            .any(|[a, _]| (a[0] - 6.).abs() < 1e-7 && a[2] > 4.75));
        for &[y, z] in &q.top {
            assert!((z + 0.009 - h.decks[1].height_on(&h, q.center[0], y)).abs() < 1e-9);
        }
        let loaded = Hull::from_json(&h.to_json().unwrap()).unwrap();
        let wide = loaded
            .with_lines(LinesEdit {
                line: Line::Breadth,
                range: [0, 16],
                handles: [[0., 12.], [0.33, 12.], [0.66, 12.], [1., 12.]],
            })
            .unwrap();
        let wider = &wide.deck_beams().unwrap()[&17];
        assert!(wider.length > q.length && wider.knees[0][0][0] < q.knees[0][0][0]);
    }

    #[test]
    fn rejects_obstructions_and_excessive_knees() {
        let mut h = sample(0.12, 45);
        h.decks[1].hatch = Some(DeckHatch {
            x: [8., 10.],
            y: [-1., 1.],
        });
        assert!(h.deck_beams().is_err());
        h.decks[1].hatch = None;
        h.bindings[0] = Binding::Arch {
            id: 17,
            deck: 1,
            knee_cm: 400,
        };
        assert!(h.refit_bound().is_err());
        h.unbind_deck(1);
        assert!(h.bindings.is_empty());
    }
}
