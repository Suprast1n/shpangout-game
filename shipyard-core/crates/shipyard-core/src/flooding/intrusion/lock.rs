//! Квазистатический подпор запертой воды при смятии обшивки.
//! Вода хранится как объём при нормальном давлении. Единственный перенос
//! через выпуск по-прежнему выполняет решатель проёмов.
use super::{clip, loss, BTreeMap, FloodingNetwork, Vec3};
use crate::flooding::{OpeningKind, Port};
use crate::GRAVITY;

const BULK_PA: f64 = 2.2e9;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub(super) struct Spring {
    // Податливость воды и стенки, м³/Па. Выход за время шага, м³/√Па.
    compliance: f64,
    outlet: f64,
    // Объём, занятый металлом сверх уже принятого слоями.
    extra: f64,
}

impl Spring {
    // v = C p + B √p. Устойчивая форма положительного корня.
    fn pressure(self, v: f64) -> f64 {
        if v <= 0. {
            return 0.;
        }
        let root = (self.outlet * self.outlet + 4. * self.compliance * v).sqrt();
        (2. * v / (root + self.outlet)).powi(2)
    }

    fn work(self, v: f64) -> f64 {
        let p = self.pressure(v);
        p * (0.5 * self.compliance * p + self.outlet * p.sqrt() / 3.)
    }
}

impl FloodingNetwork {
    fn applied_loss(&self, i: usize) -> f64 {
        self.intrusion.applied.rooms.get(&i).map_or(0., |b| loss(b))
    }

    fn spring(&self, i: usize, dt: f64) -> Option<Spring> {
        let c = &self.compartments[i];
        if c.weather_deck || c.water <= 0. || self.deck_flow.contains(i) {
            return None;
        }
        let port = Port::Compartment(i);
        let mut area = 0.;
        for o in &self.openings {
            let other = if o.a == port {
                o.b
            } else if o.b == port {
                o.a
            } else {
                continue;
            };
            if !o.open && !o.cracked && !o.has_door_seal() {
                continue;
            }
            if o.kind == OpeningKind::Gunwale && o.open && o.effective_area() > 0. {
                return None;
            }
            if matches!(other, Port::Compartment(k) if self.compartments[k].free_volume() <= 1e-9) {
                continue;
            }
            area += o.cd * o.effective_area();
        }
        for b in &self.bulkheads {
            if (b.a == i || b.b == i)
                && self.compartments[if b.a == i { b.b } else { b.a }].free_volume() > 1e-9
            {
                area += b.cd * b.effective_area();
            }
        }
        let mut compliance = c.water / BULK_PA;
        // Среднее перемещение заделанной полосы равно 8/15 стрелы.
        // Стенки на явных опорах уже изменяют объём через Shape::sweep.
        for (k, panel) in self.panels.iter().enumerate() {
            let o = &self.openings[panel.seam];
            if (o.a != port && o.b != port) || self.bracing.moves_volume(k) {
                continue;
            }
            let other = if o.a == port { o.b } else { o.a };
            if matches!(other, Port::Compartment(j) if self.compartments[j].free_volume() <= 1e-9) {
                continue;
            }
            compliance += 8. / 15. * o.area / o.span * panel.height_m / panel.stiffness();
        }
        Some(Spring {
            compliance,
            outlet: area * dt * (2. / self.rho).sqrt(),
            extra: 0.,
        })
    }

    // Кривая строится однократно для удара. На каждой пробе хода берём
    // только уже пройденную часть каждого пересечения с помещением.
    pub(crate) fn lock_work(
        &self,
        strips: impl Iterator<Item = (Vec3, Vec3, f64)>,
        queued: impl Iterator<Item = (Vec3, Vec3, f64)>,
        dt: f64,
    ) -> impl Fn(f64) -> f64 {
        let strips: Vec<_> = strips.filter(|s| s.2 > 0.).collect();
        let queued: Vec<_> = queued.filter(|s| s.2 > 0.).collect();
        let max: f64 = strips.iter().chain(&queued).map(|s| s.2).sum();
        let mut rooms = Vec::new();
        for (i, c) in self.compartments.iter().enumerate() {
            let old = self.intrusion.target.rooms.get(&i).map_or(0., |b| loss(b));
            let mut pre = old - self.applied_loss(i) - c.free_volume();
            if pre + max <= 0. || c.water <= 0. {
                continue;
            }
            let mut spans = Vec::new();
            for &(p, u, v) in &strips {
                if let Some((a, b)) = clip(c, p, u) {
                    spans.push((a, b, v));
                }
            }
            if spans.is_empty() {
                continue;
            }
            for &(p, u, v) in &queued {
                if let Some((a, b)) = clip(c, p, u) {
                    pre += (b - a) * v;
                }
            }
            if let Some(s) = self.spring(i, dt) {
                rooms.push((s, pre, spans));
            }
        }
        move |f: f64| {
            rooms
                .iter()
                .map(|(s, pre, spans)| {
                    let v: f64 = spans
                        .iter()
                        .map(|&(a, b, dv)| (f.min(b) - a).max(0.) * dv)
                        .sum();
                    (s.work(pre + v) - s.work(*pre)).max(0.)
                })
                .sum()
        }
    }

    // Вызывается до расчёта нагрузок на листы, клёпку и панели.
    pub(crate) fn prepare_lock(&mut self, dt: f64) {
        if self.intrusion.pending.is_some() {
            self.prepare_floor(dt);
            self.project_shell();
        }
        if self.intrusion.target.rooms.is_empty() && self.intrusion.springs.is_empty() {
            return;
        }
        let mut springs = BTreeMap::new();
        for (&i, rows) in &self.intrusion.target.rooms {
            let extra = loss(rows) - self.applied_loss(i);
            if extra <= self.compartments[i].free_volume() + 1e-9 {
                continue;
            }
            if let Some(mut s) = self.spring(i, dt) {
                s.extra = extra;
                springs.insert(i, s);
            }
        }
        self.intrusion.springs = springs;
        self.intrusion.load_pa = self
            .intrusion
            .springs
            .keys()
            .map(|&i| self.lock_pa(i))
            .fold(0., f64::max);
        self.intrusion.peak_pa = self.intrusion.peak_pa.max(self.intrusion.load_pa);
    }

    pub fn lock_pa(&self, i: usize) -> f64 {
        let Some(s) = self.intrusion.springs.get(&i) else {
            return 0.;
        };
        let target = self.intrusion.target.rooms.get(&i).map_or(0., |b| loss(b));
        let v = target - self.applied_loss(i) - self.compartments[i].free_volume();
        s.pressure(v.min(s.extra))
    }

    pub(crate) fn lock_at(&self, p: Vec3) -> f64 {
        self.intrusion
            .springs
            .keys()
            .filter_map(|&i| {
                let c = &self.compartments[i];
                let dy = 0.5 * c.plan_breadth.unwrap_or(c.breadth);
                (p.x >= c.x_start
                    && p.x < c.x_end()
                    && (p.y - c.y_center).abs() <= dy + 1e-6
                    && p.z >= c.base_z - 1e-6
                    && p.z <= c.base_z + c.height + 1e-6)
                    .then(|| self.lock_pa(i))
            })
            .fold(0., f64::max)
    }

    pub fn lock_report(&self) -> (f64, f64) {
        (self.intrusion.load_pa, self.intrusion.peak_pa)
    }

    pub(in crate::flooding) fn inner_head(&self, i: usize) -> f64 {
        self.compartments[i].air_head(self.is_vented(i), self.rho)
            + self.lock_pa(i) / (self.rho * GRAVITY)
    }
}
