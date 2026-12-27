//! Уголь — насыпной груз. Оболочка бункера открыта сверху, дымоход полый.
use super::{Block, Component, Hull, Stock, Tool, GRID};
use crate::{hydrostatics::Vec3, simulation::box_inertia, CoreError::Invalid, Result};

const BULK_DENSITY: f64 = 800.;
const EPS: f64 = 1e-8;

pub(crate) struct PlantLoad {
    pub mass: f64,
    pub center: [f64; 3],
    pub inertia: Vec3,
}

impl Block {
    pub fn coal_mass(&self) -> f64 {
        if self.kind != Component::Bunker {
            return 0.;
        }
        let [l, w, h] = self.dimensions();
        let t = f64::from(self.gauge_mm) * 0.001;
        (l - 2. * t) * (w - 2. * t) * (h - t) * BULK_DENSITY * f64::from(self.coal_pct.unwrap_or(0))
            / 100.
    }

    pub(super) fn check_plant_size(&self) -> Result<()> {
        use Component::*;
        if self.coal_pct.is_some() && self.kind != Bunker {
            return Err(Invalid("Уголь загружается в бункер"));
        }
        if !matches!(self.kind, Bunker | Uptake | Stack) {
            return Ok(());
        }
        if self.material != Stock::Steel
            || !(2..=40).contains(&self.gauge_mm)
            || self.axes != [1, 2, 3]
        {
            return Err(Invalid(
                "Для бункера и дымохода нужна сталь толщиной 2–40 мм и вертикальная установка",
            ));
        }
        if self.size.iter().any(|&v| v < 10) || self.coal_pct.unwrap_or(0) > 100 {
            return Err(Invalid(
                "Минимальный габарит 10 см, загрузка угля от 0 до 100 %",
            ));
        }
        if self.kind != Bunker && self.size[0] != self.size[1] {
            return Err(Invalid("Для дымохода задайте один диаметр"));
        }
        Ok(())
    }

    pub(crate) fn plant_load(&self) -> Option<PlantLoad> {
        use Component::*;
        if !matches!(self.kind, Bunker | Uptake | Stack) {
            return None;
        }
        let [l, w, h] = self.dimensions();
        let t = f64::from(self.gauge_mm) * 0.001;
        let rho = self.material.properties().density;
        let mut center = self.center();
        if self.kind != Bunker {
            let outer = l / 2.;
            let inner = outer - t;
            let mass = std::f64::consts::PI * (outer * outer - inner * inner) * h * rho;
            let iz = mass * (outer * outer + inner * inner) * 0.5;
            let ix = iz * 0.5 + mass * h * h / 12.;
            return Some(PlantLoad {
                mass,
                center,
                inertia: Vec3::new(ix, ix, iz),
            });
        }
        // Вычитаем полость из сплошного параллелепипеда, возвращаем слой угля.
        let (a, b, c) = (l - 2. * t, w - 2. * t, h - t);
        let fill = c * f64::from(self.coal_pct.unwrap_or(0)) / 100.;
        let layers = [
            (rho * l * w * h, l, w, h, h / 2.),
            (-rho * a * b * c, a, b, c, t + c / 2.),
            (self.coal_mass(), a, b, fill, t + fill / 2.),
        ];
        let mass: f64 = layers.iter().map(|q| q.0).sum();
        let z = layers.iter().map(|q| q.0 * q.4).sum::<f64>() / mass;
        center[2] = f64::from(self.at[2]) * GRID + z;
        let mut inertia = Vec3::zeros();
        for (m, x, y, d, v) in layers {
            let shift = m * (v - z).powi(2);
            inertia += box_inertia(m, x, y, d) + Vec3::new(shift, shift, 0.);
        }
        Some(PlantLoad {
            mass,
            center,
            inertia,
        })
    }

    pub fn load_center(&self) -> [f64; 3] {
        self.plant_load()
            .map_or_else(|| self.center(), |p| p.center)
    }
}

impl Hull {
    // Обычные детали старых проектов могут лежать вне корпуса. Строгую проверку
    // фундамента и машины применяем при установке комплекта.
    pub fn check_plant(&self, mount: Option<(u32, usize)>) -> Result<()> {
        use Component::*;
        let Some(w) = &self.workbench else {
            return Ok(());
        };
        for b in &w.blocks {
            let new = mount.filter(|&(id, _)| b.id >= id);
            if new.is_none() && !matches!(b.kind, Bunker | Uptake | Stack) {
                continue;
            }
            let [x, y, z] = b.at.map(|v| f64::from(v) * GRID);
            let [u, v, q] = b.end().map(|v| f64::from(v) * GRID);
            let overlaps = |a: [f64; 2], c: [f64; 2]| {
                a[0] < u - EPS && a[1] > x + EPS && c[0] < v - EPS && c[1] > y + EPS
            };
            let xs = self.samples(b);
            if let Some((_, i)) = new {
                if matches!(b.kind, Girder | Beam | Bunker) {
                    let d = self
                        .decks
                        .get(i)
                        .ok_or(Invalid("Выберите настил фундамента"))?;
                    if d.camber.abs() > EPS
                        || d.controls().any(|p| (p[1] - z).abs() > EPS)
                        || d.openings().any(|h| overlaps(h.x, h.y))
                        || xs.iter().any(|&s| {
                            !d.span(Some(self), s)
                                .is_some_and(|(lo, hi)| lo <= y + EPS && hi >= v - EPS)
                        })
                    {
                        return Err(Invalid(
                            "Нужен сплошной плоский настил под фундаментом и бункерами",
                        ));
                    }
                }
            }
            if self.parts.iter().any(|p| {
                (p.vertical() || p.kind == Tool::Floor)
                    && p.a[2] < q - EPS
                    && p.b[2] > z + EPS
                    && overlaps([p.a[0], p.b[0]], [p.a[1], p.b[1]])
            }) {
                return Err(Invalid("Оборудование пересекает стену или настил"));
            }
            if self.frames.first().is_none_or(|f| x < f.station - EPS)
                || self.frames.last().is_none_or(|f| u > f.station + EPS)
            {
                return Err(Invalid("Установка выходит за оконечность корпуса"));
            }
            let top = self.depth();
            for s in xs {
                for level in [z, (z + q) * 0.5, q] {
                    if level < top - EPS
                        && !self
                            .deck_horizontal_span(s, level)
                            .is_some_and(|(a, b)| a <= y + EPS && b >= v - EPS)
                    {
                        return Err(Invalid("Оборудование выходит за обводы корпуса"));
                    }
                }
            }
            for d in &self.decks {
                if d.x[0] >= u - EPS || d.x[1] <= x + EPS {
                    continue;
                }
                let (lo, hi) = d
                    .controls()
                    .fold((f64::INFINITY, f64::NEG_INFINITY), |(a, b), p| {
                        (a.min(p[1]), b.max(p[1] + d.camber))
                    });
                if hi <= z + EPS || lo - d.thickness >= q - EPS {
                    continue;
                }
                if !d.follow_hull && !overlaps(d.x, [-d.width / 2., d.width / 2.]) {
                    continue;
                }
                // Вварной стакан заканчивается вровень с верхней палубой.
                // Съёмная наружная труба ставится на фланец. Свободного просвета нет.
                if b.kind == Uptake
                    && (q - top).abs() < EPS
                    && (hi - top).abs() < EPS
                    && (lo - top).abs() < EPS
                    && d.follow_hull
                    && !d.openings().any(|h| overlaps(h.x, h.y))
                    && self.samples(b).iter().all(|&s| {
                        d.span(Some(self), s)
                            .is_some_and(|(a, b)| a <= y + EPS && b >= v - EPS)
                    })
                {
                    continue;
                }
                if !d.shafts.iter().any(|h| {
                    h.x[0] <= x + EPS && h.x[1] >= u - EPS && h.y[0] <= y + EPS && h.y[1] >= v - EPS
                }) {
                    return Err(Invalid("Настил перекрывает установку. Совместите дымоход с открытой шахтой или уменьшите высоту машины"));
                }
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hydrostatics::design_float;

    fn sample() -> Hull {
        Hull::from_json(include_str!(
            "../../../../../docs/examples/boiler-room.json"
        ))
        .unwrap()
    }

    #[test]
    fn reloading_bunkers_moves_ship_without_changing_shell() {
        let mut h = sample();
        let mut check = |port, starboard| {
            let w = h.workbench.as_mut().unwrap();
            for p in &mut w.blocks {
                if p.kind == Component::Bunker {
                    p.coal_pct = Some(if p.center()[1] < 0. { port } else { starboard });
                    let load = p.plant_load().unwrap();
                    assert!(load.inertia.min() > 0.);
                }
            }
            let (st, mp) = design_float(&h).unwrap();
            println!(
                "Уголь {port}/{starboard}  M {:.3} кг  Y {:.6} м  KG {:.6} м  крен {:.5}°",
                mp.mass,
                mp.tcg,
                mp.kg,
                st.heel.to_degrees()
            );
            (mp, st.heel)
        };
        let (empty, _) = check(0, 0);
        let (even, baseline) = check(65, 65);
        let (right, starboard) = check(40, 90);
        let (left, port) = check(90, 40);
        let half = 3.588 * 1.188 * 1.894 * 400.;
        assert!((right.mass - empty.mass - half * 2.6).abs() < 1e-7);
        assert!((right.mass - even.mass).abs() < 1e-7);
        assert!((left.tcg + right.tcg - 2. * even.tcg).abs() < 1e-9);
        assert!(((right.tcg - even.tcg) * right.mass - 2.7 * half).abs() < 1e-7);
        assert!(right.kg > even.kg && (right.kg - left.kg).abs() < 1e-9);
        assert!(starboard > baseline && baseline > port);
    }

    #[test]
    fn uptake_requires_a_clear_opening_on_every_level() {
        let h = sample();
        let mut bad = h.clone();
        let duct = bad
            .workbench
            .as_mut()
            .unwrap()
            .blocks
            .iter_mut()
            .find(|p| p.kind == Component::Uptake)
            .unwrap();
        duct.at[0] += 300;
        assert!(bad.check_plant(None).is_err());
        let mut bad = h.clone();
        bad.decks[2].shafts.pop();
        assert!(bad.check_plant(None).is_err());
        let mut bad = h.clone();
        let bunker = bad
            .workbench
            .as_mut()
            .unwrap()
            .blocks
            .iter_mut()
            .find(|p| p.kind == Component::Bunker)
            .unwrap();
        bunker.coal_pct = Some(101);
        assert!(bad.validate().is_err());
        assert_eq!(h, Hull::from_json(&h.to_json().unwrap()).unwrap());
    }
}
