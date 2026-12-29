//! Напор у проёмов в мировой вертикали. У всех связанных ячеек один нуль высот.
use super::{FloodingNetwork, Opening, Port, WaterSurface};
use crate::{hydrostatics::Vec3, GRAVITY};

impl FloodingNetwork {
    pub fn surface(&self, i: usize) -> WaterSurface {
        let c = &self.compartments[i];
        if self.spatial {
            self.surfaces
                .get(i)
                .copied()
                .unwrap_or_else(|| c.water_surface(self.surface_normal(i)))
        } else {
            let mut centroid = c.center();
            centroid.z = (c.base_z + c.level()) * 0.5;
            WaterSurface {
                centroid,
                elevation: c.level(),
            }
        }
    }

    pub(super) fn refresh_surfaces(&mut self) {
        if self.spatial {
            self.surfaces
                .resize(self.compartments.len(), WaterSurface::default());
            for i in 0..self.compartments.len() {
                self.refresh_surface(i);
            }
        }
    }

    pub(super) fn refresh_surface(&mut self, i: usize) {
        let c = &self.compartments[i];
        let normal = self.surface_normal(i);
        let key = [c.water, normal.x, normal.y, normal.z].map(f64::to_bits);
        if let Some(s) = self.deck_flow.surface(i, self.up) {
            self.surfaces[i] = s;
            return;
        }
        if self.surface_keys.get(i) == Some(&key) {
            return;
        }
        let surface = c.water_surface(normal);
        if i >= self.surface_keys.len() {
            self.surface_keys.resize(i + 1, [u64::MAX; 4]);
        }
        self.surface_keys[i] = key;
        self.surfaces[i] = surface;
    }

    pub(super) fn invalidate_surface_keys(&mut self) {
        self.surface_keys.clear();
    }

    pub fn opening_center(&self, o: &Opening) -> Vec3 {
        if let Some([x, y]) = o.xy {
            return Vec3::new(x, y, o.z);
        }
        let mut p = Vec3::zeros();
        let mut n = 0;
        for side in [o.a, o.b] {
            if let Port::Compartment(i) = side {
                p += self.compartments[i].center();
                n += 1;
            }
        }
        p /= n.max(1) as f64;
        p.z = o.z;
        p
    }

    pub(super) fn sill(&self, o: &Opening) -> f64 {
        self.up.dot(&self.opening_center(o)) - 0.5 * o.span * self.up.z.abs()
    }

    // Глубина над нижней кромкой и избыточный напор воздуха.
    pub(super) fn heads(&self, p: Port, sill: f64, wave: f64, at: Vec3) -> (f64, f64) {
        match p {
            Port::Sea => ((self.sea_level + wave - sill).max(0.), 0.),
            Port::Compartment(i) => {
                let c = &self.compartments[i];
                let depth = if c.water <= 0. {
                    0.
                } else {
                    (self.level_at(i, at) - sill).max(0.)
                };
                (depth, c.air_head(self.is_vented(i), self.rho))
            }
        }
    }

    pub(super) fn opening_heads(&self, o: &Opening) -> [(f64, f64); 2] {
        // Детальный настил строится только в вентилируемых помещениях.
        if let Some(pair) = self.wall_columns(o) {
            return pair.map(|c| (c.depth, 0.));
        }
        let sill = self.sill(o);
        let at = self.opening_center(o);
        [o.a, o.b].map(|port| self.heads(port, sill, o.wave, at))
    }

    pub(super) fn local_flow(&self, o: &Opening) -> f64 {
        let [(a, pa), (b, pb)] = self.opening_heads(o);
        if self.local_heads && (a - b).abs() < 1e-12 && self.wall_columns(o).is_some() {
            return 0.;
        }
        let dz = self.up.z.abs() * o.span;
        let area = o.effective_area();
        let scale = o.cd * area * (2. * GRAVITY).sqrt();
        // По высоте ниже обоих уровней напор постоянен, выше нижнего
        // убывает линейно. Интегрируем sqrt(напор), включая сухую часть двери.
        let both = dz.min(a.min(b));
        let dh = a - b + pa - pb;
        if dz < 1e-10 {
            if (dh > 0. && a <= 0.) || (dh < 0. && b <= 0.) {
                return 0.;
            }
            return scale * dh.signum() * dh.abs().sqrt();
        }
        let submerged = both * dh.signum() * dh.abs().sqrt();
        let free = |from: f64, to: f64, pressure: f64| {
            let top = from.min(dz);
            if top <= to {
                return 0.;
            }
            2. / 3.
                * ((from - to + pressure).max(0.).powf(1.5)
                    - (from - top + pressure).max(0.).powf(1.5))
        };
        scale * (submerged + free(a, b, pa - pb) - free(b, a, pb - pa)) / dz
    }

    pub(super) fn update_glazing(&mut self) {
        for k in 0..self.openings.len() {
            let o = &self.openings[k];
            let Some([crack, fail]) = o.glazing_pa else {
                continue;
            };
            if o.open {
                continue;
            }
            let z = self.up.dot(&self.opening_center(o));
            let (a, pa) = self.heads(o.a, z, o.wave, self.opening_center(o));
            let (b, pb) = self.heads(o.b, z, o.wave, self.opening_center(o));
            let pressure = self.rho * GRAVITY * (a - b + pa - pb).abs();
            if pressure >= crack && !o.cracked {
                self.history.push((
                    self.time,
                    format!("Окно {}: трещина при {:.1} кПа", o.name, pressure * 0.001),
                ));
                self.openings[k].cracked = true;
            }
            if pressure >= fail {
                self.history.push((
                    self.time,
                    format!(
                        "Окно {} выбито при {:.1} кПа",
                        self.openings[k].name,
                        pressure * 0.001
                    ),
                ));
                self.openings[k].shattered = true;
                self.openings[k].open = true;
            }
        }
    }

    pub(super) fn wall_point(&self, i: usize) -> Vec3 {
        let b = &self.bulkheads[i];
        let mut p = (self.compartments[b.a].center() + self.compartments[b.b].center()) * 0.5;
        p.z = b.z;
        p
    }

    pub(super) fn wall_sill(&self, i: usize) -> f64 {
        self.up.dot(&self.wall_point(i))
    }

    pub fn wall_head(&self, i: usize) -> f64 {
        let b = &self.bulkheads[i];
        if !self.spatial {
            return self.compartments[b.a].level() - self.compartments[b.b].level();
        }
        let z = self.wall_sill(i);
        let (a, pa) = self.heads(Port::Compartment(b.a), z, 0., self.wall_point(i));
        let (b, pb) = self.heads(Port::Compartment(b.b), z, 0., self.wall_point(i));
        a - b + pa - pb
    }

    /// Привязывает все внешние отверстия к одной поверхности моря в заданный момент.
    pub fn sample_sea(&mut self, up: Vec3, mut sample: impl FnMut(Vec3) -> f64) {
        self.up = up;
        self.surfaces.clear();
        self.invalidate_surface_keys();
        for i in 0..self.openings.len() {
            let o = &self.openings[i];
            if o.a == Port::Sea || o.b == Port::Sea {
                self.openings[i].wave = sample(self.opening_center(o));
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::{Compartment, OpeningKind};

    fn room() -> FloodingNetwork {
        let mut net = FloodingNetwork::new(0.);
        net.spatial = true;
        net.add_compartment(Compartment::new("А", 4., 2., 0., 3.));
        net.add_compartment(Compartment::new("Б", 4., 2., 0., 3.).at_x(4.));
        net
    }

    #[test]
    fn finite_door_stops_at_sill_and_conserves_volume() {
        let mut net = room();
        let mut door = Opening::new(
            "АБ",
            Port::Compartment(0),
            Port::Compartment(1),
            2.,
            1.5,
            OpeningKind::Door,
        );
        door.span = 2.;
        net.add_opening(door);
        net.compartments[0].water = 3.;
        net.step(0.1);
        assert_eq!(net.compartments[1].water, 0.);
        net.compartments[0].water = 6.;
        net.run(60., 1. / 120.);
        assert!((net.total_water() - 6.).abs() < 1e-10);
        // Свободное истечение через прямоугольный порог: dh/dt = −K h^(3/2).
        // Над порогом остаётся конечный слой при любом конечном времени.
        let k = 2. / 3. * 0.7 * (2. * GRAVITY).sqrt() / 8.;
        let expected = 4. + 8. / (2. + 0.5 * k * 60.).powi(2);
        assert!((net.compartments[0].water - expected).abs() < 0.0002);
        net.step(1200.);
        assert!((net.compartments[0].water - 4.).abs() < 1e-10);
        net.openings[0].open = false;
        let left = net.compartments[0].water;
        net.run(1., 1. / 120.);
        assert_eq!(net.compartments[0].water, left);
    }

    #[test]
    fn local_crest_floods_only_exposed_vent_and_closure_stops_inflow() {
        let mut net = room();
        for i in 0..2 {
            net.add_opening(Opening::new(
                "вентиляция",
                Port::Sea,
                Port::Compartment(i),
                0.02,
                3.1,
                OpeningKind::Vent,
            ));
        }
        net.sample_sea(Vec3::z(), |p| if p.x < 4. { 3.4 } else { 2.9 });
        net.step(0.1);
        assert!(net.compartments[0].water > 0.);
        assert_eq!(net.compartments[1].water, 0.);
        let before = net.total_water();
        net.openings[0].open = false;
        net.step(0.1);
        assert_eq!(before, net.total_water());
    }

    #[test]
    fn window_cracks_then_breaks_and_does_not_heal() {
        let mut net = room();
        let mut pane = Opening::new(
            "ЛБ",
            Port::Sea,
            Port::Compartment(0),
            0.4,
            1.,
            OpeningKind::Window,
        )
        .closed();
        pane.glazing_pa = Some([4000., 9000.]);
        net.add_opening(pane);
        net.sea_level = 1.2;
        net.step(0.1);
        assert_eq!(net.total_water(), 0.);
        net.sea_level = 1.6;
        net.step(0.1);
        let seep = net.total_water();
        assert!(seep > 0. && net.openings[0].cracked && !net.openings[0].open);
        net.sea_level = 2.1;
        net.step(0.1);
        assert!(net.total_water() > 100. * seep);
        net.sea_level = 0.;
        net.step(0.1);
        assert!(net.openings[0].open);
    }
}
