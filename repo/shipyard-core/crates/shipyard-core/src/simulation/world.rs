//! Мир «судно + вода»: плавучесть по сечениям → силы и моменты → 6DOF.
//!
//! Уровень 1 (MVP): гидростатическая плавучесть в мгновенном положении +
//! линейное/квадратичное демпфирование + тяга/руль. Добавленная масса и
//! Фруд–Крылов — уровень 2, панельные методы — уровень 3 (не в MVP).

use super::{box_inertia, FixedClock, RigidBody6};
use crate::error::Result;
use crate::geometry::Hull;
use crate::hydrostatics::{
    compute_with_profile, compute_with_sea, solve_float, FloatState, Hydrostatics, IntegrationRule,
    MassProperties, SeaSurface, Vec3, WaterPlane,
};
use crate::wave::WaveField;
use crate::GRAVITY;
use nalgebra::UnitQuaternion;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Damping {
    /// Линейное демпфирование поступательное, Н·с/м (по осям мира).
    pub linear: Vec3,
    /// Квадратичное демпфирование поступательное, Н·с²/м².
    pub quadratic: Vec3,
    /// Линейное демпфирование угловое, Н·м·с/рад (в связанных осях).
    pub angular: Vec3,
}

impl Default for Damping {
    fn default() -> Self {
        Self {
            linear: Vec3::zeros(),
            quadratic: Vec3::zeros(),
            angular: Vec3::zeros(),
        }
    }
}

impl Damping {
    /// Демпфирование по доле от критического для качки (heave), удобно для тестов.
    pub fn heave_fraction(mass: f64, rho: f64, awp: f64, zeta: f64) -> f64 {
        let k = rho * GRAVITY * awp;
        2.0 * zeta * (k * mass).sqrt()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Default, Serialize, Deserialize)]
pub struct Controls {
    /// Тяга, Н (вдоль ДП в нос).
    pub thrust_n: f64,
    /// Угол руля, рад (+ вправо).
    pub rudder_rad: f64,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct StepReport {
    pub tick: u64,
    pub time: f64,
    pub hydro: Hydrostatics,
    /// Крен, рад (+ правый борт вниз).
    pub heel: f64,
    /// Дифферент, рад (+ нос вниз).
    pub trim: f64,
    /// Осадка на миделе, м.
    pub draft: f64,
    /// Вертикальная сила, Н.
    pub force_z: f64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ShipWorld {
    pub hull: Hull,
    pub mass: MassProperties,
    pub body: RigidBody6,
    pub rho: f64,
    /// Уровень спокойной воды в мире, м.
    pub water_level: f64,
    pub sea: SeaSurface,
    /// Полное волновое поле (Герстнер). Если задано — имеет приоритет над `sea`:
    /// физика берёт η на станциях через `profile_along_hull` в текущий момент времени.
    /// `sea` остаётся упрощением (Calm/Sine) для обратной совместимости.
    pub wave_field: Option<WaveField>,
    pub damping: Damping,
    pub controls: Controls,
    pub rule: IntegrationRule,
    pub clock: FixedClock,
    pub last_hydro: Hydrostatics,
}

impl ShipWorld {
    /// Мир с судном, поставленным в равновесие (осадка/крен/дифферент по физике).
    pub fn at_equilibrium(
        hull: Hull,
        mass: MassProperties,
        rho: f64,
        dt: f64,
        rule: IntegrationRule,
    ) -> Result<Self> {
        let st = solve_float(&hull, &mass, rho, rule)?;
        Ok(Self::from_float_state(hull, mass, rho, dt, rule, st))
    }

    pub fn from_float_state(
        hull: Hull,
        mass: MassProperties,
        rho: f64,
        dt: f64,
        rule: IntegrationRule,
        st: FloatState,
    ) -> Self {
        let inertia = box_inertia(mass.mass, hull.length(), hull.breadth(), hull.depth());
        let mut body = RigidBody6::new(mass.mass, inertia);
        // R = Rx(−крен)·Ry(дифферент) — конвенция ADR-0001.
        let qx = UnitQuaternion::from_axis_angle(&Vec3::x_axis(), -st.heel);
        let qy = UnitQuaternion::from_axis_angle(&Vec3::y_axis(), st.trim);
        body.orientation = qx * qy;
        // Начало корабельной СК ставим так, чтобы ватерлиния была на water_level = 0.
        let origin = Vec3::new(0.0, 0.0, -st.sinkage);
        body.position = origin + body.orientation.transform_vector(&mass.cg());
        let mut w = Self {
            hull,
            mass,
            body,
            rho,
            water_level: 0.0,
            sea: SeaSurface::Calm,
            wave_field: None,
            damping: Damping::default(),
            controls: Controls::default(),
            rule,
            clock: FixedClock::new(dt),
            last_hydro: st.hydro,
        };
        w.last_hydro = w.hydrostatics_now();
        w
    }

    /// Начало корабельной СК в мировых координатах.
    #[inline]
    pub fn origin_world(&self) -> Vec3 {
        self.body.position - self.body.orientation.transform_vector(&self.mass.cg())
    }

    /// Ватерлиния в корабельной СК для текущего положения тела.
    pub fn plane_now(&self) -> WaterPlane {
        WaterPlane::from_body(self.body.up_in_body(), self.water_level - self.origin_world().z)
    }

    pub fn hydrostatics_now(&self) -> Hydrostatics {
        match self.sea_profile_now() {
            Some(profile) => compute_with_profile(&self.hull, &self.plane_now(), &profile, self.rule)
                .unwrap_or_default(),
            None => compute_with_sea(&self.hull, &self.plane_now(), &self.sea, self.rule)
                .unwrap_or_default(),
        }
    }

    /// Курс (yaw вокруг мировой Z), рад: направление корабельной оси +X в горизонтальной
    /// плоскости мира. Нужен для выборки волнового профиля вдоль корпуса.
    pub fn heading(&self) -> f64 {
        let fwd = self.body.orientation.transform_vector(&Vec3::new(1.0, 0.0, 0.0));
        fwd.y.atan2(fwd.x)
    }

    /// Волновой профиль η на станциях в текущий момент (если задано `wave_field`).
    /// Это единая точка связи физики с `WaveField` (тот же набор компонент, что и в шейдере).
    pub fn sea_profile_now(&self) -> Option<Vec<f64>> {
        self.wave_field.as_ref().map(|f| {
            let o = self.origin_world();
            f.profile_along_hull(
                &self.hull.stations(),
                self.heading(),
                [o.x, o.y, o.z],
                self.clock.time(),
            )
        })
    }

    /// Задать полное волновое поле (имеет приоритет над `sea`).
    pub fn set_wave_field(&mut self, field: WaveField) {
        self.wave_field = Some(field);
        self.last_hydro = self.hydrostatics_now();
    }

    /// Вернуться к упрощённой поверхности `sea` (Calm/Sine).
    pub fn clear_wave_field(&mut self) {
        self.wave_field = None;
        self.last_hydro = self.hydrostatics_now();
    }

    /// Крен и дифферент из ориентации (конвенция ADR-0001).
    pub fn attitude(&self) -> (f64, f64) {
        let n = self.body.up_in_body();
        // atan2, а не asin: судно может перевернуться (|крен| > 90°), и это
        // должно быть видно в отчёте, а не «схлопываться» в диапазон ±90°.
        let heel = (-n.y).atan2(n.z);
        let trim = (-n.x).atan2((n.y * n.y + n.z * n.z).sqrt());
        (heel, trim)
    }

    /// Осадка на миделе, м.
    pub fn draft(&self) -> f64 {
        self.water_level - self.origin_world().z
    }

    /// Силы и моменты от воды (для отладочных графиков и «чёрного ящика»).
    pub fn buoyancy_force_torque(&self) -> (Vec3, Vec3, Hydrostatics) {
        let h = self.hydrostatics_now();
        let f = Vec3::new(0.0, 0.0, self.rho * GRAVITY * h.volume);
        let cb_world = self.origin_world() + self.body.orientation.transform_vector(&h.cb);
        let torque = (cb_world - self.body.position).cross(&f);
        (f, torque, h)
    }

    /// Один фиксированный тик.
    pub fn step(&mut self) -> StepReport {
        let dt = self.clock.dt;
        let (mut force, mut torque, h) = self.buoyancy_force_torque();

        // Вес.
        force += Vec3::new(0.0, 0.0, -self.mass.mass * GRAVITY);

        // Демпфирование (поступательное в мире, угловое в связанных осях).
        let v = self.body.velocity;
        force -= Vec3::new(
            self.damping.linear.x * v.x + self.damping.quadratic.x * v.x.abs() * v.x,
            self.damping.linear.y * v.y + self.damping.quadratic.y * v.y.abs() * v.y,
            self.damping.linear.z * v.z + self.damping.quadratic.z * v.z.abs() * v.z,
        );
        let w_body = self.body.orientation.inverse_transform_vector(&self.body.angular_velocity);
        let damp_body = Vec3::new(
            -self.damping.angular.x * w_body.x,
            -self.damping.angular.y * w_body.y,
            -self.damping.angular.z * w_body.z,
        );
        torque += self.body.orientation.transform_vector(&damp_body);

        // Тяга и руль (MVP: тяга вдоль ДП, руль даёт момент по рысканью).
        if self.controls.thrust_n != 0.0 {
            let dir = self.body.orientation.transform_vector(&Vec3::new(1.0, 0.0, 0.0));
            force += dir * self.controls.thrust_n;
            let rudder_arm = 0.25 * self.hull.length();
            let yaw = -self.controls.thrust_n * self.controls.rudder_rad.sin() * rudder_arm;
            torque += self.body.orientation.transform_vector(&Vec3::new(0.0, 0.0, yaw));
        }

        self.body.integrate(dt, force, torque);
        self.clock.tick += 1;
        self.last_hydro = h;
        let (heel, trim) = self.attitude();
        StepReport {
            tick: self.clock.tick,
            time: self.clock.time(),
            hydro: h,
            heel,
            trim,
            draft: self.draft(),
            force_z: force.z,
        }
    }

    /// Прогон `seconds` модельного времени фиксированными шагами.
    pub fn run(&mut self, seconds: f64) -> StepReport {
        let steps = (seconds / self.clock.dt).round() as usize;
        let mut last = None;
        for _ in 0..steps {
            last = Some(self.step());
        }
        last.unwrap_or_else(|| {
            let (heel, trim) = self.attitude();
            StepReport {
                tick: self.clock.tick,
                time: self.clock.time(),
                hydro: self.last_hydro,
                heel,
                trim,
                draft: self.draft(),
                force_z: 0.0,
            }
        })
    }

    /// Хеш полного состояния — для тестов детерминизма и replay.
    pub fn state_hash(&self) -> u64 {
        let mut h = self.body.state_hash();
        for b in self.clock.tick.to_le_bytes() {
            h ^= b as u64;
            h = h.wrapping_mul(0x100000001b3);
        }
        h
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wave::{Spectrum, SpectrumModel};
    use crate::RHO_SEAWATER;

    const L: f64 = 20.0;
    const B: f64 = 6.0;
    const D: f64 = 3.0;
    const T: f64 = 1.0;

    fn world(damping_zeta: f64) -> ShipWorld {
        let hull = Hull::barge("Баржа", L, B, D, 11);
        let mass = RHO_SEAWATER * L * B * T;
        let mp = MassProperties::new(mass, 1.5);
        let mut w = ShipWorld::at_equilibrium(hull, mp, RHO_SEAWATER, 1.0 / 240.0, IntegrationRule::Trapezoid).unwrap();
        let c = Damping::heave_fraction(mass, RHO_SEAWATER, L * B, damping_zeta);
        w.damping.linear.z = c;
        w
    }

    /// Эталон: судно в равновесии стоит на аналитической осадке T = m/(ρLB).
    #[test]
    fn equilibrium_draft_matches_analytics() {
        let w = world(0.0);
        assert!((w.draft() - T).abs() < 1e-8, "draft={}", w.draft());
        let (f, t, _) = w.buoyancy_force_torque();
        assert!((f.z - w.mass.mass * GRAVITY).abs() < 1e-3);
        assert!(t.norm() < 1e-3);
    }

    /// Эталон: период вертикальной качки T_z = 2π·√(m/(ρ·g·A_wp)).
    #[test]
    fn heave_period_matches_analytics() {
        let mut w = world(0.0);
        let mass = w.mass.mass;
        let awp = L * B;
        let t_exp = std::f64::consts::TAU * (mass / (RHO_SEAWATER * GRAVITY * awp)).sqrt();
        // Поднимаем на 0.15 м и отпускаем.
        w.body.position.z += 0.15;
        let z_eq = -T + w.mass.kg; // ЦТ в мире при равновесии
        let dt = w.clock.dt;
        let mut prev = w.body.position.z - z_eq;
        let mut crossings: Vec<f64> = Vec::new();
        for i in 0..(30.0 / dt) as usize {
            w.step();
            let z = w.body.position.z - z_eq;
            if prev < 0.0 && z >= 0.0 {
                // Линейная интерполяция момента перехода через ноль.
                let frac = -prev / (z - prev);
                crossings.push((i as f64 + frac) * dt);
            }
            prev = z;
        }
        assert!(crossings.len() >= 5, "мало периодов: {}", crossings.len());
        let periods: Vec<f64> = crossings.windows(2).map(|w| w[1] - w[0]).collect();
        let mean = periods.iter().sum::<f64>() / periods.len() as f64;
        assert!(
            (mean - t_exp).abs() / t_exp < 0.02,
            "T_num={mean:.4} T_exp={t_exp:.4}"
        );
    }

    /// Демпфированная баржа возвращается на аналитическую осадку.
    #[test]
    fn damped_barge_settles_at_analytic_draft() {
        let mut w = world(0.4);
        w.body.position.z += 0.3;
        w.run(60.0);
        assert!((w.draft() - T).abs() < 1e-3, "draft={}", w.draft());
        assert!(w.body.velocity.z.abs() < 1e-3);
    }

    /// Эталон: остойчивая баржа возвращается в прямое положение.
    #[test]
    fn stable_barge_rights_itself() {
        let mut w = world(0.2);
        w.damping.angular.x = 3e6;
        // Накреняем на 5° вокруг продольной оси через ЦТ.
        let q = UnitQuaternion::from_axis_angle(&Vec3::x_axis(), -5.0_f64.to_radians());
        let cg = w.mass.cg();
        let origin = w.origin_world();
        w.body.orientation = q;
        w.body.position = origin + q.transform_vector(&cg);
        w.run(60.0);
        let (heel, _) = w.attitude();
        assert!(heel.abs() < 1e-3, "heel={heel}");
    }

    /// Незаскриптованное опрокидывание: GM < 0 → судно уходит от вертикали.
    #[test]
    fn negative_gm_causes_capsize_without_script() {
        let hull = Hull::barge("Неваляшка", L, B, D, 11);
        let mass = RHO_SEAWATER * L * B * T;
        let mp = MassProperties::new(mass, 4.5); // KG > KM
        let mut w = ShipWorld::at_equilibrium(hull, mp, RHO_SEAWATER, 1.0 / 240.0, IntegrationRule::Trapezoid).unwrap();
        assert!(w.last_hydro.gm(mp.kg) < 0.0);
        w.damping.angular.x = 1e5;
        // Малейшее возмущение — 0.2°.
        let q = UnitQuaternion::from_axis_angle(&Vec3::x_axis(), -0.2_f64.to_radians());
        let origin = w.origin_world();
        w.body.orientation = q;
        w.body.position = origin + q.transform_vector(&mp.cg());
        w.run(20.0);
        let (heel, _) = w.attitude();
        assert!(heel.abs() > 10.0_f64.to_radians(), "heel={heel} — должно опрокинуться");
    }

    /// Тяга разгоняет судно вперёд, руль поворачивает.
    #[test]
    fn thrust_and_rudder_move_the_ship() {
        let mut w = world(0.2);
        w.damping.linear.x = 2e4;
        w.controls.thrust_n = 2e4;
        w.run(30.0);
        assert!(w.body.velocity.x > 0.1, "v={}", w.body.velocity.x);
        let x0 = w.body.position.x;
        w.controls.rudder_rad = 0.3;
        w.run(30.0);
        assert!(w.body.angular_velocity.z.abs() > 1e-4);
        assert!(w.body.position.x > x0);
    }

    /// Детерминизм: одинаковые входы → одинаковое состояние бит-в-бит.
    #[test]
    fn simulation_is_deterministic() {
        let mut a = world(0.1);
        let mut b = world(0.1);
        a.body.position.z += 0.2;
        b.body.position.z += 0.2;
        a.controls.thrust_n = 1e4;
        b.controls.thrust_n = 1e4;
        a.run(20.0);
        b.run(20.0);
        assert_eq!(a.state_hash(), b.state_hash());
        assert_eq!(a.body.position.z.to_bits(), b.body.position.z.to_bits());
    }

    /// Смещённый груз даёт крен и в динамике (согласованность со статикой).
    #[test]
    fn shifted_cargo_produces_heel_in_dynamics() {
        let hull = Hull::barge("Баржа", L, B, D, 11);
        let mass = RHO_SEAWATER * L * B * T;
        let mp = MassProperties::new(mass, 1.5).shift_cargo_transverse(10_000.0, 3.0);
        let mut w = ShipWorld::at_equilibrium(hull, mp, RHO_SEAWATER, 1.0 / 240.0, IntegrationRule::Trapezoid).unwrap();
        w.damping.angular.x = 3e6;
        w.damping.linear.z = 3e5;
        let static_heel = w.attitude().0;
        w.run(60.0);
        let (heel, _) = w.attitude();
        assert!(heel > 0.0);
        assert!((heel - static_heel).abs() < 1e-3, "heel={heel} static={static_heel}");
    }

    /// Волновое поле имеет приоритет над `sea`: профиль на станциях = `profile_along_hull`.
    #[test]
    fn wave_field_overrides_sea() {
        let mut w = world(0.1);
        let field = Spectrum::new(SpectrumModel::JonswapLite, 10.0, 30_000.0, 77).generate();
        w.set_wave_field(field.clone());
        let prof = w.sea_profile_now().expect("поле задано");
        let o = w.origin_world();
        let expect = field.profile_along_hull(
            &w.hull.stations(),
            w.heading(),
            [o.x, o.y, o.z],
            w.clock.time(),
        );
        assert_eq!(prof, expect, "профиль физики обязан совпадать с полем");
        w.clear_wave_field();
        assert!(w.sea_profile_now().is_none(), "после clear — снова упрощённый sea");
    }

    /// Детерминизм с волновым полем: одинаковый seed → одинаковый хеш состояния после прогона.
    #[test]
    fn wave_field_simulation_is_deterministic() {
        let spec = Spectrum::new(SpectrumModel::PiersonMoskowitz, 9.0, 0.0, 5);
        let mut a = world(0.2);
        let mut b = world(0.2);
        a.set_wave_field(spec.generate());
        b.set_wave_field(spec.generate());
        a.run(10.0);
        b.run(10.0);
        assert_eq!(a.state_hash(), b.state_hash());
    }
}
