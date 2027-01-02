//! Упругий изгиб стальной полосы между стойками и остаточный перекос.
//! Вода проходит через обычные рёбра графа — шов и полосу под полотном.
use super::{FloodingNetwork, OpeningKind, Port, Vec3};
use crate::{materials::Material, CoreError, Result, GRAVITY};
use serde::{Deserialize, Serialize};

const SETTLE_S: f64 = 2.5;
const FRAME_CLEARANCE: f64 = 0.003;
const SEAM_CLEARANCE: f64 = 0.006;

// Память первой формы изгиба. В сохранении воспроизводится по рецепту рейса.
#[derive(Clone, Debug, Default, PartialEq)]
pub(super) struct Strike {
    pub(super) impulse_ns: f64,
    pressure_pa: f64,
    rate: f64,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct SteelPanel {
    /// Индексы проёмов шва и связанной с ним непроницаемой двери.
    pub seam: usize,
    pub door: Option<usize>,
    /// Ось нормали к стенке (0 — поперечная, 1 — продольная).
    pub axis: usize,
    pub height_m: f64,
    pub pitch_m: f64,
    pub gauge_m: f64,
    /// У старых рецептов и изолированных испытаний нет истории шва.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub weld: Option<super::Weld>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rivets: Option<super::SeamRivets>,
    /// Знак нагрузки, при котором брус упирается в распорку.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub shore: Option<bool>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub patched: bool,
    #[serde(skip)]
    pub(super) reaction_pa: f64,
    /// Знаковая добавка от соседних швов, приведённая к площади полосы.
    #[serde(skip)]
    pub transfer_pa: f64,
    /// Знак плюс соответствует изгибу от первого помещения ко второму.
    #[serde(default)]
    pub set_m: f64,
    #[serde(default)]
    pub peak_set_m: f64,
    #[serde(skip)]
    pub pressure_pa: f64,
    #[serde(skip)]
    pub contact_pa: f64,
    #[serde(skip)]
    pub(super) strike: Strike,
    /// Давление отражения после отклика полосы, приложенное в этом такте.
    #[serde(skip)]
    pub strike_pa: f64,
    #[serde(skip)]
    pub bow_m: f64,
    #[serde(skip)]
    pub support_m: f64,
    #[serde(skip)]
    pub stress_pa: f64,
}

impl SteelPanel {
    pub fn new(
        seam: usize,
        door: Option<usize>,
        axis: usize,
        height_m: f64,
        pitch_m: f64,
        gauge_m: f64,
    ) -> Self {
        Self {
            seam,
            door,
            axis,
            height_m,
            pitch_m,
            gauge_m,
            weld: None,
            rivets: None,
            shore: None,
            patched: false,
            reaction_pa: 0.,
            transfer_pa: 0.,
            set_m: 0.,
            peak_set_m: 0.,
            pressure_pa: 0.,
            contact_pa: 0.,
            strike: Strike::default(),
            strike_pa: 0.,
            bow_m: 0.,
            support_m: 0.,
            stress_pa: 0.,
        }
    }

    /// Перепад и динамическая добавка, действующие на лист и опоры.
    pub fn load_pa(&self) -> f64 {
        self.pressure_pa + self.strike_pa
    }

    /// Нагрузка на участок после обхода повреждённой кромки и до распорки.
    pub fn distributed_pa(&self) -> f64 {
        self.load_pa() + self.transfer_pa
    }

    /// Эквивалентное давление изгиба при постоянной добавке q за dt.
    /// Первая форма заделанной полосы с присоединённой массой воды с одной стороны.
    pub fn respond_to_strike(&mut self, q: f64, rho: f64, dt: f64) -> f64 {
        let s = &mut self.strike;
        if q == 0. && s.pressure_pa == 0. && s.rate == 0. {
            return 0.;
        }
        let steel = Material::STEEL;
        let k = 4.730040744862704 / self.pitch_m;
        let mass = steel.density * self.gauge_m + rho / k;
        let rigidity = steel.young * self.gauge_m.powi(3) / 12.;
        let omega = k * k * (rigidity / mass).sqrt();
        // Точное решение x″ + 2ωx′ + ω²x = ω²q при постоянной правой части.
        let e = (-omega * dt).exp();
        let y = s.pressure_pa - q;
        let z = s.rate + omega * y;
        s.pressure_pa = q + (y + dt * z) * e;
        s.rate = (s.rate - dt * omega * z) * e;
        s.pressure_pa
    }

    /// Эквивалентная ширина раскрытия шва. Остаточное раскрытие не убывает.
    pub fn seam_gap(&self) -> f64 {
        ((self.peak_set_m - SEAM_CLEARANCE) * 0.20).max(0.)
    }

    pub fn jam(&self) -> f64 {
        ((self.peak_set_m - FRAME_CLEARANCE) * 0.5).clamp(0., 0.2)
    }

    pub(super) fn stiffness(&self) -> f64 {
        32. * Material::STEEL.young * self.gauge_m.powi(3) / self.pitch_m.powi(4)
    }

    // Полоса единичной высоты, заделка по обоим краям. Остаточный изгиб
    // следует за превышением предела с линейным кинематическим упрочнением.
    fn advance(&mut self, pressure: f64, contact: f64, dt: f64) {
        let t = self.gauge_m;
        let l = self.pitch_m;
        let steel = Material::STEEL;
        let k = self.stiffness();
        let limit = 2. * steel.yield_strength * (t / l).powi(2);
        let hardening = 0.5 * k;
        self.pressure_pa = pressure;
        let load = self.residual_pa();
        let trial = load - hardening * self.set_m;
        let excess = trial - trial.clamp(-limit, limit);
        let cap = 0.05 * l;
        self.set_m =
            (self.set_m + excess / hardening * (-(-dt / SETTLE_S).exp_m1())).clamp(-cap, cap);
        self.peak_set_m = self.peak_set_m.max(self.set_m.abs());
        // Контакт при опрокидывании по-прежнему только упругий (ADR-0078).
        self.contact_pa = contact;
        self.stress_pa = load * l * l / (2. * t * t);
        self.bow_m = self.set_m + (load + contact) / k + self.support_m;
    }
}

// Средняя положительная часть линейного напора по высоте. Ноль между
// концами отсекает сухой треугольник, включая случай перевёрнутого судна.
fn wet_mean(a: f64, b: f64) -> f64 {
    if a.min(b) >= 0. {
        (a + b) * 0.5
    } else if a.max(b) <= 0. {
        0.
    } else {
        a.max(b).powi(2) / (2. * (a - b).abs())
    }
}

impl FloodingNetwork {
    pub(super) fn validate_panels(&self) -> Result<()> {
        let mut seen = std::collections::BTreeSet::new();
        for p in &self.panels {
            let Some(o) = self.openings.get(p.seam) else {
                return Err(CoreError::Invalid("не найден шов переборки"));
            };
            if !self.spatial
                || !seen.insert(p.seam)
                || o.kind != OpeningKind::BulkheadRupture
                || !matches!((o.a, o.b), (Port::Compartment(_), Port::Compartment(_)))
                || o.span <= 0.
                || o.xy.is_none()
                || o.component_id.is_some()
                || p.axis > 1
                || !(0.1..=50.).contains(&p.height_m)
                || !(0.1..=3.).contains(&p.pitch_m)
                || !(0.002..=0.1).contains(&p.gauge_m)
                || p.rivets
                    .as_ref()
                    .is_some_and(|r| p.weld.is_some() || !(1..=2).contains(&r.rows) || o.area <= 0.)
                || p.weld
                    .as_ref()
                    .is_some_and(|w| !w.valid(p.gauge_m, o.area / o.span))
                || !(0. ..=0.05 * p.pitch_m).contains(&p.peak_set_m)
                || !(0. ..=p.peak_set_m).contains(&p.set_m.abs())
                || (p.patched && !p.torn())
                || p.door.is_some_and(|i| {
                    !self.openings.get(i).is_some_and(|d| {
                        d.door_seal.is_some_and(|s| !s.cabin && s.axis != p.axis)
                            && ((d.a, d.b) == (o.a, o.b) || (d.a, d.b) == (o.b, o.a))
                            && d.xy
                                .zip(o.xy)
                                .is_some_and(|(x, y)| (x[p.axis] - y[p.axis]).abs() < 1e-6)
                    })
                })
            {
                return Err(CoreError::Invalid(
                    "проверьте геометрию стальной переборки, шов и дверь",
                ));
            }
        }
        Ok(())
    }

    pub(crate) fn hash_panels(&self, mut mix: impl FnMut(u64)) {
        self.bracing.hash(&mut mix);
        for p in &self.panels {
            if self.floor_strikes {
                mix(0x737472696b6531);
                mix(p.strike.pressure_pa.to_bits());
                mix(p.strike.rate.to_bits());
            }
            if let Some(r) = &p.rivets {
                r.hash(&mut mix);
            }
            if let Some(weld) = &p.weld {
                weld.hash(&mut mix);
                // До сквозного дефекта старый и новый опыты идентичны.
                if self.bracing.weld_paths && weld.half_m > 0. {
                    mix(0x7365616d3031);
                }
            }
            if let Some(side) = p.shore {
                mix(0x73686f726531);
                mix(side as u64);
            }
            if p.patched {
                mix(0x7061643031);
            }
            mix(0x666c65783031);
            mix(p.seam as u64);
            mix(p.door.map_or(u64::MAX, |i| i as u64));
            mix(p.axis as u64);
            for v in [p.height_m, p.pitch_m, p.gauge_m, p.set_m, p.peak_set_m] {
                mix(v.to_bits());
            }
        }
    }

    fn same_leaf(&self, i: usize, k: usize) -> bool {
        i == k
            || self.openings[i]
                .component_id
                .is_some_and(|id| self.openings[k].component_id == Some(id))
    }

    pub(super) fn panel_door(&self, k: usize) -> bool {
        self.panels
            .iter()
            .filter_map(|p| p.door)
            .any(|i| self.same_leaf(i, k))
    }

    pub(crate) fn panel_blocks_order(&self, k: usize, open: bool) -> bool {
        self.panels.iter().any(|p| p.seam == k)
            || (open
                && self
                    .openings
                    .get(k)
                    .is_some_and(|o| !o.open && o.door_seal.is_some_and(|s| s.jam_m > 0.))
                && self.panel_door(k))
    }

    fn panel_load(&self, p: &SteelPanel, dt: f64) -> (f64, f64) {
        let o = &self.openings[p.seam];
        let (Port::Compartment(a), Port::Compartment(b)) = (o.a, o.b) else {
            return (0., 0.);
        };
        let mut lo = self.opening_center(o);
        lo.z -= o.span * 0.5;
        let hi = lo + Vec3::z() * p.height_m;
        let pressure = if let Some(cols) = self.wall_columns(o) {
            let [x, y] = cols.map(|r| wet_mean(r.depth, r.depth - self.up.z * p.height_m));
            x - y
        } else {
            let head = |i: usize| {
                let c = &self.compartments[i];
                let depth = |at| self.level_at(i, at) - self.up.dot(&at);
                self.inner_head(i)
                    + if c.water > 0. {
                        wet_mean(depth(lo), depth(hi))
                    } else {
                        0.
                    }
            };
            head(a) - head(b)
        };
        let width = o.area / o.span;
        let forward = self.compartments[a].center()[p.axis] < self.compartments[b].center()[p.axis];
        let face = 2 * p.axis + usize::from(forward);
        let along = 1 - p.axis;
        let mut impact = 0.;
        for c in self.turning_contacts() {
            if (c.point[p.axis] - lo[p.axis]).abs() > 1e-6
                || (c.point[along] - lo[along]).abs() > 0.5 * width
                || c.point.z < lo.z
                || c.point.z > hi.z
            {
                continue;
            }
            if c.room == a && c.face == face {
                impact += c.impulse;
            }
            if c.room == b && c.face == (face ^ 1) {
                impact -= c.impulse;
            }
        }
        (
            self.rho * GRAVITY * pressure,
            impact / (dt * width * p.height_m),
        )
    }

    // Подшаги переноса уже завершились. Следующий расчёт опор и швов
    // получит этот отклик один раз, до перераспределения нагрузки.
    pub(super) fn finish_strikes(&mut self, dt: f64) {
        if !self.floor_strikes {
            return;
        }
        for p in &mut self.panels {
            let o = &self.openings[p.seam];
            let area = o.area / o.span * p.height_m;
            let impulse = std::mem::take(&mut p.strike.impulse_ns);
            if area > 0. {
                p.respond_to_strike(impulse / (dt * area), self.rho, dt);
            }
        }
    }

    pub(super) fn advance_panels(&mut self, dt: f64) {
        if self.panels.is_empty() {
            return;
        }
        for i in 0..self.panels.len() {
            let (pressure, hit) = self.panel_load(&self.panels[i], dt);
            self.panels[i].strike_pa = if self.floor_strikes {
                self.panels[i].strike.pressure_pa
            } else {
                0.
            };
            self.panels[i].support_m = 0.;
            self.panels[i].pressure_pa = pressure;
            self.panels[i].contact_pa = hit;
        }
        // Сначала распределяем один и тот же снимок давления по всему набору.
        self.bracing.resolve(
            &mut self.panels,
            &self.openings,
            self.time,
            &mut self.history,
        );
        for i in 0..self.panels.len() {
            self.check_patch(i);
            let p = &mut self.panels[i];
            let was_torn = p.torn();
            p.advance(p.pressure_pa, p.contact_pa, dt);
            let (door, jam) = (p.door, p.jam());
            let o = &mut self.openings[p.seam];
            let mut gap = p.seam_gap();
            let load = p.residual_pa();
            if let Some(r) = &mut p.rivets {
                let width = o.area / o.span;
                let lost = r.advance(load * width * p.height_m, width, p.gauge_m, dt);
                if lost > 0 {
                    self.history.push((
                        self.time,
                        format!(
                            "{} · сорвано заклёпок за шаг {lost}, всего {}",
                            o.name,
                            r.lost()
                        ),
                    ));
                }
                gap = r.gap(p.bow_m, o.span);
            }
            if let Some(weld) = &mut p.weld {
                let width = o.area / o.span;
                if width > 0. {
                    if weld.observe(p.stress_pa, p.gauge_m, width) {
                        self.history.push((
                            self.time,
                            format!("Сквозная трещина в соединении «{}»", o.name),
                        ));
                    }
                    // Оба механизма раскрывают один участок. Просвет
                    // сквозной трещины приводим к ширине существующего шва.
                    gap = gap.max(weld.area_m2(p.stress_pa) / width);
                }
            }
            let gap = if p.patched { 0. } else { gap.min(o.span) };
            if gap > 0. && !was_torn && !p.weld.as_ref().is_some_and(|w| w.half_m > 0.) {
                self.history
                    .push((self.time, format!("Раскрылся шов «{}»", o.name)));
            }
            o.open = gap > 0.;
            o.patch_factor = gap / o.span;
            let Some(k) = door else { continue };
            if jam <= 0. {
                continue;
            }
            let announce = self.openings[k].door_seal.is_some_and(|s| s.jam_m == 0.);
            for j in 0..self.openings.len() {
                if self.same_leaf(k, j) {
                    if let Some(seal) = &mut self.openings[j].door_seal {
                        seal.jam_m = seal.jam_m.max(jam);
                    }
                }
            }
            if announce {
                self.history.push((
                    self.time,
                    format!("Перекос рамы «{}»", self.openings[k].name),
                ));
            }
        }
    }
}

#[cfg(test)]
mod tests;
