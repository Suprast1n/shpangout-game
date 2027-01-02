//! Шаговый решатель затопления: Торричелли + воздушные карманы + переборки + насосы.
//!
//! Детерминизм: фиксированный dt, фиксированный порядок обхода рёбер,
//! число подшагов вычисляется из величин (не из времени), лимит подшагов постоянен.

use super::{BulkheadState, Compartment, FloodingNetwork, Opening, OpeningKind, Port};
use crate::hydrostatics::Vec3;
use crate::GRAVITY;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum FloodEventKind {
    BulkheadDeformed,
    BulkheadRuptured,
    CompartmentFull,
    FloodedToSeaLevel,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FloodEvent {
    pub time: f64,
    pub kind: FloodEventKind,
    pub compartment: Option<usize>,
    /// Человекочитаемая строка для «чёрного ящика».
    pub detail: String,
}

/// Строка Damage Control Console.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CompartmentStatus {
    pub index: usize,
    pub name: String,
    pub level: f64,
    pub fill: f64,
    pub water: f64,
    /// Приток (+) / откачка (−), м³/с.
    pub net_flow: f64,
    pub air_pressure: f64,
    /// Напор на переборку / предел (1.0 = срыв).
    pub bulkhead_head_ratio: f64,
}

/// Максимальная доля объёма отсека, которая может измениться за подшаг.
const MAX_FILL_STEP: f64 = 0.02;
/// Жёсткий лимит подшагов (детерминированный).
const MAX_SUBSTEPS: usize = 64;

// Только гидравлические данные для переноса. Не копируем имя и поля
// интерфейса при обходе отверстий на каждом подшаге, в том числе у сухих.
struct OpeningTransfer {
    a: Port,
    b: Port,
    q: f64,
    dv: f64,
    sill: f64,
    center: Vec3,
}

impl FloodingNetwork {
    /// Уровень порта, м.
    #[inline]
    fn level_of(&self, p: Port) -> f64 {
        match p {
            Port::Sea => self.sea_level,
            Port::Compartment(i) => self.compartments[i].level(),
        }
    }

    /// Пьезометрический напор порта, м.
    #[inline]
    fn head_of(&self, p: Port) -> f64 {
        match p {
            Port::Sea => self.sea_level,
            Port::Compartment(i) => {
                let c = &self.compartments[i];
                c.level() + c.air_head(self.is_vented(i), self.rho)
            }
        }
    }

    /// Расход через отверстие, м³/с (положительный = из `a` в `b`).
    /// MVP: точечное отверстие на отметке z; сухо, если оба уровня ниже z.
    pub fn opening_flow(&self, o: &Opening) -> f64 {
        self.channel_flow(o)
            .unwrap_or_else(|| self.hydraulic_flow(o))
    }

    fn hydraulic_flow(&self, o: &Opening) -> f64 {
        if o.has_door_seal() {
            return o
                .door_leaks()
                .iter()
                .flatten()
                .map(|leak| self.hydraulic_flow(leak))
                .sum();
        }
        if (!o.open && !o.cracked) || o.area <= 0.0 {
            return 0.0;
        }
        // Обратная створка: на этом ребре вода может уйти только из
        // палубной ячейки в море, даже если внешняя волна зальёт выход.
        if o.kind == OpeningKind::Scupper {
            if !matches!((o.a, o.b), (Port::Compartment(_), Port::Sea)) {
                return 0.0;
            }
            return if self.spatial {
                self.local_flow(o).max(0.0)
            } else {
                self.orifice_flow(o.a, o.b, o.effective_area(), o.cd, o.z).max(0.0)
            };
        }
        if self.spatial {
            return self.local_flow(o);
        }
        let la = self.level_of(o.a);
        let lb = self.level_of(o.b);
        if la.max(lb) <= o.z + 1e-12 {
            return 0.0;
        }
        self.orifice_flow(o.a, o.b, o.effective_area(), o.cd, o.z)
    }

    #[inline]
    fn orifice_flow(&self, a: Port, b: Port, area: f64, cd: f64, z: f64) -> f64 {
        if area <= 0.0 {
            return 0.0;
        }
        let la = self.level_of(a);
        let lb = self.level_of(b);
        if la.max(lb) <= z + 1e-12 {
            return 0.0;
        }
        let dh = self.head_of(a) - self.head_of(b);
        if dh.abs() < 1e-12 {
            return 0.0;
        }
        cd * area * dh.signum() * (2.0 * GRAVITY * dh.abs()).sqrt()
    }

    /// Расход через переборку с учётом её состояния, м³/с (a → b).
    pub fn bulkhead_flow(&self, i: usize) -> f64 {
        let b = &self.bulkheads[i];
        if self.spatial {
            let dh = self.wall_head(i);
            return b.cd * b.effective_area() * dh.signum() * (2. * GRAVITY * dh.abs()).sqrt();
        }
        self.orifice_flow(
            Port::Compartment(b.a),
            Port::Compartment(b.b),
            b.effective_area(),
            b.cd,
            b.z,
        )
    }

    /// Доступная для перетекания вода на стороне-доноре, м³.
    #[inline]
    fn donor_available(&self, p: Port, z: f64, at: Vec3) -> f64 {
        match p {
            Port::Sea => f64::INFINITY,
            Port::Compartment(i) if self.spatial => {
                let c = &self.compartments[i];
                if z.is_finite() {
                    if let Some(v) = self.deck_flow.available(i, at, z, self.up) {
                        return v;
                    }
                }
                (c.water - c.below(self.surface_normal(i), z + self.plane_offset(i, at))).max(0.)
            }
            Port::Compartment(i) => self.compartments[i].water_above(z),
        }
    }

    #[inline]
    fn receiver_free(&self, p: Port) -> f64 {
        match p {
            Port::Sea => f64::INFINITY,
            Port::Compartment(i) if self.deck_flow.filled_by_post(i) => 0.,
            Port::Compartment(i) => self.compartments[i].free_volume(),
        }
    }

    /// На открытом проходе поток за один шаг не должен менять знак
    /// перепада высот. Особенно важно над узким верхом переборки.
    fn equalization_limit(&self, a: Port, b: Port, dv: f64, at: Vec3) -> f64 {
        let (Port::Compartment(i), Port::Compartment(j)) = (a, b) else {
            return dv;
        };
        let (p, r) = (&self.compartments[i], &self.compartments[j]);
        if !self.is_vented(i) || !self.is_vented(j) {
            return dv;
        }
        let (ha, hb) = (self.level_at(i, at), self.level_at(j, at));
        let target = (ha * p.plan_area() + hb * r.plan_area()) / (p.plan_area() + r.plan_area());
        // Клиппинг учитывает клин воды при крене и дифференте.
        // Если уровень ниже дна приёмника, свободное падение не ограничиваем.
        let left = (p.water - p.below(self.surface_normal(i), target + self.plane_offset(i, at)))
            * dv.signum();
        let right = (r.below(self.surface_normal(j), target + self.plane_offset(j, at)) - r.water)
            * dv.signum();
        if left <= 0. || right <= 0. {
            return dv;
        }
        dv.signum() * dv.abs().min(left.min(right))
    }

    /// Перенос объёма с ограничением по донору и приёмнику. Возвращает перенесённый объём.
    pub(super) fn transfer(&mut self, a: Port, b: Port, mut dv: f64, z: f64, at: Vec3) -> f64 {
        if dv > 0.0 {
            dv = dv
                .min(self.donor_available(a, z, at))
                .min(self.receiver_free(b));
        } else if dv < 0.0 {
            dv = -((-dv)
                .min(self.donor_available(b, z, at))
                .min(self.receiver_free(a)));
        } else {
            return 0.0;
        }
        // Стоки в море, насосы и узкие отверстия уносят локальный импульс.
        // Входная струя не задаёт горизонтальную скорость всей ячейке.
        if let Port::Compartment(i) = if dv > 0. { a } else { b } {
            if let Some(q) = self.momentum.get_mut(i) {
                let v = self.compartments[i].water;
                if v > 0. {
                    *q = q.map(|p| p * (1. - dv.abs() / v).max(0.));
                }
            }
        }
        self.deck_flow
            .remove(if dv > 0. { a } else { b }, at, dv.abs(), z.is_finite());
        match a {
            Port::Compartment(i) => self.compartments[i].water -= dv,
            Port::Sea => {}
        }
        match b {
            Port::Compartment(i) => self.compartments[i].water += dv,
            Port::Sea => {}
        }
        dv
    }

    fn prepare_transfer(&self, o: &Opening, h: f64) -> Option<OpeningTransfer> {
        let q = self.hydraulic_flow(o);
        if q == 0. {
            return None;
        }
        let center = self.opening_center(o);
        let mut sill = if self.spatial { self.sill(o) } else { o.z };
        let dv = if let Some([a, b]) = self.wall_columns(o) {
            // Перенос снимает воду в центре участка. Приводим порог к той же
            // точке, сохраняя физическую высоту в расчёте давления.
            sill -= if q > 0. { a.offset } else { b.offset };
            // При затопленном пороге два местных уровня не должны перескочить
            // друг через друга за шаг. При свободном изливе действует порог донора.
            if a.depth.min(b.depth) > 0. {
                let capacity =
                    (a.depth - b.depth).abs() / (self.up.z * (1. / a.area + 1. / b.area));
                q.signum() * (q.abs() * h).min(capacity)
            } else {
                q * h
            }
        } else if self.spatial {
            self.equalization_limit(o.a, o.b, q * h, center)
        } else {
            q * h
        };
        Some(OpeningTransfer { a: o.a, b: o.b, q, dv, sill, center })
    }

    fn transfer_opening(
        &mut self,
        k: usize,
        plan: OpeningTransfer,
        h: f64,
        dt: f64,
        overflow_paths: Option<&mut Option<super::overflow::OverflowPaths>>,
    ) -> f64 {
        let OpeningTransfer { a, b, q, dv, sill, center } = plan;
        let moved = self.transfer(a, b, dv, sill, center);
        if moved != 0. {
            self.ship_water(k, moved, h);
        }
        let mut landed = moved;
        if moved > 0. && !self.profile_steps.is_empty() && self.openings[k].profile_hatch.is_some()
        {
            if let (Port::Compartment(i), Port::Compartment(j)) = (a, b) {
                let src = &self.compartments[i];
                let airborne = self.deck_flow.hatch_drop(
                    b,
                    center,
                    [src.length, src.breadth],
                    moved,
                    h,
                    GRAVITY * self.up.z,
                    self.stream_breakup.then(|| {
                        let o = &self.openings[k];
                        let speed = moved / (h * o.cd * o.effective_area()).max(1e-14);
                        (self.time, speed)
                    }),
                );
                // transfer уже снял воду с донора и зарезервировал место
                // внизу. Пока она летит, исключаем её из местного напора.
                self.compartments[j].water -= airborne;
                landed -= airborne;
            }
        }
        if landed != 0. && self.deck_flow.wettable(if moved > 0. { b } else { a }) {
            let mut o = self.openings[k].clone();
            o.moved = moved / h;
            let (at, u) = self.jet(&o).map_or((center, Vec3::zeros()), |j| {
                (j.landing(), j.velocity + j.gravity * j.seconds)
            });
            self.deck_flow
                .add(if moved > 0. { b } else { a }, at, u, landed.abs());
        }
        let moved = if moved == 0. && self.spatial {
            overflow_paths.map_or(0., |paths| self.overflow(k, q, h, dt, paths))
        } else {
            moved
        };
        if self.spatial && moved != 0. {
            for port in [a, b] {
                if let Port::Compartment(i) = port {
                    self.refresh_surface(i);
                }
            }
        }
        moved
    }

    pub(super) fn record_flow(&mut self, k: usize, moved: f64, dt: f64) {
        self.openings[k].moved += moved / dt;
        let o = &self.openings[k];
        let inward = match (o.a, o.b) {
            (Port::Sea, Port::Compartment(_)) => moved,
            (Port::Compartment(_), Port::Sea) => -moved,
            _ => 0.,
        };
        self.balance.received += inward.max(0.);
        self.balance.discharged += (-inward).max(0.);
        if self.spatial && !o.first_flow && moved.abs() > 1e-12 {
            let name = |port| match port {
                Port::Sea => "Море",
                Port::Compartment(i) => self.compartments[i].name.as_str(),
            };
            let (src, dst) = if moved > 0. { (o.a, o.b) } else { (o.b, o.a) };
            self.history.push((
                self.time,
                format!("{} → {} через «{}»", name(src), name(dst), o.name),
            ));
            self.openings[k].first_flow = true;
        }
    }

    /// Один шаг затопления. `dt` — фиксированный шаг симуляции, с.
    /// Возвращает события (срыв переборки, заполнение отсека) в порядке времени.
    pub fn step(&mut self, dt: f64) -> Vec<FloodEvent> {
        assert!(dt > 0.0, "шаг должен быть положительным");
        self.balance = Default::default();
        self.current_load = Default::default();
        self.landing_n = 0.;
        self.wall_loads = [0.; 3];
        self.meeting_peak = [0.; 4];
        let mut events = Vec::new();
        if self.compartments.is_empty() {
            self.time += dt;
            return events;
        }

        self.advance_turning(dt);
        self.prepare_floor(dt);
        self.invalidate_surface_keys();
        self.advance_slosh(dt);
        for o in &mut self.openings {
            o.seal_moved = [0.; 4];
            o.moved = 0.;
        }
        self.refresh_surfaces();
        self.project_shell();
        if self.intrusion.waiting {
            self.update_wall_volumes();
        }
        if self.spatial {
            for i in 0..self.compartments.len() {
                if self.is_vented(i) {
                    self.compartments[i].air_volume0 = self.compartments[i].air_volume();
                }
            }
            self.update_glazing();
            self.advance_panels(dt);
            self.update_wall_volumes();
            self.update_door_strain();
        }
        self.cache_vents();
        let manifolds = self.size_bilges();
        let mut grid = super::shallow::Grid::new(self, dt);
        let mut overflow_paths = None;
        let mut max_q: f64 = 0.0;
        let mut local_rate: f64 = 0.;
        let profile = !self.profile_steps.is_empty();
        for (k, o) in self.openings.iter().enumerate() {
            if !grid.handles(k) && !self.deck_flow.handles(k) {
                let rate = self.hydraulic_flow(o).abs();
                if profile && rate > 0. {
                    // Размер удалённого сухого угла не ограничивает расход
                    // в люке. Проверяем 2% на обоих концах каждого потока.
                    for port in [o.a, o.b] {
                        if let Port::Compartment(i) = port {
                            local_rate = local_rate.max(rate / self.compartments[i].volume());
                        }
                    }
                } else {
                    max_q = max_q.max(rate);
                }
            }
        }
        for i in 0..self.bulkheads.len() {
            max_q = max_q.max(self.bulkhead_flow(i).abs());
        }
        for p in &self.pumps {
            if p.on {
                max_q = max_q.max(p.capacity_m3s);
            }
        }
        let min_vol = self
            .compartments
            .iter()
            .map(|c| c.volume())
            .fold(f64::INFINITY, f64::min)
            .max(1e-6);
        let n_sub = (((max_q * dt) / (MAX_FILL_STEP * min_vol))
            .max(local_rate * dt / MAX_FILL_STEP)
            .ceil() as usize)
            .max(grid.steps)
            .clamp(1, MAX_SUBSTEPS);
        let mut h = dt / n_sub as f64;

        let start_water: Vec<f64> = self.compartments.iter().map(|c| c.water).collect();
        self.balance.before = self.total_water();
        let power_factor = self.pump_power_factor();
        let pumps_off = !self.pumps.iter().any(|p| p.on);

        let mut remaining = n_sub;
        let mut sub = 0;
        while remaining > 0 {
            // Пересматриваем режим при пересечении верхней кромки.
            if sub > 0 && (self.shallow_water || self.weather_flow) {
                grid = super::shallow::Grid::new(self, h);
                // После прихода фронта на сухую грань скорость может вырасти.
                let refined = remaining.saturating_mul(grid.steps).min(MAX_SUBSTEPS - sub);
                if refined > remaining {
                    h *= remaining as f64 / refined as f64;
                    remaining = refined;
                }
            }
            sub += 1;
            remaining -= 1;
            grid.advance(self, h, dt);
            self.advance_floor(h, dt);
            let mut quiet = grid.is_empty() && pumps_off && !self.deck_flow.wet();
            // 1. Потоки через отверстия (порядок фиксирован → детерминизм).
            for k in 0..self.openings.len() {
                if grid.handles(k) || self.deck_flow.handles(k) {
                    continue;
                }
                let moved = if self.openings[k].has_door_seal() {
                    let leaks = self.openings[k].door_leaks();
                    leaks.iter().enumerate().fold(0., |total, (slot, leak)| {
                        let Some(leak) = leak else {return total};
                        let Some(plan) = self.prepare_transfer(leak, h) else {
                            return total;
                        };
                        let moved = self.transfer_opening(k, plan, h, dt, None);
                        self.openings[k].seal_moved[slot] += moved / dt;
                        quiet &= moved == 0.;
                        total + moved
                    })
                } else if let Some(plan) = self.prepare_transfer(&self.openings[k], h) {
                    self.transfer_opening(k, plan, h, dt, Some(&mut overflow_paths))
                } else {
                    0.
                };
                if moved != 0. {
                    quiet = false;
                    self.record_flow(k, moved, dt);
                }
            }
            // 2. Переборки: сначала течение через существующие проломы.
            for k in 0..self.bulkheads.len() {
                let (a, b, z) = {
                    let bh = &self.bulkheads[k];
                    (bh.a, bh.b, bh.z)
                };
                let q = self.bulkhead_flow(k);
                if q != 0.0 {
                    quiet &= self.transfer(
                        Port::Compartment(a),
                        Port::Compartment(b),
                        q * h,
                        if self.spatial { self.wall_sill(k) } else { z },
                        self.wall_point(k),
                    ) == 0.;
                }
            }
            // 3. Насосы.
            for k in 0..self.pumps.len() {
                if !self.pumps[k].intakes.is_empty() {
                    self.draw_intakes(k, h);
                    continue;
                }
                let p = &self.pumps[k];
                if !p.on {
                    continue;
                }
                if let Some(b) = p.bilge {
                    if b.rate > 0. {
                        let at = Vec3::from(b.intake);
                        let moved = self.transfer(
                            Port::Compartment(p.from),
                            Port::Sea,
                            b.rate * h,
                            self.up.dot(&at),
                            at,
                        );
                        if let Some(drive) = &mut self.pumps[k].bilge {
                            drive.moved += moved;
                            drive.total += moved;
                        }
                        self.balance.pumped += moved;
                    }
                    continue;
                }
                let cap = p.capacity_m3s * power_factor;
                let from = Port::Compartment(p.from);
                let z = if self.spatial {
                    f64::NEG_INFINITY
                } else {
                    self.compartments[p.from].base_z
                };
                let power_w = p.power_w;
                let to = p.to;
                let moved = self.transfer(from, to, cap * h, z, Vec3::zeros());
                self.energy_j += power_w * power_factor * h;
                if to == Port::Sea {
                    self.balance.pumped += moved;
                }
            }
            self.sync_floor(dt);
            self.refresh_surfaces();
            // 4. Проверка напора на переборки → деформация → срыв (каскад).
            for k in 0..self.bulkheads.len() {
                let bh = &self.bulkheads[k];
                let (b, limit, state) = (bh.b, bh.limit_head, bh.state);
                // Сорванная переборка не меняет состояние повторно.
                if state == BulkheadState::Ruptured {
                    continue;
                }
                let dh = self.wall_head(k).abs();
                if dh > limit {
                    quiet = false;
                    self.bulkheads[k].state = BulkheadState::Ruptured;
                    let name = &self.bulkheads[k].name;
                    events.push(FloodEvent {
                        time: self.time,
                        kind: FloodEventKind::BulkheadRuptured,
                        compartment: Some(b),
                        detail: format!(
                            "Переборка «{name}» сорвана: напор {dh:.2} м > предела {limit:.2} м. Каскад затопления."
                        ),
                    });
                } else if dh > 0.7 * limit && state == BulkheadState::Intact {
                    quiet = false;
                    self.bulkheads[k].state = BulkheadState::Deformed;
                    let name = &self.bulkheads[k].name;
                    events.push(FloodEvent {
                        time: self.time,
                        kind: FloodEventKind::BulkheadDeformed,
                        compartment: Some(b),
                        detail: format!(
                            "Переборка «{name}» деформирована: напор {dh:.2} м ({:.0}% предела), появилась течь.",
                            dh / limit * 100.0
                        ),
                    });
                }
            }
            self.time += h;
            if quiet {
                // На этой итерации не изменились ни объёмы, ни проходы.
                // Без волн по ячейкам и работающих насосов остальные
                // подшаги повторят те же нулевые расходы. Сохраняем
                // даже порядок сложений времени для старых replay.
                for _ in 0..remaining {
                    self.time += h;
                }
                break;
            }
        }

        self.finish_manifolds(&manifolds, dt);
        self.finish_strikes(dt);
        self.vent_cache.clear();
        self.edge_slosh(dt);
        // 5. Инварианты и события заполнения.
        for (i, c) in self.compartments.iter_mut().enumerate() {
            c.water = c.water.clamp(0.0, c.volume());
            if !c.full_reported && c.fill_fraction() >= 1.0 - 1e-6 {
                c.full_reported = true;
                events.push(FloodEvent {
                    time: self.time,
                    kind: FloodEventKind::CompartmentFull,
                    compartment: Some(i),
                    detail: format!("Отсек «{}» заполнен полностью: свободной поверхности нет, но потеряна плавучесть.", c.name),
                });
            }
        }

        self.balance.after = self.total_water();
        // 6. Приток для консоли (м³/с).
        if self.last_net_flow.len() != self.compartments.len() {
            self.last_net_flow.resize(self.compartments.len(), 0.0);
        }
        for (i, c) in self.compartments.iter().enumerate() {
            self.last_net_flow[i] = (c.water - start_water[i]) / dt;
        }
        if self.spatial {
            self.exchange_air(dt);
            self.history
                .extend(events.iter().map(|e| (e.time, e.detail.clone())));
        }
        events
    }

    /// Коэффициент урезания производительности насосов по энергобюджету.
    fn pump_power_factor(&self) -> f64 {
        let demand: f64 = self.pumps.iter().filter(|p| p.on).map(|p| p.power_w).sum();
        if demand <= self.power_budget_w || demand <= 0.0 {
            1.0
        } else {
            self.power_budget_w / demand
        }
    }

    /// Прогон на `duration` секунд фиксированными шагами (для тестов и replay).
    pub fn run(&mut self, duration: f64, dt: f64) -> Vec<FloodEvent> {
        let steps = (duration / dt).round() as usize;
        let mut all = Vec::new();
        for _ in 0..steps {
            all.extend(self.step(dt));
        }
        all
    }

    /// Суммарный дебит пробоин, м³/с (для консоли и «почему тонем»).
    pub fn breach_inflow(&self) -> f64 {
        self.openings
            .iter()
            .filter(|o| o.kind == OpeningKind::Breach)
            .map(|o| {
                let q = self.opening_flow(o);
                match (o.a, o.b) {
                    (Port::Sea, Port::Compartment(_)) => q,
                    (Port::Compartment(_), Port::Sea) => -q,
                    _ => 0.0,
                }
            })
            .sum()
    }
}

/// Оценка установившегося уровня по Торричелли для насоса (эталон для тестов):
/// h = (Q/(Cd·A))²/(2g).
pub fn steady_head_for_pump(q: f64, cd: f64, area: f64) -> f64 {
    (q / (cd * area)).powi(2) / (2.0 * GRAVITY)
}

/// Аналитическое время опорожнения бака через донное отверстие (эталон):
/// t = 2·A_бака·√h₀ / (Cd·A·√(2g)).
pub fn analytic_drain_time(tank_area: f64, h0: f64, cd: f64, hole_area: f64) -> f64 {
    2.0 * tank_area * h0.sqrt() / (cd * hole_area * (2.0 * GRAVITY).sqrt())
}

/// Аналитический уровень при сливе: h(t) = (√h₀ − k·t)², k = Cd·A·√(2g)/(2·A_бака).
pub fn analytic_drain_level(tank_area: f64, h0: f64, cd: f64, hole_area: f64, t: f64) -> f64 {
    let k = cd * hole_area * (2.0 * GRAVITY).sqrt() / (2.0 * tank_area);
    (h0.sqrt() - k * t).max(0.0).powi(2)
}

/// Вспомогательное: полностью заполнить отсек (для сценариев/тестов).
pub fn fill_compartment(c: &mut Compartment) {
    c.water = c.volume();
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::{Bulkhead, Compartment, Opening, Pump};
    use crate::P_ATM;

    /// Эталон Торричелли: время опорожнения бака и профиль уровня h(t).
    #[test]
    fn torricelli_drain_matches_analytics() {
        let (l, b, h0) = (4.0, 3.0, 2.0);
        let (cd, area) = (0.7, 0.02);
        let mut net = FloodingNetwork::new(0.0);
        let tank =
            net.add_compartment(Compartment::new("Танк", l, b, 0.0, 3.0).with_water(l * b * h0));
        net.add_opening(
            Opening::new(
                "Донное отверстие",
                Port::Compartment(tank),
                Port::Sea,
                area,
                0.0,
                OpeningKind::Valve,
            )
            .with_cd(cd),
        );
        let t_exp = analytic_drain_time(l * b, h0, cd, area);
        let dt = 0.02;
        // Профиль уровня в контрольные моменты.
        for frac in [0.25, 0.5, 0.75] {
            let target_t = t_exp * frac;
            let steps = (target_t / dt).round() as usize;
            let mut probe = net.clone();
            probe.run(steps as f64 * dt, dt);
            let h_num = probe.compartments[tank].level();
            let h_exp = analytic_drain_level(l * b, h0, cd, area, steps as f64 * dt);
            assert!(
                (h_num - h_exp).abs() < 0.01 * h0,
                "t={target_t:.2} h_num={h_num:.4} h_exp={h_exp:.4}"
            );
        }
        // Полное опорожнение.
        let mut t = 0.0;
        while net.compartments[tank].water > 1e-4 && t < t_exp * 2.0 {
            net.step(dt);
            t += dt;
        }
        assert!((t - t_exp).abs() / t_exp < 0.01, "t={t} exp={t_exp}");
    }

    /// Два соединённых танка: уровни выравниваются, вода сохраняется.
    #[test]
    fn connected_tanks_equalize_and_conserve_water() {
        let mut net = FloodingNetwork::new(0.0);
        let a = net.add_compartment(Compartment::new("A", 4.0, 3.0, 0.0, 3.0).with_water(24.0));
        let b = net.add_compartment(Compartment::new("B", 4.0, 3.0, 0.0, 3.0).with_water(0.0));
        net.add_opening(Opening::new(
            "Клапан",
            Port::Compartment(a),
            Port::Compartment(b),
            0.05,
            0.0,
            OpeningKind::Valve,
        ));
        let total0 = net.total_water();
        net.run(120.0, 0.05);
        let la = net.compartments[a].level();
        let lb = net.compartments[b].level();
        assert!((la - lb).abs() < 1e-6, "la={la} lb={lb}");
        assert!((la - 1.0).abs() < 1e-6, "ожидался уровень 1 м");
        assert!((net.total_water() - total0).abs() < 1e-9);
    }

    /// Эталон: герметичный отсек заполняется лишь частично — воздушный карман
    /// держит воду. Равновесие: z_вн + (p − p_atm)/(ρg) = z_моря.
    #[test]
    fn sealed_compartment_stops_at_air_cushion_equilibrium() {
        let (l, b, height) = (4.0, 5.0, 3.0);
        let sea = 3.0;
        let mut net = FloodingNetwork::new(sea);
        let c = net.add_compartment(Compartment::new("Герметичный", l, b, 0.0, height).sealed());
        net.breach(c, 0.05, 0.0);
        net.run(600.0, 0.05);
        let w_num = net.compartments[c].water;

        // Независимый эталон: бисекция по объёму воды.
        let v = l * b * height;
        let rho = net.rho;
        let f = |w: f64| {
            let level = w / (l * b);
            let p = P_ATM * (v / (v - w)).powf(crate::AIR_GAMMA);
            level + (p - P_ATM) / (rho * GRAVITY) - sea
        };
        let (mut lo, mut hi) = (0.0, v * 0.999);
        for _ in 0..200 {
            let m = 0.5 * (lo + hi);
            if f(m) > 0.0 {
                hi = m;
            } else {
                lo = m;
            }
        }
        let w_exp = 0.5 * (lo + hi);
        assert!(
            (w_num - w_exp).abs() < 1e-3 * v,
            "w_num={w_num} w_exp={w_exp}"
        );
        assert!(w_num < v * 0.5, "воздушный карман должен остановить воду");

        // Открыли вентиляцию → отсек заполняется до ватерлинии.
        net.add_opening(Opening::new(
            "Вентиляция",
            Port::Compartment(c),
            Port::Sea,
            0.05,
            height,
            OpeningKind::Vent,
        ));
        net.run(900.0, 0.05);
        let level = net.compartments[c].level();
        assert!((level - sea).abs() < 0.02, "level={level} sea={sea}");
    }

    /// Каскад: пробоина в A → напор растёт → переборка срывается → затопление B.
    #[test]
    fn bulkhead_rupture_produces_cascade() {
        let mut net = FloodingNetwork::new(2.5);
        let a = net.add_compartment(Compartment::new("Нос", 4.0, 6.0, 0.0, 3.0));
        let b = net.add_compartment(Compartment::new("Средний", 6.0, 6.0, 0.0, 3.0));
        net.add_bulkhead(Bulkhead::new("ПБ-1", a, b, 1.5, 0.0));
        net.breach(a, 0.08, 0.0);
        let events = net.run(400.0, 0.05);
        assert!(events
            .iter()
            .any(|e| e.kind == FloodEventKind::BulkheadDeformed));
        let rupture = events
            .iter()
            .find(|e| e.kind == FloodEventKind::BulkheadRuptured);
        assert!(rupture.is_some(), "переборка должна сорваться");
        assert!(
            net.compartments[b].water > 1.0,
            "отсек B должен затопляться"
        );
        // Времена событий монотонны.
        for w in events.windows(2) {
            assert!(w[1].time >= w[0].time);
        }
        // Напор на момент срыва превысил предел.
        assert!(net.bulkheads[0].state == BulkheadState::Ruptured);
    }

    /// Насос держит уровень: установившийся НАПОР на пробоине
    /// Δh = (Q_насос/(Cd·A))²/(2g), т.е. уровень в отсеке = z_моря − Δh.
    #[test]
    fn pump_holds_steady_level_matching_analytics() {
        let (cd, area) = (0.7, 0.03);
        let q_pump = 0.05;
        let sea = 2.0;
        let mut net = FloodingNetwork::new(sea);
        let c = net.add_compartment(Compartment::new("Машинное", 6.0, 6.0, 0.0, 3.0));
        net.breach(c, area, 0.0);
        net.openings[0].cd = cd;
        net.add_pump(Pump::new("Насос-1", c, Port::Sea, q_pump, 5_000.0));
        net.set_pump_on("Насос-1", true);
        // Постоянная времени системы ~7 мин, поэтому считаем 80 минут.
        net.run(4800.0, 0.1);
        let dh_exp = steady_head_for_pump(q_pump, cd, area);
        let level_exp = sea - dh_exp;
        let level_num = net.compartments[c].level();
        assert!(
            (level_num - level_exp).abs() < 0.02 * dh_exp,
            "level_num={level_num} level_exp={level_exp}"
        );
        assert!(net.energy_j > 0.0);
        // Приток компенсируется насосом: уровень больше не растёт.
        assert!(
            net.last_net_flow[c].abs() < 1e-3,
            "q={}",
            net.last_net_flow[c]
        );
    }

    /// Энергобюджет режет производительность насосов.
    #[test]
    fn power_budget_limits_pumps() {
        let mut net = FloodingNetwork::new(0.0);
        let c = net.add_compartment(Compartment::new("A", 4.0, 4.0, 0.0, 3.0).with_water(32.0));
        net.add_pump(Pump::new("P1", c, Port::Sea, 0.2, 20_000.0));
        net.add_pump(Pump::new("P2", c, Port::Sea, 0.2, 20_000.0));
        net.set_pump_on("P1", true);
        net.set_pump_on("P2", true);
        net.power_budget_w = 20_000.0; // половина потребности
        net.step(1.0);
        // Ожидаем 0.2 м³ вместо 0.4 м³ за секунду.
        let removed = 32.0 - net.compartments[c].water;
        assert!((removed - 0.2).abs() < 0.02, "removed={removed}");
    }

    /// Дверь закрыта → каскада нет (борьба за живучесть работает).
    #[test]
    fn closing_door_stops_spread() {
        let mut net = FloodingNetwork::new(2.0);
        let a = net.add_compartment(Compartment::new("A", 4.0, 6.0, 0.0, 3.0));
        let b = net.add_compartment(Compartment::new("B", 4.0, 6.0, 0.0, 3.0));
        net.add_opening(Opening::new(
            "Дверь-1",
            Port::Compartment(a),
            Port::Compartment(b),
            0.6,
            0.0,
            OpeningKind::Door,
        ));
        net.breach(a, 0.05, 0.0);
        assert!(net.set_opening_open("Дверь-1", false));
        net.run(300.0, 0.05);
        assert!(net.compartments[b].water < 1e-9);
        assert!(net.compartments[a].water > 1.0);
        // Открыли обратно — вода пошла.
        net.set_opening_open("Дверь-1", true);
        net.run(300.0, 0.05);
        assert!(net.compartments[b].water > 1.0);
    }

    /// Детерминизм: два одинаковых прогона дают бит-в-бит одинаковый результат.
    #[test]
    fn flooding_is_deterministic() {
        let build = || {
            let mut net = FloodingNetwork::new(2.0);
            let a = net.add_compartment(Compartment::new("A", 4.0, 6.0, 0.0, 3.0));
            let b = net.add_compartment(Compartment::new("B", 5.0, 6.0, 0.0, 3.0).sealed());
            net.add_opening(Opening::new(
                "Дверь",
                Port::Compartment(a),
                Port::Compartment(b),
                0.3,
                0.2,
                OpeningKind::Door,
            ));
            net.add_bulkhead(Bulkhead::new("ПБ", a, b, 1.2, 0.0));
            net.breach(a, 0.06, 0.0);
            net
        };
        let mut x = build();
        let mut y = build();
        x.run(200.0, 1.0 / 30.0);
        y.run(200.0, 1.0 / 30.0);
        for (a, b) in x.compartments.iter().zip(&y.compartments) {
            assert_eq!(a.water.to_bits(), b.water.to_bits());
        }
        assert_eq!(x.time.to_bits(), y.time.to_bits());
    }

    /// Инварианты: вода не отрицательна и не превышает объём отсека.
    #[test]
    fn water_stays_within_physical_bounds() {
        let mut net = FloodingNetwork::new(5.0);
        let a = net.add_compartment(Compartment::new("A", 3.0, 4.0, 0.0, 2.0));
        let b = net.add_compartment(Compartment::new("B", 3.0, 4.0, 0.0, 2.0).sealed());
        net.breach(a, 0.5, 0.0);
        net.add_opening(Opening::new(
            "Люк",
            Port::Compartment(a),
            Port::Compartment(b),
            0.5,
            0.0,
            OpeningKind::Hatch,
        ));
        for _ in 0..2000 {
            net.step(0.1);
            for c in &net.compartments {
                assert!(c.water >= 0.0 && c.water <= c.volume() + 1e-12);
                assert!(c.level().is_finite());
            }
        }
    }

    /// Консоль: прогноз времени до заполнения и дебит пробоин.
    #[test]
    fn console_reports_inflow_and_time_to_full() {
        let mut net = FloodingNetwork::new(2.0);
        let c = net.add_compartment(Compartment::new("Нос", 4.0, 6.0, 0.0, 3.0));
        net.breach(c, 0.05, 0.0);
        net.step(0.1);
        let st = &net.status()[c];
        assert!(st.net_flow > 0.0);
        assert!(net.breach_inflow() > 0.0);
        let ttf = net.time_to_full(c).expect("должен заполняться");
        assert!(ttf > 0.0 && ttf.is_finite());
    }
}

#[test]
fn thin_crest_cannot_reverse_the_head_in_one_step() {
    use super::{Compartment, Opening};
    let mut n = FloodingNetwork::new(0.);
    n.spatial = true;
    let a = n.add_compartment(Compartment::new("трюм", 2., 2., 0., 3.).with_water(6.004));
    let b = n.add_compartment(Compartment::new("гребень", 0.02, 2., 1., 2.).with_water(0.02));
    n.add_opening(Opening::new(
        "верх",
        Port::Compartment(a),
        Port::Compartment(b),
        1.,
        1.,
        OpeningKind::Passage,
    ));
    let mean = 6.064 / 4.04;
    n.step(1. / 120.);
    for c in &n.compartments {
        assert!((c.level() - mean).abs() < 1e-10);
    }
}
