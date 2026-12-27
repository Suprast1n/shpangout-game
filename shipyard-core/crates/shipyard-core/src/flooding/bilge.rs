//! Паровая осушительная помпа с местным забором воды и выпуском за борт.
use super::{build::Layer, FloodingNetwork, Port, Pump, Vec3};
use crate::{
    geometry::{Component, Hull},
    CoreError, Result, GRAVITY,
};
use serde::{Deserialize, Serialize};

/// Напор привода при 9 бар, м водяного столба.
const HEAD: f64 = 12.;

/// Расход в м³/с до ограничения по подаче пара и наличию воды.
pub fn bilge_flow(bar: f64, lift: f64, diameter: f64, length: f64, bends: usize) -> f64 {
    let head = HEAD * (bar / 9.).clamp(0., 1.);
    let k = 6. + 0.03 * length / diameter + 0.75 * bends as f64;
    let area = std::f64::consts::FRAC_PI_4 * diameter * diameter;
    area * (2. * GRAVITY * (head - lift.max(0.)).max(0.) / k).sqrt()
}

/// Удельный расход пара на м³, КПД насоса 55%, работа пара 120 кДж/кг при 9 бар.
/// Напор и удельная работа в модели уменьшаются пропорционально давлению.
pub fn steam_per_m3(rho: f64) -> f64 {
    rho * GRAVITY * HEAD / (0.55 * 120000.)
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Bilge {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub junction_cm: Option<[i32; 3]>,
    pub boiler: u32,
    pub pump: u32,
    pub intake: [f64; 3],
    pub(super) outlet: [f64; 3],
    pub(super) diameter: f64,
    pub(super) length: f64,
    bends: usize,
    #[serde(skip)]
    pub(crate) budget: f64,
    #[serde(skip)]
    pub(crate) moved: f64,
    #[serde(skip_deserializing)]
    pub bar: f64,
    #[serde(skip_deserializing)]
    pub rate: f64,
    /// Объёмный расход воздуха через насос, м³/с. В баланс трюма не входит.
    #[serde(skip_deserializing)]
    pub air_rate: f64,
    #[serde(skip_deserializing)]
    pub total: f64,
    #[serde(skip_deserializing)]
    pub consumed: f64,
    #[serde(skip_deserializing)]
    pub wet: bool,
}

impl Bilge {
    pub(super) fn valid(&self) -> bool {
        self.intake
            .iter()
            .chain(&self.outlet)
            .all(|p| p.is_finite())
            && (0.03..=0.25).contains(&self.diameter)
            && self.length.is_finite()
            && self.length > 0.
            && self.bends < 64
    }
}

impl FloodingNetwork {
    pub(super) fn install_bilges(
        &mut self,
        hull: &Hull,
        xs: &[f64],
        ys: &[f64],
        columns: &[Vec<Layer>],
    ) -> Result<()> {
        let Some(w) = &hull.workbench else {
            return Ok(());
        };
        let invalid = || {
            CoreError::Invalid(
                "приёмник осушения должен находиться внутри корпуса в свободном объёме",
            )
        };
        for l in &w.links {
            let Some(pipe) = &l.bilge else { continue };
            let Some(pump) = w
                .blocks
                .iter()
                .find(|p| p.kind == Component::Pump && (p.id == l.a || p.id == l.b))
            else {
                return Err(invalid());
            };
            if !pump.active {
                continue;
            }
            let boiler = if pump.id == l.a { l.b } else { l.a };
            let locate = |at: Vec3| -> Result<usize> {
                if !hull.block_hull
                    && !hull
                        .deck_horizontal_span(at.x, at.z)
                        .is_some_and(|(lo, hi)| lo < at.y && at.y < hi)
                {
                    return Err(invalid());
                }
                // Используем исходные границы столбцов, а не среднюю ширину криволинейного отсека.
                let cell = |v: &[f64], s: f64| v.windows(2).position(|r| r[0] <= s && s < r[1]);
                let (Some(i), Some(j)) = (cell(xs, at.x), cell(ys, at.y)) else {
                    return Err(invalid());
                };
                let Some(Layer {
                    port: Port::Compartment(from),
                    ..
                }) = columns[i * (ys.len() - 1) + j]
                    .iter()
                    .find(|c| c.bottom <= at.z && at.z < c.top)
                else {
                    return Err(invalid());
                };
                Ok(*from)
            };
            let mut path = vec![Vec3::from(pump.center())];
            let at = Vec3::from(pipe.via_cm.last().ok_or_else(invalid)?.map(f64::from)) * 0.01;
            let mut p = Pump::new(
                format!("Осушение №{}", pump.id),
                locate(at)?,
                Port::Sea,
                0.08,
                0.,
            );
            let junction_cm = pipe.manifold.as_ref().map(|m| m.junction_cm);
            if let Some(m) = &pipe.manifold {
                let junction = Vec3::from(m.junction_cm.map(f64::from)) * 0.01;
                path.push(junction);
                let mut add = |via: &[[i32; 3]], diameter: u16, open: bool| -> Result<()> {
                    let points: Vec<_> = std::iter::once(junction)
                        .chain(via.iter().map(|p| Vec3::from(p.map(f64::from)) * 0.01))
                        .collect();
                    let at = points[points.len() - 1];
                    let mut intake = super::Intake::new(locate(at)?, &points, diameter, open);
                    // Муфта перед корзиной. Если трасса проложена снаружи,
                    // повреждаем соединение непосредственно на приёмнике.
                    let joint = match points.len() {
                        2 => points[0].lerp(&points[1], 0.90),
                        3 => points[1],
                        n => points[n - 3].lerp(&points[n - 2], 0.80),
                    };
                    if let Ok(cell) = locate(joint) {
                        intake.joint = joint.into();
                        intake.joint_cell = cell;
                    }
                    p.intakes.push(intake);
                    Ok(())
                };
                add(&pipe.via_cm, pipe.diameter_mm, m.open)?;
                for t in &m.branches {
                    add(&t.via_cm, t.diameter_mm, t.open)?;
                }
            } else {
                path.extend(
                    pipe.via_cm
                        .iter()
                        .map(|p| Vec3::from(p.map(f64::from)) * 0.01),
                );
            }
            p.on = pipe.open;
            p.bilge = Some(Bilge {
                junction_cm,
                boiler,
                pump: pump.id,
                intake: at.into(),
                outlet: pump.center_at(1.),
                diameter: f64::from(pipe.diameter_mm) * 0.001,
                length: path.windows(2).map(|p| (p[1] - p[0]).norm()).sum(),
                bends: path
                    .windows(3)
                    .filter(|p| (p[1] - p[0]).normalize().dot(&(p[2] - p[1]).normalize()) < 0.99999)
                    .count(),
                bar: 0.,
                budget: 0.,
                moved: 0.,
                rate: 0.,
                air_rate: 0.,
                total: 0.,
                consumed: 0.,
                wet: false,
            });
            self.add_pump(p);
        }
        Ok(())
    }

    pub(super) fn size_bilges(&mut self) -> super::manifold::Groups {
        for k in 0..self.pumps.len() {
            let p = &self.pumps[k];
            let Some(mut b) = p.bilge else { continue };
            b.moved = 0.;
            b.air_rate = 0.;
            if b.junction_cm.is_some() {
                b.rate = 0.;
                b.wet = false;
                self.pumps[k].bilge = Some(b);
                continue;
            }
            let at = Vec3::from(b.intake);
            let level = self.level_at(p.from, at);
            b.wet = self.compartments[p.from].water > 0. && level > self.up.dot(&at);
            let lift = self.sea_level.max(self.up.dot(&Vec3::from(b.outlet))) - level;
            b.rate = if p.on && b.wet {
                bilge_flow(b.bar, lift, b.diameter, b.length, b.bends).min(p.capacity_m3s)
            } else {
                0.
            };
            self.pumps[k].bilge = Some(b);
        }
        let groups = self.prepare_manifolds();
        // Все приёмники одного котла делят один резерв пропорционально запросу.
        let mut demand = std::collections::BTreeMap::new();
        for b in self
            .pumps
            .iter()
            .filter_map(|p| p.bilge)
            .filter(|b| b.rate > 0.)
        {
            *demand.entry(b.boiler).or_insert(0.) += b.rate;
        }
        for b in self
            .pumps
            .iter_mut()
            .filter_map(|p| p.bilge.as_mut())
            .filter(|b| b.rate > 0.)
        {
            b.rate *= (b.budget / demand[&b.boiler]).min(1.);
        }
        self.limit_manifolds(&groups);
        groups
    }
}
