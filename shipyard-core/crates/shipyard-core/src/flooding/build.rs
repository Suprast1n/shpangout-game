//! Сборка гидравлической сети из деталей чертежа. Границы расчётных
//! ячеек сами по себе не мешают течению. Стенку создаёт только материал.
use super::{Compartment, DoorSeal, FloodingNetwork, Opening, OpeningKind as Kind, Port, Pump};
use crate::{
    geometry::{area, clip_half_plane, HalfPlane, Hull, Part, Point2D, Stock, Tool},
    CoreError, Result,
};

#[derive(Clone, Copy)]
pub(super) struct Layer {
    pub(super) bottom: f64,
    pub(super) top: f64,
    pub(super) port: Port,
    decks_here: u16,
    above_deck: u16,
}

fn cuts(lo: f64, hi: f64, values: impl Iterator<Item = f64>) -> Vec<f64> {
    let mut list = vec![lo, hi];
    list.extend(values.filter(|&x| x > lo && x < hi));
    list.sort_by(f64::total_cmp);
    list.dedup();
    list
}

// Длинная открытая полость принимает воду локально. Дополнительные
// сечения не создают стенок. Шаг расчёта не зависит от шага кисти.
// Для компактного пролёта сохраняем единую моду плескания. Три
// высоты корпуса — эвристика перехода к длинному мелкому каналу.
fn refined(cuts: Vec<f64>, depth: f64) -> Vec<f64> {
    let target = ((cuts[cuts.len() - 1] - cuts[0]) / 12.).max(2.);
    let mut out = vec![cuts[0]];
    for pair in cuts.windows(2) {
        let span = pair[1] - pair[0];
        let count = if span <= 3. * depth {
            1
        } else {
            (span / target).ceil() as usize
        };
        for i in 1..count {
            out.push(pair[0] + span * i as f64 / count as f64);
        }
        out.push(pair[1]);
    }
    out
}

// Если внешняя стенка занимает отдельный столбец, море нужно
// измерять на кромке этой стенки, а не в центре соседней ячейки.
fn rim(hull: &Hull, axis: usize, edge: f64, outer: f64, mid: f64, top: f64) -> bool {
    if edge == outer {
        return true;
    }
    if !hull.block_hull {
        return false;
    }
    hull.workbench.as_ref().is_some_and(|w| {
        w.blocks.iter().any(|b| {
            if !b.kind.is_solid() {
                return false;
            }
            let lo = b.at.map(|v| v as f64 * crate::geometry::GRID);
            let hi = b.end().map(|v| v as f64 * crate::geometry::GRID);
            hi[2] == top
                && lo[axis] == edge.min(outer)
                && hi[axis] == edge.max(outer)
                && lo[1 - axis] < mid
                && mid < hi[1 - axis]
                && b.size[2] > b.size[axis]
        })
    })
}

// Объём среза по шпангоутам. Между станциями линейно меняется
// площадь отсечённой части сечения, как при интегрировании трапециями.
fn capacity(hull: &Hull, x: &[f64], y: &[f64], z: &[f64]) -> f64 {
    let planes = [
        HalfPlane::new(Point2D::new(-1., 0.), -y[0]),
        HalfPlane::new(Point2D::new(1., 0.), y[1]),
        HalfPlane::upright(z[0]).flipped(),
        HalfPlane::upright(z[1]),
    ];
    let section = |i: usize| {
        let mut poly = hull.frames[i].section.clone();
        for p in &planes {
            poly = clip_half_plane(&poly, p);
        }
        area(&poly)
    };
    let mut volume = 0.;
    for (i, pair) in hull.frames.windows(2).enumerate() {
        let (a, b) = (pair[0].station, pair[1].station);
        let (l, r) = (a.max(x[0]), b.min(x[1]));
        if r <= l {
            continue;
        }
        let weight = ((l + r) * 0.5 - a) / (b - a);
        volume += (r - l) * (section(i) * (1. - weight) + section(i + 1) * weight);
    }
    volume
}

fn horizontal(parts: &[Part], xy: [f64; 2], z: f64) -> Option<Tool> {
    parts
        .iter()
        .rev()
        .find(|p| {
            !p.vertical()
                && p.kind != Tool::Pump
                && p.a[2] == z
                && p.covers(0, xy[0])
                && p.covers(1, xy[1])
        })
        .map(|p| p.kind)
}

impl FloodingNetwork {
    pub fn from_design(hull: &Hull, draft: f64) -> Result<Self> {
        Self::with_deck_divisions(hull, draft, Self::DECK_DIVISIONS)
    }

    /// Проба чувствительности на одном чертеже. Шаг редактора не меняется.
    pub fn with_deck_divisions(hull: &Hull, draft: f64, divisions: usize) -> Result<Self> {
        if !(1..=Self::MAX_DIVISIONS).contains(&divisions) {
            return Err(CoreError::Invalid("Для пробы настила нужно от 1 до 8 участков"));
        }
        hull.validate()?;
        hull.check_shell()?;
        let mut net = Self::new(draft);
        net.spatial = true;
        net.inertial = true;
        net.shallow_water = hull.block_hull;
        if !hull.block_hull {
            net.flow_floor = crate::simulation::HoldZones::for_hull(hull)
                .map(|h| h.floor_z)
                .or_else(|| super::deck_flow::layout::interior_level(hull));
        }
        let mut geometry = hull.parts.clone();
        if let Some(w) = &hull.workbench {
            let from_workbench = geometry.len();
            w.hydraulic_parts(&mut geometry);
            // 305 см и 3.05 м совпадают геометрически. Не теряем люк
            // на самой высоте кромки из-за округления сантиметров.
            let rim = hull.depth();
            for p in &mut geometry[from_workbench..] {
                if p.kind == Tool::Hatch && (p.a[2] - rim).abs() < 1e-8 {
                    p.a[2] = rim;
                    p.b[2] = rim;
                }
            }
        }
        let steps = super::deck_flow::levels::compile(&mut net, hull, &mut geometry);
        net.ballistic_hatch = !net.profile_steps.is_empty();
        net.impact_spray = net.ballistic_hatch;
        net.floor_reflection = net.flow_floor.is_some();
        net.floor_meeting = net.flow_floor.is_some();
        net.distributed_inertia = net.flow_floor.is_some();
        net.local_heads = net.flow_floor.is_some();
        net.large_angles = net.flow_floor.is_some();
        net.wall_contact = net.large_angles;
        net.stream_breakup = net.ballistic_hatch;
        net.falling_streams = !net.flow_levels.is_empty() || !net.profile_steps.is_empty();
        let exposed = hull.decks.iter().position(|d| {
            d.follow_hull
                && !hull.block_hull
                && d.openings().next().is_some()
                && d.x[0] <= hull.frames[0].station
                && d.x[1] >= hull.frames[hull.frames.len() - 1].station
                && hull
                    .decks
                    .iter()
                    .all(|other| other.edge_height(0.) <= d.edge_height(0.))
        });
        net.floor_posts = net.flow_floor.map(|z| super::deck_flow::layout::posts(hull, z));
        net.current_feedback = net.shallow_water || net.flow_floor.is_some();
        geometry.retain(|p| p.a[2] <= hull.depth() && p.b[2] >= hull.min_y());
        let parts = &geometry;
        let mut supports = hull.wall_layouts(parts);
        net.bracing = super::Bracing::compile(hull, parts, &mut supports)?;
        net.bracing.local = net.bracing.coupled && net.flow_floor.is_some();
        let points = hull
            .frames
            .iter()
            .flat_map(|f| f.section.iter().map(|p| p.x));
        let coords = |k: usize| {
            parts
                .iter()
                .filter(|p| p.kind != Tool::Pump)
                .flat_map(move |p| [p.a[k], p.b[k]])
        };
        let xs = cuts(
            hull.frames[0].station,
            hull.frames[hull.frames.len() - 1].station,
            coords(0).chain(hull.decks.iter().flat_map(|d| d.cuts(0))),
        );
        let ys = cuts(
            points.clone().fold(f64::INFINITY, f64::min),
            points.fold(f64::NEG_INFINITY, f64::max),
            coords(1).chain(hull.decks.iter().flat_map(|d| d.cuts(1))),
        );
        let (xs, ys) = if hull.block_hull {
            let top_span = hull.depth() - hull.min_y();
            (refined(xs, top_span), refined(ys, top_span))
        } else {
            (xs, ys)
        };
        let (nx, ny) = (xs.len() - 1, ys.len() - 1);
        let limit =
            CoreError::Invalid("слишком много пересечений на плане, совместите края деталей");
        if nx.saturating_mul(ny) > 16384 {
            return Err(limit);
        }
        let mut auto_tops = Vec::new();
        let mut columns: Vec<Vec<Layer>> = Vec::new();
        let top = hull.depth();
        for (i, x) in xs.windows(2).enumerate() {
            let mid_x = (x[0] + x[1]) / 2.;
            let deck_spans: Vec<_> = hull.decks.iter().map(|d| d.span(Some(hull), mid_x)).collect();
            for (j, y) in ys.windows(2).enumerate() {
                let xy = [(x[0] + x[1]) / 2., (y[0] + y[1]) / 2.];
                // Настил дискретизируем только для гидравлических ячеек.
                // Вид и контакт игрока используют гладкую сетку Deck::mesh.
                let mut deck_slabs = Vec::new();
                for (id, d) in hull.decks.iter().enumerate() {
                    if let Some(span) = deck_spans[id].filter(|&(lo, hi)| xy[1] >= lo && xy[1] <= hi) {
                        let top = d.height_with_span(xy[0], xy[1], span);
                        deck_slabs.push((1_u16 << id, top - d.thickness, top));
                    }
                }
                let decks_here = deck_slabs.iter().fold(0, |bits, &(d, _, _)| bits | d);
                let cover_at = |z: f64| {
                    if deck_slabs.iter().any(|&(_, a, b)| z == a || z == b) {
                        Some(Tool::Floor)
                    } else {
                        horizontal(parts, xy, z)
                    }
                };
                let levels = cuts(
                    hull.min_y(),
                    top,
                    parts
                        .iter()
                        .filter(|p| {
                            !p.vertical()
                                && p.kind != Tool::Pump
                                && p.covers(0, xy[0])
                                && p.covers(1, xy[1])
                        })
                        .map(|p| p.a[2])
                        .filter(|&z| {
                            horizontal(parts, xy, z) != Some(Tool::Stairs)
                                && horizontal(parts, xy, z) != Some(Tool::Cut)
                        })
                        .chain(deck_slabs.iter().flat_map(|&(_, a, b)| [a, b])),
                );
                let mut column: Vec<Layer> = Vec::new();
                for z in levels.windows(2) {
                    if net.compartments.len() >= 16384 {
                        return Err(limit);
                    }
                    let (l, h) = (x[1] - x[0], z[1] - z[0]);
                    let z_mid = (z[0] + z[1]) * 0.5;
                    if steps.iter().any(|s| s.contains(xy, z_mid)) {
                        continue;
                    }
                    if deck_slabs.iter().any(|&(_, a, b)| z_mid > a && z_mid < b) {
                        continue;
                    }
                    if hull.workbench.as_ref().is_some_and(|w| {
                        w.blocks.iter().any(|b| {
                            let center = [xy[0], xy[1], (z[0] + z[1]) / 2.];
                            b.kind.is_solid()
                                && (0..3).all(|k| {
                                    (center[k] - b.center()[k]).abs() < b.dimensions()[k] * 0.5
                                })
                        })
                    }) {
                        continue;
                    }
                    let v = capacity(hull, x, y, z);
                    if v <= 1e-10 {
                        continue;
                    }
                    let n = net.compartments.len() + 1;
                    let mut cell =
                        Compartment::new(format!("№{n}"), l, v / (l * h), z[0], h).at_x(x[0]);
                    cell.y_center = xy[1];
                    if hull.lofted_shell == Some(true) && cell.breadth != y[1] - y[0] {
                        cell.plan_breadth = Some(y[1] - y[0]);
                    }
                    // Над верхней непрерывной палубой вместимость определяется
                    // площадью настила, а не срезом сужающейся обшивки.
                    if let Some(id) = exposed {
                        if z[1] == top
                            && deck_slabs
                                .iter()
                                .any(|&(bit, _, hi)| bit == 1 << id && hi == z[0])
                        {
                            cell.weather_deck = true;
                            cell.breadth = y[1] - y[0];
                            cell.air_volume0 = cell.volume();
                        }
                    }
                    let port = Port::Compartment(net.add_compartment(cell));
                    if hull.block_hull
                        && z[0] == hull.min_y()
                        && horizontal(parts, xy, z[0]) != Some(Tool::Floor)
                    {
                        net.deck_hole(
                            Port::Sea,
                            port,
                            xy,
                            z[0],
                            l * (y[1] - y[0]),
                            Some(Tool::Cut),
                        );
                    }
                    let cover = cover_at(z[1]);
                    if cover != Some(Tool::Floor) {
                        let exterior = z[1] == top;
                        let mut has_rim = false;
                        if exterior && cover.is_none() {
                            for (edge, pos, width, along) in [
                                (rim(hull, 1, y[0], ys[0], xy[0], top), [xy[0], ys[0]], l, 0),
                                (
                                    rim(hull, 1, y[1], ys[ny], xy[0], top),
                                    [xy[0], ys[ny]],
                                    l,
                                    0,
                                ),
                                (
                                    rim(hull, 0, x[0], xs[0], xy[1], top),
                                    [xs[0], xy[1]],
                                    y[1] - y[0],
                                    1,
                                ),
                                (
                                    rim(hull, 0, x[1], xs[nx], xy[1], top),
                                    [xs[nx], xy[1]],
                                    y[1] - y[0],
                                    1,
                                ),
                            ] {
                                if edge {
                                    has_rim = true;
                                    let mut o = Opening::new(
                                        format!("→ {n}"),
                                        Port::Sea,
                                        port,
                                        width * h,
                                        top + h / 2.,
                                        Kind::Gunwale,
                                    );
                                    o.span = h;
                                    o.xy = Some(pos);
                                    net.sample_edge(o, pos, along, hull.block_hull);
                                }
                            }
                        }
                        if exterior && !has_rim {
                            let k =
                                net.deck_hole(Port::Sea, port, xy, z[1], l * (y[1] - y[0]), cover);
                            if exposed.is_some() && cover.is_none() {
                                auto_tops.push(k);
                            }
                        }
                    }
                    if let Some(lower) = column.last() {
                        let profile_hatch = hull.decks.iter().enumerate().find(|(i, d)| {
                            d.openings().any(|h| h.contains(xy[0], xy[1]))
                                && deck_spans[*i].is_some_and(|span| d.height_with_span(xy[0], xy[1], span) == z[0])
                                && z[0] - d.thickness == lower.top
                        });
                        let floor = cover_at(z[0]);
                        if profile_hatch.is_some_and(|(_,d)| d.shafts.iter().any(|h|h.contains(xy[0],xy[1]))) {
                            net.deck_hole(port, lower.port, xy, z[0], l*(y[1]-y[0]), Some(Tool::Cut));
                        } else if let Some((id, _)) = profile_hatch {
                            let mut o = Opening::new(
                                format!("Палубный люк №{}", id + 1), port, lower.port,
                                l * (y[1] - y[0]), z[0], Kind::Hatch,
                            ).closed();
                            o.profile_hatch = Some(id);
                            o.xy = Some(xy);
                            net.add_opening(o);
                        } else if lower.top == z[0] && floor != Some(Tool::Floor) {
                            net.deck_hole(port, lower.port, xy, z[0], l * (y[1] - y[0]), floor);
                        }
                    }
                    column.push(Layer {
                        bottom: z[0],
                        top: z[1],
                        port,
                        decks_here,
                        above_deck: deck_slabs
                            .iter()
                            .filter(|&&(_, _, b)| z_mid > b)
                            .fold(0, |bits, &(d, _, _)| bits | d),
                    });
                }
                for p in parts.iter().filter(|p| p.kind == Tool::Pump) {
                    let inside = |k: usize, r: &[f64], last: bool| {
                        p.a[k] >= r[0] && (p.a[k] < r[1] || (last && p.a[k] == r[1]))
                    };
                    if inside(0, x, i + 1 == nx) && inside(1, y, j + 1 == ny) {
                        if let Some(Layer {
                            port: Port::Compartment(id),
                            ..
                        }) = column
                            .iter()
                            .rev()
                            .find(|c| c.bottom <= p.a[2] && p.a[2] <= c.top)
                        {
                            let mut pump = Pump::new(
                                format!("Насос №{}", id + 1),
                                *id,
                                Port::Sea,
                                0.08,
                                6000.,
                            );
                            if let Some(w) = &hull.workbench {
                                use crate::geometry::{Channel, Component};
                                if let Some(b) = w
                                    .blocks
                                    .iter()
                                    .find(|b| b.kind == Component::Pump && b.center() == p.a)
                                {
                                    pump.name = b.name.clone();
                                    pump.on = b.active
                                        || w.connected(b.id, Channel::Bool, Component::Switch);
                                }
                            }
                            net.add_pump(pump);
                        }
                    }
                }
                for (axis, idx, count, stride, r, s) in [(0, i, nx, ny, x, y), (1, j, ny, 1, y, x)]
                {
                    for &cell in &column {
                        // Снаружи сборки нет неявной обшивки. Зазор до границы
                        // соединяется с морем на своей реальной высоте.
                        let outer = hull.block_hull.then_some(Layer {
                            port: Port::Sea,
                            ..cell
                        });
                        if idx > 0 {
                            for &prev in &columns[columns.len() - stride] {
                                let shared = cell.decks_here & prev.decks_here;
                                if (cell.above_deck ^ prev.above_deck) & shared != 0 {
                                    // Не соединяем разные стороны одной наклонной
                                    // палубы через ступеньку расчётной сетки.
                                    continue;
                                }
                                net.face((parts, &supports), axis, r[0], s, cell, Some(prev));
                            }
                        } else {
                            net.face((parts, &supports), axis, r[0], s, cell, outer);
                        }
                        if idx + 1 == count {
                            net.face((parts, &supports), axis, r[1], s, cell, outer);
                        }
                    }
                }
                columns.push(column);
            }
        }
        if let Some(w) = &hull.workbench {
            use crate::geometry::{Channel, Component};
            for b in &w.blocks {
                if matches!(b.kind, Component::Door | Component::Hatch) {
                    let on = b.active || w.connected(b.id, Channel::Bool, Component::Switch);
                    for o in &mut net.openings {
                        let Some([x, y]) = o.xy else {
                            continue;
                        };
                        if matches!(
                            (b.kind, o.kind),
                            (Component::Door, Kind::Door) | (Component::Hatch, Kind::Hatch)
                        ) && [x, y, o.z]
                            .iter()
                            .enumerate()
                            .all(|(i, v)| (v - b.center()[i]).abs() <= b.dimensions()[i] / 2. + 1e-8)
                        {
                            o.open = on;
                            o.name = b.name.clone();
                            o.component_id = Some(b.id);
                            if let Some(seal) = &mut o.door_seal {
                                if !seal.cabin {
                                    seal.obstruction_m = f64::from(b.door_gap_mm) / 1000.;
                                }
                            }
                        }
                    }
                }
            }
        }
        if let Some(id) = exposed {
            net.profile_edges(hull, id, &auto_tops);
        }
        let fittings = hull.fixtures()?;
        let holes = hull.sheet_holes()?.into_iter().map(|(p, a)| (p, a, None));
        let mounted = fittings
            .iter()
            .map(|(id, f)| ((f.moment / f.area).into(), f.area, Some((id, f))));
        for ([x, y, z], area, item) in holes.chain(mounted) {
            let distance = |c: &Compartment| {
                let dx = (x - x.clamp(c.x_start, c.x_start + c.length)).abs();
                let dy = ((y - c.y_center).abs() - c.breadth * 0.5).max(0.);
                let dz = z - z.clamp(c.base_z, c.base_z + c.height);
                dx * dx + dy * dy + dz * dz
            };
            if let Some((id, _)) = net
                .compartments
                .iter()
                .enumerate()
                .min_by(|(_, a), (_, b)| distance(a).total_cmp(&distance(b)))
            {
                let k = if let Some((key, f)) = item {
                    let (name, kind) = match f.kind {
                        2 => ("Окно", Kind::Window),
                        3 => ("Люк", Kind::Hatch),
                        _ => ("Решётка", Kind::Passage),
                    };
                    let mut o = Opening::new(
                        format!("{name} {}.{}", key.0, key.1),
                        Port::Sea,
                        Port::Compartment(id),
                        area,
                        z,
                        kind,
                    );
                    o.open = f.kind == 1;
                    if f.kind == 2 {
                        let scale = (f.mm / 6.).powi(2);
                        o.glazing_pa = Some([6500. * scale, 18000. * scale]);
                        o.operable = true;
                    }
                    net.add_opening(o)
                } else {
                    net.breach(id, area, z)
                };
                net.openings[k].xy = Some([x, y]);
            }
        }
        net.install_bilges(hull, &xs, &ys, &columns)?;
        if exposed.is_some() {
            net.refine_deck_bands(divisions);
        }
        net.weather_decks(hull)?;
        net.weather_flow = net.compartments.iter().any(|c| c.weather_deck);
        net.current_feedback |= net.weather_flow;
        net.weather_front = net.weather_flow;
        net.floor_strikes = net.floor_reflection && !net.panels.is_empty();
        // Сплошной плот без внутренних пустот не требует гидравлической сети.
        if !(hull.block_hull && net.compartments.is_empty()) {
            net.validate()?;
        }
        Ok(net)
    }

    // Отдельные точки замера по ширине кромки, но один объём за ней.
    // Суммарная площадь сохраняется, даже когда волна дошла лишь до угла.
    fn sample_edge(&mut self, mut o: Opening, xy: [f64; 2], along: usize, distributed: bool) {
        let width = o.area / o.span;
        let n = if distributed {
            (width / 2. - 1e-10).ceil().clamp(1., 12.) as usize
        } else {
            1
        };
        if n == 1 {
            self.add_opening(o);
            return;
        }
        o.area /= n as f64;
        for i in 0..n {
            let mut point = xy;
            point[along] += width * ((i as f64 + 0.5) / n as f64 - 0.5);
            o.xy = Some(point);
            self.add_opening(o.clone());
        }
    }

    fn deck_hole(
        &mut self,
        a: Port,
        b: Port,
        xy: [f64; 2],
        z: f64,
        area: f64,
        cover: Option<Tool>,
    ) -> usize {
        let (kind, name) = match cover {
            Some(Tool::Hatch) => (Kind::Hatch, "Люк"),
            Some(Tool::Vent) => (Kind::Vent, "Вентиляция"),
            Some(Tool::Cut) => (Kind::Passage, "Проём"),
            Some(Tool::Stairs) => (Kind::Passage, "Лестница"),
            _ => (Kind::Passage, "Открытый верх"),
        };
        let mut o = Opening::new(name, a, b, area, z, kind);
        o.xy = Some(xy);
        self.add_opening(o)
    }

    fn face(
        &mut self,
        (parts, supports): (&[Part], &[Option<crate::geometry::WallLayout>]),
        axis: usize,
        at: f64,
        s: &[f64],
        cell: Layer,
        other: Option<Layer>,
    ) {
        let mid = (s[0] + s[1]) / 2.;
        let mut xy = [mid; 2];
        xy[axis] = at;
        let (mut lo, mut hi, b) = (cell.bottom, cell.top, other.map_or(Port::Sea, |l| l.port));
        if let Some(prev) = other {
            lo = lo.max(prev.bottom);
            hi = hi.min(prev.top);
        }
        if hi <= lo {
            return;
        }
        let panels: Vec<_> = parts
            .iter()
            .filter(|p| {
                p.vertical() && p.a[axis] == at && p.b[axis] == at && p.covers(1 - axis, mid)
            })
            .collect();
        let first = self.openings.len();
        let levels = cuts(lo, hi, panels.iter().flat_map(|p| [p.a[2], p.b[2]]));
        for z in levels.windows(2) {
            let height = z[1] - z[0];
            let center = (z[0] + z[1]) / 2.;
            let surface = panels.iter().rev().find(|p| p.covers(2, center));
            let kind = match surface.map(|p| p.kind) {
                Some(Tool::Door) => Kind::Door,
                Some(Tool::Window) => Kind::Window,
                None if other.is_some() => Kind::Passage,
                _ => continue,
            };
            let mut o = Opening::new(
                format!("{:.2}, {:.2}", xy[0], xy[1]),
                cell.port,
                b,
                height * (s[1] - s[0]),
                center,
                kind,
            );
            o.span = height;
            o.xy = Some(xy);
            if let Some(p) = surface.filter(|p| p.kind == Tool::Door) {
                let along = 1 - axis;
                o.door_seal = Some(DoorSeal::new(
                    p.material == Stock::Wood,
                    along,
                    [p.a[along], p.b[along], p.a[2], p.b[2]],
                ));
            }
            if kind == Kind::Window {
                o = o.closed();
                o.glazing_pa = Some([6500., 18000.]);
            }
            let raised =
                kind == Kind::Passage && other.is_some_and(|p| z[0] > cell.bottom.min(p.bottom));
            // Участки единого настила на седловатости имеют общую грань.
            // Разбиение её на короткие проёмы отключило бы перенос импульса.
            let weather = [o.a, o.b].into_iter().all(|p|
                matches!(p, Port::Compartment(i) if self.compartments[i].weather_deck));
            self.sample_edge(o, xy, 1 - axis, raised && !weather);
        }
        // Только настоящий лист между двумя внутренними помещениями.
        // Вырез в сплошной стенке не превращаем в дополнительную стенку.
        let (Port::Compartment(a), Port::Compartment(b)) = (cell.port, b) else {
            return;
        };
        if self.compartments[a].weather_deck
            || self.compartments[b].weather_deck
            || hi - lo < 0.1
            || s[1] - s[0] < 0.001
        {
            return;
        }
        let Some((wall, Some(layout))) = parts.iter().zip(supports).rev().find(|(p, _)| {
            p.kind == Tool::Wall
                && p.a[axis] == at
                && p.b[axis] == at
                && p.covers(1 - axis, mid)
                && p.covers(2, lo + 1e-7)
        }) else {
            return;
        };
        let height = hi.min(wall.b[2]) - lo;
        if height < 0.1 {
            return;
        }
        let door = (first..self.openings.len()).find(|&k| {
            self.openings[k]
                .door_seal
                .is_some_and(|s| !s.cabin && s.frame[2] < lo + height)
        });
        if self.openings[first..]
            .iter()
            .any(|o| o.z - 0.5 * o.span <= lo + 1e-7 && !o.door_seal.is_some_and(|s| !s.cabin))
        {
            return;
        }
        for (start, end, pitch) in layout.portions(s[0], s[1]) {
            let width = end - start;
            let mut seam = Opening::new(
                format!("Шов №{}", self.panels.len() + 1),
                cell.port,
                Port::Compartment(b),
                width * 0.008,
                lo + 0.004,
                Kind::BulkheadRupture,
            )
            .closed()
            .with_cd(0.62);
            let mut center = xy;
            center[1 - axis] = (start + end) * 0.5;
            seam.xy = Some(center);
            seam.span = 0.008;
            seam.patch_factor = 0.;
            let k = self.add_opening(seam);
            if let Some(slot) = layout.frame_slot {
                self.bracing.bind(slot, self.panels.len());
            }
            let mut panel = super::SteelPanel::new(k, door, axis, height, pitch, wall.gauge_m());
            if wall.seam_rows > 0 {
                panel.rivets = Some(super::SeamRivets::new(wall.seam_rows));
            } else {
                // Малый исходный дефект у корня сварного шва, 0,1 мм.
                panel.weld = Some(super::Weld::new(0.0001));
            }
            self.panels.push(panel);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::{preset, preset_names, Stock};
    fn part(kind: Tool, a: [f64; 3], b: [f64; 3]) -> Part {
        Part {
            seam_rows: 0,
            gauge_mm: None,
            kind,
            a,
            b,
            material: Stock::Steel,
        }
    }
    fn hull() -> Hull {
        Hull::barge("проект", 10., 4., 3., 5)
    }
    #[test]
    fn cambered_deck_hatch_closes_all_slices_and_conserves_water() {
        use crate::geometry::DeckHatch;
        use crate::simulation::Order;
        let mut h = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/deck_demo.json"
        )).unwrap();
        h.decks[0].hatch = Some(DeckHatch { x: [-0.5, 0.6], y: [-0.45, 0.5] });
        let mut closed = FloodingNetwork::from_design(&h, 0.8).unwrap();
        // Перекрываем обходные каналы у концов испытательного настила:
        // только ячейки, имеющие общий люк, обмениваются водой в этой пробе.
        closed.openings.retain(|o| o.profile_hatch == Some(0));
        assert!(closed.openings.len() > 2);
        let into = |port| match port { Port::Compartment(i) => i, _ => panic!("внутренний проход") };
        let mut upper = std::collections::BTreeSet::new();
        let mut lower = std::collections::BTreeSet::new();
        let mut area = 0.;
        let mut sill = Vec::new();
        for o in &closed.openings {
            upper.insert(into(o.a));
            lower.insert(into(o.b));
            area += o.area;
            sill.push(o.z);
            assert!(!o.open);
        }
        assert!(upper.is_disjoint(&lower));
        assert!((area - 1.10 * 0.95).abs() < 1e-10);
        assert!(sill.iter().copied().fold(f64::NEG_INFINITY, f64::max)
            - sill.iter().copied().fold(f64::INFINITY, f64::min) > 0.01);
        for i in upper {
            let c = &mut closed.compartments[i];
            c.water = c.plan_area() * 0.10;
        }
        let initial = closed.total_water();
        let mut open = closed.clone();
        let down = |n: &FloodingNetwork| lower.iter().map(|&i| n.compartments[i].water).sum::<f64>();
        Order::SetOpening { index: 0, open: true }.apply(&mut open).unwrap();
        assert!(open.openings.iter().all(|o| o.open));
        closed.run(0.5, 1. / 120.);
        open.run(0.5, 1. / 120.);
        assert_eq!(down(&closed), 0.);
        assert!(down(&open) > initial * 0.6);
        assert!((open.total_water() - initial).abs() < 1e-10);
        Order::SetOpening { index: 0, open: false }.apply(&mut open).unwrap();
        assert!(open.openings.iter().all(|o| !o.open));
        let z = down(&open);
        open.run(0.5, 1. / 120.);
        assert_eq!(down(&open), z);
    }

    #[test]
    fn compact_bays_have_one_free_surface_each_and_local_rim_samples() {
        let hull = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/cascade.json"
        ))
        .unwrap();
        let mut net = FloodingNetwork::from_design(&hull, 0.).unwrap();
        // Три трюма и только две узкие полосы над верхом переборок.
        assert_eq!(net.compartments.len(), 5);
        for id in [0, 2, 4] {
            let c = &net.compartments[id];
            assert!((c.plan_area() - 36.).abs() < 1e-10);
            assert!((c.volume() - 92.88).abs() < 1e-10);
        }
        let edge: Vec<_> = net
            .openings
            .iter()
            .filter(|o| {
                o.kind == Kind::Gunwale
                    && o.b == Port::Compartment(2)
                    && net.opening_center(o).y < 0.
            })
            .collect();
        assert_eq!(edge.len(), 3);
        assert!((edge.iter().map(|o| o.area / o.span).sum::<f64>() - 6.).abs() < 1e-12);
        // Плескание перемещает центр воды в едином объёме. Ни одного
        // вертикального стыка внутри трюма, ни одной струи ниже порога.
        net.compartments[2].water = 18.;
        net.step(1. / 120.);
        net.sample_sea(
            crate::hydrostatics::Vec3::new(0.04, 0.07, 1.).normalize(),
            |_| 0.,
        );
        net.run(1., 1. / 120.);
        assert_eq!(net.compartments[2].water, 18.);
        assert!(net.surface(2).centroid.y < 0.);
        let mesh = net.water_triangles();
        assert_eq!(mesh.iter().filter(|v| v.uv[1] == 1.).count(), 6);
        for v in mesh {
            assert!(v.uv[1] < 2.);
            assert!(
                (v.position.x.abs() - 3.).abs() < 1e-8 && (v.position.y.abs() - 3.).abs() < 1e-8
            );
        }
    }

    #[test]
    fn long_corridors_transmit_water_but_respect_walls_and_doors() {
        let hull = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/corridors.json"
        ))
        .unwrap();
        for (inlet, open) in [(6, true), (6, false), (8, true)] {
            let mut net = FloodingNetwork::from_design(&hull, 1.26).unwrap();
            let y = net.compartments[inlet].y_center;
            assert!((y.abs() - 2.02).abs() < 1e-8);
            let gate = net
                .openings
                .iter()
                .position(|o| o.kind == Kind::Door && (net.opening_center(o).y - y).abs() < 0.01)
                .unwrap();
            assert!(net.openings[gate].open);
            net.openings[gate].open = open;
            net.breach(inlet, 0.2, 0.17);
            net.run(10., 1. / 120.);
            let mut ahead = 0.;
            for c in &net.compartments {
                if c.y_center != y {
                    assert_eq!(c.water, 0.);
                }
                if c.center().x > 0. {
                    ahead += c.water;
                }
            }
            assert!(net.total_water() > 1.);
            if open {
                assert!(ahead > 0.001);
            } else {
                assert_eq!(ahead, 0.);
            }
        }
    }

    #[test]
    fn wall_blocks_but_door_and_gap_pass_water() {
        let mut h = hull();
        let wall = part(Tool::Wall, [-5., -1., 0.], [5., -1., 3.]);
        for mode in 0..3 {
            h.parts = vec![wall];
            if mode == 1 {
                h.parts
                    .push(part(Tool::Door, [-5., -1., 0.], [-4., -1., 2.]));
            }
            if mode == 2 {
                h.parts[0].a[0] = -4.;
            }
            let mut net = FloodingNetwork::from_design(&h, 0.).unwrap();
            net.compartments[0].water = 0.5;
            for _ in 0..100 {
                net.step(1. / 120.);
            }
            assert_eq!(net.compartments[1].water > 0., mode != 0);
            assert!((net.total_water() - 0.5).abs() < 1e-10);
        }
    }
    #[test]
    fn stairwell_joins_decks_in_both_directions() {
        let mut h = hull();
        h.parts
            .push(part(Tool::Floor, [-5., -2., 1.], [5., 2., 1.]));
        let mut net = FloodingNetwork::from_design(&h, 0.).unwrap();
        net.compartments[1].water = 2.;
        net.step(0.01);
        assert_eq!(net.compartments[0].water, 0.);
        h.parts
            .push(part(Tool::Stairs, [-5., -2., 1.], [-4., 2., 1.]));
        let mut net = FloodingNetwork::from_design(&h, 0.).unwrap();
        assert_eq!(net.compartments.len(), 3);
        net.compartments[2].water = 4.;
        for _ in 0..120 {
            net.step(1. / 120.);
        }
        assert!(net.compartments[1].water > 0.);
        let mut net = FloodingNetwork::from_design(&h, 0.).unwrap();
        net.compartments[0].water = 8.;
        net.step(0.01);
        assert!(net.compartments[2].water > 0.);
    }
    #[test]
    fn lower_deck_breach_can_flood_upper_deck_only_through_a_cut() {
        for cut in [false, true] {
            let mut h = hull();
            h.parts
                .push(part(Tool::Floor, [-5., -2., 1.], [5., 2., 1.]));
            if cut {
                h.parts
                    .push(part(Tool::Stairs, [3., -2., 1.], [4., 2., 1.]));
            }
            let mut net = FloodingNetwork::from_design(&h, 2.).unwrap();
            for c in &mut net.compartments {
                if c.base_z == 0. {
                    c.water = c.plan_area();
                }
            }
            net.breach(0, 0.2, 0.);
            let mut added = 0.;
            for _ in 0..120 {
                net.step(1. / 120.);
                added += net.openings.last().unwrap().moved / 120.;
            }
            assert!((net.total_water() - 40. - added).abs() < 1e-9);
            assert_eq!(
                net.compartments
                    .iter()
                    .any(|c| c.base_z == 1. && c.water > 0.),
                cut
            );
        }
    }

    #[test]
    fn all_hulls_conserve_volume_with_partial_decks() {
        for name in preset_names() {
            let mut h = preset(name).unwrap();
            h.parts
                .push(part(Tool::Floor, [-1., -0.4, 0.5], [1., 0.6, 0.5]));
            let net = FloodingNetwork::from_design(&h, 0.).unwrap();
            let volume: f64 = net.compartments.iter().map(Compartment::volume).sum();
            assert!((volume - h.enclosed_volume()).abs() < 1e-8, "{name}");
        }
    }
    #[test]
    fn no_template_and_local_exterior_openings() {
        let mut h = hull();
        let open = FloodingNetwork::from_design(&h, 0.).unwrap();
        assert_eq!(open.compartments.len(), 1);
        assert!(open.pumps.is_empty());
        h.parts
            .push(part(Tool::Floor, [-5., -2., 3.], [5., 2., 3.]));
        h.parts.push(part(Tool::Vent, [1., 1., 3.], [2., 2., 3.]));
        h.parts
            .push(part(Tool::Window, [1., -2., 1.], [2., -2., 2.]));
        let mut net = FloodingNetwork::from_design(&h, 3.2).unwrap();
        // Перелив только на наружный настил. Через вентиляцию
        // в трюм поступает уже попавшая на палубу вода.
        assert!(net.openings.iter().filter(|o| o.kind == Kind::Gunwale)
            .all(|o| matches!(o.a, Port::Compartment(i) if net.compartments[i].weather_deck)));
        net.step(0.01);
        assert!(net.openings.iter().any(|o| o.kind == Kind::Window && o.cracked));
        net.run(0.5, 0.01);
        assert!(net
            .openings
            .iter()
            .any(|o| o.kind == Kind::Vent && o.moved > 0.));

    }
}
