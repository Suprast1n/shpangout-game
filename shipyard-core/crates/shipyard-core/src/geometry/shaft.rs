//! Шахта — совмещённые незакрываемые вырезы между заданными палубами.
//! Проход строим по высотам, порядок создания палуб значения не имеет.
use super::{HatchFrame, Hull, Part, Stock, Tool, GRID};
use crate::{CoreError::Invalid, Result};

impl Hull {
    pub fn with_shaft(&self, r: HatchFrame, through: usize, casing: bool) -> Result<Self> {
        self.validate()?;
        let level = |i: usize| {
            self.decks
                .get(i)
                .map(|d| d.edge_z[1])
                .ok_or(Invalid("Выберите обе границы шахты"))
        };
        let (a, b) = (level(r.deck)?, level(through)?);
        let (lo, hi) = (a.min(b), a.max(b));
        if casing && hi - lo < 0.05 {
            return Err(Invalid("Для выгородки укажите две разные палубы"));
        }
        let mut next = self.frame_cut(r, true)?;
        let hole = next.decks[r.deck]
            .shafts
            .last()
            .ok_or(Invalid("Нет выреза"))?
            .clone();
        let [x, u] = hole.x;
        let [y, v] = hole.y;
        for (i, d) in self.decks.iter().enumerate() {
            if i == r.deck {
                continue;
            }
            if i != through {
                if d.x[0] >= u || d.x[1] <= x {
                    continue;
                }
                let (low, high) = d
                    .controls()
                    .fold((f64::INFINITY, f64::NEG_INFINITY), |(l, h), p| {
                        (l.min(p[1]), h.max(p[1] + d.camber))
                    });
                if low > hi + 1e-8 || high < lo - 1e-8 {
                    continue;
                }
            }
            next = next.frame_cut(HatchFrame { deck: i, ..r }, true)?;
        }
        // Внутренние грани шахты должны оставаться свободными по всей высоте.
        let bottom = lo - f64::from(r.height_cm) * GRID;
        let top = hi + f64::from(r.lip_cm) * GRID;
        if self.parts.iter().any(|p| {
            p.a[2] < top + 1e-8
                && p.b[2] > bottom
                && p.a[0] < u
                && p.b[0] > x
                && p.a[1] < v
                && p.b[1] > y
        }) {
            return Err(Invalid(
                "Через шахту проходит переборка или другая деталь плана",
            ));
        }
        for p in next.workbench.iter().flat_map(|w| &w.blocks) {
            let end = p.end();
            if f64::from(p.at[2]) * GRID >= top - 1e-8 || f64::from(end[2]) * GRID <= bottom + 1e-8
            {
                continue;
            }
            if [hole.x, hole.y].iter().enumerate().all(|(k, range)| {
                (f64::from(p.at[k]) + f64::from(p.tip[k].min(0))) * GRID < range[1] - 1e-8
                    && (f64::from(end[k]) + f64::from(p.tip[k].max(0))) * GRID > range[0] + 1e-8
            }) {
                return Err(Invalid("В просвет шахты попадает деталь. Сдвиньте вырез"));
            }
        }
        if let Some(w) = &next.workbench {
            for span in w.span_boxes()? {
                if span.center[2] + span.size[2] / 2. <= bottom
                    || span.center[2] - span.size[2] / 2. >= top
                {
                    continue;
                }
                let (s, c) = span.angle.sin_cos();
                let dx = span.center[0] - (x + u) / 2.;
                let dy = span.center[1] - (y + v) / 2.;
                let [l, b, _] = span.size;
                let (length, width) = (u - x, v - y);
                // Разделяющие оси прямоугольника шахты и наклонного пролёта.
                if dx.abs() * 2. < length + c.abs() * l + s.abs() * b
                    && dy.abs() * 2. < width + s.abs() * l + c.abs() * b
                    && (dx * c + dy * s).abs() * 2. < l + c.abs() * length + s.abs() * width
                    && (dy * c - dx * s).abs() * 2. < b + s.abs() * length + c.abs() * width
                {
                    return Err(Invalid("В просвет шахты попадает пролёт надстройки"));
                }
            }
        }
        if casing {
            next.fit_walls = true;
            for (p, q, s, t) in [(x, y, x, v), (u, y, u, v), (x, y, u, y), (x, v, u, v)] {
                next.parts.push(Part {
                    seam_rows: 0,
                    gauge_mm: None,
                    kind: Tool::Wall,
                    material: Stock::Steel,
                    a: [p, q, lo],
                    b: [s, t, hi],
                });
            }
        }
        next.validate()?;
        Ok(next)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::{FloodingNetwork, Port};
    use crate::geometry::{BeamRun, Binding, Route};

    fn sample() -> (Hull, HatchFrame) {
        let mut h = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/ladoga.json"
        ))
        .unwrap();
        h.bindings.clear();
        h.parts.clear();
        let w = h.workbench.as_mut().unwrap();
        w.blocks.clear();
        w.links.clear();
        w.spans.clear();
        let deck = h.decks[0].clone();
        h.decks.clear();
        for z in [3.5, 1.4, 2.45] {
            let mut d = deck.clone();
            d.x = [-9., 9.];
            d.edge_z = [z; 3];
            h.decks.push(d);
        }
        let r = HatchFrame {
            deck: 0,
            x_cm: 0,
            y_cm: -130,
            length_cm: 300,
            breadth_cm: 120,
            width_cm: 14,
            height_cm: 24,
            lip_cm: 0,
            gauge_mm: 6,
        };
        (h, r)
    }

    #[test]
    fn three_decks_water_and_casing() {
        let (h, r) = sample();
        let k = h.with_shaft(r, 1, true).unwrap();
        assert_eq!(k.parts.len(), 4);
        assert!(k
            .decks
            .iter()
            .all(|d| d.shafts == k.decks[0].shafts && d.shafts.len() == 1));
        assert_eq!(k.bindings.len(), 12);
        let mut net = FloodingNetwork::from_design(&k, 0.8).unwrap();
        // Выгородка перекрывает боковое сообщение только между нужными палубами.
        let lateral = |n: &FloodingNetwork| {
            n.openings.iter().any(|o| {
                o.open
                    && o.span > 0.
                    && o.z > 1.4
                    && o.z < 3.5
                    && o.xy.is_some_and(|p| {
                        (p[0].abs() - 1.5).abs() < 1e-8 && p[1] > -1.9 && p[1] < -0.7
                    })
            })
        };
        assert!(!lateral(&net));
        let bare = h.with_shaft(r, 1, false).unwrap();
        assert!(lateral(&FloodingNetwork::from_design(&bare, 0.8).unwrap()));
        // Изолируем проходы от обходных путей вокруг концов частичных настилов.
        // Оставляем только вертикальные переходы, без швов боковых стен.
        net.clear_panels();
        net.openings.retain(|o| {
            o.name == "Проём"
                && o.xy
                    .is_some_and(|p| k.decks[0].shafts[0].contains(p[0], p[1]))
        });
        let index = |p| {
            if let Port::Compartment(i) = p {
                i
            } else {
                panic!("внешний порт")
            }
        };
        let mut bottom = std::collections::BTreeSet::new();
        for z in [3.5, 2.45, 1.4] {
            let mut area = 0.;
            for o in net.openings.iter().filter(|o| (o.z - z).abs() < 1e-8) {
                assert!(o.open && o.profile_hatch.is_none());
                area += o.area;
                if z == 3.5 {
                    let c = &mut net.compartments[index(o.a)];
                    c.water = c.plan_area() * 0.10;
                }
                if z == 1.4 {
                    bottom.insert(index(o.b));
                }
            }
            assert!((area - 3.6).abs() < 1e-8, "{z}: {area}");
        }
        let total = net.total_water();
        net.run(2., 1. / 120.);
        let down = bottom
            .iter()
            .map(|&i| net.compartments[i].water)
            .sum::<f64>();
        println!(
            "Шахта, 2 с: начальный объём {total:.8}, внизу {down:.8}, весь объём {:.8}",
            net.total_water()
        );
        assert!(
            down > 0. && (total - net.total_water()).abs() < 1e-8,
            "{down} / {total}"
        );
    }

    #[test]
    fn side_by_side_with_hatch_and_inner_bay() {
        let (h, r) = sample();
        let (h, _) = h
            .with_beam_run(BeamRun {
                deck: 0,
                first: 31,
                last: 41,
                stride: 1,
                width_cm: 16,
                height_cm: 24,
                gauge_mm: 6,
                knee_cm: 35,
                material: Stock::Steel,
                strong_every: 0,
                strong_height_cm: 30,
            })
            .unwrap();
        let h = h.with_hatch_frame(r).unwrap();
        let k = h
            .with_shaft(HatchFrame { y_cm: 130, ..r }, 0, false)
            .unwrap();
        let paths = k.deck_beams().unwrap();
        let mut count = 0;
        for link in &k.bindings {
            if let Binding::Rail {
                id,
                route: Route::Half { outer: Some(_), .. },
            } = *link
            {
                let b = &paths[&id];
                assert!(b.knees.is_empty() && (b.length - 1.12).abs() < 1e-7);
                count += 1;
            }
        }
        assert_eq!(count, 5);
        // Управление крышкой не должно перекрыть соседнюю открытую шахту.
        let mut net = FloodingNetwork::from_design(&k, 0.8).unwrap();
        let lid = net
            .openings
            .iter()
            .position(|o| o.profile_hatch == Some(0))
            .unwrap();
        for open in [true, false] {
            crate::simulation::Order::SetOpening { index: lid, open }
                .apply(&mut net)
                .unwrap();
            let mut areas = [0.; 2];
            for o in &net.openings {
                if o.profile_hatch == Some(0) {
                    assert_eq!(o.open, open);
                    areas[0] += o.area;
                } else if o.name == "Проём"
                    && (o.z - 3.5).abs() < 1e-8
                    && o.xy
                        .is_some_and(|p| k.decks[0].shafts[0].contains(p[0], p[1]))
                {
                    assert!(o.open && o.profile_hatch.is_none());
                    areas[1] += o.area;
                }
            }
            assert!(areas.iter().all(|&a| (a - 3.6).abs() < 1e-8), "{areas:?}");
        }
        let mut copy = Hull::from_json(&k.to_json().unwrap()).unwrap();
        copy.refit_bound().unwrap();
        assert_eq!(k, copy);
        assert!(copy.with_shaft(r, 1, false).is_err());
        assert!(copy.decks[1].shafts.is_empty());
    }
    #[test]
    fn invalid_middle_deck_keeps_original() {
        let (mut h, r) = sample();
        h.decks[2].camber = 0.1;
        assert!(h.with_shaft(r, 1, false).is_err());
        assert!(h.decks.iter().all(|d| d.shafts.is_empty()));
        assert!(h.bindings.is_empty());
    }
}
