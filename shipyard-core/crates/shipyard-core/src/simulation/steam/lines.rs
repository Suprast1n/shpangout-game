//! Подача пара по отдельным ветвям от котлов к машинам.
use super::{pressure, work_kj, Boiler, ShipWorld, SteamPlant};
use crate::{
    geometry::{Block, Component, SteamPipe, Workbench},
    hydrostatics::Vec3,
};

impl SteamPipe {
    /// Штуцеры на кормовом щите котла и на борту цилиндра высокого давления.
    pub(crate) fn points(&self, boiler: &Block, engine: &Block) -> Vec<Vec3> {
        let mut a = Vec3::from(boiler.center());
        let mut b = Vec3::from(engine.center());
        let da = boiler.dimensions();
        let db = engine.dimensions();
        a.x -= 0.44 * da[0];
        a.z += 0.26 * da[2];
        b.x -= (if self.header { 0.43 } else { 0.29 }) * db[0];
        let offset = if self.header { 0.32 } else { 0.14 };
        b.y += if a.y < b.y { -offset } else { offset } * db[1];
        b.z += 0.295 * db[2];
        let mut path = vec![a];
        path.extend(
            self.via_cm
                .iter()
                .map(|p| Vec3::from(p.map(f64::from)) * 0.01),
        );
        path.push(b);
        path
    }
}

/// Оценка по Дарси–Вейсбаху при заданном допустимом перепаде (Па).
/// Диаметр и длина в м, плотность в кг/м³, результат в кг/с.
pub fn pipe_capacity(d: f64, length: f64, bends: usize, rho: f64, dp: f64) -> f64 {
    let k = 2. + 0.025 * length / d + 0.75 * bends as f64;
    std::f64::consts::FRAC_PI_4 * d * d * (2. * rho * dp / k).sqrt()
}

#[derive(Clone, Debug, PartialEq)]
pub(super) struct Line {
    pub source: usize,
    pub boiler: u32,
    pub engine: u32,
    pub open: bool,
    pub broken: bool,
    pub header: bool,
    pub escaped: f64,
    pub request: f64,
    pub fraction: f64,
    diameter: f64,
    length: f64,
    bends: usize,
    pub(super) flow: f64,
    leak: f64,
    pub(super) upstream: f64,
    downstream: f64,
    pub(super) limit: f64,
}

impl Line {
    pub(super) fn build(w: &Workbench, boilers: &[Boiler]) -> Vec<Self> {
        let mut result = Vec::new();
        for l in &w.links {
            let Some(pipe) = &l.pipe else { continue };
            let Some(source) = boilers.iter().position(|b| b.id == l.a || b.id == l.b) else {
                continue;
            };
            let id = boilers[source].id;
            let other = if l.a == id { l.b } else { l.a };
            let Some(a) = w.blocks.iter().find(|b| b.id == id && b.active) else {
                continue;
            };
            let Some(b) = w
                .blocks
                .iter()
                .find(|b| b.id == other && b.kind == Component::SteamEngine && b.active)
            else {
                continue;
            };
            let path = pipe.points(a, b);
            let length = path.windows(2).map(|p| (p[1] - p[0]).norm()).sum();
            let bends = path
                .windows(3)
                .filter(|p| (p[1] - p[0]).normalize().dot(&(p[2] - p[1]).normalize()) < 0.99999)
                .count();
            result.push(Self {
                source,
                boiler: id,
                engine: other,
                open: pipe.open,
                broken: false,
                header: pipe.header,
                escaped: 0.,
                request: 0.,
                fraction: 0.,
                diameter: f64::from(pipe.diameter_mm) * 0.001,
                length,
                bends,
                flow: 0.,
                leak: 0.,
                upstream: 0.,
                downstream: 0.,
                limit: 0.,
            });
        }
        result
    }
}

impl ShipWorld {
    /// 0 — закрыть, 1 — открыть, 2 — разрыв после вентиля, 3 — ремонт после изоляции.
    pub fn pipe_order(&mut self, boiler: u32, engine: u32, action: u8) -> bool {
        if self.debris.is_some() {
            return false;
        }
        let Some(l) = self.steam.as_mut().and_then(|p| {
            p.lines
                .iter_mut()
                .find(|l| l.boiler == boiler && l.engine == engine)
        }) else {
            return false;
        };
        match action {
            0 if l.open => l.open = false,
            1 if !l.open => l.open = true,
            2 if !l.broken => l.broken = true,
            3 if l.broken && !l.open => l.broken = false,
            _ => return false,
        }
        true
    }
}

impl SteamPlant {
    pub(super) fn allocate_lines(&mut self) {
        for line in &mut self.lines {
            let b = &mut self.boilers[line.source];
            let p = pressure(b.temp);
            let rho = (p + 1.01) * 100000. / (461.5 * (273.15 + b.temp));
            line.upstream = p;
            line.limit = pipe_capacity(line.diameter, line.length, line.bends, rho, p * 10000.);
            line.fraction = 0.;
            line.leak = 0.;
            line.flow = 0.;
            line.downstream = 0.;
            if !line.open {
                continue;
            }
            if line.broken {
                // Свободный выход до отказавшей муфты ограничен сечением трубы.
                line.leak = line.limit;
                b.leak_rate += line.leak;
            } else if !line.header {
                let kw = line.request.min(line.limit * work_kj(b.temp));
                if line.request > 0. {
                    line.fraction = kw / line.request;
                }
                b.demand += kw;
            }
        }
    }

    pub(super) fn measure_lines(&mut self, dt: f64) {
        for line in &mut self.lines {
            let b = &self.boilers[line.source];
            if line.broken && line.leak > 0. {
                // Ограничение испарения применяется один раз на все разрывы котла.
                line.leak *= b.leak_scale;
                line.escaped += line.leak * dt;
            } else if line.open && !line.broken && line.limit > 0. {
                if b.demand > 0. {
                    line.flow = b.steam * (line.fraction * line.request / b.demand);
                }
                line.downstream = line.upstream * (1. - 0.1 * (line.flow / line.limit).powi(2));
            }
        }
    }

    pub(super) fn line_report(&self) -> Vec<serde_json::Value> {
        self.lines
            .iter()
            .map(|l| {
                serde_json::json!({
                    "boiler":l.boiler,"engine":l.engine,"open":l.open,"broken":l.broken,
                    "flow":l.flow,"leak":l.leak,"escaped":l.escaped,"bar":l.downstream,
                    "header":l.header,"length":l.length,"bends":l.bends,"limit":l.limit
                })
            })
            .collect()
    }
}
