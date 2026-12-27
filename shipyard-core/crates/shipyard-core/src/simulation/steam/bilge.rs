//! Пар на осушение выдаётся до машины. Возврата выхлопа в конденсатор нет.
use super::{pressure, SteamPlant, CP, LATENT};
use crate::flooding::{steam_per_m3, FloodingNetwork};

impl SteamPlant {
    pub(in crate::simulation) fn supply_bilges(&self, net: &mut FloodingNetwork, dt: f64) {
        for d in net.pumps.iter_mut().filter_map(|p| p.bilge.as_mut()) {
            d.bar = 0.;
            d.budget = 0.;
            let Some(b) = self.boilers.iter().find(|b| b.id == d.boiler && b.enabled) else {
                continue;
            };
            d.bar = pressure(b.temp);
            let thermal = CP * b.water + 0.46 * b.volume * 35.;
            let flash = thermal * (b.temp - 100.).max(0.) / LATENT;
            let available = (b.water - b.volume * 70. * 0.20).max(0.);
            let rate = b.volume * 0.014 * (d.bar / 9.).clamp(0., 1.);
            d.budget = rate.min(available.min(flash) / dt) / steam_per_m3(net.rho);
        }
    }

    pub(in crate::simulation) fn charge_bilges(&mut self, net: &mut FloodingNetwork, dt: f64) {
        for b in &mut self.boilers {
            b.aux_rate = 0.;
        }
        for d in net.pumps.iter_mut().filter_map(|p| p.bilge.as_mut()) {
            d.rate = d.moved / dt;
            d.budget = 0.;
            // Работа паровой поршневой помпы тратится и на холостой ход с воздухом.
            let stroke = d.moved + d.air_rate * dt;
            if stroke <= 0. {
                continue;
            }
            if let Some(b) = self.boilers.iter_mut().find(|b| b.id == d.boiler) {
                let spent = stroke * steam_per_m3(net.rho);
                d.consumed += spent;
                b.aux_rate += spent / dt;
            }
        }
        for b in &mut self.boilers {
            if b.aux_rate > 0. {
                let spent = b.aux_rate * dt;
                let thermal = CP * b.water + 0.46 * b.volume * 35.;
                b.temp -= spent * LATENT / thermal;
                b.water -= spent;
            }
        }
    }
}
