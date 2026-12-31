//! Корпусная балка: эпюры нагрузки, срезающей силы, изгибающего момента,
//! напряжения σ = M/Z, трещины и разрыв (незаскриптованный разлом).

use super::{thin_wall_uniform, StructuralProperties};
use crate::error::{CoreError, Result};
use crate::geometry::Hull;
use crate::hydrostatics::{
    buoyancy_per_meter, cumulative, integrate, submerged_sections_with_profile, IntegrationRule,
    SeaSurface, WaterPlane,
};
use crate::materials::Material;
use crate::GRAVITY;
use serde::{Deserialize, Serialize};

/// Сосредоточенный груз, Н (положительный = вниз).
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct PointLoad {
    pub x: f64,
    pub force_n: f64,
}

impl PointLoad {
    pub fn from_mass(x: f64, mass_kg: f64) -> Self {
        Self {
            x,
            force_n: mass_kg * GRAVITY,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default, PartialOrd, Ord)]
pub enum SectionDamage {
    #[default]
    Intact,
    /// σ > yield: прочность сечения снижена.
    Cracked,
    /// σ > ultimate: кольцо соединений разрушено → корпус делится на тела.
    Ruptured,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum DamageKind {
    Crack,
    Rupture,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct DamageEvent {
    pub station_index: usize,
    pub x: f64,
    pub kind: DamageKind,
    /// Достигнутое напряжение, Па.
    pub sigma: f64,
    /// Предел, который был превышен, Па.
    pub limit: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BeamStation {
    pub x: f64,
    /// Погонный вес (конструкция + груз), Н/м, вниз положителен.
    pub weight_per_m: f64,
    /// Погонная плавучесть, Н/м, вверх положительна.
    pub buoyancy_per_m: f64,
    pub structural: StructuralProperties,
    pub material: Material,
    /// Качество шва 0..1 — множитель к допускаемым напряжениям.
    pub weld_quality: f64,
    #[serde(default)]
    pub damage: SectionDamage,
}

impl BeamStation {
    /// Допустимое напряжение по текучести с учётом качества шва, Па.
    #[inline]
    pub fn allow_yield(&self) -> f64 {
        self.material.yield_strength * self.weld_quality.clamp(0.0, 1.0)
    }

    #[inline]
    pub fn allow_ultimate(&self) -> f64 {
        self.material.ultimate_strength * self.weld_quality.clamp(0.0, 1.0)
    }

    /// Эффективные моменты сопротивления с учётом повреждения.
    /// Трещина «съедает» 40% момента сопротивления (игровой коэффициент,
    /// вынесен в константу, чтобы тюнинг был явным).
    pub fn effective_z(&self) -> (f64, f64) {
        const CRACKED_Z_FACTOR: f64 = 0.6;
        let k = match self.damage {
            SectionDamage::Intact => 1.0,
            SectionDamage::Cracked => CRACKED_Z_FACTOR,
            SectionDamage::Ruptured => 0.0,
        };
        (self.structural.z_deck * k, self.structural.z_keel * k)
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BeamModel {
    pub stations: Vec<BeamStation>,
}

/// Отчёт по прочности — вход «чёрного ящика» и теплокарты напряжений.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct AnalysisReport {
    pub x: Vec<f64>,
    /// Сбалансированная погонная нагрузка (плавучесть − вес), Н/м.
    pub net_load: Vec<f64>,
    /// Срезающая сила, Н.
    pub shear: Vec<f64>,
    /// Изгибающий момент, Н·м (>0 провис, <0 перегиб).
    pub moment: Vec<f64>,
    /// Напряжение в палубе, Па (растяжение +).
    pub sigma_deck: Vec<f64>,
    /// Напряжение в киле, Па.
    pub sigma_keel: Vec<f64>,
    /// Использование прочности (max|σ| / σ_yield_eff), 1.0 = предел.
    pub utilization: Vec<f64>,
    pub damage: Vec<SectionDamage>,
    pub events: Vec<DamageEvent>,
    pub max_abs_moment: f64,
    pub max_utilization: f64,
    /// Индекс станции с максимальным использованием прочности.
    pub critical_station: usize,
}

impl AnalysisReport {
    /// Человекочитаемая причина для кнопки «Почему это произошло?».
    pub fn explain(&self) -> String {
        let i = self.critical_station;
        let m = self.moment[i];
        let mode = if m < 0.0 {
            "перегиб/hogging"
        } else {
            "провис/sagging"
        };
        let u = self.utilization[i];
        let state = match self.damage[i] {
            SectionDamage::Intact => "конструкция целая",
            SectionDamage::Cracked => "трещина: прочность сечения снижена",
            SectionDamage::Ruptured => "разрыв: корпус разделился на части",
        };
        format!(
            "Критическое сечение x = {:.2} м: M = {:.0} кН·м ({}), σ = {:.1} МПа, \
             использование {:.0}% от предела текучести — {}.",
            self.x[i],
            m / 1e3,
            mode,
            self.sigma_deck[i].abs().max(self.sigma_keel[i].abs()) / 1e6,
            u * 100.0,
            state
        )
    }
}

/// Распределение сосредоточенных грузов по станциям «шляпкой» с сохранением
/// суммарной силы (∫q dx = ΣP при интегрировании трапециями).
pub fn distribute_point_loads(xs: &[f64], loads: &[PointLoad]) -> Result<Vec<f64>> {
    let n = xs.len();
    if n < 2 {
        return Err(CoreError::TooFewPoints { need: 2, got: n });
    }
    for w in xs.windows(2) {
        if !(w[1] > w[0]) {
            return Err(CoreError::StationsNotSorted);
        }
    }
    // «Грузовые длины» станций = веса трапеций.
    let mut trib = vec![0.0; n];
    trib[0] = (xs[1] - xs[0]) * 0.5;
    trib[n - 1] = (xs[n - 1] - xs[n - 2]) * 0.5;
    for i in 1..n - 1 {
        trib[i] = (xs[i + 1] - xs[i - 1]) * 0.5;
    }
    let mut q = vec![0.0; n];
    for l in loads {
        let (i, w) = if l.x <= xs[0] {
            (0, 1.0)
        } else if l.x >= xs[n - 1] {
            (n - 1, 1.0)
        } else {
            let idx = xs.partition_point(|&v| v < l.x) - 1;
            let h = xs[idx + 1] - xs[idx];
            let w_right = (l.x - xs[idx]) / h;
            q[idx] += l.force_n * (1.0 - w_right) / trib[idx];
            q[idx + 1] += l.force_n * w_right / trib[idx + 1];
            continue;
        };
        q[i] += l.force_n * w / trib[i];
    }
    Ok(q)
}

/// Убирает линейную невязку нагрузки, чтобы свободная балка была в равновесии:
/// ∫u dx = 0 и ∫x·u dx = 0 (иначе эпюры «уплывают» на концах).
pub fn balance_load(xs: &[f64], u: &[f64], rule: IntegrationRule) -> Result<Vec<f64>> {
    let n = xs.len();
    let ones = vec![1.0; n];
    let s0 = integrate(xs, &ones, rule)?;
    let s1 = integrate(xs, xs, rule)?;
    let s2: Vec<f64> = xs.iter().map(|x| x * x).collect();
    let s2 = integrate(xs, &s2, rule)?;
    let i0 = integrate(xs, u, rule)?;
    let ux: Vec<f64> = xs.iter().zip(u).map(|(x, v)| x * v).collect();
    let i1 = integrate(xs, &ux, rule)?;
    let det = s0 * s2 - s1 * s1;
    if det.abs() < 1e-15 {
        return Err(CoreError::Invalid("вырожденная сетка станций"));
    }
    let a = (i0 * s2 - i1 * s1) / det;
    let b = (i1 * s0 - i0 * s1) / det;
    Ok(xs.iter().zip(u).map(|(x, v)| v - (a + b * x)).collect())
}

/// Эпюры V(x) и M(x) для свободной балки (свободные концы: V=M=0 на концах).
pub fn shear_moment(
    xs: &[f64],
    net_load: &[f64],
    rule: IntegrationRule,
) -> Result<(Vec<f64>, Vec<f64>)> {
    let shear = cumulative(xs, net_load, rule)?;
    let moment = cumulative(xs, &shear, rule)?;
    Ok((shear, moment))
}

impl BeamModel {
    /// Сборка балки из корпуса: плавучесть по сечениям, вес конструкции + грузы.
    pub fn from_hull(
        hull: &Hull,
        plane: &WaterPlane,
        sea: &SeaSurface,
        loads: &[PointLoad],
        rho: f64,
        rule: IntegrationRule,
    ) -> Result<Self> {
        let profile: Vec<f64> = hull
            .frames
            .iter()
            .map(|f| sea.elevation(f.station))
            .collect();
        Self::from_hull_profile(hull, plane, &profile, loads, rho, rule)
    }

    /// Балка по явному волновому профилю η на станциях (из `WaveField::profile_along_hull`).
    /// Знаки моментов — ADR-0002 (провис M>0, перегиб M<0), не меняются.
    pub fn from_hull_profile(
        hull: &Hull,
        plane: &WaterPlane,
        elevations: &[f64],
        loads: &[PointLoad],
        rho: f64,
        rule: IntegrationRule,
    ) -> Result<Self> {
        let sections = submerged_sections_with_profile(hull, plane, elevations)?;
        Self::from_sections(hull, &sections, loads, rho, rule)
    }

    pub(crate) fn from_sections(
        hull: &Hull,
        sections: &[crate::hydrostatics::SubmergedSection],
        loads: &[PointLoad],
        rho: f64,
        rule: IntegrationRule,
    ) -> Result<Self> {
        Self::with_joints(hull, sections, loads, rho, rule, &hull.rivet_layout()?)
    }

    pub(crate) fn with_joints(
        hull: &Hull,
        sections: &[crate::hydrostatics::SubmergedSection],
        loads: &[PointLoad],
        rho: f64,
        rule: IntegrationRule,
        joints: &[crate::geometry::Joint],
    ) -> Result<Self> {
        let buoy = buoyancy_per_meter(sections, rho);
        let xs = hull.stations();
        // Проверяем сетку станций под выбранное правило интегрирования заранее,
        // чтобы analyze() не падал на неожиданном чертеже.
        let zeros = vec![0.0; xs.len()];
        let _ = integrate(&xs, &zeros, rule)?;
        let cargo = distribute_point_loads(&xs, loads)?;
        let mut stations = Vec::with_capacity(hull.frames.len());
        for (i, f) in hull.frames.iter().enumerate() {
            let structural = if hull.block_hull {
                StructuralProperties::default()
            } else {
                thin_wall_uniform(&f.section, f.plate_thickness)?
            };
            let weight_struct = structural.mass_per_meter(f.material.density) * GRAVITY;
            stations.push(BeamStation {
                x: f.station,
                weight_per_m: weight_struct + cargo[i],
                buoyancy_per_m: buoy[i],
                structural,
                material: f.material.clone(),
                weld_quality: f.weld_quality,
                damage: SectionDamage::Intact,
            });
        }
        super::framing::reinforce(hull, &mut stations, rule, joints)?;
        Ok(Self { stations })
    }

    /// Полный вес судна по балке, Н (конструкция + грузы).
    pub fn total_weight_n(&self, rule: IntegrationRule) -> Result<f64> {
        let xs: Vec<f64> = self.stations.iter().map(|s| s.x).collect();
        let w: Vec<f64> = self.stations.iter().map(|s| s.weight_per_m).collect();
        integrate(&xs, &w, rule)
    }

    /// Расчёт эпюр, напряжений и повреждений. Повреждения только нарастают.
    pub fn analyze(&self, rule: IntegrationRule) -> Result<AnalysisReport> {
        let n = self.stations.len();
        if n < 2 {
            return Err(CoreError::TooFewPoints { need: 2, got: n });
        }
        let xs: Vec<f64> = self.stations.iter().map(|s| s.x).collect();
        let raw: Vec<f64> = self
            .stations
            .iter()
            .map(|s| s.buoyancy_per_m - s.weight_per_m)
            .collect();
        let net = balance_load(&xs, &raw, rule)?;
        let (shear, moment) = shear_moment(&xs, &net, rule)?;

        let mut sigma_deck = vec![0.0; n];
        let mut sigma_keel = vec![0.0; n];
        let mut utilization = vec![0.0; n];
        let mut damage = vec![SectionDamage::Intact; n];
        let mut events = Vec::new();

        for (i, s) in self.stations.iter().enumerate() {
            let (zd, zk) = s.effective_z();
            let m = moment[i];
            // Провис (M>0): палуба сжата, киль растянут. Перегиб — наоборот.
            sigma_deck[i] = if zd > 1e-12 { -m / zd } else { 0.0 };
            sigma_keel[i] = if zk > 1e-12 { m / zk } else { 0.0 };
            let sigma_max = sigma_deck[i].abs().max(sigma_keel[i].abs());
            let ay = s.allow_yield();
            let au = s.allow_ultimate();
            utilization[i] = if ay > 0.0 {
                sigma_max / ay
            } else {
                f64::INFINITY
            };

            let mut state = s.damage;
            if s.damage == SectionDamage::Ruptured {
                // Разорванное сечение не несёт момент.
                sigma_deck[i] = 0.0;
                sigma_keel[i] = 0.0;
            } else {
                if sigma_max > au && state != SectionDamage::Ruptured {
                    state = SectionDamage::Ruptured;
                    events.push(DamageEvent {
                        station_index: i,
                        x: s.x,
                        kind: DamageKind::Rupture,
                        sigma: sigma_max,
                        limit: au,
                    });
                } else if sigma_max > ay && state == SectionDamage::Intact {
                    state = SectionDamage::Cracked;
                    events.push(DamageEvent {
                        station_index: i,
                        x: s.x,
                        kind: DamageKind::Crack,
                        sigma: sigma_max,
                        limit: ay,
                    });
                }
            }
            damage[i] = state;
        }

        let max_abs_moment = moment.iter().fold(0.0_f64, |a, b| a.max(b.abs()));
        let mut critical_station = 0;
        let mut max_u = f64::NEG_INFINITY;
        for (i, u) in utilization.iter().enumerate() {
            if *u > max_u {
                max_u = *u;
                critical_station = i;
            }
        }
        Ok(AnalysisReport {
            x: xs,
            net_load: net,
            shear,
            moment,
            sigma_deck,
            sigma_keel,
            utilization,
            damage,
            events,
            max_abs_moment,
            max_utilization: max_u,
            critical_station,
        })
    }

    /// Применить повреждения из отчёта (для шага симуляции).
    pub fn apply_damage(&mut self, report: &AnalysisReport) {
        for (s, d) in self.stations.iter_mut().zip(&report.damage) {
            if *d > s.damage {
                s.damage = *d;
            }
        }
    }

    /// Станции, где кольцо соединений разрушено → точки деления корпуса на тела.
    pub fn rupture_stations(&self) -> Vec<f64> {
        self.stations
            .iter()
            .filter(|s| s.damage == SectionDamage::Ruptured)
            .map(|s| s.x)
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::Hull;
    use crate::RHO_SEAWATER;

    fn grid(a: f64, b: f64, n: usize) -> Vec<f64> {
        (0..=n).map(|i| a + (b - a) * i as f64 / n as f64).collect()
    }

    /// Эталон: свободная балка с u(x) = q₀·cos(2πx/L) (самосбалансирована):
    /// V(x) = q₀·sin(kx)/k, M(x) = q₀·(1 − cos(kx))/k², k = 2π/L.
    #[test]
    fn cosine_load_matches_beam_analytics() {
        let l = 20.0;
        let q0 = 1e5;
        let k = std::f64::consts::TAU / l;
        let xs = grid(0.0, l, 200);
        let u: Vec<f64> = xs.iter().map(|x| q0 * (k * x).cos()).collect();
        let (v, m) = shear_moment(&xs, &u, IntegrationRule::Simpson).unwrap();
        for i in 0..xs.len() {
            let x = xs[i];
            let v_exp = q0 * (k * x).sin() / k;
            let m_exp = q0 * (1.0 - (k * x).cos()) / (k * k);
            assert!((v[i] - v_exp).abs() < 1e-3 * q0 / k, "V at {x}");
            assert!(
                (m[i] - m_exp).abs() < 1e-6 * q0 / (k * k),
                "M at {x}: {} vs {m_exp}",
                m[i]
            );
        }
        // Свободные концы.
        assert!(v[0].abs() < 1e-9 && v[xs.len() - 1].abs() < 1e-3);
        assert!(m[0].abs() < 1e-9 && m[xs.len() - 1].abs() < 1e-2);
        // Максимум момента — на миделе, провис (вес amidships).
        let mid = xs.len() / 2;
        assert!(m[mid] > 0.0);
        assert!((m[mid] - 2.0 * q0 / (k * k)).abs() < 1e-6 * q0 / (k * k));
    }

    /// Нулевая нагрузка → нулевые эпюры.
    #[test]
    fn zero_load_gives_zero_diagrams() {
        let xs = grid(-10.0, 10.0, 20);
        let u = vec![0.0; xs.len()];
        let (v, m) = shear_moment(&xs, &u, IntegrationRule::Simpson).unwrap();
        assert!(v.iter().all(|x| x.abs() < 1e-12));
        assert!(m.iter().all(|x| x.abs() < 1e-12));
    }

    /// Балансировка: несбалансированная нагрузка обнуляет силу и момент на концах.
    #[test]
    fn balancing_enforces_free_free_boundary_conditions() {
        let xs = grid(0.0, 20.0, 40);
        let u: Vec<f64> = xs.iter().map(|x| 1e4 + 500.0 * x).collect();
        let bal = balance_load(&xs, &u, IntegrationRule::Simpson).unwrap();
        let (v, m) = shear_moment(&xs, &bal, IntegrationRule::Simpson).unwrap();
        let scale = 1e4 * 20.0;
        assert!(v.last().unwrap().abs() < 1e-6 * scale);
        assert!(m.last().unwrap().abs() < 1e-6 * scale * 20.0);
        assert!(v[0].abs() < 1e-12 && m[0].abs() < 1e-12);
    }

    /// Сохранение суммарной силы при размазывании грузов.
    #[test]
    fn point_loads_conserve_total_force() {
        let xs = grid(-10.0, 10.0, 20);
        let loads = vec![
            PointLoad::from_mass(-7.3, 5_000.0),
            PointLoad::from_mass(0.0, 12_000.0),
            PointLoad::from_mass(9.99, 3_000.0),
            PointLoad::from_mass(-25.0, 1_000.0), // вне диапазона → на конец
        ];
        let q = distribute_point_loads(&xs, &loads).unwrap();
        let total = integrate(&xs, &q, IntegrationRule::Trapezoid).unwrap();
        let expected: f64 = loads.iter().map(|l| l.force_n).sum();
        assert!(
            (total - expected).abs() < 1e-6 * expected,
            "{total} vs {expected}"
        );
    }

    /// Баржа на спокойной воде с равномерным грузом: момент ≈ 0.
    #[test]
    fn uniformly_loaded_barge_has_almost_no_bending() {
        let (l, b, d) = (20.0, 6.0, 3.0);
        let hull = Hull::barge("Баржа", l, b, d, 21);
        let target_mass = RHO_SEAWATER * l * b * 1.0;
        let structural_mass: f64 = hull
            .frames
            .iter()
            .map(|f| {
                thin_wall_uniform(&f.section, f.plate_thickness)
                    .unwrap()
                    .mass_per_meter(f.material.density)
            })
            .sum::<f64>()
            / hull.frames.len() as f64
            * l;
        let cargo = target_mass - structural_mass;
        assert!(cargo > 0.0);
        // Равномерно распределённый груз задаём погонной нагрузкой напрямую.
        // (Точечные грузы по станциям дают удвоенную интенсивность на концевых
        // станциях — у них грузовая длина вдвое меньше, это отдельный тест.)
        let mut model = BeamModel::from_hull(
            &hull,
            &WaterPlane::upright(1.0),
            &SeaSurface::Calm,
            &[],
            RHO_SEAWATER,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        let q_cargo = cargo * GRAVITY / l;
        for st in &mut model.stations {
            st.weight_per_m += q_cargo;
        }
        // Суммарный вес = весу вытесненной воды → свободная балка не нагружена.
        let total_w = model.total_weight_n(IntegrationRule::Trapezoid).unwrap();
        assert!((total_w - target_mass * GRAVITY).abs() < 1.0, "{total_w}");
        let rep = model.analyze(IntegrationRule::Trapezoid).unwrap();
        // Эталон: при равномерном весе и равномерной плавучести M ≡ 0.
        assert!(rep.max_abs_moment < 1.0, "M={}", rep.max_abs_moment);
        assert!(rep.max_utilization < 1e-3);
        assert!(rep.events.is_empty());
    }

    /// Груз по концам → перегиб (hogging, M<0) и максимальные напряжения на миделе.
    #[test]
    fn end_loads_cause_hogging_and_crack_amidships() {
        let (l, b, d) = (20.0, 6.0, 3.0);
        let hull = Hull::barge("Баржа", l, b, d, 21);
        let target_mass = RHO_SEAWATER * l * b * 1.0;
        let loads = vec![
            PointLoad::from_mass(-l / 2.0, target_mass * 0.45),
            PointLoad::from_mass(l / 2.0, target_mass * 0.45),
        ];
        let model = BeamModel::from_hull(
            &hull,
            &WaterPlane::upright(1.0),
            &SeaSurface::Calm,
            &loads,
            RHO_SEAWATER,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        let rep = model.analyze(IntegrationRule::Trapezoid).unwrap();
        let mid = rep.x.len() / 2;
        assert!(
            rep.moment[mid] < 0.0,
            "ожидался перегиб, M={}",
            rep.moment[mid]
        );
        assert_eq!(rep.critical_station, mid);
        // Палуба растянута при перегибе.
        assert!(rep.sigma_deck[mid] > 0.0);
        assert!(rep.sigma_keel[mid] < 0.0);
        assert!(rep.max_utilization > 0.0);
        assert!(rep.explain().contains("перегиб"));
    }

    /// σ = M/Z на конкретном примере: сверка с ручным расчётом.
    #[test]
    fn sigma_equals_m_over_z() {
        let (l, b, d, t) = (20.0, 6.0, 3.0, 0.01);
        let hull = Hull::barge("Баржа", l, b, d, 21);
        let loads = vec![
            PointLoad::from_mass(-l / 2.0, 40_000.0),
            PointLoad::from_mass(l / 2.0, 40_000.0),
        ];
        let model = BeamModel::from_hull(
            &hull,
            &WaterPlane::upright(1.0),
            &SeaSurface::Calm,
            &loads,
            RHO_SEAWATER,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        let rep = model.analyze(IntegrationRule::Trapezoid).unwrap();
        let i = rep.x.len() / 2;
        let s = &model.stations[i];
        let z_exp = t * b * d * d / 2.0 + t * d.powi(3) / 6.0;
        let z_exp = z_exp / (d / 2.0);
        assert!((s.structural.z_deck - z_exp).abs() < 1e-12);
        let sigma_exp = -rep.moment[i] / z_exp;
        assert!((rep.sigma_deck[i] - sigma_exp).abs() < 1e-6 * sigma_exp.abs().max(1.0));
    }

    /// Волна: гребень на миделе → перегиб, подошва на миделе → провис.
    #[test]
    fn wave_crest_amidships_causes_hogging_trough_sagging() {
        let (l, b, d) = (20.0, 6.0, 3.0);
        let hull = Hull::barge("Баржа", l, b, d, 21);
        let mass = RHO_SEAWATER * l * b * 1.0;
        let loads: Vec<PointLoad> = hull
            .stations()
            .iter()
            .map(|&x| PointLoad::from_mass(x, mass / hull.frames.len() as f64))
            .collect();
        let crest = SeaSurface::Sine {
            amplitude: 0.6,
            length: l,
            phase: 0.0,
        };
        let trough = SeaSurface::Sine {
            amplitude: 0.6,
            length: l,
            phase: std::f64::consts::PI,
        };
        let mid = hull.frames.len() / 2;
        let a = BeamModel::from_hull(
            &hull,
            &WaterPlane::upright(1.0),
            &crest,
            &loads,
            RHO_SEAWATER,
            IntegrationRule::Trapezoid,
        )
        .unwrap()
        .analyze(IntegrationRule::Trapezoid)
        .unwrap();
        let b_rep = BeamModel::from_hull(
            &hull,
            &WaterPlane::upright(1.0),
            &trough,
            &loads,
            RHO_SEAWATER,
            IntegrationRule::Trapezoid,
        )
        .unwrap()
        .analyze(IntegrationRule::Trapezoid)
        .unwrap();
        assert!(
            a.moment[mid] < 0.0,
            "гребень → перегиб, M={}",
            a.moment[mid]
        );
        assert!(
            b_rep.moment[mid] > 0.0,
            "подошва → провис, M={}",
            b_rep.moment[mid]
        );
    }

    /// Разрушение не заскриптовано: разрыв там, где σ превысила ultimate.
    #[test]
    fn rupture_happens_where_stress_exceeds_ultimate() {
        let (l, b, d) = (20.0, 6.0, 3.0);
        let mut hull = Hull::barge("Слабая баржа", l, b, d, 21);
        // Ослабляем середину: обшивка 1 мм вместо 10 мм + качество шва 0.3.
        for f in &mut hull.frames[9..=11] {
            f.plate_thickness = 0.001;
            f.weld_quality = 0.3;
        }
        let mass = RHO_SEAWATER * l * b * 1.0;
        let loads = vec![
            PointLoad::from_mass(-l / 2.0, mass * 0.5),
            PointLoad::from_mass(l / 2.0, mass * 0.5),
        ];
        let mut model = BeamModel::from_hull(
            &hull,
            &WaterPlane::upright(1.0),
            &SeaSurface::Calm,
            &loads,
            RHO_SEAWATER,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        let rep = model.analyze(IntegrationRule::Trapezoid).unwrap();
        assert!(rep.max_utilization > 1.0, "u={}", rep.max_utilization);
        assert!(rep.events.iter().any(|e| e.kind == DamageKind::Rupture));
        // Все события — в ослабленной зоне.
        for e in &rep.events {
            assert!(
                (9..=11).contains(&e.station_index),
                "событие вне слабой зоны: {e:?}"
            );
        }
        model.apply_damage(&rep);
        assert!(!model.rupture_stations().is_empty());
        // Повреждения не «лечатся»: повторный расчёт не понижает состояние.
        let rep2 = model.analyze(IntegrationRule::Trapezoid).unwrap();
        for (a, b) in rep.damage.iter().zip(&rep2.damage) {
            assert!(*b >= *a);
        }
    }

    /// Трещина снижает Z → напряжения растут при том же моменте.
    #[test]
    fn crack_reduces_section_modulus() {
        let (l, b, d) = (20.0, 6.0, 3.0);
        let hull = Hull::barge("Баржа", l, b, d, 21);
        let mass = RHO_SEAWATER * l * b * 1.0;
        let loads = vec![
            PointLoad::from_mass(-l / 2.0, mass * 0.3),
            PointLoad::from_mass(l / 2.0, mass * 0.3),
        ];
        let mut model = BeamModel::from_hull(
            &hull,
            &WaterPlane::upright(1.0),
            &SeaSurface::Calm,
            &loads,
            RHO_SEAWATER,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        let before = model.analyze(IntegrationRule::Trapezoid).unwrap();
        let mid = model.stations.len() / 2;
        model.stations[mid].damage = SectionDamage::Cracked;
        let after = model.analyze(IntegrationRule::Trapezoid).unwrap();
        assert!(
            after.sigma_deck[mid].abs() > before.sigma_deck[mid].abs() * 1.5,
            "трещина должна поднять напряжение"
        );
    }
}
