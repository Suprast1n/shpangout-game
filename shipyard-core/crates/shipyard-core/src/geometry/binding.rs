//! Проектные привязки. Результат пересчёта хранится в обычных размерах
//! деталей для общего пути от редактора до расчёта масс и рейса.
use super::{Block, Component, Hull, Route, Tool};
use crate::{CoreError, Result};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub enum Binding {
    Rail { id: u32, route: Route },
    Arch { id: u32, deck: usize, knee_cm: u16 },
    Beam { id: u32, deck: Option<usize> },
    Foot { id: u32, deck: usize },
    Wall { index: usize },
}

impl Hull {
    pub fn unbind_deck(&mut self, index: usize) {
        self.bindings.retain_mut(|link| {
            let deck = match link {
                Binding::Rail {
                    route: Route::Prop { deck, .. } | Route::Rim { deck, .. } | Route::Half { deck, .. },
                    ..
                }
                | Binding::Foot { deck, .. }
                | Binding::Arch { deck, .. }
                | Binding::Beam {
                    deck: Some(deck), ..
                } => deck,
                _ => return true,
            };
            if *deck == index {
                return false;
            }
            if *deck > index {
                *deck -= 1;
            }
            true
        });
        self.prune_rails();
    }

    pub fn unbind_part(&mut self, erased: usize) {
        self.bindings.retain_mut(|link| {
            if let Binding::Wall { index } = link {
                if *index == erased {
                    return false;
                }
                if *index > erased {
                    *index -= 1;
                }
            }
            true
        });
    }

    pub fn prune_members(&mut self) {
        let ids: BTreeMap<_, _> = self
            .workbench
            .iter()
            .flat_map(|w| &w.blocks)
            .map(|p| (p.id, p.kind))
            .collect();
        self.bindings.retain(|link| match *link {
            Binding::Arch { id, .. } | Binding::Beam { id, .. } => {
                ids.get(&id) == Some(&Component::Beam)
            }
            Binding::Rail { id, route } => ids.get(&id) == Some(&route.component()),
            Binding::Foot { id, .. } => ids.get(&id) == Some(&Component::Pillar),
            Binding::Wall { .. } => true,
        });
        self.prune_rails();
    }

    pub(super) fn check_bindings(&self) -> Result<()> {
        if self.bindings.is_empty() {
            return Ok(());
        }
        if self.lofted_shell.is_none() || self.frames.len() < 2 {
            return Err(CoreError::Invalid("Для привязок нужен набор по сечениям"));
        }
        let mut members = BTreeSet::new();
        let mut walls = BTreeSet::new();
        let blocks: BTreeMap<_, _> = self
            .workbench
            .iter()
            .flat_map(|w| &w.blocks)
            .map(|p| (p.id, p))
            .collect();
        for link in &self.bindings {
            let valid = match *link {
                Binding::Rail { id, route } => {
                    members.insert(id)
                        && blocks.get(&id).is_some_and(|p| {
                            p.kind == route.component() && p.tip == [0; 2] && p.axes == route.axes()
                        })
                }
                Binding::Wall { index } => {
                    self.fit_walls
                        && walls.insert(index)
                        && self.parts.get(index).is_some_and(|p| p.kind == Tool::Wall)
                }
                Binding::Arch { id, deck, .. } => {
                    members.insert(id)
                        && deck < self.decks.len()
                        && blocks.get(&id).is_some_and(|p| {
                            p.kind == Component::Beam && p.axes.map(i8::unsigned_abs) == [2, 1, 3]
                        })
                }
                Binding::Beam { id, deck } => {
                    members.insert(id)
                        && deck.is_none_or(|i| i < self.decks.len())
                        && blocks.get(&id).is_some_and(|p| {
                            p.kind == Component::Beam && p.axes[0].unsigned_abs() == 2
                        })
                }
                Binding::Foot { id, deck } => {
                    members.insert(id)
                        && deck < self.decks.len()
                        && blocks.get(&id).is_some_and(|p| {
                            p.kind == Component::Pillar
                                && p.tip == [0; 2]
                                && p.axes[0].unsigned_abs() == 3
                        })
                }
            };
            if !valid {
                return Err(CoreError::Invalid(
                    "Проверьте привязки, ориентацию деталей и номера палуб",
                ));
            }
        }
        Ok(())
    }

    pub(super) fn fit_beam(&self, p: &mut Block, deck: Option<usize>) -> Result<()> {
        let x0 = f64::from(p.at[0]) * 0.01;
        let x1 = f64::from(p.end()[0]) * 0.01;
        if x0 < self.frames[0].station || x1 > self.frames[self.frames.len() - 1].station {
            return Err(CoreError::Invalid("Бимс выходит за пределы корпуса"));
        }
        let mut xs = vec![x0, x1, p.center()[0]];
        xs.extend(
            self.frames
                .iter()
                .map(|f| f.station)
                .filter(|x| *x > x0 && *x < x1),
        );
        if let Some(index) = deck {
            let d = &self.decks[index];
            let mut z = f64::INFINITY;
            for &x in &xs {
                if d.span(Some(self), x).is_none() {
                    return Err(CoreError::Invalid("Бимс выходит за пределы палубы"));
                }
                z = z.min(d.edge_height(x) - d.thickness);
            }
            p.at[2] = ((z * 100. + 1e-8).floor() as i32)
                .checked_sub(p.size[2])
                .filter(|&v| v >= 0)
                .ok_or(CoreError::Invalid(
                    "Под палубой не хватает высоты для бимса",
                ))?;
        }
        let mut left = f64::NEG_INFINITY;
        let mut right = f64::INFINITY;
        let z0 = f64::from(p.at[2]) * 0.01;
        let z1 = f64::from(p.end()[2]) * 0.01;
        for x in xs {
            let ring = self.contour(x);
            for z in [z0, z1]
                .into_iter()
                .chain(ring.iter().map(|q| q.y).filter(|y| *y > z0 && *y < z1))
            {
                let (l, r) = self.deck_horizontal_span(x, z).ok_or(CoreError::Invalid(
                    "Бимс не помещается между бортами на этой высоте",
                ))?;
                left = left.max(l);
                right = right.min(r);
            }
        }
        // Округление внутрь. Длина не накапливает погрешность при повторе.
        p.at[1] = (left * 100. - 1e-7).ceil() as i32;
        let end = (right * 100. + 1e-7).floor() as i32;
        p.size[1] = end
            .checked_sub(p.at[1])
            .filter(|&v| v > 0)
            .ok_or(CoreError::Invalid("Слишком узкое сечение для бимса"))?;
        Ok(())
    }

    pub(super) fn seat_post(&self, p: &mut Block, index: usize) -> Result<()> {
        let d = &self.decks[index];
        let [x, y, _] = p.center();
        let end = p.end();
        for x in [p.at[0], end[0]].map(|v| f64::from(v) * 0.01) {
            let (left, right) = d
                .span(Some(self), x)
                .ok_or(CoreError::Invalid("Пиллерс вне длины настила"))?;
            if f64::from(p.at[1]) * 0.01 < left - 1e-8 || f64::from(end[1]) * 0.01 > right + 1e-8 {
                return Err(CoreError::Invalid("Основание пиллерса выходит за борт"));
            }
        }
        if d.hatch.as_ref().is_some_and(|h| {
            h.x[0] < f64::from(end[0]) * 0.01
                && h.x[1] > f64::from(p.at[0]) * 0.01
                && h.y[0] < f64::from(end[1]) * 0.01
                && h.y[1] > f64::from(p.at[1]) * 0.01
        }) {
            return Err(CoreError::Invalid("Пиллерс попадает на люк"));
        }
        let z = (d.height_on(self, x, y) * 100.).round() as i32;
        if z < 0 || z >= end[2] - 10 {
            return Err(CoreError::Invalid("Палуба слишком высоко для пиллерса"));
        }
        p.at[2] = z;
        p.size[2] = end[2] - z;
        Ok(())
    }

    /// Применяем к черновику, который проверяется до замены проекта.
    pub fn refit_bound(&mut self) -> Result<()> {
        if self.bindings.is_empty() {
            return Ok(());
        }
        self.validate_base(true)?;
        let ids: BTreeMap<_, _> = self
            .workbench
            .iter()
            .flat_map(|w| &w.blocks)
            .enumerate()
            .map(|(i, b)| (b.id, i))
            .collect();
        for link in &self.bindings {
            match *link {
                Binding::Rail { .. } => continue,
                Binding::Wall { index } => {
                    let mut p = self.parts[index];
                    if p.a[0] == p.b[0] {
                        let ring = self.contour(p.a[0]);
                        if ring.is_empty() {
                            return Err(CoreError::Invalid("Переборка за пределами корпуса"));
                        }
                        let bounds = super::bounds(&ring);
                        p.a[1] = bounds.min.x;
                        p.b[1] = bounds.max.x;
                        p.a[2] = bounds.min.y;
                        p.b[2] = bounds.max.y;
                    } else {
                        p.a[2] = self.min_y();
                        p.b[2] = self.depth();
                    }
                    p.validate()?;
                    self.parts[index] = p;
                }
                Binding::Arch { id, .. } | Binding::Beam { id, .. } | Binding::Foot { id, .. } => {
                    let Some(&i) = ids.get(&id) else {
                        return Err(CoreError::Invalid("Нет опоры"));
                    };
                    let mut p = self
                        .workbench
                        .as_ref()
                        .ok_or(CoreError::Invalid("Нет набора"))?
                        .blocks[i]
                        .clone();
                    if let Binding::Arch { deck, .. } = *link {
                        self.fit_beam(&mut p, Some(deck))?;
                    }
                    if let Binding::Beam { deck, .. } = *link {
                        self.fit_beam(&mut p, deck)?;
                    }
                    if let Binding::Foot { deck, .. } = *link {
                        self.seat_post(&mut p, deck)?;
                    }
                    if let Some(w) = &mut self.workbench {
                        w.blocks[i] = p;
                    }
                }
            }
        }
        self.fit_rails(&ids)?;
        self.validate()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::{Line, LinesEdit};

    fn ladoga() -> Hull {
        let mut h = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/ladoga.json"
        ))
        .unwrap();
        h.bindings.push(Binding::Beam {
            id: 17,
            deck: Some(1),
        });
        h.bindings
            .extend((20..=27).map(|id| Binding::Foot { id, deck: 1 }));
        h.bindings
            .extend((0..4).map(|index| Binding::Wall { index }));
        h.refit_bound().unwrap();
        h
    }

    fn item(h: &Hull, id: u32) -> &Block {
        h.workbench
            .as_ref()
            .unwrap()
            .blocks
            .iter()
            .find(|p| p.id == id)
            .unwrap()
    }

    #[test]
    fn width_and_sheer_keep_roof_level_and_fit_structure() {
        let h = ladoga();
        let wide = h
            .with_lines(LinesEdit {
                line: Line::Breadth,
                range: [0, 16],
                handles: [[0., 12.], [0.33, 12.], [0.66, 12.], [1., 12.]],
            })
            .unwrap();
        assert!(item(&wide, 17).size[1] > item(&h, 17).size[1]);
        assert!(wide.parts[1].b[1] > h.parts[1].b[1]);
        let raised = wide
            .with_lines(LinesEdit {
                line: Line::Sheer,
                range: [0, 16],
                handles: [[0., 0.], [0.33, 0.12], [0.66, 0.24], [1., 0.36]],
            })
            .unwrap();
        assert!(item(&raised, 20).at[2] < item(&raised, 22).at[2]);
        for id in 20..=27 {
            assert_eq!(item(&raised, id).end()[2], 700);
        }
        assert!(item(&raised, 17).at[2] > item(&wide, 17).at[2]);
        let mut copy = Hull::from_json(&raised.to_json().unwrap()).unwrap();
        let old = copy.to_json().unwrap();
        copy.refit_bound().unwrap();
        assert_eq!(copy.to_json().unwrap(), old);
    }

    #[test]
    fn erase_reindexes_only_surviving_links() {
        let mut h = ladoga();
        h.unbind_deck(0);
        h.decks.remove(0);
        h.unbind_part(1);
        h.parts.remove(1);
        h.refit_bound().unwrap();
        assert_eq!(h.bindings.len(), 12);
        h.unbind_deck(0);
        h.decks.clear();
        assert_eq!(h.bindings.len(), 3);
        h.refit_bound().unwrap();
        h.bindings.push(Binding::Wall { index: 2 });
        assert!(h.refit_bound().is_err());
    }

    #[test]
    fn deckless_beam_retains_its_own_level_and_must_fit_the_hull() {
        let mut h = ladoga();
        h.bindings = vec![Binding::Beam { id: 17, deck: None }];
        let raised = h
            .with_lines(LinesEdit {
                line: Line::Sheer,
                range: [0, 16],
                handles: [[0., 0.2], [0.33, 0.2], [0.66, 0.2], [1., 0.2]],
            })
            .unwrap();
        assert_eq!(item(&raised, 17).at[2], item(&h, 17).at[2]);
        let mut p = item(&h, 17).clone();
        p.at[0] = -2401;
        assert!(h.fit_beam(&mut p, None).is_err());
    }

    #[test]
    fn foot_may_not_straddle_an_opening() {
        let mut h = ladoga();
        h.decks[1].hatch = Some(crate::geometry::DeckHatch {
            x: [4.05, 4.8],
            y: [-2.2, -1.8],
        });
        assert!(h.seat_post(&mut item(&h, 20).clone(), 1).is_err());
        assert!(h.seat_post(&mut item(&h, 21).clone(), 1).is_ok());
    }

    #[test]
    fn no_support_outside_the_deck() {
        let mut h = ladoga();
        h.decks[1].x[1] = 7.;
        assert!(h.refit_bound().is_err());
        h.bindings.clear();
        h.refit_bound().unwrap();
        assert_eq!(item(&h, 20).at[2], 460);
    }
}
