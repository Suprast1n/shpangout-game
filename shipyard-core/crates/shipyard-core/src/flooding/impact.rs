//! `ImpactField` — пробой, осколки и «время смерти» (ПАКЕТ 003, CONTEXT §4.7).
//!
//! Философия: `ImpactField` — только **источник событий** (когда и где появляется
//! пробоина какого радиуса). Источником правды для физики остаётся
//! [`FloodingNetwork`]/[`super::solver`]: сюда события попадают как пробоины
//! (рёбра графа), а дальше вода считается Торричелли как обычно.
//!
//! Модель MVP (осознанные упрощения, без FEM/CFD):
//! * энергия удара `E = m·v²/2`, на пробой идёт нормальная составляющая `E·cosθ`;
//! * радиус главной пробоины — энергетическая оценка [`Compartment::puncture_radius`]
//!   (`E = k·σ_u·t·π·r²`), НЕ бронепробиваемость де Марра (это v2.5);
//! * детерминированный конус осколков вокруг внутренней нормали: у каждого осколка
//!   своя доля энергии/массы, скорость падает с расстоянием (`v(s)=v₀·e^(−s/λ)`),
//!   время подлёта до переборки задаёт **последовательность** пробоев;
//! * осколок, дошедший до соседнего отсека, пробивает переборку остаточной энергией.
//!
//! Детерминизм: никаких `rand`, фиксированный порядок обхода осколков и отсеков,
//! все формулы замкнутые. Один `ImpactEvent` → побитово одна и та же последовательность.

use super::{Compartment, FloodingNetwork, Opening, OpeningKind, Port};
use crate::hydrostatics::Vec3;
use crate::materials::Material;
use serde::{Deserialize, Serialize};

/// Форма ударника (влияет на коэффициент формы `k` в энергетической оценке пробоя).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum ImpactShape {
    /// Риф/камень: тупой, рвёт большую рваную дыру.
    #[default]
    Rock,
    /// Лёд: продольный скрежет, умеренная пробоина.
    Ice,
    /// Снаряд/торпеда: эффективное проникновение, калиброванный коэффициент.
    Shell,
    /// Осколок: мелкая рваная пробоина.
    Fragment,
}

impl ImpactShape {
    /// Безразмерный коэффициент формы `k` в `r = √(E/(k·π·σ_u·t))`.
    /// Меньше `k` → больше радиус при той же энергии (калибруется harness'ом).
    #[inline]
    pub fn form_factor(self) -> f64 {
        match self {
            ImpactShape::Rock => 1.0,
            ImpactShape::Ice => 1.4,
            ImpactShape::Shell => 0.7,
            ImpactShape::Fragment => 1.1,
        }
    }
}

/// Событие удара (корабельная СК, СИ). Нормаль — наружная нормаль обшивки.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct ImpactEvent {
    /// Точка попадания в корабельной СК (X в нос, Y на правый борт, Z вверх), м.
    pub position: Vec3,
    /// Наружная нормаль обшивки в точке попадания (единичная).
    pub normal: Vec3,
    /// Скорость ударника, м/с (вектор).
    pub velocity_ms: Vec3,
    /// Масса ударника, кг.
    pub mass_kg: f64,
    /// Форма ударника.
    pub shape: ImpactShape,
    /// Момент попадания в модельном времени, с.
    pub timestamp_s: f64,
}

impl ImpactEvent {
    /// Полная кинетическая энергия удара `E = m·|v|²/2`, Дж.
    #[inline]
    pub fn kinetic_energy(&self) -> f64 {
        0.5 * self.mass_kg * self.velocity_ms.norm_squared()
    }

    /// Нормальная составляющая энергии пробоя `E·cosθ` (θ — угол от нормали), Дж.
    /// Касательная составляющая на дыру не работает (рикошет/скрежет — v2.5).
    pub fn normal_energy(&self) -> f64 {
        let n = self.normal;
        let nl = n.norm();
        if nl <= 1e-12 {
            return self.kinetic_energy();
        }
        let v = self.velocity_ms;
        let vl = v.norm();
        if vl <= 1e-12 {
            return 0.0;
        }
        // Ударник летит внутрь: cosθ = −(v̂·n̂) ∈ [0,1].
        let cos_theta = (-(v.dot(&n)) / (vl * nl)).clamp(0.0, 1.0);
        self.kinetic_energy() * cos_theta
    }
}

/// Материалы обшивки и переборок для расчёта пробоя.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ImpactMaterials {
    /// Материал наружной обшивки.
    pub hull: Material,
    /// Толщина наружной обшивки, м.
    pub hull_thickness_m: f64,
    /// Материал переборок.
    pub bulkhead: Material,
    /// Толщина переборок, м.
    pub bulkhead_thickness_m: f64,
}

impl Default for ImpactMaterials {
    fn default() -> Self {
        Self {
            hull: Material::STEEL,
            hull_thickness_m: 0.012,
            bulkhead: Material::STEEL,
            bulkhead_thickness_m: 0.008,
        }
    }
}

/// Один осколок детерминированного конуса.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Fragment {
    /// Радиус пробоины, которую осколок пробивает в преграде, м.
    pub radius_m: f64,
    /// Площадь пробоины, м².
    pub area_m2: f64,
    /// Начальная скорость осколка, м/с.
    pub speed_ms: f64,
    /// Время подлёта до преграды (переборки), с.
    pub time_of_flight_s: f64,
    /// Направление полёта (единичное).
    pub direction: Vec3,
    /// Остаточная энергия у преграды, Дж.
    pub residual_energy_j: f64,
}

/// Детерминированное поле осколков из одной точки попадания.
///
/// Строится из события и материалов; `fragment(angle_rad, elevation_rad)` возвращает
/// осколок в заданном направлении конуса. Порядок обхода фиксирован (по индексу).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ImpactField {
    /// Число осколков в конусе.
    pub fragment_count: usize,
    /// Полуугол конуса осколков, рад.
    pub cone_half_angle_rad: f64,
    /// Доля нормальной энергии, уходящая в осколки (остальное — главная пробоина).
    pub fragment_energy_fraction: f64,
    /// Доля массы ударника, уходящая в осколки.
    pub fragment_mass_fraction: f64,
    /// Длина затухания скорости осколка `v(s)=v₀·e^(−s/λ)`, м.
    pub decay_length_m: f64,
    /// Коэффициент формы осколка при пробое переборки.
    pub fragment_form_factor: f64,
    /// Минимальный радиус пробоины, который считаем состоявшимся, м.
    pub min_breach_radius_m: f64,
}

impl Default for ImpactField {
    fn default() -> Self {
        Self {
            fragment_count: 8,
            cone_half_angle_rad: 50.0_f64.to_radians(),
            fragment_energy_fraction: 0.35,
            fragment_mass_fraction: 0.15,
            decay_length_m: 8.0,
            fragment_form_factor: ImpactShape::Fragment.form_factor(),
            min_breach_radius_m: 0.005,
        }
    }
}

impl ImpactField {
    /// Осколок в направлении `(azimuth, elevation)` вокруг внутренней нормали.
    ///
    /// `azimuth` — угол вокруг оси конуса (0 = «в нос» в плоскости, перпендикулярной
    /// нормали), `elevation` — отклонение от оси (0 = строго по оси). Для конуса
    /// используется фиксированный полуугол; `elevation` позволяет выбрать произвольный
    /// луч внутри конуса (для тестов и вариаций).
    pub fn fragment(
        &self,
        event: &ImpactEvent,
        materials: &ImpactMaterials,
        azimuth_rad: f64,
        elevation_rad: f64,
        distance_to_barrier_m: f64,
    ) -> Fragment {
        let axis = inward_axis(event.normal);
        let (t1, t2) = cone_basis(axis);
        let el = elevation_rad.clamp(0.0, self.cone_half_angle_rad);
        let dir = (axis * el.cos() + (t1 * azimuth_rad.cos() + t2 * azimuth_rad.sin()) * el.sin())
            .normalize();

        let e_total = event.normal_energy();
        let n = self.fragment_count.max(1) as f64;
        let e_frag = e_total * self.fragment_energy_fraction / n;
        let m_frag = (event.mass_kg * self.fragment_mass_fraction / n).max(1e-9);
        let v0 = (2.0 * e_frag / m_frag).sqrt();

        let l = distance_to_barrier_m.max(0.0);
        let lambda = self.decay_length_m.max(1e-6);
        // v(s) = v0·e^(−s/λ) → t = ∫0^L ds/v(s) = (λ/v0)·(e^(L/λ) − 1).
        let tof = if v0 > 1e-9 {
            (lambda / v0) * ((l / lambda).exp() - 1.0)
        } else {
            f64::INFINITY
        };
        let residual = e_frag * (-2.0 * l / lambda).exp();
        let radius = Compartment::puncture_radius(
            residual,
            &materials.bulkhead,
            materials.bulkhead_thickness_m,
            self.fragment_form_factor,
        );
        Fragment {
            radius_m: radius,
            area_m2: std::f64::consts::PI * radius * radius,
            speed_ms: v0,
            time_of_flight_s: tof,
            direction: dir,
            residual_energy_j: residual,
        }
    }
}

/// Внутренняя нормаль (ось конуса осколков) = −наружная нормаль.
fn inward_axis(normal: Vec3) -> Vec3 {
    let n = normal.norm();
    if n <= 1e-12 {
        Vec3::new(0.0, -1.0, 0.0)
    } else {
        -normal / n
    }
}

/// Ортонормированный базис (t1, t2) в плоскости, перпендикулярной оси конуса.
/// t1 по возможности «в нос» (проекция глобального X), чтобы азимут 0 = в нос.
fn cone_basis(axis: Vec3) -> (Vec3, Vec3) {
    let x = Vec3::new(1.0, 0.0, 0.0);
    let mut t1 = x - axis * axis.dot(&x);
    if t1.norm() <= 1e-6 {
        let y = Vec3::new(0.0, 1.0, 0.0);
        t1 = y - axis * axis.dot(&y);
    }
    let t1 = t1.normalize();
    let t2 = axis.cross(&t1).normalize();
    (t1, t2)
}

/// Запланированная пробоина: отсек, момент, радиус, площадь, отметка.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct ScheduledBreach {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub xy: Option<[f64; 2]>,
    pub compartment: usize,
    pub time_s: f64,
    pub radius_m: f64,
    pub area_m2: f64,
    /// Отметка центра пробоины в корабельной СК (Z), м.
    pub z: f64,
    /// Главная пробоина (от самого ударника) или осколочная.
    pub primary: bool,
}

/// Запись в ленте попаданий для HUD («чёрный ящик»).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ImpactRecord {
    pub time_s: f64,
    pub compartment: usize,
    pub compartment_name: String,
    pub radius_m: f64,
    pub area_m2: f64,
    /// Главная пробоина или осколок.
    pub primary: bool,
}

/// Состояние корпуса после попадания.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default, PartialOrd, Ord)]
pub enum HullStatus {
    #[default]
    Intact,
    /// Пробито ≥ 2 отсеков.
    Compromised,
    /// Потеря запаса плавучести ниже порога.
    Critical,
    /// Корпус разделился на обломки (ПАКЕТ 005).
    Broken,
}

impl HullStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            HullStatus::Intact => "intact",
            HullStatus::Compromised => "compromised",
            HullStatus::Critical => "critical",
            HullStatus::Broken => "broken",
        }
    }
}

/// Порог запаса плавучести (доля полного объёма), ниже которого корпус `Critical`.
pub const CRITICAL_RESERVE_FRACTION: f64 = 0.10;

/// Результат попадания: последовательность пробоев и интегральные последствия.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ImpactOutcome {
    /// Все пробоины в порядке модельного времени (главная + осколки).
    pub breaches: Vec<ScheduledBreach>,
    /// Пробитые отсеки и момент пробоя, `(usize, f64)` в порядке времени.
    pub breached_compartments: Vec<(usize, f64)>,
    /// Суммарный начальный поток воды через пробоины (Торричелли), м³/с.
    pub total_inflow_m3s: f64,
    /// Запас плавучести после попадания, % (box-аппроксимация по графу отсеков).
    pub reserve_buoyancy_pct: f64,
    /// Потеря GM на свободные поверхности, м (оценка по графу отсеков).
    pub gm_loss_m: f64,
    /// Состояние корпуса.
    pub hull_status: HullStatus,
    /// Человекочитаемые предупреждения.
    pub warnings: Vec<String>,
}

/// Индекс отсека, содержащего продольную координату `x` (детерминированный обход).
fn compartment_at(net: &FloodingNetwork, x: f64) -> Option<usize> {
    net.compartments.iter().position(|c| c.contains_x(x))
}

/// Соседний отсек за переборкой в направлении `sign` (+1 в нос, −1 в корму).
fn neighbor(net: &FloodingNetwork, comp: usize, sign: f64) -> Option<usize> {
    let c = &net.compartments[comp];
    let boundary = if sign > 0.0 { c.x_end() } else { c.x_start };
    // Ищем отсек, чья граница совпадает с boundary и который лежит за ней.
    let mut best: Option<usize> = None;
    for (i, o) in net.compartments.iter().enumerate() {
        if i == comp {
            continue;
        }
        let touches = if sign > 0.0 {
            (o.x_start - boundary).abs() < 1e-6
        } else {
            (o.x_end() - boundary).abs() < 1e-6
        };
        if touches {
            // Детерминизм: при нескольких кандидатах берём первый по индексу.
            if best.is_none() {
                best = Some(i);
            }
        }
    }
    best
}

/// Вычислить последствия попадания, НЕ изменяя граф (чистая функция).
///
/// `net` нужен только для геометрии отсеков (позиции/объёмы) и уровня моря.
pub fn compute_impacts(
    net: &FloodingNetwork,
    event: &ImpactEvent,
    field: &ImpactField,
    materials: &ImpactMaterials,
) -> ImpactOutcome {
    compute_local_impact(net, event, field, materials, None)
}

pub(crate) fn compute_local_impact(
    net: &FloodingNetwork,
    event: &ImpactEvent,
    field: &ImpactField,
    materials: &ImpactMaterials,
    cell: Option<usize>,
) -> ImpactOutcome {
    let mut breaches: Vec<ScheduledBreach> = Vec::new();
    let mut warnings: Vec<String> = Vec::new();

    let hit = cell.or_else(|| compartment_at(net, event.position.x));
    let e_normal = event.normal_energy();

    if let Some(comp) = hit {
        let c = &net.compartments[comp];
        let z = event.position.z.clamp(c.base_z, c.base_z + c.height);
        // Главная пробоина: вся нормальная энергия минус доля осколков.
        let e_primary = e_normal * (1.0 - field.fragment_energy_fraction);
        let r0 = Compartment::puncture_radius(
            e_primary,
            &materials.hull,
            materials.hull_thickness_m,
            event.shape.form_factor(),
        );
        if r0 >= field.min_breach_radius_m {
            breaches.push(ScheduledBreach {
                compartment: comp,
                time_s: event.timestamp_s,
                radius_m: r0,
                area_m2: std::f64::consts::PI * r0 * r0,
                z,
                xy: cell.map(|_| [event.position.x, event.position.y]),
                primary: true,
            });
        } else {
            warnings.push(format!(
                "Удар {:.0} Дж не пробил обшивку «{}» (радиус {:.3} м < {:.3} м).",
                e_normal, c.name, r0, field.min_breach_radius_m
            ));
        }

        // Осколки: детерминированный конус, обход по индексу.
        let n = field.fragment_count.max(1);
        // Аккумуляторы по соседним отсекам: суммарная площадь + ранний момент.
        let mut fwd_area = 0.0_f64;
        let mut fwd_time = f64::INFINITY;
        let mut aft_area = 0.0_f64;
        let mut aft_time = f64::INFINITY;
        for i in 0..n {
            let azimuth = std::f64::consts::TAU * i as f64 / n as f64;
            let el = field.cone_half_angle_rad;
            // Направление и продольная компонента.
            let axis = inward_axis(event.normal);
            let (t1, t2) = cone_basis(axis);
            let dir = (axis * el.cos() + (t1 * azimuth.cos() + t2 * azimuth.sin()) * el.sin())
                .normalize();
            let dx = dir.x;
            if dx.abs() < 1e-9 {
                continue; // осколок не идёт вдоль корпуса — переборку не пробьёт
            }
            let sign = dx.signum();
            if neighbor(net, comp, sign).is_none() {
                continue; // за переборкой нет отсека (край корпуса)
            }
            let boundary = if sign > 0.0 { c.x_end() } else { c.x_start };
            let dist = (boundary - event.position.x) / dx;
            if dist <= 0.0 || !dist.is_finite() {
                continue;
            }
            let frag = field.fragment(event, materials, azimuth, el, dist);
            if frag.radius_m < field.min_breach_radius_m {
                continue;
            }
            let t_arr = event.timestamp_s + frag.time_of_flight_s;
            if sign > 0.0 {
                fwd_area += frag.area_m2;
                fwd_time = fwd_time.min(t_arr);
            } else {
                aft_area += frag.area_m2;
                aft_time = aft_time.min(t_arr);
            }
        }
        // Агрегируем по одному пробою на соседний отсек (ранний момент, сумма площадей).
        for (sign, area, t_arr) in [(1.0, fwd_area, fwd_time), (-1.0, aft_area, aft_time)] {
            if area <= 0.0 || !t_arr.is_finite() {
                continue;
            }
            if let Some(target) = neighbor(net, comp, sign) {
                let tc = &net.compartments[target];
                let r = (area / std::f64::consts::PI).sqrt();
                let z = event.position.z.clamp(tc.base_z, tc.base_z + tc.height);
                breaches.push(ScheduledBreach {
                    compartment: target,
                    time_s: t_arr,
                    radius_m: r,
                    area_m2: area,
                    z,
                    xy: None,
                    primary: false,
                });
            }
        }
    } else {
        warnings.push(format!(
            "Попадание в X={:.2} м не сопоставлено ни с одним отсеком — пробоины нет.",
            event.position.x
        ));
    }

    // Сортировка по времени (детерминированная, стабильная по порядку добавления).
    breaches.sort_by(|a, b| a.time_s.total_cmp(&b.time_s));

    // Пробитые отсеки в порядке времени (уникальные, ранний момент).
    let mut breached_compartments: Vec<(usize, f64)> = Vec::new();
    for b in &breaches {
        if !breached_compartments
            .iter()
            .any(|(c, _)| *c == b.compartment)
        {
            breached_compartments.push((b.compartment, b.time_s));
        }
    }

    // Начальный поток через пробоины (Торричелли, уровень моря − уровень в отсеке).
    let mut total_inflow = 0.0;
    for b in &breaches {
        let c = &net.compartments[b.compartment];
        let dh = net.sea_level - c.level();
        if dh > 0.0 {
            total_inflow += 0.7 * b.area_m2 * (2.0 * crate::GRAVITY * dh).sqrt();
        }
    }

    // Запас плавучести и потеря GM — box-аппроксимация по графу отсеков.
    // (ShipWorld уточняет их реальной гидростатикой корпуса.)
    let total_vol: f64 = net.compartments.iter().map(|c| c.volume()).sum();
    let below_sea: f64 = net
        .compartments
        .iter()
        .map(|c| c.plan_area() * (net.sea_level - c.base_z).clamp(0.0, c.height))
        .sum();
    let reserve_pct = if total_vol > 1e-9 {
        100.0 * (total_vol - below_sea) / total_vol
    } else {
        0.0
    };
    let gm_loss = crate::hydrostatics::free_surface_correction(
        net.free_surface_moment_sum(),
        below_sea.max(1e-9),
    );

    // Состояние корпуса.
    let n_breached = breached_compartments.len();
    let hull_status = if reserve_pct / 100.0 < CRITICAL_RESERVE_FRACTION {
        HullStatus::Critical
    } else if n_breached >= 2 {
        HullStatus::Compromised
    } else {
        HullStatus::Intact
    };

    if n_breached >= 2 {
        warnings.push(format!(
            "Пробито отсеков: {n_breached} — корпус повреждён (Compromised), каскад затопления вероятен."
        ));
    }
    if hull_status == HullStatus::Critical {
        warnings.push(format!(
            "Запас плавучести {:.0}% ниже порога {:.0}% — корпус в критическом состоянии.",
            reserve_pct,
            CRITICAL_RESERVE_FRACTION * 100.0
        ));
    }
    if total_inflow > 1e-9 {
        warnings.push(format!(
            "Начальный приток через пробоины: {total_inflow:.3} м³/с. Борьба за живучесть: насосы, пластырь, контрзатопление."
        ));
    }

    ImpactOutcome {
        breaches,
        breached_compartments,
        total_inflow_m3s: total_inflow,
        reserve_buoyancy_pct: reserve_pct,
        gm_loss_m: gm_loss,
        hull_status,
        warnings,
    }
}

/// Применить попадание к графу: добавить пробоины как рёбра и записать ленту.
///
/// Главная пробоина открывается сразу (в момент удара); осколки — в свои моменты
/// модельного времени (их обрабатывает очередь в `ShipWorld::tick_damage`). Здесь
/// добавляются все пробоины сразу для немедленного расчёта; для отложенного
/// применения используй [`compute_impacts`] + очередь.
pub fn apply_impacts(
    net: &mut FloodingNetwork,
    event: &ImpactEvent,
    field: &ImpactField,
    materials: &ImpactMaterials,
) -> ImpactOutcome {
    let outcome = compute_impacts(net, event, field, materials);
    for b in &outcome.breaches {
        net.add_opening(
            Opening::new(
                format!("Пробоина (удар t={:.2})", b.time_s),
                Port::Sea,
                Port::Compartment(b.compartment),
                b.area_m2,
                b.z,
                OpeningKind::Breach,
            )
            .with_cd(0.7),
        );
        net.impact_log.push(ImpactRecord {
            time_s: b.time_s,
            compartment: b.compartment,
            compartment_name: net.compartments[b.compartment].name.clone(),
            radius_m: b.radius_m,
            area_m2: b.area_m2,
            primary: b.primary,
        });
    }
    outcome
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::{Bulkhead, Compartment};

    /// Баржа 20×6×3, три отсека по длине, уровень моря = осадка 1 м.
    fn barge_net() -> FloodingNetwork {
        let mut net = FloodingNetwork::new(1.0);
        let l = 20.0 / 3.0;
        net.add_compartment(Compartment::new("Корма", l, 6.0, 0.0, 3.0).at_x(-10.0));
        net.add_compartment(Compartment::new("Средний", l, 6.0, 0.0, 3.0).at_x(-10.0 + l));
        net.add_compartment(Compartment::new("Нос", l, 6.0, 0.0, 3.0).at_x(-10.0 + 2.0 * l));
        net.add_bulkhead(Bulkhead::new("ПБ-1", 0, 1, 1.5, 0.0));
        net.add_bulkhead(Bulkhead::new("ПБ-2", 1, 2, 1.5, 0.0));
        net
    }

    fn side_hit() -> ImpactEvent {
        ImpactEvent {
            position: Vec3::new(0.0, 3.0, 0.5),
            normal: Vec3::new(0.0, 1.0, 0.0),
            velocity_ms: Vec3::new(0.0, -300.0, 0.0),
            mass_kg: 20.0,
            shape: ImpactShape::Shell,
            timestamp_s: 0.0,
        }
    }

    /// Детерминизм: одно событие → идентичная последовательность пробоев (бит-в-бит).
    #[test]
    fn impact_is_deterministic() {
        let net = barge_net();
        let ev = side_hit();
        let field = ImpactField::default();
        let mat = ImpactMaterials::default();
        let a = compute_impacts(&net, &ev, &field, &mat);
        let b = compute_impacts(&net, &ev, &field, &mat);
        assert_eq!(a, b);
        for (x, y) in a.breaches.iter().zip(&b.breaches) {
            assert_eq!(x.time_s.to_bits(), y.time_s.to_bits());
            assert_eq!(x.radius_m.to_bits(), y.radius_m.to_bits());
        }
    }

    /// Аналитика: радиус главной пробоины совпадает с `Compartment::puncture_radius`
    /// при той же энергии до 1e-12.
    #[test]
    fn primary_radius_matches_puncture_formula() {
        let net = barge_net();
        let ev = side_hit();
        let field = ImpactField::default();
        let mat = ImpactMaterials::default();
        let out = compute_impacts(&net, &ev, &field, &mat);
        let primary = out.breaches.iter().find(|b| b.compartment == 1).unwrap();
        let e_primary = ev.normal_energy() * (1.0 - field.fragment_energy_fraction);
        let r_expected = Compartment::puncture_radius(
            e_primary,
            &mat.hull,
            mat.hull_thickness_m,
            ev.shape.form_factor(),
        );
        assert!((primary.radius_m - r_expected).abs() < 1e-12);
        assert!((primary.area_m2 - std::f64::consts::PI * r_expected * r_expected).abs() < 1e-12);
    }

    /// Энергия удара: E = m·v²/2 и нормальная составляющая.
    #[test]
    fn kinetic_and_normal_energy() {
        let ev = side_hit();
        assert!((ev.kinetic_energy() - 0.5 * 20.0 * 300.0_f64.powi(2)).abs() < 1e-6);
        // Нормальный удар: cosθ = 1.
        assert!((ev.normal_energy() - ev.kinetic_energy()).abs() < 1e-6);
        // Касательный удар: cosθ = 0 → на пробой энергии нет.
        let mut grazing = ev;
        grazing.velocity_ms = Vec3::new(300.0, 0.0, 0.0);
        assert!(grazing.normal_energy().abs() < 1e-9);
    }

    /// Физика: поток через пробоину по Торричелли, знак меняется при уровне выше моря.
    #[test]
    fn breach_flow_sign_follows_head() {
        let mut net = barge_net();
        let ev = side_hit();
        apply_impacts(
            &mut net,
            &ev,
            &ImpactField::default(),
            &ImpactMaterials::default(),
        );
        // Уровень моря 1.0 > уровень в отсеке 0 → приток положительный.
        assert!(net.breach_inflow() > 0.0);
        // Поднимем воду в среднем отсеке выше моря → отток (знак минус).
        net.compartments[1].water = net.compartments[1].plan_area() * 2.0; // уровень 2 м
        let q1: f64 = net
            .openings
            .iter()
            .filter(|o| o.kind == OpeningKind::Breach && o.b == Port::Compartment(1))
            .map(|o| net.opening_flow(o))
            .sum();
        assert!(
            q1 < 0.0,
            "при уровне выше моря поток должен быть отрицательным (отток), q={q1}"
        );
    }

    /// Осколки пробивают соседние отсеки: последовательность по времени.
    #[test]
    fn fragments_breach_neighbors_in_time_order() {
        let net = barge_net();
        let out = compute_impacts(
            &net,
            &side_hit(),
            &ImpactField::default(),
            &ImpactMaterials::default(),
        );
        // Главная в среднем (1), осколки в корму (0) и нос (2).
        assert!(out.breached_compartments.iter().any(|(c, _)| *c == 1));
        assert!(
            out.breached_compartments.len() >= 2,
            "должны быть пробиты соседи"
        );
        // Времена монотонны.
        for w in out.breaches.windows(2) {
            assert!(w[1].time_s >= w[0].time_s);
        }
        // Главная пробоина — самая ранняя.
        assert_eq!(out.breaches[0].compartment, 1);
        assert_eq!(out.breaches[0].time_s, 0.0);
    }

    /// Обратная связь: hull_status меняется, warnings читаемы.
    #[test]
    fn hull_status_and_warnings() {
        let net = barge_net();
        let out = compute_impacts(
            &net,
            &side_hit(),
            &ImpactField::default(),
            &ImpactMaterials::default(),
        );
        assert!(out.hull_status >= HullStatus::Compromised);
        assert!(!out.warnings.is_empty());
        assert!(out.warnings.iter().any(|w| w.contains("Пробито отсеков")));
    }

    /// Слабый удар не пробивает обшивку.
    #[test]
    fn weak_impact_does_not_breach() {
        let net = barge_net();
        let mut ev = side_hit();
        ev.mass_kg = 0.05;
        ev.velocity_ms = Vec3::new(0.0, -5.0, 0.0);
        let out = compute_impacts(
            &net,
            &ev,
            &ImpactField::default(),
            &ImpactMaterials::default(),
        );
        assert!(out.breaches.is_empty());
        assert_eq!(out.hull_status, HullStatus::Intact);
        assert!(out.warnings.iter().any(|w| w.contains("не пробил")));
    }

    /// Время подлёта осколка растёт с расстоянием (замкнутая формула).
    #[test]
    fn time_of_flight_increases_with_distance() {
        let field = ImpactField::default();
        let ev = side_hit();
        let mat = ImpactMaterials::default();
        let f1 = field.fragment(&ev, &mat, 0.0, field.cone_half_angle_rad, 2.0);
        let f2 = field.fragment(&ev, &mat, 0.0, field.cone_half_angle_rad, 6.0);
        assert!(f2.time_of_flight_s > f1.time_of_flight_s);
        // Аналитика: t = (λ/v0)(e^(L/λ) − 1).
        let lambda = field.decay_length_m;
        let v0 = f1.speed_ms;
        let t_expected = (lambda / v0) * ((2.0_f64 / lambda).exp() - 1.0);
        assert!((f1.time_of_flight_s - t_expected).abs() < 1e-12);
        // Остаточная энергия падает с расстоянием.
        assert!(f2.residual_energy_j < f1.residual_energy_j);
    }

    /// Попадание мимо отсеков → нет пробоин, есть предупреждение.
    #[test]
    fn miss_outside_compartments() {
        let net = barge_net();
        let mut ev = side_hit();
        ev.position.x = 50.0;
        let out = compute_impacts(
            &net,
            &ev,
            &ImpactField::default(),
            &ImpactMaterials::default(),
        );
        assert!(out.breaches.is_empty());
        assert!(out.warnings.iter().any(|w| w.contains("не сопоставлено")));
    }

    /// apply_impacts добавляет пробоины как рёбра графа; затопление идёт.
    #[test]
    fn apply_impacts_feeds_flooding() {
        let mut net = barge_net();
        let out = apply_impacts(
            &mut net,
            &side_hit(),
            &ImpactField::default(),
            &ImpactMaterials::default(),
        );
        assert_eq!(net.openings.len(), out.breaches.len());
        net.run(120.0, 0.05);
        assert!(
            net.total_water() > 1.0,
            "вода должна поступать через пробоины"
        );
        assert!(net.compartments[1].water > 0.0);
    }
}
