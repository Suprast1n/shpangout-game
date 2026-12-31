//! Гидростатика по сечениям: клиппинг ватерлинией → интегрирование по станциям.
//!
//! Формулы (все покрыты тестами против эталонов):
//! * `V = ∫A(x)dx`, `Δ = ρ·g·V`
//! * `CB = (∫A·x dx, ∫A·y_c dx, ∫A·z_c dx)/V`
//! * `BM_T = I_T/V`, `BM_L = I_L/V`, `KB = z_CB`
//! * `GM = KB + BM − KG` (с поправкой на свободные поверхности — см. stability)
//!
//! Ватерлиния — плоскость в корабельной СК: `n·p ≤ d`. Крен и дифферент —
//! просто поворот нормали, никакого пересчёта меша.

mod integrate;
mod stability;

pub use integrate::{cumulative, first_moment, integrate, IntegrationRule};
pub use stability::{
    design_float, equilibrium_residual, free_surface_correction, gm_fluid, gz, gz_curve,
    rect_free_surface_inertia, solve_float, solve_heel, solve_sinkage, solve_trim,
    stability_warnings, FloatState, MassProperties, Warning, WarningLevel,
};

use crate::error::{CoreError, Result};
use crate::geometry::{
    clip_half_plane, section_properties, waterline_chords, HalfPlane, Hull, Point2D,
    SectionProperties,
};
use crate::GRAVITY;
use nalgebra::Vector3;
use serde::{Deserialize, Serialize};

pub type Vec3 = Vector3<f64>;

/// Плоскость воды в корабельной системе координат: `n·p ≤ d` — под водой.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct WaterPlane {
    /// Единичная нормаль «вверх» (в воздух), в корабельной СК.
    pub normal: Vec3,
    /// Смещение плоскости от начала корабельной СК вдоль нормали, м.
    pub offset: f64,
}

impl WaterPlane {
    /// Спокойная вода, прямое положение, осадка `draft` (м).
    pub fn upright(draft: f64) -> Self {
        Self {
            normal: Vec3::new(0.0, 0.0, 1.0),
            offset: draft,
        }
    }

    /// Крен `heel` (+ правый борт вниз) и дифферент `trim` (+ нос вниз), рад.
    /// `sinkage` — смещение плоскости вдоль нормали, м.
    pub fn from_heel_trim(sinkage: f64, heel: f64, trim: f64) -> Self {
        Self {
            normal: Vec3::new(
                -trim.sin() * heel.cos(),
                -heel.sin(),
                trim.cos() * heel.cos(),
            ),
            offset: sinkage,
        }
    }

    /// Из состояния твёрдого тела: `up_in_body = R⁻¹·e_z`,
    /// `offset = water_level − origin_world.z`.
    pub fn from_body(up_in_body: Vec3, offset: f64) -> Self {
        Self {
            normal: up_in_body,
            offset,
        }
    }

    /// 2D-полуплоскость в плоскости станции `x`.
    #[inline]
    pub fn at_station(&self, x: f64) -> HalfPlane {
        HalfPlane::new(
            Point2D::new(self.normal.y, self.normal.z),
            self.offset - self.normal.x * x,
        )
    }

    /// Оси внутри плоскости воды: продольная `l` и поперечная `t`.
    /// Нужны, чтобы моменты инерции ватерлинии считались в самой плоскости
    /// (при крене ширина ватерлинии растёт как 1/cos φ).
    pub fn waterplane_axes(&self) -> (Vec3, Vec3) {
        let ey = Vec3::new(0.0, 1.0, 0.0);
        let t = ey - self.normal * self.normal.y;
        let t = if t.norm() > 1e-9 {
            t.normalize()
        } else {
            Vec3::new(0.0, 1.0, 0.0)
        };
        let l = t.cross(&self.normal);
        (l, t)
    }
}

/// Волнение MVP: длинная волна как локальное смещение уровня воды по длине
/// (гидростатическое приближение). Gerstner-визуал живёт в Godot, физика берёт
/// только уровень/наклон. Уровень 2 (Фруд–Крылов, добавленная масса) — позже.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize, Default)]
pub enum SeaSurface {
    #[default]
    Calm,
    /// η(x) = a·cos(2πx/λ + phase)
    Sine {
        amplitude: f64,
        length: f64,
        phase: f64,
    },
}

impl SeaSurface {
    #[inline]
    pub fn elevation(&self, x: f64) -> f64 {
        match self {
            SeaSurface::Calm => 0.0,
            SeaSurface::Sine {
                amplitude,
                length,
                phase,
            } => amplitude * (std::f64::consts::TAU * x / length + phase).cos(),
        }
    }

    /// Наклон поверхности dη/dx (для локальных ударов и Фруд–Крылова позже).
    #[inline]
    pub fn slope(&self, x: f64) -> f64 {
        match self {
            SeaSurface::Calm => 0.0,
            SeaSurface::Sine {
                amplitude,
                length,
                phase,
            } => {
                let k = std::f64::consts::TAU / length;
                -amplitude * k * (k * x + phase).sin()
            }
        }
    }
}

/// Погружённая часть одного сечения.
#[derive(Debug, Clone, PartialEq)]
pub struct SubmergedSection {
    pub station: f64,
    /// Свойства погружённой площади (в плоскости сечения).
    pub props: SectionProperties,
    /// Отрезки ватерлинии в координатах сечения.
    pub chords: Vec<(Point2D, Point2D)>,
}

impl SubmergedSection {
    #[inline]
    pub fn area(&self) -> f64 {
        self.props.area
    }

    /// Ширина ватерлинии в плоскости сечения, м (для однокорпусного — одна хорда).
    pub fn waterline_width(&self) -> f64 {
        self.chords.iter().map(|(a, b)| (*b - *a).length()).sum()
    }
}

/// Интегральные гидростатические характеристики корпуса при данном положении.
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct Hydrostatics {
    /// Погружённый объём, м³.
    pub volume: f64,
    /// Центр величины в корабельной СК, м.
    pub cb: Vec3,
    /// Площадь ватерлинии, м².
    pub awp: f64,
    /// Продольный центр площади ватерлинии (LCF) в плоскости воды, м.
    pub lcf: f64,
    /// Поперечный центр площади ватерлинии (TCF) в плоскости воды, м.
    pub tcf: f64,
    /// Поперечный момент инерции ватерлинии, м⁴.
    pub i_t: f64,
    /// Продольный момент инерции ватерлинии, м⁴.
    pub i_l: f64,
    /// Поперечный метацентрический радиус BM = I_T/V, м.
    pub bm_t: f64,
    /// Продольный метацентрический радиус BM_L = I_L/V, м.
    pub bm_l: f64,
    /// Высота центра величины над базовой линией, м.
    pub kb: f64,
    /// Поперечная метацентрическая высота KM = KB + BM, м.
    pub km_t: f64,
    /// Продольная метацентрическая высота KM_L, м.
    pub km_l: f64,
    /// Коэффициент полноты ватерлинии (для подсказок редактора).
    pub cwp: f64,
}

impl Hydrostatics {
    /// Водоизмещение как сила, Н.
    #[inline]
    pub fn displacement_n(&self, rho: f64) -> f64 {
        rho * GRAVITY * self.volume
    }

    /// Водоизмещение как масса, кг.
    #[inline]
    pub fn displacement_kg(&self, rho: f64) -> f64 {
        rho * self.volume
    }

    /// GM = KB + BM − KG, м.
    #[inline]
    pub fn gm(&self, kg: f64) -> f64 {
        self.km_t - kg
    }

    /// GM_L = KB + BM_L − KG, м.
    #[inline]
    pub fn gm_longitudinal(&self, kg: f64) -> f64 {
        self.km_l - kg
    }
}

/// Погружённые сечения всех станций. Порядок = порядок станций (детерминизм).
/// При включённой feature `parallel` map идёт в rayon, но reduce — последовательный
/// и упорядоченный, поэтому результат бит-в-бит совпадает с однопоточным.
pub fn submerged_sections(
    hull: &Hull,
    plane: &WaterPlane,
    sea: &SeaSurface,
) -> Result<Vec<SubmergedSection>> {
    let profile: Vec<f64> = hull
        .frames
        .iter()
        .map(|f| sea.elevation(f.station))
        .collect();
    submerged_sections_with_profile(hull, plane, &profile)
}

/// То же, что [`submerged_sections`], но уровень волны η задан явно по станциям
/// (в порядке станций). Так `WaveField::profile_along_hull` кормит физику (hogging/sagging).
pub fn submerged_sections_with_profile(
    hull: &Hull,
    plane: &WaterPlane,
    elevations: &[f64],
) -> Result<Vec<SubmergedSection>> {
    hull.rivet_layout()?;
    sections_with_slopes(hull, plane, elevations, None)
}

/// Поперечный уклон η даёт разную глубину у бортов одной станции.
pub(crate) fn sections_with_slopes(
    hull: &Hull,
    plane: &WaterPlane,
    elevations: &[f64],
    slopes: Option<&[f64]>,
) -> Result<Vec<SubmergedSection>> {
    hull.validate_for_water()?;
    if elevations.len() != hull.frames.len() || slopes.is_some_and(|s| s.len() != elevations.len())
    {
        return Err(CoreError::Invalid(
            "длина волнового профиля не совпадает с числом станций",
        ));
    }
    let compute_one = |(i, f): (usize, &crate::geometry::Frame)| -> SubmergedSection {
        let local = plane.at_station(f.station);
        let mut local = local.with_offset(local.offset + elevations[i]);
        if let Some(s) = slopes {
            local.normal.x -= s[i];
            let length = local.normal.length();
            if length > 1e-12 {
                local.normal = local.normal * (1. / length);
                local.offset /= length;
            }
        }
        let clipped = clip_half_plane(&f.section, &local);
        let eps = crate::geometry::chord_eps(&f.section);
        let chords = waterline_chords(&clipped, &local, eps);
        SubmergedSection {
            station: f.station,
            props: section_properties(&clipped),
            chords,
        }
    };

    #[cfg(feature = "parallel")]
    {
        use rayon::prelude::*;
        Ok(hull
            .frames
            .par_iter()
            .enumerate()
            .map(compute_one)
            .collect())
    }
    #[cfg(not(feature = "parallel"))]
    {
        Ok(hull.frames.iter().enumerate().map(compute_one).collect())
    }
}

/// Гидростатика на спокойной воде.
pub fn compute(hull: &Hull, plane: &WaterPlane, rule: IntegrationRule) -> Result<Hydrostatics> {
    compute_with_sea(hull, plane, &SeaSurface::Calm, rule)
}

/// Гидростатика с учётом волновой опоры по длине (hogging/sagging).
///
/// NB: при волнении площадь ватерлинии считается по «средней» плоскости —
/// это инженерное приближение MVP (уровень 1), не панельный метод.
pub fn compute_with_sea(
    hull: &Hull,
    plane: &WaterPlane,
    sea: &SeaSurface,
    rule: IntegrationRule,
) -> Result<Hydrostatics> {
    let sections = submerged_sections(hull, plane, sea)?;
    compute_from_sections(hull, plane, sections, rule)
}

/// Гидростатика по явному волновому профилю η на станциях (из `WaveField`).
/// Тот же интегратор, что и [`compute_with_sea`], — расхождение исключено.
pub fn compute_with_profile(
    hull: &Hull,
    plane: &WaterPlane,
    elevations: &[f64],
    rule: IntegrationRule,
) -> Result<Hydrostatics> {
    let sections = submerged_sections_with_profile(hull, plane, elevations)?;
    compute_from_sections(hull, plane, sections, rule)
}

pub(crate) fn compute_from_sections(
    hull: &Hull,
    plane: &WaterPlane,
    sections: Vec<SubmergedSection>,
    rule: IntegrationRule,
) -> Result<Hydrostatics> {
    let xs: Vec<f64> = sections.iter().map(|s| s.station).collect();
    let areas: Vec<f64> = sections.iter().map(|s| s.area()).collect();

    let volume = integrate(&xs, &areas, rule)?;
    if volume <= 1e-12 {
        return Ok(Hydrostatics::default());
    }

    let m_x: Vec<f64> = sections.iter().map(|s| s.area() * s.station).collect();
    let m_y: Vec<f64> = sections
        .iter()
        .map(|s| s.area() * s.props.centroid.x)
        .collect();
    let m_z: Vec<f64> = sections
        .iter()
        .map(|s| s.area() * s.props.centroid.y)
        .collect();
    let cb = Vec3::new(
        integrate(&xs, &m_x, rule)? / volume,
        integrate(&xs, &m_y, rule)? / volume,
        integrate(&xs, &m_z, rule)? / volume,
    );

    // Ватерлиния как 2D-полигон в самой плоскости воды.
    let wp_poly = waterplane_polygon(&sections, plane);
    let (awp, lcf, tcf, i_t, i_l) = if wp_poly.len() >= 3 {
        let p = section_properties(&wp_poly);
        (p.area, p.centroid.x, p.centroid.y, p.i_about_x, p.i_about_y)
    } else {
        (0.0, 0.0, 0.0, 0.0, 0.0)
    };

    let bbox_len = hull.length();
    let bbox_b = hull.breadth();
    let cwp = if bbox_len * bbox_b > 1e-12 {
        awp / (bbox_len * bbox_b)
    } else {
        0.0
    };

    Ok(Hydrostatics {
        volume,
        cb,
        awp,
        lcf,
        tcf,
        i_t,
        i_l,
        bm_t: i_t / volume,
        bm_l: i_l / volume,
        kb: cb.z,
        km_t: cb.z + i_t / volume,
        km_l: cb.z + i_l / volume,
        cwp,
    })
}

/// Погонная плавучесть ρ·g·A(x), Н/м — вход корпусной балки.
pub fn buoyancy_per_meter(sections: &[SubmergedSection], rho: f64) -> Vec<f64> {
    sections.iter().map(|s| rho * GRAVITY * s.area()).collect()
}

/// Замкнутый контур ватерлинии из хорд станций (левый борт вперёд, правый назад).
fn waterplane_polygon(sections: &[SubmergedSection], plane: &WaterPlane) -> Vec<Point2D> {
    let (l, t) = plane.waterplane_axes();
    let mut left: Vec<Point2D> = Vec::new();
    let mut right: Vec<Point2D> = Vec::new();
    for s in sections {
        if s.chords.is_empty() {
            continue;
        }
        // MVP: однокорпусное сечение — одна хорда; если их несколько (вогнутая
        // ватерлиния), берём крайние точки, т.е. считаем по габаритной хорде.
        let a = s.chords.first().unwrap().0;
        let b = s.chords.last().unwrap().1;
        let pa = Vec3::new(s.station, a.x, a.y);
        let pb = Vec3::new(s.station, b.x, b.y);
        left.push(Point2D::new(pa.dot(&l), pa.dot(&t)));
        right.push(Point2D::new(pb.dot(&l), pb.dot(&t)));
    }
    if left.len() < 2 {
        return Vec::new();
    }
    left.extend(right.into_iter().rev());
    left
}

/// Погружённый объём при заданном смещении плоскости (для решателя осадки).
pub(crate) fn volume_at(
    hull: &Hull,
    sinkage: f64,
    heel: f64,
    trim: f64,
    rule: IntegrationRule,
) -> Result<Hydrostatics> {
    compute(hull, &WaterPlane::from_heel_trim(sinkage, heel, trim), rule)
}

/// Проверка: хватает ли запаса плавучести (полного замкнутого объёма).
pub(crate) fn check_buoyancy_reserve(hull: &Hull, target_volume: f64) -> Result<()> {
    let total = hull.enclosed_volume();
    if target_volume > total * (1.0 + 1e-9) {
        return Err(CoreError::NotBracketed {
            what: "осадка: не хватает запаса плавучести (судно тонет)",
            lo: 0.0,
            hi: total,
        });
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::RHO_SEAWATER;

    const L: f64 = 20.0;
    const B: f64 = 6.0;
    const D: f64 = 3.0;
    const T: f64 = 1.0;

    fn barge() -> Hull {
        Hull::barge("Эталонная баржа", L, B, D, 11)
    }

    /// Эталон: V = L·B·T, CB = (0, 0, T/2), A_wp = L·B,
    /// I_T = L·B³/12, I_L = B·L³/12, BM = B²/(12T), KB = T/2.
    #[test]
    fn barge_hydrostatics_match_analytics() {
        let h = barge();
        let s = compute(&h, &WaterPlane::upright(T), IntegrationRule::Trapezoid).unwrap();
        assert!((s.volume - L * B * T).abs() < 1e-9);
        assert!((s.cb.x).abs() < 1e-12);
        assert!((s.cb.y).abs() < 1e-12);
        assert!((s.cb.z - T / 2.0).abs() < 1e-12);
        assert!((s.awp - L * B).abs() < 1e-9);
        assert!((s.i_t - L * B.powi(3) / 12.0).abs() < 1e-9);
        assert!((s.i_l - B * L.powi(3) / 12.0).abs() < 1e-9);
        assert!((s.bm_t - B * B / (12.0 * T)).abs() < 1e-12);
        assert!((s.kb - T / 2.0).abs() < 1e-12);
        assert!((s.cwp - 1.0).abs() < 1e-12);
        // Водоизмещение: Δ = ρgV.
        assert!((s.displacement_kg(RHO_SEAWATER) - RHO_SEAWATER * L * B * T).abs() < 1e-6);
        assert!((s.displacement_n(RHO_SEAWATER) - RHO_SEAWATER * GRAVITY * L * B * T).abs() < 1e-4);
    }

    /// Оба правила интегрирования дают одинаковый ответ на барже
    /// (распределение постоянное по длине → точность обоих правил).
    #[test]
    fn trapezoid_and_simpson_agree_on_barge() {
        let h = barge();
        let a = compute(&h, &WaterPlane::upright(T), IntegrationRule::Trapezoid).unwrap();
        let b = compute(&h, &WaterPlane::upright(T), IntegrationRule::Simpson).unwrap();
        assert!((a.volume - b.volume).abs() < 1e-9);
        assert!((a.i_t - b.i_t).abs() < 1e-9);
    }

    /// Эталон: накренённая баржа, V = L·B·T (объём сохраняется),
    /// I_T = L·(B/cos φ)³/12 — ширина ватерлинии растёт как 1/cos φ.
    #[test]
    fn heeled_barge_waterplane_inertia_matches_analytics() {
        let h = barge();
        for heel in [0.1_f64, 0.25] {
            let plane = WaterPlane::from_heel_trim(T * heel.cos(), heel, 0.0);
            let s = compute(&h, &plane, IntegrationRule::Trapezoid).unwrap();
            let v_exp = L * B * T;
            let i_exp = L * (B / heel.cos()).powi(3) / 12.0;
            assert!((s.volume - v_exp).abs() < 1e-8, "heel={heel}");
            assert!((s.i_t - i_exp).abs() < 1e-7, "heel={heel}");
            assert!(s.cb.y > 0.0, "ЦВ должен смещаться на накренённый борт");
        }
    }

    /// Дифферент: объём сохраняется, ЦВ смещается в нос при дифференте на нос.
    #[test]
    fn trimmed_barge_conserves_volume() {
        let h = barge();
        let trim = 0.05_f64;
        let plane = WaterPlane::from_heel_trim(T * trim.cos(), 0.0, trim);
        let s = compute(&h, &plane, IntegrationRule::Trapezoid).unwrap();
        assert!((s.volume - L * B * T).abs() < 1e-8);
        assert!(s.cb.x > 0.0);
    }

    /// Волна: гребень на миделе увеличивает опору amidships, прогиб/провис
    /// считаются в structure. Здесь — только контроль знака и объёма.
    #[test]
    fn sine_wave_changes_buoyancy_distribution() {
        let h = barge();
        let sea = SeaSurface::Sine {
            amplitude: 0.5,
            length: L,
            phase: 0.0,
        };
        let plane = WaterPlane::upright(T);
        let sections = submerged_sections(&h, &plane, &sea).unwrap();
        let mid = sections[5].area();
        let end = sections[0].area();
        assert!(mid > end, "на гребне amidships опора больше");
        // Наклон в вершине гребня = 0.
        assert!(sea.slope(0.0).abs() < 1e-12);
    }

    #[test]
    fn fully_submerged_and_fully_dry_are_safe() {
        let h = barge();
        let dry = compute(&h, &WaterPlane::upright(-1.0), IntegrationRule::Trapezoid).unwrap();
        assert_eq!(dry.volume, 0.0);
        assert_eq!(dry.bm_t, 0.0);
        let deep = compute(&h, &WaterPlane::upright(10.0), IntegrationRule::Trapezoid).unwrap();
        assert!((deep.volume - L * B * D).abs() < 1e-9);
        // Палуба под водой → ватерлинии нет.
        assert_eq!(deep.awp, 0.0);
    }

    /// Плоскость из твёрдого тела совпадает с параметрической при тех же углах.
    #[test]
    fn body_plane_matches_heel_trim_plane() {
        use nalgebra::UnitQuaternion;
        let (heel, trim) = (0.2, 0.07);
        // R = Rx(-heel) · Ry(trim) — та же конвенция, что в from_heel_trim.
        let qx = UnitQuaternion::from_axis_angle(&Vec3::x_axis(), -heel);
        let qy = UnitQuaternion::from_axis_angle(&Vec3::y_axis(), trim);
        let q = qx * qy;
        let up = q.inverse_transform_vector(&Vec3::new(0.0, 0.0, 1.0));
        let a = WaterPlane::from_body(up, 1.0);
        let b = WaterPlane::from_heel_trim(1.0, heel, trim);
        assert!(
            (a.normal - b.normal).norm() < 1e-12,
            "{:?} vs {:?}",
            a.normal,
            b.normal
        );
    }
}
