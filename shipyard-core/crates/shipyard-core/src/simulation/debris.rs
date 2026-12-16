//! Обломки (ПАКЕТ 005): L1-динамика фрагментов после разлома корпуса.
//!
//! После разрыва сечения корпус делится на фрагменты. Каждый фрагмент —
//! самостоятельный `ShipWorld` (уровень 1: гидростатика по сечениям + демпфирование),
//! который наследует скорость `v + ω×r`, имеет собственную геометрию (под-корпус),
//! сухую массу (конструкция + груз по балке) и собственный граф затопления
//! (вода отсеков сохраняется, разрезанные отсеки делятся пропорционально длине,
//! срез открыт морю). Дальше каждый тонет/плавает по своей гидростатике.
//!
//! Столкновения обломков и точная инерция — L2/Rapier (v9); здесь box-инерция
//! и независимые тела. Один уровень разлома: фрагменты повторно не ломаются.

use super::world::ShipWorld;
use super::{box_inertia, Damping, RigidBody6, StepReport};
use crate::error::{CoreError, Result};
use crate::flooding::{FloodingNetwork, Opening, OpeningKind, Port};
use crate::geometry::Hull;
use crate::hydrostatics::MassProperties;
use crate::GRAVITY;

/// Поле обломков: фрагменты в порядке от кормы к носу (детерминированный порядок).
#[derive(Debug, Clone, PartialEq)]
pub struct DebrisField {
    pub fragments: Vec<ShipWorld>,
    /// Модельное время разлома, с.
    pub broken_at_s: f64,
}

/// Масса сегмента и продольный ЦТ по погонному весу (трапеции с подрезкой по границам).
/// Та же схема, что в `ShipWorld::breakup_segments` (ПАКЕТ 004) — масса сохраняется.
fn segment_mass_centroid(xs: &[f64], w: &[f64], a: f64, b: f64) -> (f64, f64) {
    let mut mass = 0.0;
    let mut mx = 0.0;
    for i in 0..xs.len() - 1 {
        let (x0, x1) = (xs[i], xs[i + 1]);
        let lo = x0.max(a);
        let hi = x1.min(b);
        if hi <= lo {
            continue;
        }
        let f0 = (lo - x0) / (x1 - x0);
        let f1 = (hi - x0) / (x1 - x0);
        let w0 = w[i] + (w[i + 1] - w[i]) * f0;
        let w1 = w[i] + (w[i + 1] - w[i]) * f1;
        let dm = 0.5 * (w0 + w1) * (hi - lo) / GRAVITY;
        let cx = 0.5 * (lo + hi);
        mass += dm;
        mx += dm * cx;
    }
    (mass, if mass > 1e-9 { mx / mass } else { 0.0 })
}

/// Разделить граф затопления по сегменту [a, b]: отсеки по пересечению (вода
/// пропорционально длине), связи только если оба конца целиком в сегменте,
/// на каждой внутренней границе разреза — пробоина (срез открыт морю).
fn split_network(
    net: &FloodingNetwork,
    a: f64,
    b: f64,
    sea_level: f64,
    cuts: &[f64],
) -> FloodingNetwork {
    let mut out = FloodingNetwork::new(sea_level);
    out.rho = net.rho;
    out.time = net.time;
    out.power_budget_w = net.power_budget_w;
    // Ремап индексов: только отсеки целиком внутри сегмента сохраняют связи.
    let mut map: Vec<Option<usize>> = vec![None; net.compartments.len()];
    for (oi, c) in net.compartments.iter().enumerate() {
        let lo = c.x_start.max(a);
        let hi = c.x_end().min(b);
        if hi - lo <= 1e-9 {
            continue;
        }
        let frac = (hi - lo) / c.length;
        let mut nc = c.clone();
        nc.length = hi - lo;
        nc.x_start = lo;
        nc.water = c.water * frac;
        nc.air_volume0 = (nc.volume() - nc.water).max(1e-9);
        nc.full_reported = false;
        if frac < 1.0 - 1e-9 {
            nc.name = format!("{} [срез]", c.name);
        }
        let ni = out.add_compartment(nc);
        if lo <= c.x_start + 1e-9 && hi >= c.x_end() - 1e-9 {
            map[oi] = Some(ni);
        }
    }
    let remap = |p: &Port| -> Option<Port> {
        match p {
            Port::Sea => Some(Port::Sea),
            Port::Compartment(i) => map.get(*i).copied().flatten().map(Port::Compartment),
        }
    };
    for o in &net.openings {
        if let (Some(pa), Some(pb)) = (remap(&o.a), remap(&o.b)) {
            let mut no = o.clone();
            no.a = pa;
            no.b = pb;
            out.add_opening(no);
        }
    }
    for bh in &net.bulkheads {
        if let (Some(na), Some(nb)) = (
            map.get(bh.a).copied().flatten(),
            map.get(bh.b).copied().flatten(),
        ) {
            let mut nbh = bh.clone();
            nbh.a = na;
            nbh.b = nb;
            out.add_bulkhead(nbh);
        }
    }
    for p in &net.pumps {
        if let (Some(nfrom), Some(nto)) = (map.get(p.from).copied().flatten(), remap(&p.to)) {
            let mut np = p.clone();
            np.from = nfrom;
            np.to = nto;
            out.add_pump(np);
        }
    }
    for r in &net.impact_log {
        if let Some(ni) = map.get(r.compartment).copied().flatten() {
            let mut nr = r.clone();
            nr.compartment = ni;
            out.impact_log.push(nr);
        }
    }
    // Срез открыт морю: пробоина на каждой внутренней границе сегмента.
    for &x in &[a, b] {
        if !cuts.iter().any(|&c| (c - x).abs() < 1e-9) {
            continue;
        }
        if let Some(ci) = out
            .compartments
            .iter()
            .position(|c| c.contains_x(x) || (c.x_end() - x).abs() < 1e-9)
        {
            let c = &out.compartments[ci];
            let h = (sea_level - c.base_z).clamp(0.0, c.height);
            let area = c.breadth * h;
            if area > 1e-9 {
                out.add_opening(
                    Opening::new(
                        format!("Срез разлома x={:.1}", x),
                        Port::Sea,
                        Port::Compartment(ci),
                        area,
                        c.base_z,
                        OpeningKind::Breach,
                    )
                    .with_cd(0.7),
                );
            }
        }
    }
    out.last_net_flow = vec![0.0; out.compartments.len()];
    out
}

impl DebrisField {
    /// Разделить мир на фрагменты по станциям разрыва. Вызывается в момент разлома
    /// (из `tick_structure`) или напрямую для тестов/отчёта. Скорости наследуются,
    /// вода и сухой вес сохраняются; целый корпус после этого заморожен.
    pub fn from_world(world: &ShipWorld, cuts: &[f64]) -> Result<Self> {
        let st = world
            .structure
            .as_ref()
            .ok_or(CoreError::Invalid("разлом без подключённой прочности"))?;
        if cuts.is_empty() {
            return Err(CoreError::Invalid("нет станций разрыва"));
        }
        let mut cuts = cuts.to_vec();
        cuts.sort_by(|a, b| a.total_cmp(b));
        cuts.dedup();
        let xs: Vec<f64> = st.beam.stations.iter().map(|s| s.x).collect();
        let wpm = &st.dry_weight_per_m;
        let (x_min, x_max) = (xs[0], xs[xs.len() - 1]);
        let (total_dry, _) = segment_mass_centroid(&xs, wpm, x_min, x_max);
        let mut bounds = vec![x_min];
        bounds.extend(cuts.iter().copied());
        bounds.push(x_max);
        let mut fragments = Vec::new();
        for win in bounds.windows(2) {
            let (a, b) = (win[0], win[1]);
            if b - a < 1e-9 {
                continue;
            }
            // Под-корпус: шпангоуты сегмента (разрезы совпадают со станциями).
            let frames: Vec<_> = world
                .hull
                .frames
                .iter()
                .filter(|f| f.station >= a - 1e-9 && f.station <= b + 1e-9)
                .cloned()
                .collect();
            if frames.len() < 2 {
                continue;
            }
            let hull = Hull::new(
                format!("{} [обломок {:.1}…{:.1}]", world.hull.name, a, b),
                frames,
            );
            let (m_dry, cx) = segment_mass_centroid(&xs, wpm, a, b);
            if m_dry <= 1e-9 {
                continue;
            }
            let mass = MassProperties::new(m_dry, world.mass.kg).with_lcg(cx);
            // Наследование состояния тела: ЦТ сегмента в мире, v + ω×r.
            let cg_world =
                world.origin_world() + world.body.orientation.transform_vector(&mass.cg());
            let r = cg_world - world.body.position;
            let mut body = RigidBody6::new(
                m_dry,
                box_inertia(m_dry, hull.length(), hull.breadth(), hull.depth()),
            );
            body.position = cg_world;
            body.orientation = world.body.orientation;
            body.velocity = world.body.velocity + world.body.angular_velocity.cross(&r);
            body.angular_velocity = world.body.angular_velocity;
            let mut frag =
                ShipWorld::from_body_state(hull, mass, world.rho, world.clock.dt, world.rule, body);
            frag.water_level = world.water_level;
            frag.sea = world.sea;
            frag.wave_field = world.wave_field.clone();
            // Демпфирование — доля родителя по сухой массе (игровое масштабирование).
            let share = m_dry / total_dry.max(1e-9);
            frag.damping = Damping {
                linear: world.damping.linear * share,
                quadratic: world.damping.quadratic * share,
                angular: world.damping.angular * share,
            };
            if let Some(net) = &world.flooding {
                frag.flooding = Some(split_network(net, a, b, world.draft(), &cuts));
            }
            frag.clock.tick = world.clock.tick;
            fragments.push(frag);
        }
        if fragments.is_empty() {
            return Err(CoreError::Invalid("разлом не породил фрагментов"));
        }
        Ok(Self {
            fragments,
            broken_at_s: world.clock.time(),
        })
    }

    /// Шаг всех фрагментов; отчёт — по самому тяжёлому (часы у всех синхронны).
    pub fn step(&mut self) -> StepReport {
        let mut best: Option<StepReport> = None;
        let mut best_mass = -1.0;
        for f in &mut self.fragments {
            let r = f.step();
            if f.mass.mass > best_mass {
                best_mass = f.mass.mass;
                best = Some(r);
            }
        }
        best.expect("фрагменты есть")
    }

    /// Самый тяжёлый фрагмент.
    pub fn largest(&self) -> Option<&ShipWorld> {
        self.fragments
            .iter()
            .max_by(|a, b| a.mass.mass.total_cmp(&b.mass.mass))
    }

    /// Индекс самого тяжёлого фрагмента.
    pub fn largest_index(&self) -> usize {
        self.fragments
            .iter()
            .enumerate()
            .max_by(|(_, a), (_, b)| a.mass.mass.total_cmp(&b.mass.mass))
            .map(|(i, _)| i)
            .unwrap_or(0)
    }

    /// Суммарная вода во всех фрагментах, м³.
    pub fn total_water(&self) -> f64 {
        self.fragments
            .iter()
            .filter_map(|f| f.flooding.as_ref())
            .map(|n| n.total_water())
            .sum()
    }

    /// Суммарная сухая масса фрагментов, кг.
    pub fn total_dry_mass(&self) -> f64 {
        self.fragments.iter().map(|f| f.mass.mass).sum()
    }

    /// Хеш состояния поля обломков (FNV-1a по хешам фрагментов).
    pub fn state_hash(&self) -> u64 {
        let mut h: u64 = 0xcbf29ce484222325;
        for f in &self.fragments {
            h ^= f.state_hash();
            h = h.wrapping_mul(0x100000001b3);
        }
        h
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::{Compartment, ImpactMaterials};
    use crate::hydrostatics::{IntegrationRule, SeaSurface, Vec3};
    use crate::structure::PointLoad;
    use crate::RHO_SEAWATER;

    const L: f64 = 20.0;
    const B: f64 = 6.0;
    const D: f64 = 3.0;
    const T: f64 = 1.0;

    /// Ослаблённый мидель (станция 10), груз у середины → прогиб → разрыв на миделе.
    fn weak_world(breakup: bool) -> ShipWorld {
        let mut hull = Hull::barge("Слабая баржа", L, B, D, 21);
        hull.frames[10].plate_thickness = 0.001;
        hull.frames[10].weld_quality = 0.3;
        let mp = MassProperties::new(RHO_SEAWATER * L * B * T, 1.5);
        let mut w = ShipWorld::at_equilibrium(
            hull,
            mp,
            RHO_SEAWATER,
            1.0 / 120.0,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        w.damping.linear.z = Damping::heave_fraction(mp.mass, RHO_SEAWATER, L * B, 0.5);
        w.damping.angular = Vec3::new(3e6, 3e6, 1e6);
        let mut net = FloodingNetwork::new(T);
        let l = L / 3.0;
        net.add_compartment(Compartment::new("Корма", l, B, 0.0, D).at_x(-L / 2.0));
        net.add_compartment(Compartment::new("Средний", l, B, 0.0, D).at_x(-L / 2.0 + l));
        net.add_compartment(Compartment::new("Нос", l, B, 0.0, D).at_x(-L / 2.0 + 2.0 * l));
        // Груз у середины (прогиб): максимальный момент в районе миделя,
        // ослабленный шпангоут ломается, а срез каждого обломка уходит под воду.
        let cargo = vec![
            PointLoad::from_mass(-L / 100.0, mp.mass * 0.5),
            PointLoad::from_mass(L / 100.0, mp.mass * 0.5),
        ];
        let w = w
            .with_flooding(net, ImpactMaterials::default())
            .with_structure(cargo)
            .unwrap();
        if breakup {
            w.with_breakup()
        } else {
            w
        }
    }

    /// Разлом делит корпус; число фрагментов = разрезов + 1.
    #[test]
    fn split_produces_fragments_per_cut() {
        let mut w = weak_world(false);
        w.step();
        let cuts = w.structure.as_ref().unwrap().beam.rupture_stations();
        assert!(!cuts.is_empty());
        let field = DebrisField::from_world(&w, &cuts).unwrap();
        assert_eq!(field.fragments.len(), cuts.len() + 1);
    }

    /// Сухая масса сохраняется: Σ масс фрагментов = ∫ сухого веса балки / g.
    #[test]
    fn split_conserves_dry_mass() {
        let mut w = weak_world(false);
        w.step();
        let cuts = w.structure.as_ref().unwrap().beam.rupture_stations();
        let st = w.structure.as_ref().unwrap();
        let xs: Vec<f64> = st.beam.stations.iter().map(|s| s.x).collect();
        let full =
            crate::hydrostatics::integrate(&xs, &st.dry_weight_per_m, IntegrationRule::Trapezoid)
                .unwrap()
                / GRAVITY;
        let field = DebrisField::from_world(&w, &cuts).unwrap();
        assert!((field.total_dry_mass() - full).abs() < 1e-6 * full);
    }

    /// Вода сохраняется: Σ воды фрагментов = вода родителя на момент разлома.
    #[test]
    fn split_conserves_water() {
        let mut w = weak_world(false);
        w.step();
        // Задаём воду в отсеках вручную (до разделения).
        {
            let net = w.flooding.as_mut().unwrap();
            net.compartments[0].water = 10.0;
            net.compartments[1].water = 20.0;
            net.compartments[2].water = 5.0;
        }
        let total = w.flooding.as_ref().unwrap().total_water();
        let cuts = w.structure.as_ref().unwrap().beam.rupture_stations();
        let field = DebrisField::from_world(&w, &cuts).unwrap();
        assert!((field.total_water() - total).abs() < 1e-9 * total);
    }

    /// Импульс сохраняется в симметричном сценарии: Σ m_i·v_i = M·v.
    #[test]
    fn split_conserves_momentum_symmetric() {
        let mut w = weak_world(false);
        w.step();
        w.body.velocity = Vec3::new(1.0, 0.0, -0.5);
        w.body.angular_velocity = Vec3::new(0.0, 0.1, 0.0);
        let cuts = w.structure.as_ref().unwrap().beam.rupture_stations();
        let field = DebrisField::from_world(&w, &cuts).unwrap();
        let m = field.total_dry_mass();
        let p: Vec3 = field
            .fragments
            .iter()
            .map(|f| f.body.velocity * f.mass.mass)
            .fold(Vec3::zeros(), |a, b| a + b);
        let expect = w.body.velocity * m;
        assert!((p - expect).norm() < 1e-6 * m * w.body.velocity.norm());
    }

    /// Скорость каждого фрагмента = v + ω×(r_i − r_ЦТ).
    #[test]
    fn fragments_inherit_velocity() {
        let mut w = weak_world(false);
        w.step();
        w.body.velocity = Vec3::new(1.0, 0.2, -0.5);
        w.body.angular_velocity = Vec3::new(0.05, 0.1, 0.02);
        let cuts = w.structure.as_ref().unwrap().beam.rupture_stations();
        let field = DebrisField::from_world(&w, &cuts).unwrap();
        for f in &field.fragments {
            let r = f.body.position - w.body.position;
            let v_exp = w.body.velocity + w.body.angular_velocity.cross(&r);
            assert!((f.body.velocity - v_exp).norm() < 1e-9);
            assert!((f.body.angular_velocity - w.body.angular_velocity).norm() < 1e-12);
        }
    }

    /// Интегрированный сценарий: разлом → обломки тонут независимо через срез.
    #[test]
    fn fragments_flood_and_sink_independently() {
        let mut w = weak_world(true);
        w.run(120.0);
        let field = w.debris.as_ref().expect("разлом должен породить обломки");
        assert!(field.fragments.len() >= 2);
        assert_eq!(w.hull_status, crate::flooding::HullStatus::Broken);
        assert!(field.total_water() > 0.0, "срез должен затопить фрагменты");
        let big = field.largest().unwrap();
        assert!(
            big.draft() > T + 0.05,
            "фрагмент должен тонуть: draft={}",
            big.draft()
        );
        // Часы фрагментов синхронизированы с родителем.
        for f in &field.fragments {
            assert_eq!(f.clock.tick, w.clock.tick);
        }
    }

    /// Детерминизм: два прогона с разломом → идентичный хеш.
    #[test]
    fn breakup_is_deterministic() {
        let mut a = weak_world(true);
        let mut b = weak_world(true);
        a.run(60.0);
        b.run(60.0);
        assert_eq!(a.state_hash(), b.state_hash());
        let fa = a.debris.as_ref().unwrap();
        let fb = b.debris.as_ref().unwrap();
        assert_eq!(fa.state_hash(), fb.state_hash());
    }

    /// Replay через разлом: покадровая хеш-сверка, 0 расхождений.
    #[test]
    fn replay_across_breakup() {
        use crate::simulation::{record, replay};
        let mut w = weak_world(true);
        let log = record(&mut w, 240, &[]);
        let v = replay(|| weak_world(true), &log);
        assert!(v.ok, "расхождение на тике {:?}", v.first_mismatch);
        assert_eq!(v.ticks_compared, 240);
    }

    /// DTO несёт обломки; hull_status = broken; JSON-контракт для HUD.
    #[test]
    fn dto_carries_debris() {
        let mut w = weak_world(true);
        w.run(30.0);
        let dto = crate::export::ship_state(&w);
        assert!(!dto.debris.is_empty());
        assert_eq!(dto.flooding.as_ref().unwrap().hull_status, "broken");
        let json = crate::export::to_json(&dto);
        assert!(json.contains("debris") && json.contains("broken"));
        // Без разлома debris не сериализуется.
        let clean = weak_world(false);
        let dto2 = crate::export::ship_state(&clean);
        assert!(dto2.debris.is_empty());
        assert!(!crate::export::to_json(&dto2).contains("debris"));
    }

    /// Волновое поле наследуется фрагментами (единый источник η).
    #[test]
    fn fragments_inherit_wave_field() {
        use crate::wave::{Spectrum, SpectrumModel};
        let mut w = weak_world(true);
        let field = Spectrum::new(SpectrumModel::PiersonMoskowitz, 9.0, 0.0, 5).generate();
        w.set_wave_field(field);
        w.run(30.0);
        let debris = w.debris.as_ref().unwrap();
        for f in &debris.fragments {
            assert!(f.wave_field.is_some());
            assert_eq!(f.sea, SeaSurface::Calm);
        }
    }
}
