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
    Boiler,
    Bunker,
    Uptake,
    Stack,
    SteamEngine,
    Condenser,
    Shaft,
    Propeller,
    Sensor,
    Display,
}

#[derive(Debug, Default, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DriveChannel {
    #[default]
    Auto,
    Port,
    Center,
    Starboard,
}

impl DriveChannel {
    fn is_auto(&self) -> bool { *self == Self::Auto }

    pub fn index(self, y: f64) -> usize {
        match self {
            Self::Port => 0,
            Self::Center => 1,
            Self::Starboard => 2,
            Self::Auto if y < -0.2 => 0,
            Self::Auto if y > 0.2 => 2,
            Self::Auto => 1,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct DriveSettings {
    pub diameter_cm: u16,
    #[serde(default)]
    pub pitch_cm: u16,
    #[serde(default)]
    pub blades: u8,
    #[serde(default)]
    pub yaw_deg: i16,
    #[serde(default)]
    pub tilt_deg: i16,
    #[serde(default)]
    pub length_cm: u32,
    #[serde(default)]
    pub left_hand: bool,
    #[serde(default, skip_serializing_if = "DriveChannel::is_auto")]
    pub channel: DriveChannel,
}

/// Округлые силуэты палубного декора; размеры блока остаются редактируемыми.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DecorProfile {
    Mast,
    Funnel,
    FunnelTop,
    Vent,
    Winch,
    Boat,
    Roof,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Block {
    #[serde(default, skip_serializing_if = "upright")]
    pub tip: [i32; 2],
    pub id: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub drive: Option<DriveSettings>,
    pub kind: Component,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub decor_profile: Option<DecorProfile>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub coal_pct: Option<u8>,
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

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SteamPipe {
    pub via_cm: Vec<[i32; 3]>,
    pub diameter_mm: u16,
    pub open: bool,
    /// Общий коллектор на входе машины с обратным клапаном на этой ветви.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub header: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Link {
    pub a: u32,
    pub b: u32,
    pub channel: Channel,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pipe: Option<SteamPipe>,
    /// Всасывающая линия парового насоса. Последняя точка — приёмник.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bilge: Option<BilgePipe>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BilgePipe {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub manifold: Option<Manifold>,
    pub via_cm: Vec<[i32; 3]>,
    pub diameter_mm: u16,
    pub open: bool,
}

/// Совпадающие координаты распределительной коробки соединяют помпы.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Manifold {
    pub junction_cm: [i32; 3],
    pub open: bool,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub branches: Vec<SuctionBranch>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SuctionBranch {
    pub via_cm: Vec<[i32; 3]>,
    pub diameter_mm: u16,
    pub open: bool,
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
    pub fn drive_axis(&self) -> [f64; 3] {
        let d = self.drive;
        let (sy, cy) = f64::from(d.map_or(0, |p| p.yaw_deg)).to_radians().sin_cos();
        let (st, ct) = f64::from(d.map_or(0, |p| p.tilt_deg)).to_radians().sin_cos();
        let mut axis = [0.0; 3];
        for (code, weight) in self.axes.into_iter().zip([ct*cy, ct*sy, st]) {
            if (1..=3).contains(&code.unsigned_abs()) {
                axis[code.unsigned_abs() as usize - 1] = f64::from(code.signum()) * weight;
            }
        }
        axis
    }

    pub fn drive_length(&self) -> f64 {
        if let Some(d) = self.drive {
            if self.kind == Component::Propeller {
                let dia=f64::from(d.diameter_cm);
                return (0.50*dia+0.40*(f64::from(d.pitch_cm)-1.6*dia).max(0.0)).ceil()*GRID;
            }
            if d.length_cm > 0 {
                return f64::from(d.length_cm)*GRID;
            }
        }
        let code = self.axes[0].unsigned_abs();
        if (1..=3).contains(&code) { self.dimensions()[usize::from(code)-1] } else { 0.0 }
    }

    fn drive_footprint(&self, diameter_cm: u16) -> [i32; 3] {
        let length = self.drive_length() / GRID;
        let axis = self.drive_axis();
        axis.map(|v| ((length*v.abs() + f64::from(diameter_cm)*(1.-v*v).max(0.).sqrt() - 1e-8).ceil() as i32).max(1))
    }

    pub fn mass(&self) -> f64 {
        if let Some(p) = self.plant_load() { return p.mass; }
        if let Some(d) = self.drive {
            let diameter = f64::from(d.diameter_cm)*GRID;
            let density = self.material.properties().density;
            if self.kind == Component::Shaft {
                return std::f64::consts::PI * (diameter * 0.5).powi(2) * self.drive_length() * density;
            }
            if self.kind == Component::Propeller {
                return 0.025 * diameter.powi(3) * density * (f64::from(d.blades) / 4.0);
            }
        }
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
            Channel::Fluid | Channel::Steam => matches!(self.kind, Pump | Valve | Motor | Boiler | SteamEngine | Condenser),
            Channel::Air => matches!(self.kind, Valve | Pump),
            Channel::Torque => matches!(self.kind, Shaft | Propeller | Motor | Pump | SteamEngine),
        }
    }
}

impl Workbench {
    pub(super) fn validate_members(&self) -> Result<()> {
        if self.step_cm == 0 || self.bounds.iter().any(|&v| v <= 0) {
            return Err(CoreError::Invalid("неверный габарит верфи"));
        }
        let mut ids = BTreeMap::new();
        for b in &self.blocks {
            b.profile()?;
            b.check_plant_size()?;
            if b.decor_profile.is_some() && b.kind != Component::Decor {
                return Err(CoreError::Invalid("округлый профиль доступен только декору"));
            }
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
            if b.kind == Component::Propeller && b.drive.is_none() {
                return Err(CoreError::Invalid("у винта нет параметров"));
            }
            if let Some(d) = b.drive {
                if !matches!(b.kind, Component::Shaft | Component::Propeller)
                    || !(4..=1500).contains(&d.diameter_cm)
                    || (b.kind == Component::Propeller
                        && (!(4..=2000).contains(&d.pitch_cm) || !(2..=8).contains(&d.blades)))
                    || d.yaw_deg.unsigned_abs() > 80 || d.tilt_deg.unsigned_abs() > 80
                    || (b.kind == Component::Shaft && !(4..=100_000).contains(&d.length_cm))
                    || (0..3).any(|i| (i64::from(b.size[i]) - i64::from(b.drive_footprint(d.diameter_cm)[i])).abs() > 1)
                {
                    return Err(CoreError::Invalid("проверьте диаметр, шаг, лопасти и габарит движителя"));
                }
            }
            for i in 0..3 {
                let min = if i == 2 && b.drive.is_none() { 0 } else { -self.bounds[i] / 2 };
                let max = if i == 2 { self.bounds[i] } else { min + self.bounds[i] };
                let tip = i64::from(b.at[i]) + i64::from(b.tip.get(i).copied().unwrap_or_default());
                if tip < i64::from(min)
                    || tip + i64::from(b.size[i]) > i64::from(max)
                    || b.size[i] <= 0
                    || b.at[i] < min
                    || b.at[i]
                        .checked_add(b.size[i])
                        .map_or(true, |v| v > max)
                {
                    return Err(CoreError::Invalid("деталь выходит за границы верфи"));
                }
            }
        }
        if self.blocks.iter().filter(|b| b.kind == Component::Propeller).count() > 32 {
            return Err(CoreError::Invalid("не более 32 гребных винтов на проект"));
        }
        let mut suction = BTreeSet::new();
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
            if let Some(pipe) = &l.bilge {
                let (a, b) = (ids[&l.a], ids[&l.b]);
                let (pump, boiler) = if a.kind == Component::Pump {
                    (a, b)
                } else {
                    (b, a)
                };
                if l.channel != Channel::Steam
                    || pump.kind != Component::Pump
                    || boiler.kind != Component::Boiler
                    || !suction.insert(pump.id)
                    || self.links.iter().any(|other| {
                        matches!(other.channel, Channel::Power | Channel::Fluid)
                            && (other.a == pump.id || other.b == pump.id)
                    })
                {
                    return Err(CoreError::Invalid(
                        "для осушения нужен отдельный насос с подачей от одного котла",
                    ));
                }
                if !(30..=250).contains(&pipe.diameter_mm) || !(1..=64).contains(&pipe.via_cm.len())
                {
                    return Err(CoreError::Invalid(
                        "диаметр 30–250 мм, от 1 до 64 точек всасывающей трубы",
                    ));
                }
                let mut start = pump.center();
                let mut routes = vec![&pipe.via_cm];
                if let Some(m) = &pipe.manifold {
                    if m.branches.len() >= 16
                        || m.junction_cm.iter().enumerate().any(|(axis, &v)| {
                            let lo = if axis == 2 { 0 } else { -self.bounds[axis] / 2 };
                            v < lo || v > lo + self.bounds[axis]
                        })
                    {
                        return Err(CoreError::Invalid(
                            "проверьте положение коробки и число приёмников (до 16 на насос)",
                        ));
                    }
                    let joint = m.junction_cm.map(|v| f64::from(v) * GRID);
                    if (0..3).map(|k| (joint[k] - start[k]).powi(2)).sum::<f64>() < 0.00249999 {
                        return Err(CoreError::Invalid(
                            "от насоса до коробки нужно не менее 5 см",
                        ));
                    }
                    start = joint;
                    for branch in &m.branches {
                        if !(30..=250).contains(&branch.diameter_mm)
                            || !(1..=64).contains(&branch.via_cm.len())
                        {
                            return Err(CoreError::Invalid(
                                "неверный диаметр или число точек ветви осушения",
                            ));
                        }
                        routes.push(&branch.via_cm);
                    }
                }
                for route in routes {
                    let mut last = start;
                    for xyz in route {
                        let pos = xyz.map(|v| f64::from(v) * GRID);
                        if (0..3).any(|axis| {
                            let lo = if axis == 2 { 0 } else { -self.bounds[axis] / 2 };
                            xyz[axis] < lo || xyz[axis] > lo + self.bounds[axis]
                        }) || (0..3).map(|k| (pos[k] - last[k]).powi(2)).sum::<f64>() < 0.00249999
                        {
                            return Err(CoreError::Invalid("проверьте границы верфи и шаг между точками всасывающей трубы (от 5 см)"));
                        }
                        last = pos;
                    }
                }
            }
            if let Some(pipe) = &l.pipe {
                let (a,b) = (ids[&l.a], ids[&l.b]);
                let (boiler,engine) = if a.kind==Component::Boiler {(a,b)} else {(b,a)};
                if l.channel != Channel::Steam || boiler.kind != Component::Boiler
                    || engine.kind != Component::SteamEngine {
                    return Err(CoreError::Invalid("паропровод должен соединять котёл с машиной"));
                }
                if !(15..=350).contains(&pipe.diameter_mm) || pipe.via_cm.len()>64 {
                    return Err(CoreError::Invalid("диаметр 15–350 мм, не более 64 промежуточных точек"));
                }
                if pipe.via_cm.iter().any(|p| (0..3).any(|axis| {
                    let lo=if axis==2 {0} else {-self.bounds[axis]/2};
                    p[axis]<lo || p[axis]>lo+self.bounds[axis]
                })) || pipe.points(boiler, engine).windows(2).any(|s| (s[0]-s[1]).norm()<0.049999) {
                    return Err(CoreError::Invalid("проверьте границы верфи и шаг между точками трубы (от 5 см)"));
                }
            }
        }
        Ok(())
    }

    pub fn validate(&self) -> Result<()> {
        self.validate_members()?;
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
        Ok(())
    }

    /// Связь соосного активного вала с винтом по месту установки. При
    /// равных зазорах выбор по ID, независимо от порядка блоков.
    pub fn shaft_for(&self, prop: &Block) -> Option<&Block> {
        use crate::hydrostatics::Vec3;
        let settings = prop.drive?;
        if prop.kind != Component::Propeller || !prop.active {
            return None;
        }
        let axis = Vec3::from(prop.drive_axis());
        let center = Vec3::from(prop.center());
        let mut best: Option<(f64, &Block)> = None;
        for shaft in self.blocks.iter().filter(|b| b.kind == Component::Shaft && b.active && b.drive.is_some()) {
            let Some(d) = shaft.drive else { continue; };
            let line = Vec3::from(shaft.drive_axis());
            if line.dot(&axis).abs() < 0.999 {
                continue;
            }
            let half = 0.5 * shaft.drive_length();
            let origin = Vec3::from(shaft.center());
            let dia = f64::from(d.diameter_cm) * GRID;
            if dia > f64::from(settings.diameter_cm) * GRID * 0.85 {
                continue;
            }
            for end in [origin - line * half, origin + line * half] {
                let delta = end - center;
                let axial = delta.dot(&axis);
                let lateral = (delta - axis * axial).norm();
                if axial.abs() > 0.5 * prop.drive_length() + (0.32 * dia).max(0.06)
                    || lateral > (0.60 * dia).clamp(0.035, 0.18)
                {
                    continue;
                }
                let gap = delta.norm_squared();
                if best.is_none_or(|(g, b)| gap < g || (gap == g && shaft.id < b.id)) {
                    best = Some((gap, shaft));
                }
            }
        }
        best.map(|(_, b)| b)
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
                            seam_rows: 0,
                            gauge_mm: None,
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
                        seam_rows: 0,
                        gauge_mm: None,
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
                seam_rows: 0,
                gauge_mm: None,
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
        let (mut mass, mut moment) = super::part::panels(&self.parts,self.fit_walls.then_some(self), |_| {});
        if self.lofted_shell.is_some() {
            for (extra, extra_moment) in [self.lofted_member_load(), self.lofted_shell_load()] {
                mass += extra;
                for (total, m) in moment.iter_mut().zip(extra_moment) {
                    *total += m;
                }
            }
        }
        for deck in &self.decks {
            let (extra, extra_moment) = deck.load_on(Some(self));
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
            let beams = self.deck_beams().unwrap_or_default();
            for b in &w.blocks {
                let (m, center) = beams.get(&b.id).map_or_else(|| (b.mass(), b.load_center()), |q| (q.mass, q.center));
                mass += m;
                for (sum, c) in moment.iter_mut().zip(center) {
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
                drive: None,
                id: 1,
                coal_pct: None,
                decor_profile: None,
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
            drive: None,
            id: 2,
            coal_pct: None,
            decor_profile: None,
            kind: Component::Decor,
            size: [5, 5, 5],
            at: [50, 0, 50],
            ..w.blocks[0].clone()
        });
        h.parts.push(Part {
            seam_rows: 0,
            gauge_mm: None,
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
            pipe: None,
            bilge: None,
            a: 1,
            b: 2,
            channel: Channel::Power,
        });
        assert!(w.validate().is_err());
        w.blocks.push(Block {
            drive: None,
            id: 2,
            coal_pct: None,
            decor_profile: None,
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
