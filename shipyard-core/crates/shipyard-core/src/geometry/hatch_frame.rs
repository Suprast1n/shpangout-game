//! Вырез в существующем настиле. Одна операция сохраняет номера левых
//! половин и создаёт независимые правые полубимсы и четыре профиля обвязки.
use super::{Binding, Block, DeckHatch, Hull, Route, Stock, GRID};
use crate::{CoreError::Invalid, Result};
use serde::Deserialize;

#[derive(Clone, Copy, Debug, Deserialize)]
pub struct HatchFrame {
    pub deck: usize,
    pub x_cm: i32,
    pub y_cm: i32,
    pub length_cm: i32,
    pub breadth_cm: i32,
    pub width_cm: u16,
    pub height_cm: u16,
    pub lip_cm: u16,
    pub gauge_mm: u16,
}

impl Hull {
    pub(super) fn fit_opening(&self, p: &mut Block, route: Route) -> Result<()> {
        let (deck, slot) = match route {
            Route::Half { deck, slot, .. } | Route::Rim { deck, slot, .. } => (deck, slot),
            _ => return Err(Invalid("Нет привязки люка")),
        };
        let d = self.decks.get(deck).ok_or(Invalid("Нет палубы люка"))?;
        let h = d
            .opening(slot)
            .ok_or(Invalid("Сначала снимите обрамление люка"))?;
        let level = d.edge_height(h.x[0]);
        if d.camber.abs() > 1e-8 || d.controls().any(|q| (q[1] - level).abs() > 1e-8) {
            return Err(Invalid(
                "Для обрамления выберите плоскую палубу без седловатости",
            ));
        }
        let cm = |v: f64| (v / GRID).round() as i32;
        let [a, b] = h.x.map(cm);
        let [l, r] = h.y.map(cm);
        if h.x
            .iter()
            .chain(&h.y)
            .any(|&v| (f64::from(cm(v)) * GRID - v).abs() > 1e-7)
        {
            return Err(Invalid("Границы обрамления задаются в целых сантиметрах"));
        }
        match route {
            Route::Half {
                right,
                width_cm,
                outer,
                ..
            } => {
                self.fit_beam(p, Some(deck))?;
                let w = i32::from(width_cm);
                if w < 2 || p.at[0] >= b + w || p.end()[0] <= a - w {
                    return Err(Invalid("Полубимс потерял опору на карлингс люка"));
                }
                let mut end = p.end()[1];
                // Между двумя шахтами отрезок опирается на два карлингса.
                if let Some((other, inset)) = outer {
                    let neighbor = d.opening(other).ok_or(Invalid("Нет второй опоры бимса"))?;
                    if p.at[0] >= cm(neighbor.x[1]) + i32::from(inset)
                        || p.end()[0] <= cm(neighbor.x[0]) - i32::from(inset)
                    {
                        return Err(Invalid("Соседняя шахта больше не поддерживает бимс"));
                    }
                    if right {
                        end = cm(neighbor.y[0]) - i32::from(inset);
                    } else {
                        p.at[1] = cm(neighbor.y[1]) + i32::from(inset);
                    }
                }
                if right {
                    p.at[1] = r + w;
                    p.size[1] = end - p.at[1];
                } else {
                    p.size[1] = l - w - p.at[1];
                }
                if p.size[1] < 2 {
                    return Err(Invalid("Слишком близко к борту для полубимса"));
                }
            }
            Route::Rim { edge, lip_cm, .. } => {
                let w = p.size[usize::from(edge < 2)];
                let z = cm(level) + i32::from(lip_cm) - p.size[2];
                if !(2..=150).contains(&w) || z < 0 || f64::from(z) * GRID >= level - d.thickness {
                    return Err(Invalid("Проверьте высоту и ширину обвязки"));
                }
                let (x, y, dx, dy) = match edge {
                    0 => (a - w, l - w, b - a + 2 * w, w),
                    1 => (a - w, r, b - a + 2 * w, w),
                    2 => (a - w, l, w, r - l),
                    3 => (b, l, w, r - l),
                    _ => return Err(Invalid("Нет такой стороны люка")),
                };
                p.at = [x, y, z];
                p.size = [dx, dy, p.size[2]];
                let [low, high] = [z, p.end()[2]].map(|v| f64::from(v) * GRID);
                for x in self.samples(p) {
                    let fits = |(lo, hi): (f64, f64)| {
                        f64::from(y) * GRID >= lo - 1e-8 && f64::from(y + dy) * GRID <= hi + 1e-8
                    };
                    if !d.span(Some(self), x).is_some_and(fits)
                        || !self.deck_horizontal_span(x, low).is_some_and(fits)
                        || !self.deck_horizontal_span(x, high).is_some_and(fits)
                    {
                        return Err(Invalid("Обрамление выходит за пределы корпуса или настила"));
                    }
                    for (i, other) in self.decks.iter().enumerate() {
                        if i != deck
                            && other.span(Some(self), x).is_some()
                            && other.edge_height(x) - other.thickness < high
                            && other.edge_height(x) + other.camber > low
                        {
                            return Err(Invalid("Обрамление пересекает другую палубу"));
                        }
                    }
                }
            }
            _ => unreachable!(),
        }
        Ok(())
    }

    pub fn with_hatch_frame(&self, r: HatchFrame) -> Result<Self> {
        self.frame_cut(r, false)
    }

    pub(super) fn frame_cut(&self, r: HatchFrame, shaft: bool) -> Result<Self> {
        self.validate()?;
        if !(-100000..=100000).contains(&r.x_cm)
            || !(-100000..=100000).contains(&r.y_cm)
            || !(40..=10000).contains(&r.length_cm)
            || !(40..=10000).contains(&r.breadth_cm)
            || !(2..=150).contains(&r.width_cm)
            || !(3..=250).contains(&r.height_cm)
            || r.lip_cm > 150
            || !(1..=80).contains(&r.gauge_mm)
        {
            return Err(Invalid("Проверьте размеры проёма и обрамления"));
        }
        let mut next = self.clone();
        let deck = r.deck;
        let d = next
            .decks
            .get_mut(deck)
            .ok_or(Invalid("Выберите палубу люка"))?;
        let interval =
            |c: i32, len: i32| [c - len / 2, c - len / 2 + len].map(|v| f64::from(v) * GRID);
        let h = DeckHatch {
            x: interval(r.x_cm, r.length_cm),
            y: interval(r.y_cm, r.breadth_cm),
        };
        if !shaft
            && d.hatch.as_ref().is_some_and(|old| {
                old.x
                    .iter()
                    .chain(&old.y)
                    .zip(h.x.iter().chain(&h.y))
                    .any(|(a, b)| (a - b).abs() > 1e-7)
            })
        {
            return Err(Invalid("У палубы уже есть другой вырез"));
        }
        let slot = if shaft {
            d.shafts.push(h.clone());
            d.shafts.len()
        } else {
            d.hatch = Some(h.clone());
            0
        };
        next.validate_base(true)?;
        let w = next
            .workbench
            .as_mut()
            .ok_or(Invalid("Сначала установите бимсы"))?;
        let mut last = w.blocks.iter().map(|b| b.id).max().unwrap_or(0);
        let mut alloc = || {
            last = last
                .checked_add(1)
                .ok_or(Invalid("Закончились номера деталей"))?;
            Ok::<_, crate::CoreError>(last)
        };
        let width_cm = r.width_cm;
        let width = i32::from(width_cm);
        let start = r.x_cm - r.length_cm / 2 - width;
        let end = start + r.length_cm + 2 * width;
        let mut added = vec![];
        for link in &mut next.bindings {
            let (id, i, knee_cm, left_bound, right_bound) = match *link {
                Binding::Arch { id, deck, knee_cm } => (id, deck, knee_cm, None, None),
                Binding::Rail {
                    id,
                    route:
                        Route::Half {
                            deck,
                            knee_cm,
                            right,
                            slot,
                            width_cm,
                            outer,
                        },
                } => {
                    let edge = Some((slot, width_cm));
                    if right {
                        (id, deck, knee_cm, edge, outer)
                    } else {
                        (id, deck, knee_cm, outer, edge)
                    }
                }
                _ => continue,
            };
            if i != deck {
                continue;
            }
            let b = w
                .blocks
                .iter_mut()
                .find(|q| q.id == id)
                .ok_or(Invalid("Нет бимса"))?;
            let lo = r.y_cm - r.breadth_cm / 2 - width;
            let hi = lo + r.breadth_cm + width * 2;
            if b.at[0] >= end || b.end()[0] <= start || b.at[1] >= hi || b.end()[1] <= lo {
                continue;
            }
            if self.bindings.iter().any(|q|matches!(q,Binding::Rail{route:Route::Carling{aft,fore},..} if *aft==id||*fore==id)) {
                return Err(Invalid("Сначала снимите карлингсы с пересекаемых бимсов"));
            }
            if lo <= b.at[1] || hi >= b.end()[1] {
                return Err(Invalid("Нет места между обрамлениями или у борта"));
            }
            let half = |id, right, outer: Option<(usize, u16)>| Binding::Rail {
                id,
                route: Route::Half {
                    deck,
                    slot,
                    outer,
                    right,
                    knee_cm: if outer.is_some() { 0 } else { knee_cm },
                    width_cm,
                },
            };
            *link = half(id, false, left_bound);
            b.name = if left_bound.is_some() {
                "Бимс между шахтами"
            } else {
                "Полубимс ЛБ"
            }
            .into();
            let mut other = b.clone();
            other.id = alloc()?;
            other.name = if right_bound.is_some() {
                "Бимс между шахтами"
            } else {
                "Полубимс ПБ"
            }
            .into();
            added.push(half(other.id, true, right_bound));
            w.blocks.push(other);
        }
        next.bindings.extend(added);
        for edge in 0..4 {
            let id = alloc()?;
            let route = Route::Rim {
                slot,
                edge,
                deck,
                lip_cm: r.lip_cm,
            };
            let height = i32::from(r.height_cm + r.lip_cm);
            let block = Block {
                id,
                kind: route.component(),
                material: Stock::Steel,
                axes: route.axes(),
                tip: [0; 2],
                at: [0; 3],
                size: [width, width, height],
                name: route.name().into(),
                colors: std::array::from_fn(|_| "d49b50".into()),
                glow: [false; 6],
                gauge_mm: r.gauge_mm,
                drive: None,
                coal_pct: None,
                decor_profile: None,
                door_gap_mm: 0,
                limit: 90.,
                active: true,
            };
            w.blocks.push(block);
            next.bindings.push(Binding::Rail { id, route });
        }
        next.refit_bound()?;
        let z = next.decks[deck].edge_height(h.x[0]);
        if next.workbench.iter().flat_map(|w| &w.blocks).any(|p| {
            p.kind.is_member()
                && f64::from(p.at[2]) * GRID < z + f64::from(r.lip_cm) * GRID
                && f64::from(p.end()[2]) * GRID > z - f64::from(r.height_cm) * GRID
                && [h.x, h.y].iter().enumerate().all(|(i, range)| {
                    f64::from(p.at[i]) * GRID < range[1] - 1e-8
                        && f64::from(p.end()[i]) * GRID > range[0] + 1e-8
                })
        }) {
            return Err(Invalid("В просвете люка осталась балка или стойка"));
        }
        Ok(next)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::BeamRun;
    fn sample() -> (Hull, HatchFrame) {
        let mut h = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/ladoga.json"
        ))
        .unwrap();
        let mut d = h.decks[0].clone();
        d.x = [4., 17.];
        d.edge_z = [3.4; 3];
        d.name = "Твиндек".into();
        h.decks.push(d);
        let (h, q) = h
            .with_beam_run(BeamRun {
                deck: 2,
                first: 44,
                last: 57,
                stride: 1,
                width_cm: 16,
                height_cm: 24,
                gauge_mm: 6,
                knee_cm: 45,
                material: Stock::Steel,
                strong_every: 4,
                strong_height_cm: 36,
            })
            .unwrap();
        assert!(q.placed.len() > 8);
        (
            h,
            HatchFrame {
                deck: 2,
                x_cm: 1000,
                y_cm: 20,
                length_cm: 300,
                breadth_cm: 200,
                width_cm: 16,
                height_cm: 36,
                lip_cm: 25,
                gauge_mm: 8,
            },
        )
    }
    #[test]
    fn halves_terminate_outside_the_opening() {
        let (h, r) = sample();
        let mut k = h.with_hatch_frame(r).unwrap();
        let paths = k.deck_beams().unwrap();
        let mut halves = 0;
        for link in &k.bindings {
            if let Binding::Rail {
                id,
                route: Route::Half { right, .. },
            } = *link
            {
                let b = &paths[&id];
                assert!(!b.knees.is_empty());
                assert!(b.knees.iter().all(|tri| (tri[0][0] > 0.) == right));
                assert!(b.top.iter().all(|p| if right {
                    p[0] >= 1.36 - 1e-8
                } else {
                    p[0] <= -0.96 + 1e-8
                }));
                halves += 1;
            }
        }
        assert!(halves >= 6 && halves % 2 == 0);
        let before = k.to_json().unwrap();
        k.refit_bound().unwrap();
        assert_eq!(before, k.to_json().unwrap());
        Hull::from_json(&before).unwrap().validate().unwrap();
        assert!(k.with_hatch_frame(r).is_err());
        assert!(h.decks[2].hatch.is_none());
        k.decks[2].hatch = None;
        assert!(k.refit_bound().is_err());
    }
    #[test]
    fn bad_or_occupied_openings_are_atomic() {
        let (mut h, r) = sample();
        assert!(h.with_hatch_frame(HatchFrame { y_cm: 350, ..r }).is_err());
        h.decks[2].camber = 0.1;
        assert!(h.with_hatch_frame(r).is_err());
        h.decks[2].camber = 0.;
        let k = h.with_hatch_frame(HatchFrame { lip_cm: 0, ..r }).unwrap();
        assert!(k.with_hatch_frame(HatchFrame { x_cm: 1200, ..r }).is_err());
    }
}
