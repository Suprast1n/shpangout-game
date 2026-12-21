//! Остойчивость: GM, кривая GZ, поиск равновесного положения (осадка/крен/дифферент).
//!
//! Все решатели детерминированы: бисекция/защищённый Ньютон с фиксированным
//! лимитом итераций, никаких зависимостей от времени и порядка потоков.

use super::{compute, IntegrationRule, Vec3, WaterPlane};
use crate::error::{CoreError, Result};
use crate::geometry::Hull;
use crate::GRAVITY;
use serde::{Deserialize, Serialize};

/// Массовая модель судна (MVP: сосредоточенная масса + координаты ЦТ).
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct MassProperties {
    /// Масса, кг.
    pub mass: f64,
    /// Высота ЦТ над базовой линией (KG), м.
    pub kg: f64,
    /// Поперечное смещение ЦТ (+ правый борт), м.
    pub tcg: f64,
    /// Продольное смещение ЦТ (+ в нос), м.
    pub lcg: f64,
}

impl MassProperties {
    pub fn new(mass: f64, kg: f64) -> Self {
        Self {
            mass,
            kg,
            tcg: 0.0,
            lcg: 0.0,
        }
    }

    pub fn with_tcg(mut self, tcg: f64) -> Self {
        self.tcg = tcg;
        self
    }

    pub fn with_lcg(mut self, lcg: f64) -> Self {
        self.lcg = lcg;
        self
    }

    /// ЦТ в корабельной СК.
    pub fn cg(&self) -> Vec3 {
        Vec3::new(self.lcg, self.tcg, self.kg)
    }

    pub fn weight_n(&self) -> f64 {
        self.mass * GRAVITY
    }

    /// Сдвинуть груз массы `w` на `dy` в поперечном направлении:
    /// новый TCG = (M·TCG + w·dy)/(M) — груз уже входит в массу M.
    pub fn shift_cargo_transverse(&self, w: f64, dy: f64) -> Self {
        let mut m = *self;
        m.tcg += w * dy / self.mass;
        m
    }

    /// Аналогично вдоль ДП.
    pub fn shift_cargo_longitudinal(&self, w: f64, dx: f64) -> Self {
        let mut m = *self;
        m.lcg += w * dx / self.mass;
        m
    }
}

/// Равновесное плавучее положение.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct FloatState {
    /// Смещение плоскости воды вдоль нормали, м.
    pub sinkage: f64,
    /// Крен, рад (+ правый борт вниз).
    pub heel: f64,
    /// Дифферент, рад (+ нос вниз).
    pub trim: f64,
    pub hydro: super::Hydrostatics,
    /// GM = KB + BM − KG, м (без поправки на свободные поверхности).
    pub gm: f64,
}

impl FloatState {
    pub fn plane(&self) -> WaterPlane {
        WaterPlane::from_heel_trim(self.sinkage, self.heel, self.trim)
    }
    /// Осадка по ДП на миделе (для UX), м.
    pub fn draft_midship(&self) -> f64 {
        self.sinkage / (self.heel.cos() * self.trim.cos()).max(1e-9)
    }
}

/// Бисекция с защитой от неверной скобки. Работает при любой ориентации знака f.
fn bisect<F>(mut f: F, lo: f64, hi: f64, xtol: f64, what: &'static str) -> Result<f64>
where
    F: FnMut(f64) -> Result<f64>,
{
    let (mut a, mut b) = (lo, hi);
    let mut fa = f(a)?;
    let fb = f(b)?;
    if fa == 0.0 {
        return Ok(a);
    }
    if fb == 0.0 {
        return Ok(b);
    }
    if fa.signum() == fb.signum() {
        return Err(CoreError::NotBracketed { what, lo, hi });
    }
    for _ in 0..crate::numeric::MAX_BISECT_ITERS {
        let m = 0.5 * (a + b);
        let fm = f(m)?;
        if fm == 0.0 || (b - a) * 0.5 < xtol {
            return Ok(m);
        }
        if fm.signum() == fa.signum() {
            a = m;
            fa = fm;
        } else {
            b = m;
        }
    }
    Ok(0.5 * (a + b))
}

/// Решатель осадки: ищем смещение плоскости, при котором ρ·V = m.
/// Защищённый Ньютон: производная dV/dd ≈ A_wp, при выходе из скобки — бисекция.
pub fn solve_sinkage(
    hull: &Hull,
    heel: f64,
    trim: f64,
    mass: f64,
    rho: f64,
    rule: IntegrationRule,
) -> Result<f64> {
    if !(mass > 0.0) || !(rho > 0.0) {
        return Err(CoreError::Invalid("масса и плотность должны быть > 0"));
    }
    let target = mass / rho;
    super::check_buoyancy_reserve(hull, target)?;

    let span = hull.length().max(hull.breadth()).max(hull.depth());
    let mut lo = hull.min_y() - span - 1.0;
    let mut hi = hull.depth() + span + 1.0;
    let mut d = 0.5 * (lo + hi);
    let vtol = 1e-10 * target.max(1.0);

    for _ in 0..100 {
        let h = super::volume_at(hull, d, heel, trim, rule)?;
        let fv = h.volume - target;
        if fv.abs() <= vtol || (hi - lo) < 1e-12 {
            return Ok(d);
        }
        if fv > 0.0 {
            hi = d;
        } else {
            lo = d;
        }
        let deriv = if h.awp > 1e-9 {
            h.awp
        } else {
            target / (hi - lo).max(1e-6)
        };
        let mut next = d - fv / deriv;
        if !next.is_finite() || next <= lo || next >= hi {
            next = 0.5 * (lo + hi);
        }
        d = next;
    }
    // На сильно наклонённой плоскости приближённая площадь ватерлинии
    // может давать слишком маленькие шаги. Скобка всё ещё содержит
    // решение: сохраняем старый быстрый путь и доводим только этот случай.
    bisect(
        |d| Ok(super::volume_at(hull, d, heel, trim, rule)?.volume - target),
        lo,
        hi,
        5e-13,
        "осадка",
    )
}

/// Плечо остойчивости GZ(φ) при постоянном водоизмещении, м.
///
/// GZ = ((CB − CG) × n)_x, где n — «верх» в корабельной СК.
/// Положительное GZ = восстанавливающий момент.
pub fn gz(
    hull: &Hull,
    mass: &MassProperties,
    rho: f64,
    heel: f64,
    trim: f64,
    rule: IntegrationRule,
) -> Result<f64> {
    let d = solve_sinkage(hull, heel, trim, mass.mass, rho, rule)?;
    let plane = WaterPlane::from_heel_trim(d, heel, trim);
    let h = compute(hull, &plane, rule)?;
    let r = h.cb - mass.cg();
    Ok(r.y * plane.normal.z - r.z * plane.normal.y)
}

/// Кривая GZ по углам (для графика «почему опрокинулось»).
pub fn gz_curve(
    hull: &Hull,
    mass: &MassProperties,
    rho: f64,
    angles_rad: &[f64],
    rule: IntegrationRule,
) -> Result<Vec<(f64, f64)>> {
    angles_rad
        .iter()
        .map(|&a| Ok((a, gz(hull, mass, rho, a, 0.0, rule)?)))
        .collect()
}

/// Равновесный крен при заданном дифференте (корень GZ = 0).
pub fn solve_heel(
    hull: &Hull,
    mass: &MassProperties,
    rho: f64,
    trim: f64,
    rule: IntegrationRule,
) -> Result<f64> {
    let limit = 60.0_f64.to_radians();
    bisect(
        |heel| gz(hull, mass, rho, heel, trim, rule),
        -limit,
        limit,
        1e-12,
        "крен (равновесие не найдено — возможно опрокидывание)",
    )
}

/// Равновесный дифферент при заданном крене (корень момента по Y = 0).
pub fn solve_trim(
    hull: &Hull,
    mass: &MassProperties,
    rho: f64,
    heel: f64,
    rule: IntegrationRule,
) -> Result<f64> {
    let limit = 30.0_f64.to_radians();
    bisect(
        |trim| {
            let d = solve_sinkage(hull, heel, trim, mass.mass, rho, rule)?;
            let plane = WaterPlane::from_heel_trim(d, heel, trim);
            let h = compute(hull, &plane, rule)?;
            let r = h.cb - mass.cg();
            Ok(r.z * plane.normal.x - r.x * plane.normal.z)
        },
        -limit,
        limit,
        1e-12,
        "дифферент (равновесие не найдено)",
    )
}

/// Полное равновесие: осадка + крен + дифферент.
/// MVP-решатель: попеременные бисекции по крену и дифференту (координатный спуск).
/// Для сильно связанных случаев (Фаза 1+) — заменить на Ньютон 2×2.
pub fn solve_float(
    hull: &Hull,
    mass: &MassProperties,
    rho: f64,
    rule: IntegrationRule,
) -> Result<FloatState> {
    let (mut heel, mut trim) = (0.0, 0.0);
    for _ in 0..16 {
        let h = solve_heel(hull, mass, rho, trim, rule)?;
        let t = solve_trim(hull, mass, rho, h, rule)?;
        let conv = (h - heel).abs() < 1e-10 && (t - trim).abs() < 1e-10;
        heel = h;
        trim = t;
        if conv {
            break;
        }
    }
    let sinkage = solve_sinkage(hull, heel, trim, mass.mass, rho, rule)?;
    let plane = WaterPlane::from_heel_trim(sinkage, heel, trim);
    let hydro = compute(hull, &plane, rule)?;
    Ok(FloatState {
        sinkage,
        heel,
        trim,
        hydro,
        gm: hydro.gm(mass.kg),
    })
}

/// Поправка на свободные поверхности: ΔGM = Σ(ρ_i·i_i)/(ρ·V) ≈ Σ i_i / V, м.
/// `free_surface_moment_sum` — сумма моментов инерции свободных поверхностей
/// отсеков относительно их продольных осей, м⁴ (для воды той же плотности).
#[inline]
pub fn free_surface_correction(free_surface_moment_sum: f64, volume: f64) -> f64 {
    if volume <= 1e-12 {
        return 0.0;
    }
    free_surface_moment_sum / volume
}

/// Эффективная (жидкостная) метацентрическая высота, м.
#[inline]
pub fn gm_fluid(gm: f64, free_surface_moment_sum: f64, volume: f64) -> f64 {
    gm - free_surface_correction(free_surface_moment_sum, volume)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum WarningLevel {
    /// Синий — информация о воде.
    Info,
    Green,
    Yellow,
    Orange,
    Red,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Warning {
    pub level: WarningLevel,
    pub code: &'static str,
    /// Человекочитаемое объяснение (UX-принцип: каждое число объясняется).
    pub message: String,
}

/// Проектная проба (Фаза 3: редактор и CLI `json`/`presets`).
///
/// Типовые допущения о загрузке на этапе проектирования: масса = 35 % полного
/// замкнутого объёма корпуса (морская вода), KG = D/2, правило трапеций —
/// ровно как в CLI, поэтому предупреждения панели совпадают с CLI бит-в-бит.
/// Это конвенция проектирования, не новая физика: равновесие считает `solve_float`.
pub fn design_float(hull: &Hull) -> Result<(FloatState, MassProperties)> {
    hull.validate()?;
    hull.check_shell()?;
    let mass = if hull.block_hull || hull.lofted_shell.is_some() {
        0.
    } else {
        crate::RHO_SEAWATER * hull.enclosed_volume() * 0.35
    };
    let (extra, [mx, my, mz]) = hull.equipment_load();
    let mut mp = MassProperties::new(mass, hull.depth() * 0.5);
    if extra > 0. {
        mp.mass += extra;
        mp.kg = (mp.kg * mass + mz) / mp.mass;
        mp.tcg = my / mp.mass;
        mp.lcg = mx / mp.mass;
    }
    let st = solve_float(hull, &mp, crate::RHO_SEAWATER, IntegrationRule::Trapezoid)?;
    Ok((st, mp))
}

/// Диагностика остойчивости для панели жизнеспособности.
pub fn stability_warnings(
    hull: &Hull,
    hydro: &super::Hydrostatics,
    mass: &MassProperties,
    free_surface_moment_sum: f64,
) -> Vec<Warning> {
    let mut out = Vec::new();
    let gm_raw = hydro.gm(mass.kg);
    let gm_eff = gm_fluid(gm_raw, free_surface_moment_sum, hydro.volume);

    if hydro.awp <= 1e-9 {
        out.push(Warning {
            level: WarningLevel::Red,
            code: "no_waterplane",
            message: "Ватерлиния выше палубы: корпус полностью погружён, остойчивости нет.".into(),
        });
    }
    if gm_eff < 0.0 {
        out.push(Warning {
            level: WarningLevel::Red,
            code: "gm_negative",
            message: format!(
                "GM = {gm_eff:.2} м < 0: судно не удержится вертикально и опрокинется даже на слабом ветру. Опусти ЦТ (KG = {:.2} м) или расширь ватерлинию.",
                mass.kg
            ),
        });
    } else if gm_eff < 0.15 {
        out.push(Warning {
            level: WarningLevel::Orange,
            code: "gm_critical",
            message: format!(
                "GM = {gm_eff:.2} м: запас остойчивости критический, крен от любого смещения груза будет большим."
            ),
        });
    } else if gm_eff < 0.30 {
        out.push(Warning {
            level: WarningLevel::Yellow,
            code: "gm_low",
            message: format!("GM = {gm_eff:.2} м: остойчивость малая, следи за свободными поверхностями и верхним грузом."),
        });
    } else {
        out.push(Warning {
            level: WarningLevel::Green,
            code: "gm_ok",
            message: format!("GM = {gm_eff:.2} м: остойчивость в норме для спокойной воды и умеренного волнения."),
        });
    }

    let total = hull.enclosed_volume();
    if total > 1e-9 {
        let reserve = (total - hydro.volume) / total;
        if reserve < 0.10 {
            out.push(Warning {
                level: WarningLevel::Red,
                code: "reserve_low",
                message: format!(
                    "Запас плавучести {:.0}%: почти вся палуба у воды, первая же волна зальёт корпус.",
                    reserve * 100.0
                ),
            });
        } else if reserve < 0.25 {
            out.push(Warning {
                level: WarningLevel::Orange,
                code: "reserve_small",
                message: format!(
                    "Запас плавучести {:.0}%: маловато для волнения.",
                    reserve * 100.0
                ),
            });
        }
    }
    if free_surface_moment_sum > 1e-9 {
        out.push(Warning {
            level: WarningLevel::Info,
            code: "free_surface",
            message: format!(
                "Свободные поверхности съедают {:.3} м GM (было {:.2} м, стало {:.2} м). Раздели отсек переборками или осуши его.",
                free_surface_correction(free_surface_moment_sum, hydro.volume),
                gm_raw,
                gm_eff
            ),
        });
    }
    out
}

/// Момент инерции свободной поверхности прямоугольного отсека l×b, м⁴.
#[inline]
pub fn rect_free_surface_inertia(length: f64, breadth: f64) -> f64 {
    length * breadth.powi(3) / 12.0
}

/// Проверка равновесия: сумма сил и моментов должна быть ~0 (для harness).
pub fn equilibrium_residual(
    hull: &Hull,
    mass: &MassProperties,
    state: &FloatState,
    rho: f64,
    rule: IntegrationRule,
) -> Result<(f64, f64, f64)> {
    let h = compute(hull, &state.plane(), rule)?;
    let force = rho * GRAVITY * h.volume - mass.weight_n();
    let r = h.cb - mass.cg();
    let n = state.plane().normal;
    let m_roll = rho * GRAVITY * h.volume * (r.y * n.z - r.z * n.y);
    let m_pitch = rho * GRAVITY * h.volume * (r.z * n.x - r.x * n.z);
    Ok((force, m_roll, m_pitch))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hydrostatics::Hydrostatics;
    use crate::RHO_SEAWATER;

    const L: f64 = 20.0;
    const B: f64 = 6.0;
    const D: f64 = 3.0;
    const RHO: f64 = RHO_SEAWATER;

    fn barge() -> Hull {
        Hull::barge("Эталон", L, B, D, 11)
    }

    /// Эталон: осадка прямоугольной баржи T = m/(ρ·L·B).
    #[test]
    fn barge_draft_matches_analytics() {
        let h = barge();
        let t_expected = 1.0;
        let mass = RHO * L * B * t_expected;
        let d = solve_sinkage(&h, 0.0, 0.0, mass, RHO, IntegrationRule::Trapezoid).unwrap();
        assert!((d - t_expected).abs() < 1e-9, "d={d}");
        // И второй режим: половина осадки.
        let d2 = solve_sinkage(&h, 0.0, 0.0, mass * 0.5, RHO, IntegrationRule::Simpson).unwrap();
        assert!((d2 - 0.5).abs() < 1e-9, "d={d2}");
    }

    /// Эталон: GM баржи = T/2 + B²/(12T) − KG.
    #[test]
    fn barge_gm_matches_analytics() {
        let h = barge();
        let (t, kg) = (1.0, 1.5);
        let mass = RHO * L * B * t;
        let st = solve_float(
            &h,
            &MassProperties::new(mass, kg),
            RHO,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        let gm_exp = t / 2.0 + B * B / (12.0 * t) - kg;
        assert!((st.gm - gm_exp).abs() < 1e-9, "gm={} exp={gm_exp}", st.gm);
        assert!(st.heel.abs() < 1e-9);
        assert!(st.trim.abs() < 1e-9);
        assert!((st.sinkage - t).abs() < 1e-9);
    }

    /// Эталон (wall-sided, ТОЧНАЯ для прямоугольной баржи):
    /// GZ = sin φ·(GM + ½·BM·tan²φ).
    ///
    /// Область применимости wall-sided: ни кромка палубы не ушла под воду,
    /// ни скула/киль противоположного борта не вышли из воды:
    /// tan φ < min(T, D−T)/(B/2) = 1/3 → φ < 18.4° для баржи 6×3 при T=1.
    /// Выше этого угла формула уже не эталон — там проверяем только физику.
    #[test]
    fn gz_curve_matches_wall_sided_formula() {
        let h = barge();
        let (t, kg) = (1.0, 1.5);
        let mass = RHO * L * B * t;
        let mp = MassProperties::new(mass, kg);
        let gm = t / 2.0 + B * B / (12.0 * t) - kg;
        let bm = B * B / (12.0 * t);
        let wall_sided_limit = ((t.min(D - t)) / (B / 2.0)).atan();
        for deg in [1.0_f64, 5.0, 10.0, 15.0, 18.0] {
            let a = deg.to_radians();
            assert!(a < wall_sided_limit, "{deg}° вне области wall-sided");
            let num = gz(&h, &mp, RHO, a, 0.0, IntegrationRule::Trapezoid).unwrap();
            let exact = a.sin() * (gm + 0.5 * bm * a.tan().powi(2));
            assert!(
                (num - exact).abs() < 1e-8,
                "deg={deg} num={num} exact={exact}"
            );
        }
        // За пределами wall-sided: киль противоположного борта вышел из воды,
        // реальное плечо меньше наивной экстраполяции, но остойчивость ещё есть.
        let a = 25.0_f64.to_radians();
        let num = gz(&h, &mp, RHO, a, 0.0, IntegrationRule::Trapezoid).unwrap();
        let naive = a.sin() * (gm + 0.5 * bm * a.tan().powi(2));
        assert!(
            num > 0.0,
            "GZ должен оставаться положительным до опрокидывания"
        );
        assert!(
            num < naive,
            "после выхода киля из воды wall-sided завышает GZ"
        );
    }

    /// Эталон: крен от поперечного смещения груза.
    /// Малые углы: tan φ = TCG/GM. Точнее (wall-sided): tan φ·(GM + ½BM tan²φ) = TCG.
    #[test]
    fn heel_from_transverse_cargo_shift_matches_analytics() {
        let h = barge();
        let (t, kg) = (1.0, 1.5);
        let mass = RHO * L * B * t;
        let gm = t / 2.0 + B * B / (12.0 * t) - kg;
        let bm = B * B / (12.0 * t);
        // Груз 10 т на 3 м в правый борт.
        let (w, dy) = (10_000.0, 3.0);
        let mp = MassProperties::new(mass, kg).shift_cargo_transverse(w, dy);
        let tcg = w * dy / mass;
        assert!((mp.tcg - tcg).abs() < 1e-12);

        let heel = solve_heel(&h, &mp, RHO, 0.0, IntegrationRule::Trapezoid).unwrap();
        assert!(heel > 0.0, "крен должен быть на правый борт");

        // Точный эталон для wall-sided: решаем кубическое уравнение независимой бисекцией.
        let f = |x: f64| x * (gm + 0.5 * bm * x * x) - tcg;
        let (mut a, mut b) = (0.0, 1.0);
        for _ in 0..200 {
            let m = 0.5 * (a + b);
            if f(m) > 0.0 {
                b = m;
            } else {
                a = m;
            }
        }
        let tan_exact = 0.5 * (a + b);
        let heel_exact = tan_exact.atan();
        assert!(
            (heel - heel_exact).abs() < 1e-7,
            "heel={heel} exact={heel_exact}"
        );
        // Малые углы: tan φ ≈ TCG/GM — грубее (член ½·BM·tan²φ даёт ~1%).
        let small = (tcg / gm).atan();
        assert!((heel - small).abs() / small < 0.02);
    }

    /// Эталон: дифферент от продольного смещения груза, tan θ = LCG/GM_L,
    /// GM_L = T/2 + L²/(12T) − KG.
    #[test]
    fn trim_from_longitudinal_cargo_shift_matches_analytics() {
        let h = barge();
        let (t, kg) = (1.0, 1.5);
        let mass = RHO * L * B * t;
        let gm_l = t / 2.0 + L * L / (12.0 * t) - kg;
        let (w, dx) = (10_000.0, 5.0);
        let mp = MassProperties::new(mass, kg).shift_cargo_longitudinal(w, dx);
        let lcg = w * dx / mass;
        // ВАЖНО: ∫A(x)·x dx — квадратичная функция, трапеции на 11 станциях
        // дают ~2% ошибки LCF. Симпсон точен → эталон сходится.
        let trim = solve_trim(&h, &mp, RHO, 0.0, IntegrationRule::Simpson).unwrap();
        // Полный wall-sided эталон: tan θ·(GM_L + ½·BM_L·tan²θ) = LCG.
        // Член ½·BM_L·t³ мал, но на допуске 1e-9 его уже видно.
        let bm_l = L * L / (12.0 * t);
        let mut tan_t = lcg / gm_l;
        for _ in 0..8 {
            tan_t = lcg / (gm_l + 0.5 * bm_l * tan_t * tan_t);
        }
        let expected = tan_t.atan();
        assert!(trim > 0.0, "дифферент на нос");
        assert!((trim - expected).abs() < 1e-9, "trim={trim} exp={expected}");
        // Для сравнения: трапеции на той же сетке расходятся с эталоном на проценты.
        let trap = solve_trim(&h, &mp, RHO, 0.0, IntegrationRule::Trapezoid).unwrap();
        assert!((trap - expected).abs() / expected < 0.05);
        // И малый угол tan θ ≈ LCG/GM_L — точность ~0.02% для таких углов.
        assert!(((lcg / gm_l).atan() - expected).abs() / expected < 1e-3);
    }

    /// Эталон: потеря GM на свободной поверхности ΔGM = i/V, i = l·b³/12.
    #[test]
    fn free_surface_correction_matches_analytics() {
        let t = 1.0;
        let v = L * B * t;
        let (l, b) = (6.0, 4.0);
        let i = rect_free_surface_inertia(l, b);
        let loss = free_surface_correction(i, v);
        assert!((loss - (l * b.powi(3) / 12.0) / v).abs() < 1e-15);
        let gm = 2.0;
        assert!((gm_fluid(gm, i, v) - (gm - loss)).abs() < 1e-15);
        // Два одинаковых отсека = двойная потеря (поэтому переборки помогают).
        assert!((free_surface_correction(2.0 * i, v) - 2.0 * loss).abs() < 1e-15);
    }

    /// Отрицательный GM: угол покоя (angle of loll) для wall-sided
    /// tan²φ = −2GM/BM. Проверяем, что GZ обращается в ноль именно там.
    #[test]
    fn negative_gm_produces_angle_of_loll() {
        let h = barge();
        // KG = 3.6 → GM = −0.1: угол покоя ~14.5°, т.е. внутри области
        // применимости wall-sided (киль не выходит из воды до 18.4°).
        let (t, kg) = (1.0, 3.6);
        let mass = RHO * L * B * t;
        let mp = MassProperties::new(mass, kg);
        let bm = B * B / (12.0 * t);
        let gm = t / 2.0 + bm - kg;
        assert!(gm < 0.0);
        let loll = (-2.0 * gm / bm).sqrt().atan();
        assert!(loll < ((t.min(D - t)) / (B / 2.0)).atan());
        let val = gz(&h, &mp, RHO, loll, 0.0, IntegrationRule::Trapezoid).unwrap();
        assert!(val.abs() < 1e-8, "GZ(loll)={val}");
        // И предупреждение обязано быть красным.
        let st = solve_float(&h, &mp, RHO, IntegrationRule::Trapezoid).unwrap();
        let w = stability_warnings(&h, &st.hydro, &mp, 0.0);
        assert!(w.iter().any(|w| w.level == WarningLevel::Red));
    }

    #[test]
    fn insufficient_buoyancy_is_reported_not_panicking() {
        let h = barge();
        let mass = RHO * L * B * D * 1.5;
        let err = solve_sinkage(&h, 0.0, 0.0, mass, RHO, IntegrationRule::Trapezoid).unwrap_err();
        assert!(matches!(err, CoreError::NotBracketed { .. }));
    }

    /// Равновесие действительно равновесие: силы и моменты ≈ 0.
    #[test]
    fn equilibrium_residuals_are_zero() {
        let h = barge();
        let mass = RHO * L * B * 1.0;
        let mp = MassProperties::new(mass, 1.5)
            .shift_cargo_transverse(8_000.0, 2.5)
            .shift_cargo_longitudinal(6_000.0, 4.0);
        let st = solve_float(&h, &mp, RHO, IntegrationRule::Trapezoid).unwrap();
        let (f, mr, mp_) =
            equilibrium_residual(&h, &mp, &st, RHO, IntegrationRule::Trapezoid).unwrap();
        assert!(f.abs() < 1e-3, "force={f}");
        assert!(mr.abs() < 1e-2, "roll moment={mr}");
        assert!(mp_.abs() < 1e-2, "pitch moment={mp_}");
        assert!(st.heel > 0.0 && st.trim > 0.0);
    }

    #[test]
    fn warnings_are_human_readable_and_color_coded() {
        let h = barge();
        let mass = RHO * L * B * 1.0;
        let mp = MassProperties::new(mass, 1.5);
        let hydro: Hydrostatics =
            compute(&h, &WaterPlane::upright(1.0), IntegrationRule::Trapezoid).unwrap();
        let w = stability_warnings(&h, &hydro, &mp, 0.0);
        assert!(w.iter().any(|x| x.level == WarningLevel::Green));
        assert!(w.iter().all(|x| !x.message.is_empty()));
        let fs = rect_free_surface_inertia(10.0, 6.0);
        let w2 = stability_warnings(&h, &hydro, &mp, fs);
        assert!(w2.iter().any(|x| x.code == "free_surface"));
    }

    /// Эталон: баржа 20×6×3 — проектная осадка 0.35·D = 1.05 м (трапеции точны
    /// на прямоугольнике), GM = KB + BM − KG = 0.525 + 360/126 − 1.5.
    #[test]
    fn cargo_steamer_floats_at_design_load() {
        let hull=Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/cargo_steamer.json"
        )).unwrap();
        let (state,mass)=design_float(&hull).unwrap();
        assert!((3.0..8.5).contains(&state.draft_midship()));
        assert!(state.gm>0.25);
        assert!((state.hydro.volume*crate::RHO_SEAWATER-mass.mass).abs()<0.01);
    }

    #[test]
    fn design_float_barge_matches_analytics() {
        let h = Hull::barge("Баржа", 20.0, 6.0, 3.0, 11);
        let (st, mp) = design_float(&h).unwrap();
        let mass = crate::RHO_SEAWATER * 360.0 * 0.35;
        assert!((mp.mass - mass).abs() < 1e-9);
        assert!((mp.kg - 1.5).abs() < 1e-12);
        assert!(
            (st.draft_midship() - 1.05).abs() < 1e-9,
            "T={}",
            st.draft_midship()
        );
        let gm = 0.525 + 360.0 / 126.0 - 1.5;
        assert!((st.gm - gm).abs() < 1e-9, "GM={} ожидали {gm}", st.gm);
        let w = stability_warnings(&h, &st.hydro, &mp, 0.0);
        assert!(w.iter().any(|x| x.code == "gm_ok"));
    }

    /// Узкий корпус: GM < 0 → красное предупреждение, как в CLI.
    #[test]
    fn design_float_narrow_hull_warns_negative_gm() {
        let h = Hull::barge("Узкий", 10.0, 0.5, 3.0, 5);
        let (st, mp) = design_float(&h).unwrap();
        assert!(st.gm < 0.0);
        let w = stability_warnings(&h, &st.hydro, &mp, 0.0);
        assert!(w
            .iter()
            .any(|x| x.level == WarningLevel::Red && x.code == "gm_negative"));
    }

    /// Невалидный чертёж проектная проба отвергает (не паникует).
    #[test]
    fn design_float_rejects_invalid_blueprint() {
        let h = Hull::new("пусто", vec![]);
        assert!(design_float(&h).is_err());
    }
}
