//! Exposed decks above a lofted hull. Build extra control volumes only over
//! actual horizontal panels. Neither the hydrostatic envelope nor the deck
//! dimensions are inferred from the height of the wheelhouse.
use super::{Compartment, DoorSeal, FloodingNetwork, Opening, OpeningKind as Kind, Port};
use crate::geometry::{Block, Component, Hull, Stock, Tool, Workbench, GRID};
use crate::{CoreError, Result};
use std::collections::{BTreeMap, BTreeSet};

type Point = [f64; 2];
const EPS: f64 = 1e-7;
fn covers(b: &Block, p: Point) -> bool {
    (0..2).all(|k| p[k] >= f64::from(b.at[k]) * GRID && p[k] < f64::from(b.end()[k]) * GRID)
}
fn deck(b: &Block) -> bool {
    b.kind.is_solid()
        && b.size[2] <= 30
        && b.size[0].min(b.size[1]) >= b.size[2]
        && b.size[0].max(b.size[1]) >= 60
}
struct Wall {
    a: Point,
    b: Point,
    aperture: Option<Opening>,
    best: Option<(f64, Port, Port)>,
}
impl Wall {
    // Crossing of the wall with the segment joining neighbouring cell centres.
    fn cuts(&self, p: Point, q: Point, k: usize) -> bool {
        let j = 1 - k;
        let delta = self.b[j] - self.a[j];
        if delta.abs() < EPS {
            return false;
        }
        let t = (p[j] - self.a[j]) / delta;
        let x = self.a[k] + t * (self.b[k] - self.a[k]);
        (-EPS..=1. + EPS).contains(&t) && x >= p[k].min(q[k]) - EPS && x <= p[k].max(q[k]) + EPS
    }
    fn block(&mut self, xy: Point, a: Port, b: Port) {
        if let Some(p) = self.aperture.as_ref().and_then(|o| o.xy) {
            let distance = (xy[0] - p[0]).hypot(xy[1] - p[1]);
            if self.best.map_or(true, |old| distance < old.0) {
                self.best = Some((distance, a, b));
            }
        }
    }
}

fn leaf(kind: Kind, xy: Point, width: f64, bottom: f64, h: f64) -> Opening {
    let mut o = Opening::new(
        match kind {
            Kind::Window => "Окно рубки",
            Kind::Door => "Дверь рубки",
            _ => "Проём рубки",
        },
        Port::Sea,
        Port::Sea,
        width * h,
        bottom + 0.5 * h,
        kind,
    );
    o.span = h;
    o.xy = Some(xy);
    o.open = kind == Kind::Passage;
    if kind == Kind::Door {
        o.door_seal = Some(DoorSeal::new(
            true,
            0,
            [xy[0] - width * 0.5, xy[0] + width * 0.5, bottom, bottom + h],
        ));
    }
    if kind == Kind::Window {
        o.glazing_pa = Some([6500., 18000.]);
    }
    o
}

fn walls(w: &Workbench, level: i32, roof: i32) -> Vec<Wall> {
    let posts: BTreeMap<_, _> = w.blocks.iter().map(|b| (b.id, b)).collect();
    let mut out = vec![];
    for (index, s) in w.spans.iter().enumerate().filter(|(_, s)| !s.beam) {
        let start = posts[&s.a];
        let end = posts[&s.b];
        if start.at[2] != level {
            continue;
        }
        let [x, y, z] = start.center_at(0.);
        let [u, v, _] = end.center_at(0.);
        let aperture = s.finish.as_ref().filter(|f| f.kind != 0).map(|f| {
            let dz = f64::from(f.sill) * GRID;
            let t = dz / start.dimensions()[2];
            let a = start.center_at(t);
            let b = end.center_at(t);
            let len = (a[0] - b[0]).hypot(a[1] - b[1]);
            let xy = std::array::from_fn(|k| {
                (a[k] + b[k]) * 0.5 + (b[k] - a[k]) * f64::from(f.offset) * GRID / len
            });
            let kind = match f.kind {
                1 => Kind::Window,
                2 => Kind::Door,
                _ => Kind::Passage,
            };
            let mut o = leaf(
                kind,
                xy,
                f64::from(f.width) * GRID,
                z + dz,
                f64::from(f.height) * GRID,
            );
            o.span_index = Some(index);
            o.operable = kind == Kind::Window;
            o.name.push_str(&format!(" №{}", index + 1));
            o
        });
        out.push(Wall {
            a: [x, y],
            b: [u, v],
            aperture,
            best: None,
        });
    }
    // Panel-built houses. A window above a sill and the sill itself cut the
    // same interface. Only the window contributes an opening.
    for b in &w.blocks {
        let fitting = matches!(b.kind, Component::Door | Component::Window);
        if b.at[2] >= roof
            || b.end()[2] <= level
            || (!fitting && (!b.kind.is_solid() || deck(b) || b.at[2] != level))
        {
            continue;
        }
        let k = usize::from(b.size[1] > b.size[0]);
        let [x, y, _] = b.center();
        let mut a = [x, y];
        let mut end = a;
        a[k] = f64::from(b.at[k]) * GRID;
        end[k] = f64::from(b.end()[k]) * GRID;
        let aperture = fitting.then(|| {
            let kind = if b.kind == Component::Door {
                Kind::Door
            } else {
                Kind::Window
            };
            let mut o = leaf(
                kind,
                [x, y],
                b.dimensions()[k],
                f64::from(b.at[2]) * GRID,
                b.dimensions()[2],
            );
            o.component_id = Some(b.id);
            o.open = b.active;
            if let Some(s) = &mut o.door_seal {
                s.cabin = b.material == crate::geometry::Stock::Wood;
                s.obstruction_m = f64::from(b.door_gap_mm) * 0.001;
            }
            o
        });
        out.push(Wall {
            a,
            b: end,
            aperture,
            best: None,
        });
    }
    out
}

/// Продольная низкая сплошная панель касается края настила. Не включаем
/// проёмы рубок, высокие стены, щели внутри настила или торцы палубы.
fn solid_bulwark(block: &Block, level: i32, xy: Point, length: f64) -> bool {
    let end = block.end();
    block.kind.is_solid()
        && block.at[2] == level
        && (35..=135).contains(&block.size[2])
        && block.size[1] <= 20
        && block.size[0] >= 60
        && block.tip == [0, 0]
        && xy[1] >= f64::from(block.at[1]) * GRID - EPS
        && xy[1] <= f64::from(end[1]) * GRID + EPS
        && xy[0] - 0.5 * length >= f64::from(block.at[0]) * GRID - EPS
        && xy[0] + 0.5 * length <= f64::from(end[0]) * GRID + EPS
}

fn divisions(floors: &[&Block], walls: &[Wall], k: usize, extra: &[f64]) -> Vec<f64> {
    let mut cuts: Vec<_> = floors
        .iter()
        .flat_map(|b| [b.at[k], b.end()[k]])
        .map(|x| f64::from(x) * GRID)
        .collect();
    cuts.extend_from_slice(extra);
    let lo = cuts.iter().copied().fold(f64::INFINITY, f64::min);
    let hi = cuts.iter().copied().fold(f64::NEG_INFINITY, f64::max);
    for wall in walls {
        cuts.extend(
            [wall.a[k], wall.b[k]]
                .into_iter()
                .filter(|v| *v > lo && *v < hi),
        );
    }
    cuts.sort_by(f64::total_cmp);
    cuts.dedup_by(|a, b| (*a - *b).abs() < EPS);
    let mut grid = vec![lo];
    for pair in cuts.windows(2) {
        let width = pair[1] - pair[0];
        let n = (width / 1.5).ceil().clamp(1., 24.) as usize;
        for i in 1..=n {
            grid.push(pair[0] + width * i as f64 / n as f64);
        }
    }
    grid
}

impl FloodingNetwork {
    pub(super) fn weather_decks(&mut self, hull: &Hull) -> Result<()> {
        let w = hull.workbench.as_ref();
        let blocks = w.map_or(&[][..], |w| w.blocks.as_slice());
        // Block-built hulls already contain these volumes.
        if hull.block_hull {
            return Ok(());
        }
        let mut levels: BTreeSet<_> = blocks
            .iter()
            .filter(|b| deck(b) && f64::from(b.at[2]) * GRID + EPS >= hull.depth())
            .map(|b| b.end()[2])
            .collect();
        // Настил вровень с верхом обшивки не оставляет места над собой
        // в сетке внутренних помещений. Добавляем слой только снаружи.
        let top = hull.depth();
        let rim = (top / GRID).round() as i32;
        let panels: Vec<_> = hull
            .parts
            .iter()
            .filter(|p| p.kind == Tool::Floor && (p.a[2] - top).abs() < EPS)
            .collect();
        let upper = hull.decks.iter().find(|d| {
            d.follow_hull
                && d.camber == 0.
                && d.controls().all(|p| (p[1] - top).abs() < EPS)
                && d.x[0] <= hull.frames[0].station
                && d.x[1] >= hull.frames[hull.frames.len() - 1].station
                && d.openings().next().is_none()
        });
        let mut extra: [Vec<f64>; 2] = std::array::from_fn(|axis| {
            panels.iter().flat_map(|p| [p.a[axis], p.b[axis]]).collect()
        });
        if let Some(deck) = upper {
            extra[0].extend(deck.x);
            let half = hull.breadth() / 2.;
            extra[1].extend([-half, half]);
        }
        // Если прямо на крышке корпуса собран настил из панелей, вода
        // лежит на их верхней грани. Второй слой под ними дал бы двойной
        // приток с моря и подменил бы бортовые шпигаты сливом вниз.
        let overlay = blocks
            .iter()
            .any(|b| deck(b) && (f64::from(b.at[2]) * GRID - top).abs() < EPS);
        let has_rim = !extra[0].is_empty() && !overlay;
        if has_rim {
            levels.insert(rim);
        }
        let first = self.compartments.len();
        let original_openings = self.openings.len();
        let rim_hatches: BTreeSet<_> = self
            .openings
            .iter()
            .filter_map(|o| {
                (o.kind == Kind::Hatch && o.a == Port::Sea)
                    .then_some(o.component_id)
                    .flatten()
            })
            .collect();
        for level in levels {
            let at_rim = has_rim && level == rim;
            let floor = if at_rim { top } else { f64::from(level) * GRID };
            let mut floors: Vec<_> = blocks
                .iter()
                .filter(|b| deck(b) && b.end()[2] == level)
                .collect();
            let floor_count = floors.len();
            // Люк заменяет часть настила. Сверху это та же проходимая плоскость
            // для потока, снизу — отдельная заслонка. Изолированный люк не
            // создаёт воображаемую палубу в пустоте.
            for hatch in blocks.iter().filter(|b| {
                b.kind == Component::Hatch && b.end()[2] == level && rim_hatches.contains(&b.id)
            }) {
                if floors[..floor_count].iter().any(|b| {
                    let end = b.end();
                    let hatch_end = hatch.end();
                    (0..2).any(|k| {
                        let j = 1 - k;
                        (end[k] == hatch.at[k] || hatch_end[k] == b.at[k])
                            && end[j].min(hatch_end[j]) > b.at[j].max(hatch.at[j])
                    })
                }) {
                    floors.push(hatch);
                }
            }
            let roof = blocks
                .iter()
                .filter(|b| deck(b) && b.at[2] > level)
                .map(|b| b.at[2])
                .min()
                .unwrap_or(level.saturating_add(300));
            let mut walls = w.map_or_else(Vec::new, |w| walls(w, level, roof));
            if at_rim {
                for part in hull.parts.iter().filter(|p| {
                    p.vertical() && p.a[2] >= floor - EPS && p.a[2] < f64::from(roof) * GRID
                }) {
                    let a = [part.a[0], part.a[1]];
                    let b = [part.b[0], part.b[1]];
                    let axis = usize::from(a[0] == b[0]);
                    let aperture = if part.kind == Tool::Wall {
                        None
                    } else {
                        let xy = std::array::from_fn(|i| (a[i] + b[i]) * 0.5);
                        let kind = if part.kind == Tool::Door {
                            Kind::Door
                        } else {
                            Kind::Window
                        };
                        let mut o = leaf(
                            kind,
                            xy,
                            b[axis] - a[axis],
                            part.a[2],
                            part.b[2] - part.a[2],
                        );
                        if kind == Kind::Door {
                            o.door_seal = Some(DoorSeal::new(
                                part.material == Stock::Wood,
                                axis,
                                [a[axis], b[axis], part.a[2], part.b[2]],
                            ));
                        }
                        Some(o)
                    };
                    walls.push(Wall {
                        a,
                        b,
                        aperture,
                        best: None,
                    });
                }
            }
            let axis =
                |k: usize| divisions(&floors, &walls, k, if at_rim { &extra[k] } else { &[] });
            let (x, y) = (axis(0), axis(1));
            let start = self.compartments.len();
            if x.len().saturating_mul(y.len()) > 16384 {
                return Err(CoreError::Invalid("слишком много пересечений на палубе"));
            }
            let mut cells = BTreeMap::new();
            let bulwarks: Vec<_> = if hull.deck_scuppers {
                blocks
                    .iter()
                    .filter(|b| {
                        b.kind.is_solid() && b.at[2] == level && (35..=135).contains(&b.size[2])
                    })
                    .collect()
            } else {
                Vec::new()
            };
            for (i, u) in x.windows(2).enumerate() {
                let span = upper
                    .filter(|_| at_rim)
                    .and_then(|d| d.span(Some(hull), 0.5 * (u[0] + u[1])));
                for (j, v) in y.windows(2).enumerate() {
                    let p = [(u[0] + u[1]) * 0.5, (v[0] + v[1]) * 0.5];
                    let on_rim = at_rim
                        && (span.is_some_and(|(lo, hi)| p[1] >= lo && p[1] <= hi)
                            || panels
                                .iter()
                                .any(|part| part.covers(0, p[0]) && part.covers(1, p[1])));
                    if !on_rim && !floors.iter().any(|b| covers(b, p)) {
                        continue;
                    }
                    let h = f64::from(roof - level) * GRID;
                    let mut cell = Compartment::new(
                        format!("Палуба {floor:.2} · {}:{}", i + 1, j + 1),
                        u[1] - u[0],
                        v[1] - v[0],
                        floor,
                        h,
                    )
                    .at_x(u[0]);
                    cell.y_center = p[1];
                    cell.weather_deck = true;
                    if self.compartments.len() >= 16384 {
                        return Err(CoreError::Invalid("слишком много ячеек палубы"));
                    }
                    let id = self.add_compartment(cell);
                    cells.insert([i, j], id);
                }
            }
            for (&ij, &id) in &cells {
                let cell = &self.compartments[id];
                let p = [cell.x_start + cell.length * 0.5, cell.y_center];
                let size = [cell.length, cell.breadth];
                let h = cell.height;
                for k in 0..2 {
                    for sign in [-1, 1] {
                        let mut neighbour = ij;
                        neighbour[k] = ij[k].wrapping_add_signed(sign);
                        let mut xy = p;
                        xy[k] += sign as f64 * size[k] * 0.5;
                        let mut q = xy;
                        q[k] += sign as f64 * 0.001;
                        let a = Port::Compartment(id);
                        let mut stairs = false;
                        let b = if let Some(&next) = cells.get(&neighbour) {
                            if sign < 0 {
                                continue;
                            }
                            q[k] = self.compartments[next].center()[k];
                            Port::Compartment(next)
                        } else {
                            stairs = blocks.iter().any(|b| {
                                b.kind == Component::Stairs && b.end()[2] == level && covers(b, q)
                            });
                            // A missing patch above another deck spills down onto it.
                            let lower = (first..start).rev().find(|&n| {
                                let c = &self.compartments[n];
                                c.contains_x(q[0]) && (q[1] - c.y_center).abs() <= c.breadth * 0.5
                            });
                            lower.map_or(Port::Sea, Port::Compartment)
                        };
                        let mut blocked = false;
                        for wall in &mut walls {
                            if wall.cuts(p, q, k) {
                                wall.block(xy, a, b);
                                blocked = true;
                            }
                        }
                        if k == 1
                            && b == Port::Sea
                            && !stairs
                            && bulwarks
                                .iter()
                                .any(|wall| solid_bulwark(wall, level, xy, size[0]))
                        {
                            // Одна створка на расчётную грань. Высота 12 см,
                            // ширина до 24 см и не больше половины грани.
                            let span = 0.12;
                            let width = (0.50 * size[0]).min(0.24);
                            let mut o = Opening::new(
                                "Шпигат с обратной створкой",
                                a,
                                b,
                                width * span,
                                floor + 0.5 * span,
                                Kind::Scupper,
                            );
                            o.span = span;
                            o.xy = Some(xy);
                            self.add_opening(o);
                            continue;
                        }
                        if blocked {
                            continue;
                        }
                        let (name, kind) = if b == Port::Sea {
                            ("Кромка палубы", Kind::Gunwale)
                        } else if stairs {
                            ("Лестница", Kind::Passage)
                        } else {
                            ("Проход палубы", Kind::Passage)
                        };
                        let mut o =
                            Opening::new(name, a, b, size[1 - k] * h, floor + h * 0.5, kind);
                        o.span = h;
                        o.xy = Some(xy);
                        self.add_opening(o);
                    }
                }
            }
            // Перенаправляем существующий внешний люк на фактическую ячейку
            // над ним. Одно отверстие, один расход и одна команда игрока.
            for o in &mut self.openings[..original_openings] {
                let (Port::Sea, Port::Compartment(_)) = (o.a, o.b) else {
                    continue;
                };
                let Some(xy) = o.xy else { continue };
                if let Some(id) = o.component_id {
                    if o.kind != Kind::Hatch
                        || !floors[floor_count..]
                            .iter()
                            .any(|h| h.id == id && (f64::from(h.at[2]) * GRID - o.z).abs() <= EPS)
                    {
                        continue;
                    }
                } else if !at_rim
                    || o.span != 0.
                    || (o.z - top).abs() > EPS
                    || !matches!(o.kind, Kind::Hatch | Kind::Vent | Kind::Passage)
                {
                    continue;
                }
                let index = |cuts: &[f64], p: f64| cuts.partition_point(|v| *v <= p).checked_sub(1);
                if let (Some(i), Some(j)) = (index(&x, xy[0]), index(&y, xy[1])) {
                    if let Some(&c) = cells.get(&[i, j]) {
                        o.a = Port::Compartment(c);
                        // Вход измеряется на верхней поверхности крышки.
                        o.z = floor;
                    }
                }
            }
            for wall in walls {
                if let (Some(mut o), Some((_, a, b))) = (wall.aperture, wall.best) {
                    o.a = a;
                    o.b = b;
                    self.add_opening(o);
                }
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hydrostatics::Vec3;

    fn trial_design() -> Hull {
        Hull::from_json(include_str!(
            "../../../../../shipyard-godot/tests/fixtures/weather_deck.json"
        ))
        .unwrap()
    }

    #[test]
    fn scuppers_follow_outer_bulwarks_and_block_reverse_flow() {
        let mut hull = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/tests/fixtures/deck_scupper.json"
        ))
        .unwrap();
        let without = FloodingNetwork::from_design(&hull, 0.).unwrap();
        assert!(without.openings.iter().all(|o| o.kind != Kind::Scupper));
        hull.deck_scuppers = true;
        let mut n = FloodingNetwork::from_design(&hull, 0.).unwrap();
        let slots: Vec<_> = n
            .openings
            .iter()
            .filter(|o| o.kind == Kind::Scupper)
            .cloned()
            .collect();
        assert!(!slots.is_empty());
        assert_eq!(n.compartments.len(), without.compartments.len());
        assert!(slots.iter().all(|o| {
            let Port::Compartment(a) = o.a else {
                return false;
            };
            o.b == Port::Sea
                && n.compartments[a].weather_deck
                && !o.operable
                && (o.xy.unwrap()[1].abs() - 0.9).abs() < EPS
        }));
        let slot = slots[0].clone();
        let Port::Compartment(a) = slot.a else {
            panic!("Палубная ячейка");
        };
        // Изолируем слив, чтобы проверить перенос объёма решателем.
        n.openings.retain(|o| *o == slot);
        let area = n.compartments[a].plan_area();
        n.compartments[a].water = 0.08 * area;
        n.sample_sea(Vec3::z(), |_| 3.5);
        n.run(1., 1. / 120.);
        assert!((n.total_water() - 0.08 * area).abs() < 1e-10);
        n.sample_sea(Vec3::z(), |_| 0.);
        n.run(1., 1. / 120.);
        assert!(n.total_water() < 0.08 * area);
        assert!(n.openings[0].moved > 0.);
        assert!(n.water_triangles().iter().any(|v| v.uv[1] >= 8.));
    }

    #[test]
    fn green_water_goes_around_the_house_and_through_its_open_door() {
        use crate::geometry::Part;
        let mut hull = Hull::barge("Рубка", 10., 6., 2., 11);
        let mut add = |kind, a, b| {
            hull.parts.push(Part {
                seam_rows: 0,
                gauge_mm: None,
                kind,
                a,
                b,
                material: Stock::Steel,
            })
        };
        add(Tool::Floor, [-5., -3., 2.], [5., 3., 2.]);
        for v in [-1., 1.] {
            add(Tool::Wall, [v, -1., 2.], [v, 1., 4.]);
            add(Tool::Wall, [-1., v, 2.], [1., v, 4.]);
        }
        add(Tool::Door, [1., -0.5, 2.], [1., 0.5, 4.]);
        for open in [false, true] {
            let mut n = FloodingNetwork::from_design(&hull, 0.).unwrap();
            let door = n
                .openings
                .iter_mut()
                .find(|o| o.kind == Kind::Door)
                .unwrap();
            door.open = open;
            n.sample_sea(Vec3::z(), |p| if p.x > 4.99 { 2.6 } else { 0. });
            let mut crossed = 0.;
            for _ in 0..480 {
                n.step(1. / 120.);
                for o in &n.openings {
                    if o.a == Port::Sea {
                        crossed += o.moved / 120.;
                    }
                    if o.b == Port::Sea {
                        crossed -= o.moved / 120.;
                    }
                }
                assert!((n.total_water() - crossed).abs() < 1e-10);
            }
            let mut inside = 0.;
            let mut behind = [0.; 2];
            for c in n.compartments.iter().filter(|c| c.weather_deck) {
                let p = c.center();
                if p.x.abs() < 1. && p.y.abs() < 1. {
                    inside += c.water;
                }
                if p.x < -1. {
                    behind[usize::from(p.y > 0.)] += c.water;
                }
            }
            assert!(behind.iter().all(|v| *v > 1e-5), "{behind:?}");
            if open {
                assert!(inside > 1e-5);
            } else {
                assert_eq!(inside, 0.);
            }
        }
    }

    #[test]
    fn one_crest_uses_deck_water_not_a_direct_sea_hatch() {
        let mut closed = FloodingNetwork::from_design(&trial_design(), 1.).unwrap();
        let hatches: Vec<_> = closed
            .openings
            .iter()
            .enumerate()
            .filter(|(_, o)| o.kind == Kind::Hatch)
            .map(|(i, o)| {
                let (Port::Compartment(a), Port::Compartment(b)) = (o.a, o.b) else {
                    panic!("палубный люк не должен напрямую выходить в море");
                };
                assert!(closed.compartments[a].weather_deck);
                assert!(!closed.compartments[b].weather_deck);
                i
            })
            .collect();
        assert!(!hatches.is_empty());
        let mut open = closed.clone();
        for i in hatches {
            open.openings[i].open = true;
        }

        let sum = |net: &FloodingNetwork, deck| {
            net.compartments
                .iter()
                .filter(|c| c.weather_deck == deck)
                .map(|c| c.water)
                .sum::<f64>()
        };
        closed.step(1. / 120.);
        assert_eq!(closed.total_water(), 0.);
        // Гребень только у носовой кромки, на самом люке море ниже
        // порога. Вода должна проделать весь путь по настилу.
        for net in [&mut closed, &mut open] {
            net.sample_sea(Vec3::z(), |p| if p.x > 3.59 { 2.85 } else { 0. });
            net.run(1.4, 1. / 120.);
        }
        let wet = sum(&closed, true);
        let entered = sum(&open, false);
        assert!(wet > 0.01, "на палубе {wet}");
        assert_eq!(sum(&closed, false), 0.);
        assert!(entered > 0.01, "под люком {entered}");
        assert!(closed.water_triangles().iter().any(|v| v.uv[1] == 5.));

        closed.sample_sea(Vec3::z(), |_| 0.);
        closed.run(12., 1. / 120.);
        assert!(sum(&closed, true) < wet * 0.03);
        assert_eq!(sum(&closed, false), 0.);
    }
}
