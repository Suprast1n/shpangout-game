//! Тепловой баланс котлов, потеря запаса угля и питание валов.
//! Температуры в °C, давление избыточное в барах, энергия в кДж.
use super::{box_inertia, ShipWorld};
use crate::{flooding::FloodingNetwork, geometry::Component, hydrostatics::Vec3};

mod bilge;
mod exhaust;
mod header;
use header::Header;
pub use header::{header_balance, Inlet};
mod lines;
pub use exhaust::entrainment;
pub use lines::pipe_capacity;
use lines::Line;

const AMBIENT: f64 = 20.;
const CP: f64 = 4.18;
const HEAT: f64 = 26000. * 0.68;
const LATENT: f64 = 2100.;
const RELIEF: f64 = 195.;

/// Узлы кривой насыщения воды, округление до 0,01 бар (абс.).
pub fn pressure(c: f64) -> f64 {
    let table = [
        1.01, 1.43, 1.99, 2.70, 3.62, 4.76, 6.18, 7.92, 10.03, 12.55, 15.55,
    ];
    let x = ((c - 100.) / 10.).clamp(0., 10.);
    let i = (x as usize).min(9);
    table[i] - 1.01 + (x - i as f64) * (table[i + 1] - table[i])
}

/// Три ступени с одинаковым отношением давлений, общий КПД и конденсатор 0,2 бар.
pub fn work_kj(c: f64) -> f64 {
    let p = pressure(c);
    let ratio = (0.2 / (p + 1.01)).powf(1. / 3.);
    3. * 0.55 * 2.08 * (c + 273.15) * (1. - ratio.powf(0.30 / 1.30))
}

#[derive(Clone, Debug, PartialEq)]
struct Boiler {
    id: u32,
    center: Vec3,
    grates: [Vec3; 3],
    enabled: bool,
    volume: f64,
    temp: f64,
    water: f64,
    well: f64,
    vented: f64,
    aux_rate: f64,
    leak_rate: f64,
    leak_scale: f64,
    escaped: f64,
    wet: bool,
    relief: bool,
    lit: bool,
    burn: f64,
    steam: f64,
    returned: f64,
    demand: f64,
    kw: f64,
}

#[derive(Clone, Debug, PartialEq)]
struct Bin {
    at: Vec3,
    area: [f64; 2],
    capacity: f64,
    height: f64,
    coal: f64,
}

#[derive(Clone, Debug, PartialEq)]
struct Feed {
    sources: Vec<(usize, Option<usize>)>,
    lever: f64,
    share_kw: f64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct SteamPlant {
    mode: u8,
    fresh: bool,
    bins: Vec<Bin>,
    boilers: Vec<Boiler>,
    feeds: Vec<Feed>,
    headers: Vec<Header>,
    lines: Vec<Line>,
    exhaust: exhaust::Exhaust,
}

// Вода у нижней кромки конкретной топки с учётом крена и местного плеска.
fn immersed(net: &FloodingNetwork, p: Vec3) -> bool {
    net.spatial
        && net.compartments.iter().enumerate().any(|(i, c)| {
            c.water > 0.
                && p.x >= c.x_start
                && p.x < c.x_start + c.length
                && p.y >= c.y_center - c.breadth / 2.
                && p.y < c.y_center + c.breadth / 2.
                && p.z >= c.base_z
                && p.z < c.base_z + c.height
                && net.level_at(i, p) > p.dot(&net.up)
        })
}

impl Boiler {
    fn fuel_rate(&self, mode: u8) -> f64 {
        if !self.lit {
            return 0.;
        }
        let regulator = if mode == 3 {
            1.
        } else {
            ((186. - self.temp) / 12.).clamp(0., 1.)
        };
        self.volume * 0.0025 * regulator
    }

    fn step(&mut self, dt: f64, fuel: f64) -> f64 {
        self.burn = fuel / dt;
        let capacity = self.volume * 70.;
        // Конденсат в приёмнике, затем питательный насос с ограниченной подачей.
        let back = (self.well * (1. - (-dt / 3.).exp())).min(self.volume * 0.016 * dt);
        self.well -= back;
        self.returned = back / dt;
        let thermal = CP * self.water + 0.46 * self.volume * 35.;
        let excess = self.temp - AMBIENT;
        let loss = excess * (0.003 * self.volume + if self.wet { thermal * 0.025 } else { 0. });
        let heat = (thermal * excess + HEAT * fuel - loss * dt).max(0.);
        self.water += back;
        let thermal = thermal + CP * back;
        self.temp = AMBIENT + heat / thermal;
        let gauge = pressure(self.temp);
        let work = work_kj(self.temp);
        let rate = (self.volume * 0.014 * (gauge / 9.).clamp(0., 1.) - self.aux_rate).max(0.);
        let available = (self.water - capacity * 0.20).max(0.);
        let flash = (thermal * (self.temp - 100.) / LATENT).max(0.);
        let draw = (self.demand / work).min(rate) * dt;
        // Разрыв после вентиля. Утечка и машина расходуют один запас воды и тепла.
        let lost = (self.leak_rate.min(rate) * dt).min(available).min(flash);
        self.escaped += lost;
        self.leak_scale = if self.leak_rate > 0. {
            lost / (self.leak_rate * dt)
        } else {
            0.
        };
        let drawn = draw
            .min(available - lost)
            .min(flash - lost)
            .min((rate * dt - lost).max(0.));
        self.steam = drawn / dt;
        self.kw = self.steam * work;
        self.well += drawn;
        self.water -= drawn + lost;
        self.temp -= (drawn + lost) * LATENT / thermal;
        // Клапан открывается на границе насыщения и стравливает избыток.
        let vent = (thermal * (self.temp - RELIEF) / LATENT)
            .max(0.)
            .min(self.water);
        self.relief = vent > 0.;
        self.vented += vent;
        self.temp -= vent * LATENT / thermal;
        self.water -= vent;
        if self.water < capacity * 0.25 {
            self.lit = false;
        }
        vent + lost
    }
}

impl ShipWorld {
    /// Новые суда со складом угля. Для старых записей этот режим не включается.
    pub fn enable_steam(&mut self) {
        if self.steam.is_some() {
            return;
        }
        let Some(w) = &self.hull.workbench else {
            return;
        };
        if !w.blocks.iter().any(|b| b.kind == Component::Bunker) {
            return;
        }
        let mut bins = vec![];
        let mut boilers = vec![];
        for b in &w.blocks {
            let [l, width, h] = b.dimensions();
            let center = Vec3::from(b.center());
            if b.kind == Component::Bunker && b.active {
                let t = f64::from(b.gauge_mm) * 0.001;
                let mut full = b.clone();
                full.coal_pct = Some(100);
                bins.push(Bin {
                    at: center - Vec3::z() * (h / 2. - t),
                    area: [l - 2. * t, width - 2. * t],
                    height: h - t,
                    capacity: full.coal_mass(),
                    coal: b.coal_mass(),
                });
            }
            if b.kind != Component::Boiler {
                continue;
            }
            let radius = (h * 0.405).min(width * 0.47);
            let volume = l * width * h;
            // Геометрия трёх топочных дверец совпадает с моделью на верфи.
            let grates = [-1., 0., 1.].map(|s| {
                center + Vec3::new(-l * 0.489, s * radius * 0.52, -0.4 * h + 0.46 * radius)
            });
            boilers.push(Boiler {
                id: b.id,
                center,
                grates,
                enabled: b.active,
                volume,
                temp: AMBIENT,
                water: volume * 70.,
                well: 0.,
                vented: 0.,
                aux_rate: 0.,
                leak_rate: 0.,
                leak_scale: 0.,
                escaped: 0.,
                wet: false,
                relief: false,
                lit: false,
                burn: 0.,
                steam: 0.,
                returned: 0.,
                demand: 0.,
                kw: 0.,
            });
        }
        if boilers.is_empty() {
            return;
        }
        // Без установленного винта пробный двигатель не обходит котельную.
        let drives = self.installed_drives.get_or_insert_with(Vec::new);
        self.propeller = None;
        let lines = Line::build(w, &boilers);
        let feeds = drives
            .iter()
            .map(|d| {
                let paths = d.shaft_id.map(|id| w.shaft_paths(id)).unwrap_or_default();
                let mut sources = Vec::new();
                // Старый контур без маршрута по-прежнему учитывается раз на котёл.
                for (i, b) in boilers.iter().enumerate() {
                    let mut legacy = false;
                    for &(_, engine) in paths.iter().filter(|(id, _)| *id == b.id) {
                        let line = lines
                            .iter()
                            .position(|l| l.source == i && l.engine == engine);
                        if line.is_some() || !legacy {
                            sources.push((i, line));
                        }
                        legacy |= line.is_none();
                    }
                }
                Feed {
                    sources,
                    lever: 0.,
                    share_kw: 0.,
                }
            })
            .collect();
        self.steam = Some(SteamPlant {
            mode: 0,
            fresh: true,
            bins,
            exhaust: exhaust::Exhaust::build(w, &boilers),
            boilers,
            feeds,
            headers: Header::build(&lines),
            lines,
        });
    }

    /// 0 — погасить, 1 — регулятор, 2 — исходный прогрев, 3 — полная топка.
    pub fn stoke(&mut self, mode: u8) -> bool {
        if self.debris.is_some() || mode > 3 {
            return false;
        }
        let Some(p) = &mut self.steam else {
            return false;
        };
        p.sample_water(self.flooding.as_ref());
        if mode == 2 && !p.fresh {
            return false;
        }
        if mode != 0 && (p.coal() <= 0. || !p.boilers.iter().any(Boiler::ready)) {
            return false;
        }
        if mode != 0 {
            p.fresh = false;
        }
        for b in &mut p.boilers {
            b.lit = mode != 0 && b.ready();
            if b.lit && mode == 2 {
                b.temp = 180.;
            }
        }
        p.mode = if mode == 2 { 1 } else { mode };
        true
    }

    pub(super) fn tick_steam(&mut self, dt: f64) {
        let Some(mut plant) = self.steam.take() else {
            return;
        };
        plant.sample_water(self.flooding.as_ref());
        let power = self.nominal_trial_thrust();
        let common = (self.controls.thrust_n / power).clamp(-0.5, 1.);
        for b in &mut plant.boilers {
            b.demand = 0.;
            b.leak_rate = 0.;
        }
        for line in &mut plant.lines {
            line.request = 0.;
        }
        for (f, d) in plant
            .feeds
            .iter_mut()
            .zip(self.installed_drives.iter().flatten())
        {
            let lever = self.telegraph.map_or(common, |orders| {
                let v = orders[d.channel];
                if v < 0. {
                    v * 0.5
                } else {
                    v
                }
            });
            f.lever = lever;
            // Буксировочная оценка номинала при 8 м/с, P ~ n³, T ~ n².
            f.share_kw = d.propeller.max_thrust * 0.008 * lever.abs().powf(1.5)
                / f.sources.len().max(1) as f64;
            for &(i, line) in &f.sources {
                if let Some(j) = line {
                    plant.lines[j].request += f.share_kw;
                } else {
                    plant.boilers[i].demand += f.share_kw;
                }
            }
        }
        plant.allocate_lines();
        plant.allocate_headers(dt);
        let coal = plant.coal();
        let need = plant
            .boilers
            .iter()
            .map(|b| b.fuel_rate(plant.mode))
            .sum::<f64>()
            * dt;
        let fraction = if need > 0. { (coal / need).min(1.) } else { 0. };
        if coal > 0. && need > 0. {
            for bin in &mut plant.bins {
                let used = bin.coal * (need / coal).min(1.);
                let height = bin.height * used / bin.capacity;
                let point =
                    bin.at + Vec3::z() * (bin.height * bin.coal / bin.capacity - height / 2.);
                self.consume(
                    used,
                    point,
                    box_inertia(used, bin.area[0], bin.area[1], height),
                );
                bin.coal -= used;
            }
        }
        for b in &mut plant.boilers {
            let vent = b.step(dt, b.fuel_rate(plant.mode) * dt * fraction);
            self.consume(vent + b.aux_rate * dt, b.center, Vec3::zeros());
            b.aux_rate = 0.;
            if coal <= need {
                b.lit = false;
            }
        }
        plant.measure_lines(dt);
        self.steam = Some(plant);
    }

    // Переносим точку отсчёта тела, сохраняя положение и скорость киля.
    fn consume(&mut self, m: f64, at: Vec3, inertia: Vec3) {
        if m <= 0. || m >= self.mass.mass {
            return;
        }
        let old = self.mass.cg();
        let mass = self.mass.mass - m;
        let delta = (old - at) * (m / mass);
        let next = old + delta;
        let parallel =
            |d: Vec3, total: f64| (Vec3::repeat(d.norm_squared()) - d.component_mul(&d)) * total;
        self.body.inertia_body -= inertia + parallel(at - old, m) + parallel(delta, mass);
        let shift = self.body.orientation.transform_vector(&delta);
        self.body.position += shift;
        self.body.velocity += self.body.angular_velocity.cross(&shift);
        self.body.mass = mass;
        self.mass.mass = mass;
        self.mass.lcg = next.x;
        self.mass.tcg = next.y;
        self.mass.kg = next.z;
    }
}

impl Boiler {
    fn ready(&self) -> bool {
        self.enabled && !self.wet && self.water >= self.volume * 70. * 0.25
    }
}

impl SteamPlant {
    fn sample_water(&mut self, net: Option<&FloodingNetwork>) {
        for b in &mut self.boilers {
            b.wet = net.is_some_and(|n| b.grates.iter().any(|&p| immersed(n, p)));
            if b.wet {
                b.lit = false;
                self.fresh = false;
            }
        }
    }

    fn coal(&self) -> f64 {
        self.bins.iter().map(|v| v.coal).sum()
    }

    pub(super) fn lever(&self, i: usize) -> f64 {
        let Some(f) = self.feeds.get(i) else {
            return 0.;
        };
        if f.sources.is_empty() || f.share_kw == 0. {
            return 0.;
        }
        let ratio = f
            .sources
            .iter()
            .map(|&(i, line)| {
                let b = &self.boilers[i];
                if b.demand > 0. {
                    (b.kw / b.demand) * line.map_or(1., |j| self.lines[j].fraction)
                } else {
                    0.
                }
            })
            .sum::<f64>()
            / f.sources.len() as f64;
        f.lever * ratio.clamp(0., 1.).powf(2. / 3.)
    }

    pub fn report(&self) -> serde_json::Value {
        let boilers:Vec<_>=self.boilers.iter().map(|b|serde_json::json!({
            "id":b.id,"temp":b.temp,"bar":pressure(b.temp),"water":b.water,"condensate":b.well,
            "vented":b.vented,"relief":b.relief,"lit":b.lit,"wet":b.wet,"ready":b.ready(),
            "flow":b.steam,"feed":b.returned,"burn":b.burn,"kw":b.kw,
            "connected":self.feeds.iter().any(|f| f.sources.iter().any(|&(i,_)| self.boilers[i].id==b.id))
        })).collect();
        serde_json::json!({"fresh":self.fresh,"mode":self.mode,"coal":self.coal(),"boilers":boilers,"pipes":self.line_report(),"headers":self.header_report()})
    }

    pub(super) fn hash_into(&self, mut add: impl FnMut(u64)) {
        add(self.mode as u64);
        add(self.fresh as u64);
        for h in &self.headers {
            add(u64::from(h.engine));
            add(h.open as u64);
            add(h.bar.to_bits());
        }
        for l in &self.lines {
            add(u64::from(l.boiler));
            add(u64::from(l.engine));
            add(l.open as u64);
            add(l.broken as u64);
            add(l.escaped.to_bits());
        }
        for bin in &self.bins {
            add(bin.coal.to_bits());
        }
        for b in &self.boilers {
            add(b.id as u64);
            for v in [
                b.temp, b.water, b.well, b.vented, b.burn, b.steam, b.returned, b.kw,
            ] {
                add(v.to_bits());
            }
            for v in [b.lit, b.wet, b.relief] {
                add(v as u64);
            }
        }
    }
}

#[cfg(test)]
mod tests;
