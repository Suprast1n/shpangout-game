//! Связи продольного набора. Прямые прокатные профили подрезаем по месту.
//! Сначала опоры корпуса, затем пролёты между бимсами, в конце пиллерсы.
use super::{Binding, Block, Component, DeckBeam, Hull, Stock, Workbench, GRID};
use crate::{CoreError::Invalid, Result};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "lowercase")]
pub enum Route {
    Carling {
        aft: u32,
        fore: u32,
    },
    Prop {
        girder: u32,
        deck: usize,
    },
    Stringer {
        right: bool,
    },
    Bent {
        right: bool,
    },
    Half {
        deck: usize,
        #[serde(default, skip_serializing_if = "zero_slot")]
        slot: usize,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        outer: Option<(usize, u16)>,
        right: bool,
        knee_cm: u16,
        width_cm: u16,
    },
    Rim {
        deck: usize,
        #[serde(default, skip_serializing_if = "zero_slot")]
        slot: usize,
        edge: u8,
        lip_cm: u16,
    },
    Keelson,
}

fn zero_slot(value: &usize) -> bool {
    *value == 0
}

impl Route {
    pub(super) fn component(self) -> Component {
        if matches!(self, Self::Prop { .. }) {
            Component::Pillar
        } else if matches!(self, Self::Half { .. }) {
            Component::Beam
        } else {
            Component::Girder
        }
    }
    pub(super) fn axes(self) -> [i8; 3] {
        if self.component() == Component::Pillar {
            [3, 2, -1]
        } else if matches!(self, Self::Half { .. } | Self::Rim { edge: 2.., .. }) {
            [2, -1, 3]
        } else {
            [1, 2, 3]
        }
    }
    pub fn name(self) -> &'static str {
        match self {
            Self::Carling { .. } => "Карлингс",
            Self::Prop { .. } => "Пиллерс",
            Self::Stringer { .. } => "Бортовой стрингер",
            Self::Bent { .. } => "Стрингер по обводам",
            Self::Half { .. } => "Полубимс",
            Self::Rim { edge: 0..=1, .. } => "Карлингс люка",
            Self::Rim { .. } => "Концевой бимс люка",
            Self::Keelson => "Кильсон",
        }
    }
}

type Index = BTreeMap<u32, usize>;

impl Hull {
    // Если игрок удалил опору, оставляем зависимые детали в их последних
    // координатах. Номер удалённой детали можно безопасно использовать снова.
    pub fn prune_rails(&mut self) {
        let arches: BTreeSet<_> = self
            .bindings
            .iter()
            .filter_map(|b| match b {
                Binding::Arch { id, .. } => Some(*id),
                _ => None,
            })
            .collect();
        let mut spans = BTreeSet::new();
        self.bindings.retain(|b| match *b {
            Binding::Rail {
                id,
                route: Route::Carling { aft, fore },
            } => arches.contains(&aft) && arches.contains(&fore) && spans.insert(id),
            _ => true,
        });
        self.bindings.retain(|b|!matches!(b,Binding::Rail{route:Route::Prop{girder,..},..} if !spans.contains(girder)));
    }

    fn rail_index(&self) -> Index {
        self.workbench
            .iter()
            .flat_map(|w| &w.blocks)
            .enumerate()
            .map(|(i, b)| (b.id, i))
            .collect()
    }
    pub(super) fn check_rails(&self) -> Result<()> {
        if !self
            .bindings
            .iter()
            .any(|b| matches!(b, Binding::Rail { .. }))
        {
            return Ok(());
        }
        let ids = self.rail_index();
        for link in &self.bindings {
            if let Binding::Rail { id, route } = *link {
                let b = self.member_at(&ids, id)?;
                let mut fitted = b.clone();
                self.fit_rail(&mut fitted, route, &ids)?;
                if b.at != fitted.at || b.size != fitted.size {
                    return Err(Invalid("Нарушена посадка продольного набора"));
                }
            }
        }
        Ok(())
    }
    fn member_at(&self, ids: &Index, id: u32) -> Result<&Block> {
        ids.get(&id)
            .and_then(|&i| self.workbench.as_ref()?.blocks.get(i))
            .ok_or(Invalid("Нет опоры продольного набора"))
    }

    pub(super) fn fit_rails(&mut self, ids: &Index) -> Result<()> {
        for posts in [false, true] {
            for link in &self.bindings {
                let Binding::Rail { id, route } = *link else {
                    continue;
                };
                if matches!(route, Route::Prop { .. }) != posts {
                    continue;
                }
                let mut p = self.member_at(ids, id)?.clone();
                self.fit_rail(&mut p, route, ids)?;
                if let Some(w) = &mut self.workbench {
                    w.blocks[ids[&id]] = p;
                }
            }
        }
        Ok(())
    }

    pub(super) fn samples(&self, b: &Block) -> Vec<f64> {
        let (a, z) = (f64::from(b.at[0]) * GRID, f64::from(b.end()[0]) * GRID);
        let mut xs = vec![a, (a + z) * 0.5, z];
        xs.extend(
            self.frames
                .iter()
                .map(|f| f.station)
                .filter(|x| *x > a && *x < z),
        );
        // Проверяем также перегибы профиля настила между шпангоутами.
        for d in &self.decks {
            xs.extend(
                d.controls()
                    .map(|[u, _]| d.x[0] + u * (d.x[1] - d.x[0]))
                    .filter(|x| *x > a && *x < z),
            );
        }
        let count = ((z - a) * 4.).ceil().clamp(1., 4096.) as usize;
        xs.extend((1..count).map(|i| a + (z - a) * i as f64 / count as f64));
        xs
    }

    fn fit_rail(&self, p: &mut Block, route: Route, ids: &Index) -> Result<()> {
        if self.frames.len() < 2 {
            return Err(Invalid("Задайте обводы корпуса"));
        }
        match route {
            Route::Half { .. } | Route::Rim { .. } => return self.fit_opening(p, route),
            Route::Prop { girder, deck } => {
                if deck >= self.decks.len()
                    || !self.bindings.iter().any(
                        |b| matches!(b,Binding::Rail{id,route:Route::Carling{..}} if *id==girder),
                    )
                {
                    return Err(Invalid("Укажите карлингс и нижний настил"));
                }
                let g = self.member_at(ids, girder)?;
                if g.size[0] < p.size[0] || g.size[1] < p.size[1] {
                    return Err(Invalid("Пиллерс шире посадочного места"));
                }
                p.at = [g.at[0], g.at[1] + (g.size[1] - p.size[1]) / 2, 0];
                p.size[2] = g.at[2];
                self.seat_post(p, deck)?;
                let [x, y, _] = p.center();
                if self.decks.iter().enumerate().any(|(i, d)| {
                    i != deck && d.span(Some(self), x).is_some_and(|(l, r)| l <= y && y <= r) && {
                        let z = d.height_on(self, x, y);
                        z > f64::from(p.at[2]) * GRID + 0.006 && z < f64::from(g.at[2]) * GRID
                    }
                }) {
                    return Err(Invalid("Пиллерс пересекает промежуточную палубу"));
                }
                return Ok(());
            }
            Route::Carling { aft, fore } => {
                let arch = |key| {
                    self.bindings
                        .iter()
                        .find_map(|b| match *b {
                            Binding::Arch { id, deck, knee_cm } if id == key => {
                                Some((deck, knee_cm))
                            }
                            _ => None,
                        })
                        .ok_or(Invalid("Нужны два бимса по погиби"))
                };
                let (i, k) = arch(aft)?;
                let (j, t) = arch(fore)?;
                let a = self.member_at(ids, aft)?;
                let b = self.member_at(ids, fore)?;
                p.at[0] = a.end()[0];
                p.size[0] = b.at[0]
                    .checked_sub(p.at[0])
                    .filter(|v| *v >= 2)
                    .ok_or(Invalid("Между бимсами нет места"))?;
                let d = self
                    .decks
                    .get(i)
                    .filter(|_| i == j)
                    .ok_or(Invalid("Бимсы должны опираться на одну палубу"))?;
                let lo = f64::from(p.at[1]) * GRID;
                let hi = f64::from(p.end()[1]) * GRID;
                if d.openings().any(|h| {
                    h.x[0] < f64::from(p.end()[0]) * GRID
                        && h.x[1] > f64::from(p.at[0]) * GRID
                        && h.y[0] < hi
                        && h.y[1] > lo
                }) {
                    return Err(Invalid("Карлингс проходит через люк"));
                }
                let mut top = f64::INFINITY;
                for x in self.samples(p) {
                    let span = d
                        .span(Some(self), x)
                        .ok_or(Invalid("Нет настила над карлингсом"))?;
                    if lo < span.0 || hi > span.1 {
                        return Err(Invalid("Карлингс вышел за борт"));
                    }
                    for y in [lo, hi] {
                        top = top.min(d.height_with_span(x, y, span) - d.thickness);
                    }
                }
                let z = (top * 100. + 1e-8).floor() as i32;
                p.at[2] = z
                    .checked_sub(p.size[2])
                    .filter(|v| *v >= 0)
                    .ok_or(Invalid("Нет места под палубой"))?;
                for (beam, knee) in [(a, k), (b, t)] {
                    let inset = i32::from(knee);
                    if p.at[1] - beam.at[1] < inset || beam.end()[1] - p.end()[1] < inset {
                        return Err(Invalid("Карлингс попадает на кницу или за конец бимса"));
                    }
                    let underside = d.height_on(self, beam.center()[0], p.center()[1])
                        - d.thickness
                        - beam.dimensions()[2];
                    if f64::from(z) * GRID <= underside {
                        return Err(Invalid("Перепад высот больше высоты бимса"));
                    }
                }
            }
            _ => {}
        }
        let xs = self.samples(p);
        if xs[0] < self.frames[0].station - 1e-8
            || xs[2] > self.frames[self.frames.len() - 1].station + 1e-8
        {
            return Err(Invalid("Балка выходит за оконечность"));
        }
        if route == Route::Keelson {
            let mut bottom = 0.0_f64;
            for &x in &xs {
                let ring = self.contour(x);
                for y in [p.at[1], p.end()[1]].map(|v| f64::from(v) * GRID) {
                    let mut z = f64::INFINITY;
                    for (a, b) in ring.iter().zip(ring.iter().cycle().skip(1)) {
                        if y < a.x.min(b.x) || y > a.x.max(b.x) || a.x == b.x {
                            continue;
                        }
                        z = z.min(a.y + (b.y - a.y) * (y - a.x) / (b.x - a.x));
                    }
                    if !z.is_finite() {
                        return Err(Invalid("Кильсон за пределами днища"));
                    }
                    bottom = bottom.max(z);
                }
            }
            // Киль под всей длиной центрального кильсона служит его опорой.
            // Частичное пересечение, вал и оборудование остаются препятствиями.
            for k in self.workbench.iter().flat_map(|w| &w.blocks) {
                if k.kind == Component::Keel
                    && k.axes[0].unsigned_abs() == 1
                    && k.at[0] <= p.at[0]
                    && k.end()[0] >= p.end()[0]
                    && k.at[1] <= p.at[1]
                    && k.end()[1] >= p.end()[1]
                {
                    bottom = bottom.max(f64::from(k.end()[2]) * GRID);
                }
            }
            p.at[2] = (bottom * 100. - 1e-8).ceil() as i32;
        }
        // Прямой профиль должен помещаться по всей высоте стенки.
        let (low, high) = (f64::from(p.at[2]) * GRID, f64::from(p.end()[2]) * GRID);
        let (mut left, mut right) = (f64::NEG_INFINITY, f64::INFINITY);
        for x in xs {
            let ring = self.contour(x);
            let edge = ring.iter().map(|v| v.y).fold(f64::NEG_INFINITY, f64::max);
            let top = if matches!(route, Route::Carling { .. }) {
                high.min(edge)
            } else {
                high
            };
            if low >= top {
                return Err(Invalid("Проверьте высоту профиля"));
            }
            for z in [low, top]
                .into_iter()
                .chain(ring.iter().map(|v| v.y).filter(|z| *z > low && *z < top))
            {
                let (l, r) = self
                    .deck_horizontal_span(x, z)
                    .ok_or(Invalid("Нет места между бортами"))?;
                left = left.max(l);
                right = right.min(r);
            }
            if !matches!(route, Route::Carling { .. }) {
                for d in &self.decks {
                    if d.span(Some(self), x).is_some() {
                        let z = d.edge_height(x);
                        if low < z + d.camber && high > z - d.thickness {
                            return Err(Invalid("Продольная балка пересекает настил"));
                        }
                    }
                }
            }
        }
        if let Route::Stringer { right: starboard } | Route::Bent { right: starboard } = route {
            p.at[1] = if starboard {
                (right * 100. + 1e-8).floor() as i32 - p.size[1]
            } else {
                (left * 100. - 1e-8).ceil() as i32
            };
        }
        if f64::from(p.at[1]) * GRID < left - 1e-8 || f64::from(p.end()[1]) * GRID > right + 1e-8 {
            return Err(Invalid("Профиль выходит за обводы"));
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Copy, Deserialize, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum Mode {
    Carling,
    Stringer,
    Bent,
    Keelson,
}

#[derive(Debug, Clone, Copy, Deserialize)]
pub struct LongRun {
    pub mode: Mode,
    pub first: usize,
    pub last: usize,
    pub deck: usize,
    pub offset_cm: i32,
    pub level_cm: i32,
    pub pair: bool,
    pub right: bool,
    pub width_cm: i32,
    pub height_cm: i32,
    pub gauge_mm: u16,
    pub material: Stock,
    pub every: usize,
    pub floor: usize,
    pub post_cm: i32,
}
#[derive(Debug, Default, Serialize)]
pub struct LongReport {
    pub placed: Vec<Block>,
    pub skipped: Vec<(f64, String)>,
    pub mass: f64,
    pub posts: usize,
    pub paths: BTreeMap<u32, DeckBeam>,
}

impl LongRun {
    fn part(self, route: Route, id: u32, start: i32, end: i32, y: i32) -> Block {
        let post = route.component() == Component::Pillar;
        let color = match route {
            Route::Carling { .. } => "d8964a",
            Route::Prop { .. } => "eed19c",
            Route::Stringer { .. } | Route::Bent { .. } => "75baa5",
            Route::Rim { .. } | Route::Half { .. } => "d8964a",
            Route::Keelson => "c96248",
        };
        Block {
            id,
            kind: route.component(),
            material: self.material,
            axes: route.axes(),
            tip: [0; 2],
            at: [start, y - self.width_cm / 2, self.level_cm],
            size: if post {
                [self.post_cm, self.post_cm, 1]
            } else {
                [end - start, self.width_cm, self.height_cm]
            },
            name: route.name().into(),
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
    pub fn with_long_run(&self, r: LongRun) -> Result<(Self, LongReport)> {
        self.validate()?;
        let xs = self.rib_stations()?;
        if r.first == 0 || r.last <= r.first || r.last > xs.len() {
            return Err(Invalid("Укажите две разные рамы от кормы к носу"));
        }
        if !(2..=150).contains(&r.width_cm)
            || !(3..=250).contains(&r.height_cm)
            || !(1..=80).contains(&r.gauge_mm)
            || !(-100000..=100000).contains(&r.offset_cm)
            || !(0..=100000).contains(&r.level_cm)
            || !(4..=100).contains(&r.post_cm)
        {
            return Err(Invalid("Проверьте размеры и положение профиля"));
        }
        if r.mode == Mode::Carling
            && (r.deck >= self.decks.len()
                || (r.every > 0
                    && (r.floor >= self.decks.len()
                        || r.floor == r.deck
                        || r.post_cm > r.width_cm)))
        {
            return Err(Invalid("Проверьте палубы и ширину пиллерса"));
        }
        if r.pair
            && !matches!(r.mode, Mode::Stringer | Mode::Bent)
            && 2 * r.offset_cm.abs() < r.width_cm
        {
            return Err(Invalid("Разведите парные балки от оси"));
        }
        let (lo, hi) = (xs[r.first - 1], xs[r.last - 1]);
        let start = (lo * 100.).round() as i32;
        let end = (hi * 100.).round() as i32;
        let mut next = self.clone();
        let mut report = LongReport::default();
        next.workbench.get_or_insert_with(|| Workbench {
            blocks: vec![],
            links: vec![],
            spans: vec![],
            step_cm: 1,
            bounds: [
                (self.length() * 160.).ceil().max(4000.) as i32,
                (self.breadth() * 200.).ceil().max(2000.) as i32,
                (self.depth() * 200.).ceil().max(1500.) as i32,
            ],
        });
        let mut ids = next.rail_index();
        let mut last_id = ids.keys().next_back().copied().unwrap_or(0);
        let mut seats = vec![];
        if r.mode == Mode::Carling {
            for link in &self.bindings {
                if let Binding::Arch { id, deck, .. } = *link {
                    if deck != r.deck {
                        continue;
                    }
                    let x = self.member_at(&ids, id)?.center()[0];
                    if x >= lo - 0.005001 && x <= hi + 0.005001 {
                        seats.push((x, id));
                    }
                }
            }
            seats.sort_by(|a, b| a.0.total_cmp(&b.0));
            if seats.len() < 2 {
                return Err(Invalid(
                    "Сначала установите хотя бы два бимса по погиби в этом диапазоне",
                ));
            }
        }
        let mut add = |route: Route, y: i32, x: f64| -> Result<Option<u32>> {
            let id = last_id
                .checked_add(1)
                .ok_or(Invalid("Закончились номера деталей"))?;
            let mut part = r.part(route, id, start, end, y);
            part.profile()?;
            let side = match route {
                Route::Stringer { right: true } | Route::Bent { right: true } => "ПБ",
                Route::Stringer { right: false } | Route::Bent { right: false } => "ЛБ",
                _ if y == 0 => "ДП",
                _ if y > 0 => "ПБ",
                _ => "ЛБ",
            };
            let reason = |why: String| format!("{} · {} · {}", side, route.name(), why);
            if let Err(e) = next.fit_rail(&mut part, route, &ids) {
                report.skipped.push((x, reason(e.to_string())));
                return Ok(None);
            }
            let w = next.workbench.as_mut().ok_or(Invalid("Нет набора"))?;
            // Указываем игроку конкретную деталь, которая мешает установке.
            let end = part.end();
            if let Some(other) = w.blocks.iter().find(|q| {
                q.tip == [0; 2] && (0..3).all(|k| q.at[k] < end[k] && q.end()[k] > part.at[k])
            }) {
                report.skipped.push((
                    x,
                    reason(format!("место занято · №{} {}", other.id, other.name)),
                ));
                return Ok(None);
            }
            let complex = !w.spans.is_empty() || w.blocks.iter().any(|q| q.tip != [0; 2]);
            w.blocks.push(part.clone());
            if complex {
                if let Err(e) = w.validate() {
                    w.blocks.pop();
                    report.skipped.push((x, reason(e.to_string())));
                    return Ok(None);
                }
            }
            ids.insert(id, w.blocks.len() - 1);
            next.bindings.push(Binding::Rail { id, route });
            report.mass += part.mass();
            report.posts += usize::from(part.kind == Component::Pillar);
            report.placed.push(part);
            last_id = id;
            Ok(Some(id))
        };
        for side in 0..=usize::from(r.pair) {
            let y = if side == 0 {
                r.offset_cm
            } else {
                -r.offset_cm - r.width_cm % 2
            };
            match r.mode {
                Mode::Carling => {
                    for (i, pair) in seats.windows(2).enumerate() {
                        let ((x, aft), (_, fore)) = (pair[0], pair[1]);
                        if let Some(girder) = add(Route::Carling { aft, fore }, y, x)? {
                            if r.every > 0 && i % r.every == 0 {
                                add(
                                    Route::Prop {
                                        girder,
                                        deck: r.floor,
                                    },
                                    y,
                                    x,
                                )?;
                            }
                        }
                    }
                }
                Mode::Bent => {
                    add(
                        Route::Bent {
                            right: r.right ^ (side == 1),
                        },
                        y,
                        lo,
                    )?;
                }
                Mode::Stringer => {
                    add(
                        Route::Stringer {
                            right: r.right ^ (side == 1),
                        },
                        y,
                        lo,
                    )?;
                }
                Mode::Keelson => {
                    add(Route::Keelson, y, lo)?;
                }
            }
        }
        if report.placed.is_empty() {
            return Ok((self.clone(), report));
        }
        next.validate()?;
        if r.mode == Mode::Bent {
            let mut paths = next.deck_beams()?;
            for b in &report.placed {
                if let Some(path) = paths.remove(&b.id) {
                    report.mass += path.mass - b.mass();
                    report.paths.insert(b.id, path);
                }
            }
        }
        Ok((next, report))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn sample() -> (Hull, LongRun) {
        let h = Hull::from_json(include_str!(
            "../../../../../docs/examples/ladoga-beam-run.json"
        ))
        .unwrap();
        (
            h,
            LongRun {
                mode: Mode::Carling,
                first: 20,
                last: 24,
                deck: 1,
                offset_cm: 150,
                level_cm: 220,
                pair: true,
                right: true,
                width_cm: 16,
                height_cm: 24,
                gauge_mm: 6,
                material: Stock::Steel,
                every: 2,
                floor: 0,
                post_cm: 12,
            },
        )
    }
    #[test]
    fn supported_bays_refit_mass_and_save() {
        let (h, r) = sample();
        let (mut n, q) = h.with_long_run(r).unwrap();
        assert_eq!((q.placed.len(), q.posts), (12, 4), "{:?}", q.skipped);
        let b = &q.placed[0];
        let p = &q.placed[1];
        assert_eq!(b.at[0], -1192);
        assert_eq!(b.size, [59, 16, 24]);
        assert_eq!(p.at[2], 75);
        assert_eq!(p.end()[2], b.at[2]);
        assert_eq!(n.check_member(b.id, 10000.).unwrap().support_count, 1);
        assert!(n.check_member(b.id, 10000.).unwrap().coupled);
        let area = 2. * 0.16 * 0.006 + 0.228 * 0.006;
        assert!((b.mass() - 7850. * area * 0.59).abs() < 1e-8);
        assert!((n.equipment_load().0 - h.equipment_load().0 - q.mass).abs() < 1e-6);
        let (again, repeat) = n.with_long_run(r).unwrap();
        assert!(repeat.placed.is_empty());
        assert_eq!(again.to_json().unwrap(), n.to_json().unwrap());
        n.decks[1].camber = 0.08;
        n.decks[0].edge_z = [0.85; 3];
        let w = n.workbench.as_mut().unwrap();
        let a = w.blocks.iter_mut().find(|b| b.id == 34).unwrap();
        a.size[0] += 4;
        n.refit_bound().unwrap();
        let ids = n.rail_index();
        let nb = n.member_at(&ids, b.id).unwrap();
        let np = n.member_at(&ids, p.id).unwrap();
        assert_eq!(nb.size[0], 55);
        assert_eq!(np.at[2], 85);
        assert_eq!(np.at[0], nb.at[0]);
        assert_eq!(np.end()[2], nb.at[2]);
        assert!(nb.at[2] < b.at[2]);
        let saved = n.to_json().unwrap();
        let mut next = Hull::from_json(&saved).unwrap();
        next.validate().unwrap();
        next.refit_bound().unwrap();
        assert_eq!(next.to_json().unwrap(), saved);
        next.workbench
            .as_mut()
            .unwrap()
            .blocks
            .retain(|p| p.id != 34);
        next.prune_members();
        next.validate().unwrap();
        assert!(!next
            .bindings
            .iter()
            .any(|link| matches!(link,Binding::Rail{id,..} if *id==b.id||*id==p.id)));
    }
    #[test]
    fn hatch_and_collisions_preserve_pattern() {
        let (mut h, r) = sample();
        h.decks[0].hatch = Some(super::super::DeckHatch {
            x: [-12.1, -11.6],
            y: [1.2, 1.8],
        });
        let (_, q) = h.with_long_run(r).unwrap();
        assert_eq!(q.posts, 3, "{:?}", q.skipped);
        assert!(q.skipped[0].1.contains("люк"));
        assert_eq!(
            q.placed
                .iter()
                .find(|p| p.kind == Component::Pillar)
                .unwrap()
                .at[0],
            -1042
        );
        assert!(h.with_long_run(LongRun { floor: 1, ..r }).is_err());
        assert!(h.with_long_run(LongRun { last: 20, ..r }).is_err());
        assert!(h.with_long_run(LongRun { offset_cm: 0, ..r }).is_err());
    }
    #[test]
    fn center_keelson_seats_on_keel_and_stops_at_shaft() {
        let (h, r) = sample();
        let k = LongRun {
            mode: Mode::Keelson,
            first: 25,
            last: 47,
            offset_cm: 0,
            pair: false,
            ..r
        };
        let (same, blocked) = h.with_long_run(k).unwrap();
        assert_eq!(h.to_json().unwrap(), same.to_json().unwrap());
        assert!(
            blocked.skipped[0].1.contains("№18"),
            "{:?}",
            blocked.skipped
        );
        let (mut n, report) = h.with_long_run(LongRun { first: 30, ..k }).unwrap();
        assert_eq!(report.placed.len(), 1, "{:?}", report.skipped);
        assert_eq!(report.placed[0].at[2], 32);
        n.workbench
            .as_mut()
            .unwrap()
            .blocks
            .iter_mut()
            .find(|p| p.id == 16)
            .unwrap()
            .size[2] += 2;
        n.refit_bound().unwrap();
        assert_eq!(n.workbench.unwrap().blocks.last().unwrap().at[2], 34);
    }

    #[test]
    fn side_and_bottom_fit_and_detach() {
        let (mut h, r) = sample();
        h.workbench.as_mut().unwrap().blocks.clear();
        h.workbench.as_mut().unwrap().links.clear();
        h.workbench.as_mut().unwrap().spans.clear();
        h.bindings.clear();
        let r = LongRun {
            mode: Mode::Stringer,
            first: 32,
            last: 40,
            ..r
        };
        let (n, q) = h.with_long_run(r).unwrap();
        assert_eq!(q.placed.len(), 2, "{:?}", q.skipped);
        assert!(q.placed[0].at[1] > 300 && q.placed[1].at[1] < -300);
        let (mut k, z) = n
            .with_long_run(LongRun {
                mode: Mode::Keelson,
                pair: false,
                offset_cm: 0,
                ..r
            })
            .unwrap();
        assert_eq!(z.placed.len(), 1, "{:?}", z.skipped);
        assert!(z.placed[0].at[2] < 10);
        let y = q.placed[0].at[1];
        for f in &mut k.frames {
            for v in &mut f.section {
                v.x *= 1.1;
            }
        }
        k.refit_bound().unwrap();
        assert!(k.workbench.as_ref().unwrap().blocks[0].at[1] > y);
    }

    #[test]
    fn curved_pair_follows_bow_and_refits() {
        let (h, r) = sample();
        let r = LongRun {
            mode: Mode::Bent,
            first: 44,
            last: 64,
            ..r
        };
        let (mut k, q) = h.with_long_run(r).unwrap();
        assert_eq!(q.placed.len(), 2, "{:?}", q.skipped);
        let b = &q.placed[0];
        let path = &q.paths[&b.id];
        assert!(path.horizontal && path.length > b.dimensions()[0] && path.mass > b.mass());
        // Диагонали треугольников обшивки на двух бортах могут различаться.
        let other = &q.paths[&q.placed[1].id];
        assert!((path.mass + other.mass - q.mass).abs() < 1e-7);
        assert!(path.center[1] > 0. && other.center[1] < 0.);
        for (pt, port) in path.top.iter().zip(&other.top) {
            let (l, r) = h.deck_horizontal_span(pt[0], 2.20).unwrap();
            assert!(port[1] - 0.08 >= l - 1e-7 && pt[1] + 0.08 <= r + 1e-7);
        }
        assert!(path.top[0][1] > path.top.last().unwrap()[1] + 0.5);
        assert!(path.inertia.iter().all(|i| *i > 0.));
        let copy = Hull::from_json(&k.to_json().unwrap()).unwrap();
        copy.validate().unwrap();
        for f in &mut k.frames {
            for v in &mut f.section {
                v.x *= 1.08;
            }
        }
        k.refit_bound().unwrap();
        assert!(k.deck_beams().unwrap()[&b.id].length > path.length);
        let mut obstruction = b.clone();
        obstruction.id = 5000;
        obstruction.at[1] = (path.top[0][1] * 100.) as i32;
        obstruction.size[0] = 10;
        k = copy;
        k.workbench.as_mut().unwrap().blocks.push(obstruction);
        assert!(k.deck_beams().is_err());
    }
}
