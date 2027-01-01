//! Последовательный срез стержней. Состояние рейса отделено от раскладки чертежа.
use crate::{
    geometry::{Hull, Joint},
    hydrostatics::Vec3,
    materials::Material,
};

#[derive(Debug, Clone, PartialEq)]
pub struct Grip {
    // Половины нахлёста. Центральный нечётный стержень работает только на удар.
    end: Option<usize>,
    weight: f64,
    pub cut: bool,
    pub damage: f64,
    pub load_n: f64,
    pub peel_n: f64,
    pub impact: Option<f64>,
}
#[derive(Debug, Clone, PartialEq)]
pub struct Lip {
    pub a: [f64; 3],
    pub b: [f64; 3],
    pub released: bool,
    pub parts: Vec<Slit>,
}
#[derive(Debug, Clone, PartialEq)]
pub struct Slit {
    pub a: [f64; 3],
    pub b: [f64; 3],
    pub opening: usize,
}
#[derive(Debug, Clone, PartialEq)]
pub struct Fasteners {
    pub pins: Vec<Grip>,
    pub lips: Vec<Lip>,
    pub rows: usize,
    pub columns: usize,
    pub initial: [usize; 2],
    pub engagement: f64,
    pub remaining: usize,
    pub edge_t: f64,
    pub pitch: f64,
    pub holes: Vec<([f64; 3], f64, f64)>,
}

impl Joint {
    pub(crate) fn prepare_grips(&mut self, hull: &Hull) {
        let design = &hull.rivets[&self.key];
        let rows = design.rows as usize;
        let columns = self.regular / rows.max(1);
        let mut initial = [0; 2];
        let mut pins = Vec::with_capacity(self.pins.len());
        let length = self.ends[1][0] - self.ends[0][0];
        for (i, pin) in self.pins.iter().enumerate() {
            let u = (pin[0][0] - self.ends[0][0]) / length;
            let end = if i < self.regular {
                let col = i % columns;
                if col < columns / 2 {
                    Some(0)
                } else if col >= columns.div_ceil(2) {
                    Some(1)
                } else {
                    None
                }
            } else if self.through_strap.contains(&i) {
                Some(usize::from(u >= 0.5))
            } else {
                None
            };
            if let Some(side) = end {
                initial[side] += 1;
            }
            // Сдвиговое усилие выше у торцов нахлёста. Сумма весов нормируется.
            let weight = 1. + 0.25 * (1. - 4. * u.min(1. - u));
            pins.push(Grip {
                end,
                weight,
                cut: false,
                damage: 0.,
                load_n: 0.,
                peel_n: 0.,
                impact: None,
            });
        }
        let pitch = design.pitch_mm as f64 * 0.001;
        let mut state = Fasteners {
            pins,
            rows,
            columns,
            initial,
            engagement: 1.,
            remaining: self.pins.len(),
            lips: vec![],
            edge_t: self.plate,
            pitch,
            holes: vec![],
        };
        state.find_seam(self, hull);
        self.grips = Some(Box::new(state));
    }
    pub fn engagement(&self) -> f64 {
        if self.failed_at.is_some() {
            0.
        } else {
            self.grips.as_ref().map_or(1., |g| g.engagement)
        }
    }

    /// Один шаг накапливает смятие ровно один раз, даже при повторном решении балки.
    pub(crate) fn advance_grips(
        &mut self,
        time: f64,
        dt: f64,
        holes: &mut Vec<([f64; 3], f64)>,
    ) -> bool {
        let Some(g) = self.grips.as_mut() else {
            return false;
        };
        let mut changed = false;
        let strength = self.net_area * Material::STEEL.ultimate_strength;
        if self.net_area > 0. && self.force_n >= strength && strength <= self.limit_n {
            self.failed_at = Some(time);
            return true;
        }
        let mut sums = [0.; 2];
        for pin in &g.pins {
            if let Some(end) = pin.end {
                if !pin.cut {
                    sums[end] += pin.weight;
                }
            }
        }
        for (i, pin) in g.pins.iter_mut().enumerate() {
            if pin.cut {
                continue;
            }
            let shear = pin
                .end
                .map_or(0., |side| self.force_n * pin.weight / sums[side]);
            pin.load_n = shear.hypot(pin.peel_n);
            let hit = pin.impact.is_some_and(|t| t <= time + 1e-12);
            let overload = (pin.load_n / self.pin_n - 1.).max(0.);
            pin.damage = (pin.damage + dt * overload / 0.1).min(1.);
            if hit || pin.damage >= 1. {
                changed = true;
                pin.cut = true;
                pin.damage = 1.;
                pin.load_n = 0.;
                g.remaining -= 1;
                // Вблизи стыка считаем щель после потери всей колонки.
                // Сам пробой при ударе уже обрабатывается ударной моделью.
                if !hit && (g.lips.is_empty() || i >= self.regular) {
                    holes.push((
                        self.pins[i][0],
                        std::f64::consts::PI * self.diameter.powi(2) / 4.,
                    ));
                }
            }
        }
        if !changed {
            return false;
        }
        if self.net_area > 0. {
            let mut live = [0usize; 2];
            for pin in &g.pins {
                if let Some(end) = pin.end {
                    if !pin.cut {
                        live[end] += 1;
                    }
                }
            }
            self.limit_n = strength.min(self.pin_n * live[0].min(live[1]) as f64);
            // Податливости полосы и соединения включены последовательно.
            let f =
                (live[0] as f64 / g.initial[0] as f64).min(live[1] as f64 / g.initial[1] as f64);
            g.engagement = 2. * f / (1. + f);
        } else {
            self.limit_n = self.pin_n * g.remaining as f64;
        }
        if self.failed_at.is_none() && self.limit_n == 0. {
            self.failed_at = Some(time);
        }
        true
    }
}

impl Fasteners {
    // Ближайшая продольная кромка в пределах трёх диаметров от крайнего ряда.
    // Реальные координаты двух станций, включая уточнение сетки.
    fn find_seam(&mut self, j: &Joint, hull: &Hull) {
        if self.columns == 0 {
            return;
        }
        let bay = j.key / 11;
        let row = j.key % 11;
        let a = &hull.frames[bay];
        let b = &hull.frames[bay + 1];
        for side in 0..2 {
            let edge = (row + side) % 11;
            let other = if side == 0 { (row + 10) % 11 } else { edge };
            let key = bay * 11 + other;
            if other == 5 || hull.outlines.contains_key(&key) {
                continue;
            }
            let t = match hull.sheets.get(&key) {
                Some(&(1, mm)) if mm > 0. => mm * 0.001,
                None if a.material == Material::STEEL && b.material == Material::STEEL => {
                    a.plate_thickness.min(b.plate_thickness)
                }
                _ => continue,
            };
            let point = |f: &crate::geometry::Frame| {
                let p = f.section[edge * (f.section.len() / 11)];
                Vec3::new(f.station, p.x, p.y)
            };
            let start = point(a);
            let delta = point(b) - start;
            let at = |x: f64| start + delta * ((x - start.x) / delta.x).clamp(0., 1.);
            let first = side * (self.rows - 1) * self.columns;
            if (first..first + self.columns).any(|i| {
                let p = Vec3::from(j.pins[i][0]);
                (at(p.x) - p).norm() > 3. * j.diameter + 1e-9
            }) {
                continue;
            }
            self.edge_t = t.min(j.plate);
            for pin in &j.pins[..self.columns] {
                self.lips.push(Lip {
                    a: at(pin[0][0] - self.pitch * 0.5).into(),
                    b: at(pin[0][0] + self.pitch * 0.5).into(),
                    released: false,
                    parts: Vec::new(),
                });
            }
            break;
        }
    }

    pub fn released(&self, col: usize) -> bool {
        (0..self.rows).all(|r| self.pins[r * self.columns + col].cut)
    }
    pub(crate) fn hash_into(&self, mut mix: impl FnMut(u64)) {
        for (i, p) in self.pins.iter().enumerate() {
            if p.damage > 0. || p.impact.is_some() || p.peel_n > 0. {
                mix(i as u64);
                mix(p.damage.to_bits());
                mix(p.impact.unwrap_or(-1.).to_bits());
                mix(p.peel_n.to_bits());
            }
        }
        for &(center, r, t) in &self.holes {
            for x in center {
                mix(x.to_bits());
            }
            mix(r.to_bits());
            mix(t.to_bits());
        }
    }
}
