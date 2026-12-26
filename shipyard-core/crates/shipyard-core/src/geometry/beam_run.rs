//! Установка серии по реальным рамам. После применения у каждой балки
//! свой номер и обычная привязка. Параметры серии не входят в чертёж.
use super::{Binding, Block, Component, DeckBeam, Hull, Stock, Workbench, GRID};
use crate::{CoreError, Result};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, Deserialize)]
pub struct BeamRun {
    pub deck: usize,
    /// Номера рам от единицы, обе границы включены.
    pub first: usize,
    pub last: usize,
    pub stride: usize,
    pub width_cm: i32,
    pub height_cm: i32,
    pub gauge_mm: u16,
    pub knee_cm: u16,
    pub material: Stock,
    pub strong_every: usize,
    pub strong_height_cm: i32,
}

#[derive(Debug, Default, Serialize)]
pub struct RunReport {
    pub placed: Vec<Seat>,
    pub skipped: Vec<(usize, f64, String)>,
    pub mass: f64,
    pub length: f64,
    pub strong: usize,
}

#[derive(Debug, Serialize)]
pub struct Seat {
    pub frame: usize,
    pub strong: bool,
    pub height: f64,
    pub path: DeckBeam,
}

impl BeamRun {
    fn check(&self, h: &Hull, n: usize) -> Result<()> {
        if self.first == 0
            || self.first > self.last
            || self.last > n
            || self.stride == 0
            || self.stride > 2048
        {
            return Err(CoreError::Invalid("Проверьте диапазон рам и шаг серии"));
        }
        if !h.decks.get(self.deck).is_some_and(|d| d.follow_hull) {
            return Err(CoreError::Invalid("Сначала уложите настил по обводам"));
        }
        if !(2..=200).contains(&self.width_cm)
            || !(3..=400).contains(&self.height_cm)
            || (self.strong_every > 0
                && (self.strong_height_cm <= self.height_cm || self.strong_height_cm > 400))
        {
            return Err(CoreError::Invalid(
                "Проверьте размеры профиля и высоту усиленного бимса",
            ));
        }
        if self.knee_cm != 0 && (self.material == Stock::Wood || !(5..=300).contains(&self.knee_cm))
        {
            return Err(CoreError::Invalid(
                "Размер книц от 5 до 300 см, для дерева выберите 0",
            ));
        }
        if self.material != Stock::Wood
            && (!(1..=100).contains(&self.gauge_mm)
                || i32::from(self.gauge_mm) >= self.width_cm * 10
                || i32::from(self.gauge_mm) * 2 >= self.height_cm * 10)
        {
            return Err(CoreError::Invalid("Проверьте толщину стенки двутавра"));
        }
        Ok(())
    }

    fn member(&self, id: u32, x: f64, strong: bool) -> Block {
        let color = if self.material == Stock::Wood {
            "ad794c"
        } else if strong {
            "b48650"
        } else {
            "709297"
        };
        Block {
            id,
            kind: Component::Beam,
            material: self.material,
            axes: [2, -1, 3],
            tip: [0; 2],
            at: [
                (x / GRID - f64::from(self.width_cm) * 0.5).round() as i32,
                0,
                0,
            ],
            size: [
                self.width_cm,
                1,
                if strong {
                    self.strong_height_cm
                } else {
                    self.height_cm
                },
            ],
            name: if strong {
                "Усиленный бимс"
            } else {
                "Бимс"
            }
            .into(),
            colors: std::array::from_fn(|_| color.into()),
            glow: [false; 6],
            gauge_mm: self.gauge_mm,
            drive: None,
            coal_pct: None,
            decor_profile: None,
            door_gap_mm: 0,
            limit: 90.,
            active: true,
        }
    }
}

impl Hull {
    /// Формируем весь набор на копии. До последней проверки исходный проект не меняется.
    pub fn with_beam_run(&self, run: BeamRun) -> Result<(Self, RunReport)> {
        self.validate()?;
        let xs = self.rib_stations()?;
        run.check(self, xs.len())?;
        let mut next = self.clone();
        let mut report = RunReport::default();
        let mut w = next.workbench.take().unwrap_or_else(|| Workbench {
            blocks: vec![],
            links: vec![],
            spans: vec![],
            step_cm: 1,
            bounds: [
                (self.length() * 150.).ceil().max(4000.) as i32,
                (self.breadth() * 150.).ceil().max(2000.) as i32,
                (self.depth() * 200.).ceil().max(1500.) as i32,
            ],
        });
        let mut last_id = w.blocks.iter().map(|b| b.id).max().unwrap_or(0);
        for (index, frame) in (run.first..=run.last).step_by(run.stride).enumerate() {
            let x = xs[frame - 1];
            let strong = run.strong_every > 0 && (index + 1) % run.strong_every == 0;
            let id = last_id
                .checked_add(1)
                .ok_or(CoreError::Invalid("Закончились номера деталей"))?;
            let mut beam = run.member(id, x, strong);
            let height = beam.dimensions()[2];
            let fit = self
                .fit_beam(&mut beam, Some(run.deck))
                .and_then(|_| self.deck_beam(&beam, run.deck, run.knee_cm));
            let path = match fit {
                Ok(q) => q,
                Err(e) => {
                    report.skipped.push((frame, x, e.to_string()));
                    continue;
                }
            };
            // При отсутствии деталей по X достаточно общей проверки в конце.
            // Для сложных узлов действует обычная проверка стоек и пролётов.
            let occupied = w
                .blocks
                .iter()
                .any(|b| b.at[0] < beam.end()[0] && b.end()[0] > beam.at[0]);
            let verify =
                occupied || !w.spans.is_empty() || w.blocks.iter().any(|p| p.tip != [0; 2]);
            w.blocks.push(beam);
            if verify {
                if let Err(e) = w.validate() {
                    w.blocks.pop();
                    report.skipped.push((frame, x, e.to_string()));
                    continue;
                }
            }
            next.bindings.push(Binding::Arch {
                id,
                deck: run.deck,
                knee_cm: run.knee_cm,
            });
            report.mass += path.mass;
            report.length += path.length;
            report.strong += usize::from(strong);
            report.placed.push(Seat {
                frame,
                strong,
                height,
                path,
            });
            last_id = id;
        }
        if !report.placed.is_empty() {
            next.workbench = Some(w);
            next.validate()?;
        } else {
            next.workbench = self.workbench.clone();
        }
        Ok((next, report))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::DeckHatch;

    fn sample() -> (Hull, BeamRun) {
        let h = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/ladoga.json"
        ))
        .unwrap();
        (
            h,
            BeamRun {
                deck: 1,
                first: 44,
                last: 52,
                stride: 1,
                width_cm: 16,
                height_cm: 24,
                gauge_mm: 6,
                knee_cm: 45,
                material: Stock::Steel,
                strong_every: 3,
                strong_height_cm: 36,
            },
        )
    }

    #[test]
    fn keeps_pattern_through_hatch_and_existing_beam() {
        let (mut h, run) = sample();
        // Приподнимаем борт в корме. У люка настил остаётся на Z = 4,60 м.
        for p in &mut h.frames[1].section {
            if p.y > 4.59 {
                p.y = 4.85;
            }
        }
        h.decks[1].hatch = Some(DeckHatch {
            x: [7.2, 7.8],
            y: [-1., 1.],
        });
        let before = h.to_json().unwrap();
        let (next, r) = h.with_beam_run(run).unwrap();
        assert_eq!(h.to_json().unwrap(), before);
        assert_eq!(r.skipped.iter().map(|q| q.0).collect::<Vec<_>>(), [46, 48]);
        assert_eq!(r.placed.len(), 7);
        assert_eq!(
            r.placed
                .iter()
                .filter(|p| p.strong)
                .map(|p| p.frame)
                .collect::<Vec<_>>(),
            [49, 52]
        );
        assert!(!next
            .rib_lines()
            .iter()
            .any(|[a, b]| (a[0] - 7.5).abs() < 1e-8
                && a[2] > 4.59
                && b[2] > 4.59
                && a[1].min(b[1]) < 1.
                && a[1].max(b[1]) > -1.));
        let (again, repeat) = next.with_beam_run(run).unwrap();
        assert!(repeat.placed.is_empty());
        assert_eq!(again.to_json().unwrap(), next.to_json().unwrap());
        assert_eq!(
            next.workbench.as_ref().unwrap().links,
            h.workbench.as_ref().unwrap().links
        );
        assert_eq!(next.bindings.len(), 7);
    }

    #[test]
    fn invalid_ranges_and_profiles_are_rejected() {
        let (h, r) = sample();
        for bad in [
            BeamRun { first: 0, ..r },
            BeamRun { last: 90, ..r },
            BeamRun { stride: 0, ..r },
            BeamRun {
                material: Stock::Wood,
                ..r
            },
            BeamRun {
                strong_height_cm: 10,
                ..r
            },
            BeamRun {
                height_cm: 4,
                gauge_mm: 20,
                ..r
            },
        ] {
            assert!(h.with_beam_run(bad).is_err());
        }
    }

    #[test]
    fn respects_nonuniform_spacing_and_single_frame() {
        let (h, r) = sample();
        let (next, report) = h
            .with_beam_run(BeamRun {
                first: 10,
                last: 16,
                stride: 2,
                knee_cm: 0,
                material: Stock::Wood,
                ..r
            })
            .unwrap();
        assert_eq!(
            report
                .placed
                .iter()
                .map(|s| s.path.center[0])
                .collect::<Vec<_>>(),
            [-19., -18., -16.5, -15.]
        );
        assert_eq!(report.strong, 1);
        let (_, one) = next
            .with_beam_run(BeamRun {
                first: 11,
                last: 11,
                knee_cm: 0,
                ..r
            })
            .unwrap();
        assert_eq!(one.placed.len(), 1);
    }
}
