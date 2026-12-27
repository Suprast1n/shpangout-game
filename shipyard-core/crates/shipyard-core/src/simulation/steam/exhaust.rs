//! Короткая история выбросов для визуализации. На тягу и хеш мира не влияет.
use super::{Boiler, ShipWorld};
use crate::{
    geometry::{Component, Workbench},
    hydrostatics::Vec3,
};
use std::collections::VecDeque;

const LIFE: f64 = 8.;
const TAU: f64 = 0.42;
const LIMIT: usize = 4096;

/// Интеграл скорости при линейном приближении к скорости воздуха.
pub fn entrainment(seconds: f64) -> f64 {
    -TAU * (-seconds / TAU).exp_m1()
}

#[derive(Clone, Debug, PartialEq)]
struct Outlet {
    id: u32,
    boiler: usize,
    lip: Vec3,
    diameter: f64,
    share: f64,
    fuel: f64,
    last_vent: f64,
}

#[derive(Clone, Debug, PartialEq)]
struct Release {
    t: f64,
    id: u32,
    base: Vec3,
    excess: Vec3,
    diameter: f64,
    rate: f64,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub(super) struct Exhaust {
    outlets: Vec<Outlet>,
    trail: VecDeque<Release>,
    air_speed: Vec3,
    travel: Vec3,
    elapsed: f64,
    time: f64,
}

impl Exhaust {
    // Только соприкасающиеся вертикальные секции. Координаты в сантиметрах.
    pub(super) fn build(w: &Workbench, boilers: &[Boiler]) -> Self {
        use Component::*;
        let mut result = Self::default();
        for top in w.blocks.iter().filter(|b| b.kind == Stack && b.active) {
            let axis = |b: &crate::geometry::Block| {
                [0, 1].map(|i| 2 * i64::from(b.at[i]) + i64::from(b.size[i]))
            };
            let xy = axis(top);
            let mut bottom = top;
            while let Some(next) = w.blocks.iter().find(|b| {
                b.kind == Uptake && b.active && b.end()[2] == bottom.at[2] && axis(b) == xy
            }) {
                bottom = next;
            }
            let Some(source) = w.blocks.iter().find(|b| {
                b.kind == Boiler
                    && b.active
                    && b.end()[2] == bottom.at[2]
                    && (0..2).all(|i| b.at[i] <= bottom.at[i] && b.end()[i] >= bottom.end()[i])
            }) else {
                continue;
            };
            let Some(boiler) = boilers.iter().position(|b| b.id == source.id) else {
                continue;
            };
            let mut lip = Vec3::from(top.center());
            lip.z = f64::from(top.end()[2]) * 0.01;
            result.outlets.push(Outlet {
                id: top.id,
                boiler,
                lip,
                diameter: top.dimensions()[0],
                share: 1.,
                fuel: 0.,
                last_vent: 0.,
            });
        }
        let mut areas = vec![0.; boilers.len()];
        for o in &result.outlets {
            areas[o.boiler] += o.diameter * o.diameter;
        }
        for o in &mut result.outlets {
            o.share = o.diameter * o.diameter / areas[o.boiler];
        }
        result
    }
}

impl ShipWorld {
    pub(in crate::simulation) fn record_exhaust(&mut self) {
        if self
            .steam
            .as_ref()
            .is_none_or(|p| p.exhaust.outlets.is_empty())
        {
            return;
        }
        let origin = self.origin_world();
        let body = &self.body;
        let wind = self.wind_at_ship();
        let Some(plant) = &mut self.steam else { return };
        let e = &mut plant.exhaust;
        let dt = self.clock.dt;
        let now = self.clock.time();
        // Общий интеграл ветра для всех клубов. При порыве старый шлейф
        // подхватывается новым потоком без скачка координат.
        e.travel += wind * dt + (e.air_speed - wind) * entrainment(dt);
        e.air_speed += (wind - e.air_speed) * (entrainment(dt) / TAU);
        e.time = now;
        e.elapsed += dt;
        for o in &mut e.outlets {
            o.fuel += plant.boilers[o.boiler].burn * dt;
        }
        if e.elapsed + 1e-10 < 1. / 30. {
            return;
        }
        while e.trail.front().is_some_and(|p| now - p.t >= LIFE) {
            e.trail.pop_front();
        }
        let up = body.orientation.transform_vector(&Vec3::z());
        for o in &mut e.outlets {
            let b = &plant.boilers[o.boiler];
            let vent = b.vented - o.last_vent;
            o.last_vent = b.vented;
            let fuel = std::mem::take(&mut o.fuel);
            for (steam, kg) in [(false, fuel), (true, vent)] {
                if kg <= 0. {
                    continue;
                }
                let rate = kg * o.share / e.elapsed;
                // Пар выходит из отводной трубки у носовой стороны дымовой трубы.
                let local = if steam {
                    o.lip + Vec3::new(0.61, 0., 0.22) * o.diameter
                } else {
                    o.lip
                };
                let point = origin + body.orientation.transform_vector(&local);
                if point.z < self.water_level {
                    continue;
                }
                let launch = if steam {
                    10.
                } else {
                    2.4 + 3.6 * (rate / 0.055).min(1.)
                };
                let velocity = body.velocity
                    + body.angular_velocity.cross(&(point - body.position))
                    + up * launch;
                if e.trail.len() >= LIMIT {
                    e.trail.pop_front();
                }
                e.trail.push_back(Release {
                    id: o.id,
                    t: now,
                    base: point - e.travel,
                    excess: velocity - e.air_speed - Vec3::z() * 1.25,
                    diameter: o.diameter,
                    rate: if steam { -rate } else { rate },
                });
            }
        }
        e.elapsed = 0.;
    }
}

impl super::SteamPlant {
    /// Номер трубы, время выхода, возраст, центр в мире, диаметр, расход
    /// в кг/с (уголь положительный, стравленный пар отрицательный).
    pub fn plume(&self) -> impl Iterator<Item = (u32, f64, f64, Vec3, f64, f64)> + '_ {
        let e = &self.exhaust;
        e.trail.iter().filter_map(move |p| {
            let age = e.time - p.t;
            if age >= if p.rate < 0. { 1.8 } else { LIFE } {
                return None;
            }
            let point = p.base + e.travel + p.excess * entrainment(age) + Vec3::z() * (1.25 * age);
            Some((p.id, p.t, age, point, p.diameter, p.rate))
        })
    }
}
