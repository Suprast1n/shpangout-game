//! Профили на переборках. На одном шаге вода нагружает лист один раз.
//! Меняется путь передачи нагрузки, но не масса воды или сила на корпусе.
use super::{FloodingNetwork, Opening, SteelPanel};
use crate::{
    geometry::{Block, Component, Hull, Part, WallLayout},
    materials::Material,
    CoreError, Result,
};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

mod seams;
mod skin;
pub use skin::SkinLayout;
mod transfer;
const EPS: f64 = 1e-7;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Brace {
    pub id: u32,
    pub axis: usize,
    pub post: bool,
    pub at: f64,
    pub length: f64,
    pub inertia: f64,
    /// Момент образования пластического шарнира и предел местной устойчивости.
    pub plastic_nm: f64,
    pub local_nm: Option<f64>,
    pub failed_at: Option<f64>,
    pub failure_force_n: f64,
    #[serde(skip)]
    pub force_n: f64,
}

impl Brace {
    /// Нормаль к листу выбирает плоскость изгиба двутавра или коробки.
    pub fn from_profile(b: &Block, axis: usize) -> Result<Self> {
        let invalid = CoreError::Invalid("проверьте сечение опоры переборки");
        let Some(p) = b.profile()? else {
            return Err(invalid);
        };
        if axis > 1 || p.axes[0] == axis || b.material != crate::geometry::Stock::Steel {
            return Err(invalid);
        }
        let post = p.axes[0] == 2;
        let t = f64::from(b.gauge_mm) * 0.001;
        let (w, h) = (p.width, p.height);
        let strong = p.axes[2] == axis;
        let (inertia, depth) = if strong { (p.iw, h) } else { (p.ih, w) };
        let tube = b.kind == Component::Pillar;
        let web = h - 2. * t;
        let zp = if tube {
            let breadth = if strong { w } else { h };
            (breadth * depth.powi(2) - (breadth - 2. * t) * (depth - 2. * t).powi(2)) / 4.
        } else if strong {
            (w * h * h - (w - t) * web * web) / 4.
        } else {
            (2. * t * w * w + web * t * t) / 4.
        };
        // Сжатая полка с опёртыми кромками либо свес с одной свободной.
        // Для изгиба двутавра в слабой плоскости равномерного сжатия нет.
        let (c, k) = if tube {
            ((if strong { w } else { h }) - 2. * t, 4.)
        } else {
            ((w - t) * 0.5, 0.43)
        };
        let steel = Material::STEEL;
        let critical = k * std::f64::consts::PI.powi(2) * steel.young / (12. * (1. - 0.3 * 0.3))
            * (t / c).powi(2);
        let local_nm = ((tube || strong) && critical < steel.yield_strength)
            .then_some(critical * 2. * inertia / depth);
        Ok(Self {
            id: b.id,
            axis,
            post,
            at: b.center()[if post { 1 - axis } else { 2 }],
            length: p.length,
            inertia,
            plastic_nm: steel.yield_strength * zp,
            local_nm,
            force_n: 0.,
            failure_force_n: 0.,
            failed_at: None,
        })
    }

    pub fn capacity_n(&self) -> f64 {
        8. * self.local_nm.unwrap_or(self.plastic_nm) / self.length
    }

    pub fn deflection_m(&self) -> f64 {
        self.force_n * self.compliance()
    }

    fn compliance(&self) -> f64 {
        5. * self.length.powi(3) / (384. * Material::STEEL.young * self.inertia)
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct Wall {
    axis: usize,
    fixed: Vec<f64>,
    height: [f64; 2],
    members: Vec<usize>,
    panels: Vec<usize>,
    #[serde(skip)]
    accepted: Option<skin::Shape>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Bracing {
    pub members: Vec<Brace>,
    walls: Vec<Wall>,
    /// Старые записи сохраняют прежнюю вместимость и ход испытания.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub(super) coupled: bool,
    /// Отдельный признак для повторов до совместного расчёта с настилом.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub(super) local: bool,
    /// В прежних рецептах трещина определяла только расход воды.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub(super) weld_paths: bool,
    #[serde(skip)]
    runs: Option<Vec<Vec<seams::Strip>>>,
    /// Коэффициенты влияния постоянны между отказами.
    #[serde(skip)]
    links: Option<Vec<transfer::Link>>,
}

impl Bracing {
    pub fn is_empty(&self) -> bool {
        self.walls.is_empty()
    }

    pub(super) fn compile(
        hull: &Hull,
        parts: &[Part],
        layouts: &mut [Option<WallLayout>],
    ) -> Result<Self> {
        let mut data = Self::default();
        let Some(bench) = &hull.workbench else {
            return Ok(data);
        };
        let mut found = BTreeMap::new();
        for (p, layout) in parts.iter().zip(layouts) {
            let Some(layout) = layout else { continue };
            if layout.members.is_empty() {
                continue;
            }
            let axis = usize::from(p.a[1] == p.b[1]);
            let mut members = Vec::new();
            for &i in &layout.members {
                let b = &bench.blocks[i];
                let key = (b.id, axis);
                let idx = if let Some(&j) = found.get(&key) {
                    j
                } else {
                    let j = data.members.len();
                    data.members.push(Brace::from_profile(b, axis)?);
                    found.insert(key, j);
                    j
                };
                members.push(idx);
            }
            members.sort_by_key(|&j| data.members[j].id);
            layout.frame_slot = Some(data.walls.len());
            data.walls.push(Wall {
                axis,
                fixed: layout.fixed.clone(),
                height: [p.a[2], p.b[2]],
                members,
                panels: Vec::new(),
                accepted: None,
            });
        }
        data.coupled = !data.walls.is_empty();
        data.weld_paths = data.coupled;
        Ok(data)
    }

    pub(super) fn bind(&mut self, slot: usize, panel: usize) {
        self.walls[slot].panels.push(panel);
    }

    pub(super) fn validate(&self, n: &FloodingNetwork) -> Result<()> {
        let mut used = BTreeSet::new();
        let mut ids = BTreeSet::new();
        let invalid = CoreError::Invalid("проверьте опоры, пролёты и швы переборки");
        for m in &self.members {
            if m.axis > 1
                || !ids.insert((m.id, m.axis))
                || !m.at.is_finite()
                || !(0.001..=1e5).contains(&m.length)
                || !(1e-18..=1e12).contains(&m.inertia)
                || !(1e-9..=1e24).contains(&m.plastic_nm)
                || m.local_nm
                    .is_some_and(|v| !(1e-12..=m.plastic_nm).contains(&v))
                || !m.failure_force_n.is_finite()
                || m.failed_at.is_some_and(|v| !(0. ..=n.time).contains(&v))
            {
                return Err(invalid);
            }
        }
        for w in &self.walls {
            let edges = |x: &[f64]| {
                x.len() >= 2
                    && x.iter().all(|v| v.is_finite())
                    && x.windows(2).all(|p| p[1] - p[0] > EPS)
            };
            if w.axis > 1 || !edges(&w.fixed) || !edges(&w.height) {
                return Err(invalid);
            }
            let mut seen = BTreeSet::new();
            for &j in &w.members {
                let Some(m) = self.members.get(j) else {
                    return Err(invalid);
                };
                let bounds: &[f64] = if m.post { &w.fixed } else { &w.height };
                if !seen.insert(j)
                    || m.axis != w.axis
                    || m.at <= bounds[0]
                    || m.at >= bounds[bounds.len() - 1]
                {
                    return Err(invalid);
                }
            }
            for &j in &w.panels {
                let Some(p) = n.panels.get(j) else {
                    return Err(invalid);
                };
                if !used.insert(j) || p.axis != w.axis {
                    return Err(invalid);
                }
                let o = &n.openings[p.seam];
                let Some(xy) = o.xy else { return Err(invalid) };
                let x = xy[1 - w.axis];
                if x <= w.fixed[0] || x >= w.fixed[w.fixed.len() - 1] {
                    return Err(invalid);
                }
            }
        }
        Ok(())
    }

    pub(super) fn hash(&self, mix: &mut impl FnMut(u64)) {
        if self.local {
            mix(0x6465636b3031);
        }
        if self.coupled {
            mix(0x736b696e3031);
            for w in &self.walls {
                if let Some(s) = &w.accepted {
                    s.hash(mix);
                }
            }
        }
        for m in &self.members {
            mix(0x627261636531);
            mix(m.id as u64);
            mix(m.axis as u64);
            mix(m.post as u64);
            for v in [
                m.at,
                m.length,
                m.inertia,
                m.plastic_nm,
                m.local_nm.unwrap_or(0.),
                m.failed_at.unwrap_or(-1.),
                m.failure_force_n,
            ] {
                mix(v.to_bits());
            }
        }
        for w in &self.walls {
            mix(0x77616c6c31);
            mix(w.axis as u64);
            mix(w.fixed.len() as u64);
            for v in w.fixed.iter().chain(&w.height) {
                mix(v.to_bits());
            }
            for ids in [&w.members, &w.panels] {
                mix(ids.len() as u64);
                for &id in ids {
                    mix(id as u64);
                }
            }
        }
    }

    pub(super) fn resolve(
        &mut self,
        panels: &mut [SteelPanel],
        openings: &[Opening],
        time: f64,
        history: &mut Vec<(f64, String)>,
    ) {
        // Берём состояние кромок на начало такта. Рост новой трещины
        // учитывается на следующем такте, даже если стойки отказали каскадом.
        if self.weld_paths {
            let mut torn = false;
            for p in &mut *panels {
                p.transfer_pa = 0.;
                torn |= p.weld.as_ref().is_some_and(|w| w.half_m > 0.);
            }
            if torn {
                for run in self
                    .runs
                    .get_or_insert_with(|| seams::compile(&self.walls, panels, openings))
                {
                    seams::solve(run, panels);
                }
            }
        }
        let share = |panels: &mut [SteelPanel], history: &mut Vec<(f64, String)>| {
            for p in panels.iter_mut().filter(|p| p.shore.is_some()) {
                p.share_load(&openings[p.seam], time, history);
            }
        };
        if self.is_empty() {
            share(panels, history);
            return;
        }
        // Все отказы при одном распределении одновременны. Повторяем только
        // статику, ни воду, ни пластическую деформацию здесь не шагаем.
        loop {
            let links = self.links.get_or_insert_with(|| {
                transfer::build(&self.walls, &self.members, panels, openings)
            });
            // После отказа стойки изменяется пролёт и доля нагрузки распорки.
            share(panels, history);
            for m in &mut self.members {
                m.force_n = 0.;
            }
            for link in links.iter() {
                self.members[link.member].force_n += panels[link.panel].residual_pa() * link.area;
            }
            let mut changed = false;
            for m in &mut self.members {
                if m.failed_at.is_some() || m.force_n.abs() < m.capacity_n() {
                    continue;
                }
                m.failed_at = Some(time);
                m.failure_force_n = m.force_n;
                let kind = if m.post { "Стойка" } else { "Балка" };
                let cause = if m.local_nm.is_some() {
                    "потеря устойчивости полки"
                } else {
                    "пластический шарнир"
                };
                history.push((time, format!("{kind} №{} — {cause}", m.id)));
                changed = true;
            }
            if !changed {
                for link in links {
                    panels[link.panel].support_m +=
                        self.members[link.member].deflection_m() * link.sway;
                }
                break;
            }
            self.links = None;
        }
    }
}

impl Bracing {
    pub(super) fn moves_volume(&self, panel: usize) -> bool {
        self.coupled && self.walls.iter().any(|w| w.panels.contains(&panel))
    }
}

#[cfg(test)]
mod tests;
