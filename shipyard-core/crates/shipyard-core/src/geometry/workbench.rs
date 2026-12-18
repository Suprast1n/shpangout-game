//! Разреженный чертёж. Один прямоугольный компонент занимает сразу
//! несколько ячеек. Оси задаются знаковой перестановкой 1, 2, 3.
use super::{Hull, Part, Stock, Tool};
use crate::{CoreError, Result};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

pub const GRID: f64 = 0.01;
fn default_gauge() -> u16 {
    6
}
fn upright(v: &[i32; 2]) -> bool {
    *v == [0; 2]
}
fn is_zero(v: &u16) -> bool {
    *v == 0
}
fn is_default_gauge(g: &u16) -> bool {
    *g == 6
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Component {
    Block,
    Solid,
    Girder,
    Keel,
    Beam,
    Webframe,
    Pillar,
    Door,
    Window,
    Hatch,
    Stairs,
    Decor,
    Pump,
    Battery,
    Switch,
    Light,
    Valve,
    Motor,
    Shaft,
    Sensor,
    Display,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Block {
    #[serde(default, skip_serializing_if = "upright")]
    pub tip: [i32; 2],
    pub id: u32,
    pub kind: Component,
    #[serde(default = "default_gauge", skip_serializing_if = "is_default_gauge")]
    pub gauge_mm: u16,
    /// Искусственное препятствие при закрытии водонепроницаемой двери.
    #[serde(default, skip_serializing_if = "is_zero")]
    pub door_gap_mm: u16,
    pub at: [i32; 3],
    pub size: [i32; 3],
    pub axes: [i8; 3],
    pub material: Stock,
    pub colors: [String; 6],
    pub glow: [bool; 6],
    pub name: String,
    pub limit: f64,
    pub active: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Channel {
    Bool,
    Number,
    Composite,
    Power,
    Fluid,
    Steam,
    Air,
    Torque,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Link {
    pub a: u32,
    pub b: u32,
    pub channel: Channel,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Workbench {
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub spans: Vec<super::Span>,
    pub bounds: [i32; 3],
    pub step_cm: u16,
    pub blocks: Vec<Block>,
    pub links: Vec<Link>,
}
impl Component {
    pub fn is_solid(self) -> bool {
        matches!(self, Self::Block | Self::Solid)
    }
}
impl Block {
    pub fn end(&self) -> [i32; 3] {
        std::array::from_fn(|i| self.at[i] + self.size[i])
    }
    pub fn center(&self) -> [f64; 3] {
        self.center_at(0.5)
    }
    pub fn center_at(&self, t: f64) -> [f64; 3] {
        std::array::from_fn(|i| {
            GRID * (f64::from(self.at[i])
                + if i == 2 {
                    f64::from(self.size[i]) * t
                } else {
                    f64::from(self.size[i]) * 0.5 + f64::from(self.tip[i]) * t
                })
        })
    }
    pub fn dimensions(&self) -> [f64; 3] {
        self.size.map(|v| GRID * v as f64)
    }
    /// Масса условной панели на каждый шаг толщины блока. Единая
    /// плотность для разбиения одного блока на произвольное число частей.
    pub fn mass(&self) -> f64 {
        if self.kind == Component::Solid {
            return self.dimensions().iter().product::<f64>() * self.material.properties().density;
        }
        if let Ok(Some(profile)) = self.profile() {
            return profile.area * profile.length * self.material.properties().density;
        }
        self.size.iter().map(|&s| s as f64).product::<f64>() * GRID.powi(3) / 0.25
            * self.material.surface_density()
    }

    fn supports(&self, channel: Channel) -> bool {
        use Component::*;
        match channel {
            Channel::Bool => matches!(
                self.kind,
                Switch | Door | Hatch | Light | Pump | Valve | Motor | Display | Sensor
            ),
            Channel::Number | Channel::Composite => {
                matches!(self.kind, Sensor | Display | Motor | Valve | Pump)
            }
            Channel::Power => matches!(
                self.kind,
                Battery | Light | Motor | Pump | Sensor | Display | Switch
            ),
            Channel::Fluid | Channel::Steam => matches!(self.kind, Pump | Valve | Motor),
            Channel::Air => matches!(self.kind, Valve | Pump),
            Channel::Torque => matches!(self.kind, Shaft | Motor | Pump),
        }
    }
}

impl Workbench {
    pub fn validate(&self) -> Result<()> {
        if self.step_cm == 0 || self.bounds.iter().any(|&v| v <= 0) {
            return Err(CoreError::Invalid("неверный габарит верфи"));
        }
        let mut ids = BTreeMap::new();
        for b in &self.blocks {
            b.profile()?;
            if !upright(&b.tip) && (b.kind != Component::Pillar || b.axes[0].unsigned_abs() != 3) {
                return Err(CoreError::Invalid("наклон доступен только для стоек"));
            }

            if b.door_gap_mm > 200 || (b.door_gap_mm != 0 && b.kind != Component::Door) {
                return Err(CoreError::Invalid("зазор двери должен быть от 0 до 200 мм"));
            }
            if ids.insert(b.id, b).is_some() {
                return Err(CoreError::Invalid("повтор номера блока"));
            }
            let mut axes = b.axes.map(i8::unsigned_abs);
            axes.sort();
            if axes != [1, 2, 3]
                || !(0. ..=180.).contains(&b.limit)
                || b.colors
                    .iter()
                    .any(|s| s.len() != 6 || !s.bytes().all(|c| c.is_ascii_hexdigit()))
            {
                return Err(CoreError::Invalid("проверьте оси, цвета и угол детали"));
            }
            for i in 0..3 {
                let min = if i == 2 { 0 } else { -self.bounds[i] / 2 };
                let tip = i64::from(b.at[i]) + i64::from(b.tip.get(i).copied().unwrap_or_default());
                if tip < i64::from(min)
                    || tip + i64::from(b.size[i]) > i64::from(min + self.bounds[i])
                    || b.size[i] <= 0
                    || b.at[i] < min
                    || b.at[i]
                        .checked_add(b.size[i])
                        .map_or(true, |v| v > min + self.bounds[i])
                {
                    return Err(CoreError::Invalid("деталь выходит за границы верфи"));
                }
            }
        }
        for post in self.blocks.iter().filter(|p| !upright(&p.tip)) {
            for other in &self.blocks {
                if post.id != other.id && super::span::post_collision(post, other) {
                    return Err(CoreError::Invalid("наклонная стойка пересекает деталь"));
                }
            }
        }
        let mut order: Vec<_> = self.blocks.iter().filter(|b| upright(&b.tip)).collect();
        order.sort_by_key(|b| b.at[0]);
        for (i, b) in order.iter().enumerate() {
            let end = b.end();
            for c in order[i + 1..].iter().take_while(|c| c.at[0] < end[0]) {
                if (1..3).all(|k| c.at[k] < end[k] && b.at[k] < c.end()[k]) {
                    return Err(CoreError::Invalid("это место уже занято"));
                }
            }
        }
        self.span_boxes()?;
        let mut seen = BTreeSet::new();
        for l in &self.links {
            if l.a == l.b
                || !seen.insert((l.a.min(l.b), l.a.max(l.b), l.channel))
                || ![l.a, l.b]
                    .iter()
                    .all(|id| ids.get(id).is_some_and(|b| b.supports(l.channel)))
            {
                return Err(CoreError::Invalid(
                    "несовместимые порты или повтор соединения",
                ));
            }
        }
        Ok(())
    }

    pub fn connected(&self, id: u32, channel: Channel, source: Component) -> bool {
        let mut seen = BTreeSet::from([id]);
        let mut pending = vec![id];
        while let Some(node) = pending.pop() {
            for link in &self.links {
                if link.channel != channel || (link.a != node && link.b != node) {
                    continue;
                }
                let other = if link.a == node { link.b } else { link.a };
                if seen.insert(other) {
                    pending.push(other);
                }
            }
        }
        self.blocks
            .iter()
            .any(|b| seen.contains(&b.id) && b.kind == source && b.active)
    }

    pub fn hydraulic_parts(&self, parts: &mut Vec<Part>) {
        use Component::*;
        for block in &self.blocks {
            let a = block.at.map(|v| v as f64 * GRID);
            let mut b = block.end().map(|v| v as f64 * GRID);
            let material = block.material;
            let kind = match block.kind {
                Block | Solid => {
                    // Два горизонтальных сечения ограничивают твёрдый объём.
                    // Между ними ячейки нет, поэтому нет и боковых проходов.
                    for z in [a[2], b[2]] {
                        parts.push(Part {
                            kind: Tool::Floor,
                            a: [a[0], a[1], z],
                            b: [b[0], b[1], z],
                            material,
                        });
                    }
                    continue;
                }
                Window | Door => {
                    let axis = usize::from(block.size[1] < block.size[0]);
                    b[axis] = a[axis];
                    if block.kind == Door {
                        Tool::Door
                    } else {
                        Tool::Window
                    }
                }
                Hatch | Stairs => {
                    b[2] = a[2];
                    match block.kind {
                        Hatch => Tool::Hatch,
                        _ => Tool::Stairs,
                    }
                }
                Pump => {
                    if !self.connected(block.id, Channel::Power, Battery) {
                        continue;
                    }
                    let center = block.center();
                    parts.push(Part {
                        kind: Tool::Pump,
                        a: center,
                        b: center,
                        material,
                    });
                    continue;
                }
                _ => continue,
            };
            parts.push(Part {
                kind,
                a,
                b,
                material,
            });
        }
    }
}

impl Hull {
    pub fn equipment_load(&self) -> (f64, [f64; 3]) {
        let (mut mass, mut moment) = super::panel_load(&self.parts);
        if self.lofted_shell.is_some() {
            for (extra, extra_moment) in [self.lofted_member_load(), self.lofted_shell_load()] {
                mass += extra;
                for (total, m) in moment.iter_mut().zip(extra_moment) {
                    *total += m;
                }
            }
        }
        for deck in &self.decks {
            let (extra, extra_moment) = deck.load();
            mass += extra;
            for (total, m) in moment.iter_mut().zip(extra_moment) {
                *total += m;
            }
        }
        if let Some(w) = &self.workbench {
            for span in w.span_boxes().unwrap_or_default() {
                mass += span.mass;
                for (sum, c) in moment.iter_mut().zip(span.center) {
                    *sum += c * span.mass;
                }
            }
            for b in &w.blocks {
                let m = b.mass();
                mass += m;
                for (sum, c) in moment.iter_mut().zip(b.center()) {
                    *sum += c * m;
                }
            }
        }
        (mass, moment)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{flooding::FloodingNetwork, hydrostatics::design_float};

    fn sample() -> Workbench {
        Workbench {
            spans: vec![],
            bounds: [4000, 1000, 1000],
            step_cm: 25,
            blocks: vec![Block {
                id: 1,
                kind: Component::Block,
                gauge_mm: 6,
                tip: [0; 2],
                door_gap_mm: 0,
                at: [0, -300, 0],
                size: [25, 600, 300],
                axes: [1, 2, 3],
                material: Stock::Steel,
                colors: std::array::from_fn(|_| "dedede".into()),
                glow: [false; 6],
                name: "Стена".into(),
                limit: 90.,
                active: false,
            }],
            links: vec![],
        }
    }

    #[test]
    fn changing_snap_does_not_resize_the_construction() {
        let mut h = Hull::barge("тест", 20., 6., 3., 11);
        let mut w = sample();
        h.workbench = Some(w.clone());
        let before = design_float(&h).unwrap().1;
        for step in [1, 5, 10, 20, 25, 50, 100] {
            w.step_cm = step;
            h.workbench = Some(w.clone());
            assert_eq!(before, design_float(&h).unwrap().1);
            let restored = Hull::from_json(&h.to_json().unwrap()).unwrap();
            assert_eq!(h, restored);
            let net = FloodingNetwork::from_design(&restored, 1.).unwrap();
            assert_eq!(net.compartments.len(), 2);
            assert!(!net
                .openings
                .iter()
                .any(|o| o.kind == crate::flooding::OpeningKind::Passage));
            let v: f64 = net.compartments.iter().map(|c| c.volume()).sum();
            assert!((v - 355.5).abs() < 1e-8);
        }
    }

    #[test]
    fn door_command_operates_every_slice_and_decor_leaves_the_gap_open() {
        let mut h = Hull::barge("тест", 20., 6., 3., 11);
        let mut w = sample();
        w.blocks[0].kind = Component::Door;
        w.blocks.push(Block {
            id: 2,
            kind: Component::Decor,
            size: [5, 5, 5],
            at: [50, 0, 50],
            ..w.blocks[0].clone()
        });
        h.parts.push(Part {
            kind: Tool::Floor,
            a: [-10., -3., 3.],
            b: [0., 0., 3.],
            material: Stock::Wood,
        });
        h.workbench = Some(w);
        let mut n = FloodingNetwork::from_design(&h, 1.).unwrap();
        let indices: Vec<_> = n
            .openings
            .iter()
            .enumerate()
            .filter(|(_, o)| o.component_id == Some(1))
            .map(|(i, _)| i)
            .collect();
        assert_eq!(indices.len(), 2);
        assert!(indices.iter().all(|i| !n.openings[*i].open));
        crate::simulation::Order::SetOpening {
            index: indices[0],
            open: true,
        }
        .apply(&mut n);
        assert!(indices.iter().all(|i| n.openings[*i].open));
    }

    #[test]
    fn no_overlaps_or_dangling_links_and_power_reaches_pump() {
        let mut w = sample();
        w.blocks[0].size = [25, 25, 25];
        w.blocks[0].kind = Component::Pump;
        w.links.push(Link {
            a: 1,
            b: 2,
            channel: Channel::Power,
        });
        assert!(w.validate().is_err());
        w.blocks.push(Block {
            id: 2,
            kind: Component::Battery,
            active: true,
            ..w.blocks[0].clone()
        });
        assert!(w.validate().is_err());
        w.blocks[1].at[0] = 25;
        assert!(w.validate().is_ok());
        let mut h = Hull::barge("тест", 20., 6., 3., 11);
        h.workbench = Some(w.clone());
        assert_eq!(FloodingNetwork::from_design(&h, 1.).unwrap().pumps.len(), 1);
        w.links.clear();
        h.workbench = Some(w.clone());
        assert!(FloodingNetwork::from_design(&h, 1.)
            .unwrap()
            .pumps
            .is_empty());
        w.blocks[1].at[0] = i32::MAX;
        assert!(w.validate().is_err());
    }
}
