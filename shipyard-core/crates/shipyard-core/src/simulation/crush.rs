//! Остаточная деформация стальной обшивки от распределённого контакта.
//! Координаты на недеформированном чертеже. Отдельных сил к телу не добавляем.
use super::ShipWorld;
use crate::{
    flooding::{FloodingNetwork, ImpactEvent, ImpactMaterials, ImpactShape},
    geometry::Hull,
    hydrostatics::Vec3,
    materials::Material,
    structure::BeamStation,
};
use std::f64::consts::PI;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Dent {
    pub center: Vec3,
    pub outward: Vec3,
    pub radius: f64,
    pub depth: f64,
    pub rib_depth: f64,
}
impl Dent {
    fn weight(&self, p: Vec3) -> f64 {
        (1. - (p - self.center).norm_squared() / self.radius.powi(2))
            .max(0.)
            .powi(2)
    }
    fn fraction(&self) -> f64 {
        (self.depth / (0.18 * self.radius)).min(1.)
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct ShellDamage {
    pub dents: Vec<Dent>,
    pub breaks: Vec<super::RibBreak>,
    pub plates: Vec<super::UnsupportedPlate>,
    pub(super) swept: super::dent_volume::Swept,
    pending: Vec<(f64, Dent)>,
    touching: bool,
    pub jammed: usize,
}

// Поперечный разрез тех же треугольников, что у loft_skin.
// Выделяем конкретную пару листов и шпангоутов, не выбираем по одному X.
pub(super) fn steel(h: &Hull, p: Vec3, normal: Vec3) -> Option<(Vec3, f64)> {
    if h.lofted_shell != Some(true) || h.frames.len() < 2 {
        return None;
    }
    let n = 11 << h.lofted_refinements.unwrap_or(0).min(2);
    let at = h
        .frames
        .partition_point(|f| f.station < p.x)
        .clamp(1, h.frames.len() - 1);
    let mut best = 0.025;
    let mut found = None;
    for bay in at - 1..=at.min(h.frames.len() - 2) {
        let a = &h.frames[bay];
        let b = &h.frames[bay + 1];
        if a.section.len() != n || b.section.len() != n {
            continue;
        }
        let u = (p.x - a.station) / (b.station - a.station);
        if !(-1e-6..=1.000001).contains(&u) {
            continue;
        }
        for k in 0..n {
            let row = k / (n / 11);
            let key = bay * 11 + row;
            if row == 5 || h.outlines.contains_key(&key) {
                continue;
            }
            let t = match h.sheets.get(&key) {
                Some(&(1, mm)) if mm > 0. => mm * 0.001,
                None if a.material == Material::STEEL && b.material == Material::STEEL => {
                    a.plate_thickness.min(b.plate_thickness)
                }
                _ => continue,
            };
            let v = |side: usize, i: usize| {
                let frame = &h.frames[bay + side];
                let pt = frame.section[i % n];
                Vec3::new(frame.station, pt.x, pt.y)
            };
            let (l, r, s, q) = (v(0, k), v(1, k), v(0, k + 1), v(1, k + 1));
            let diag = l + (q - l) * u;
            for (x, y, z) in [(l, l + (r - l) * u, diag), (q, diag, s + (q - s) * u)] {
                let edge = y - z;
                let proj =
                    z + edge * ((p - z).dot(&edge) / edge.norm_squared().max(1e-16)).clamp(0., 1.);
                let d = (p - proj).norm();
                if d >= best {
                    continue;
                }
                let tri = if x == l {
                    (q - r).cross(&(r - l))
                } else {
                    (s - l).cross(&(q - s))
                };
                let Some(out) = tri.try_normalize(1e-10) else {
                    continue;
                };
                if out.dot(&normal) > 0.25 && t > 0. {
                    best = d;
                    found = Some((out, t));
                }
            }
        }
    }
    found
}

pub(super) fn stations(h: &Hull) -> Vec<f64> {
    h.rib_stations()
        .ok()
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| h.stations())
}

impl ShellDamage {
    pub fn displacement(&self, p: Vec3) -> Vec3 {
        self.dents.iter().fold(Vec3::zeros(), |v, d| {
            v - d.outward * (d.depth * d.weight(p))
        })
    }

    /// Сначала вычитается работа среза крепежа. При широком ударе в пробой
    /// передаём только остаток после упругого хода и пластической работы.
    pub(super) fn absorb(
        &mut self,
        h: &Hull,
        e: &mut ImpactEvent,
        m: &mut ImpactMaterials,
        base: f64,
        liquid: Option<(&FloodingNetwork, f64)>,
    ) -> bool {
        let energy = e.normal_energy();
        if energy <= 0. || !energy.is_finite() {
            return false;
        }
        let broad = matches!(e.shape, ImpactShape::Ice);
        if !broad && self.dents.is_empty() && self.pending.is_empty() {
            return false;
        }
        let p = e.position;
        let Some((normal, t)) = steel(h, p, e.normal) else {
            return false;
        };
        let radius = (h.breadth() * 0.25).clamp(0.18, 1.);
        let mut d = Dent {
            center: p,
            outward: normal,
            radius,
            depth: 0.,
            rib_depth: 0.,
        };
        let mut carried = 0.;
        for old in self.dents.iter().chain(
            self.pending
                .iter()
                .filter(|(at, _)| *at <= e.timestamp_s)
                .map(|(_, x)| x),
        ) {
            let k = old.weight(p) * normal.dot(&old.outward).max(0.);
            carried += old.depth * k;
        }
        let limit = 0.18 * radius;
        let prior = carried.min(limit);
        if !broad && prior == 0. {
            return false;
        }
        let strap = (m.hull_thickness_m - base).max(0.);
        let intact = 1. - 0.45 * prior / limit;
        m.hull_thickness_m = t * intact + strap;
        if !broad || prior >= limit {
            return true;
        }
        let sigma = Material::STEEL.yield_strength;
        let thick = t + strap;
        let mut ribs = 0.;
        let mut peak = 0.0_f64;
        for x in stations(h) {
            let foot = Vec3::new(x, p.y, p.z);
            if self.missing(foot) {
                continue;
            }
            let w = d.weight(foot);
            ribs += w;
            peak = peak.max(w);
        }
        // Кольцевой пластический шарнир и поперечные балки квадратного
        // профиля 40 мм с центральной нагрузкой, пролёт 2R.
        let zp = 0.04_f64.powi(3) / 4.;
        let force = sigma * (PI * thick * thick / 2. + 2. * zp * ribs / radius) * intact;
        let membrane = PI * sigma * thick * 0.25 * intact;
        let elastic =
            (sigma / Material::STEEL.young * radius * radius / (2. * thick)).min(0.1 * radius);
        let work = (energy - 0.5 * force * elastic).max(0.);
        let linear = force + 2. * membrane * prior;
        let capacity = (limit - prior) * (linear + membrane * (limit - prior));
        let used = work.min(capacity);
        let mut resistance = capacity;
        if used > 0. {
            d.depth = 2. * used / (linear + (linear * linear + 4. * membrane * used).sqrt());
            if let Some((net, dt)) = liquid {
                // На верхней границе полагаем, что вся энергия ушла в сталь.
                // Та же квадратура, что у плавучести, даёт ход каждой полосы.
                if net
                    .compartments
                    .iter()
                    .any(|c| c.water > 0. && c.free_volume() < 4. * radius * radius * d.depth)
                {
                    let swept = |dents| {
                        super::dent_volume::Swept::build(
                            h,
                            &Self {
                                dents,
                                ..Self::default()
                            },
                        )
                    };
                    let trial = swept(vec![d]);
                    let queued = swept(
                        self.pending
                            .iter()
                            .filter(|(at, _)| *at <= e.timestamp_s)
                            .map(|(_, d)| *d)
                            .collect(),
                    );
                    let fluid = net.lock_work(trial.strips(), queued.strips(), dt);
                    let cost = fluid(1.);
                    if cost > 0. {
                        resistance += cost;
                        if work < resistance {
                            let (mut lo, mut hi) = (0., 1.);
                            for _ in 0..42 {
                                let f = 0.5 * (lo + hi);
                                let z = f * d.depth;
                                if z * (linear + membrane * z) + fluid(f) <= work {
                                    lo = f;
                                } else {
                                    hi = f;
                                }
                            }
                            d.depth *= lo;
                        }
                    }
                }
            }
            d.rib_depth = peak * d.depth;
            self.pending.push((e.timestamp_s, d));
        }
        e.mass_kg *= (work - resistance).max(0.) / energy;
        true
    }

    pub(super) fn apply(&mut self, t: f64, net: &mut FloodingNetwork) -> bool {
        let mut changed = false;
        self.pending.retain(|(at, d)| {
            if *at > t + 1e-12 {
                return true;
            }
            if let Some(old) = self
                .dents
                .iter_mut()
                .find(|old| (old.center - d.center).norm() < 1e-6)
            {
                old.depth += d.depth;
                old.rib_depth += d.rib_depth;
            } else {
                self.dents.push(*d);
            }
            changed = true;
            false
        });
        if !changed {
            return false;
        }
        for o in &mut net.openings {
            let (Some(xy), Some(seal)) = (o.xy, &mut o.door_seal) else {
                continue;
            };
            if seal.cabin || seal.axis > 1 {
                continue;
            }
            let [l, r, b, u] = seal.frame;
            // Жёсткий перенос всей коробки не клинит дверь. Сравниваем
            // смещения по обеим стойкам и в середине порога и притолоки.
            let mut offsets = [Vec3::zeros(); 8];
            let mut spread = 0.0_f64;
            for (i, (along, z)) in [
                (l, b),
                (r, b),
                (l, u),
                (r, u),
                (l, (b + u) * 0.5),
                (r, (b + u) * 0.5),
                ((l + r) * 0.5, b),
                ((l + r) * 0.5, u),
            ]
            .into_iter()
            .enumerate()
            {
                let mut pt = Vec3::new(xy[0], xy[1], z);
                pt[seal.axis] = along;
                let offset = self.displacement(pt);
                for prev in &offsets[..i] {
                    spread = spread.max((offset - prev).norm());
                }
                offsets[i] = offset;
            }
            let jam = ((spread - 0.003) * 0.25).clamp(0., 0.2);
            if jam > 0. && seal.jam_m == 0. {
                self.jammed += 1;
            }
            seal.jam_m = seal.jam_m.max(jam);
        }
        true
    }

    /// Приведённые пределы станции, каждый шаг от исходного материала.
    pub(super) fn weaken(&self, h: &Hull, beam: &mut [BeamStation]) {
        if self.dents.is_empty() {
            return;
        }
        for (frame, s) in h.frames.iter().zip(beam) {
            let mut loss = 0.0_f64;
            for d in &self.dents {
                let dx = (s.x - d.center.x) / d.radius;
                let w = (1. - dx * dx).max(0.).powi(2);
                loss = loss.max(0.30 * w * d.fraction());
            }
            if loss > 0. {
                s.material.yield_strength = frame.material.yield_strength * (1. - loss);
                s.material.ultimate_strength = frame.material.ultimate_strength * (1. - loss);
            }
        }
    }
    pub(super) fn hash_into(&self, mut mix: impl FnMut(u64)) {
        self.hash_supports(&mut mix);
        if self.touching {
            mix(0x46454e444552);
        }
        for (t, d) in self
            .dents
            .iter()
            .map(|d| (-1., d))
            .chain(self.pending.iter().map(|(t, d)| (*t, d)))
        {
            mix(t.to_bits());
            for v in d.center.iter().chain(d.outward.iter()) {
                mix(v.to_bits());
            }
            mix(d.depth.to_bits());
            mix(d.radius.to_bits());
        }
    }
}

impl ShipWorld {
    /// Попадание на верфи или в рейсе должно прийтись на материал целого
    /// стального листа. Для остальных форм удара действует прежняя модель.
    pub fn can_dent_skin(&self, point: Vec3, normal: Vec3) -> bool {
        self.plastic_skin && steel(&self.hull, point, normal).is_some()
    }

    /// Кранец уже тормозит судно. Используем часть энергии жёсткого навала
    /// только для повреждения борта, один раз до отрыва от причала.
    pub(super) fn quay_crush(&mut self, contact: Option<(Vec3, f64, f64)>) {
        let Some((point, speed, count)) = contact else {
            self.shell_damage.touching = false;
            return;
        };
        if !self.plastic_skin
            || self.shell_damage.touching
            || speed <= 1.5
            || self.hull.lofted_shell != Some(true)
            || self.flooding.is_none()
        {
            return;
        }
        let energy = 0.1 * 0.5 * self.body.mass * (speed * speed - 1.5 * 1.5) / count;
        let x = point.x.clamp(
            self.hull.frames[0].station,
            self.hull.frames[self.hull.frames.len() - 1].station,
        );
        let side = if point.y < 0. { -1. } else { 1. };
        let Some(edge) = self
            .hull
            .contour(x)
            .into_iter()
            .max_by(|a, b| (side * a.x).total_cmp(&(side * b.x)))
        else {
            return;
        };
        let p = Vec3::new(x, edge.x, edge.y);
        let Some((normal, _)) = steel(&self.hull, p, Vec3::new(0., side, 0.)) else {
            return;
        };
        self.shell_damage.touching = true;
        self.queue_impact(ImpactEvent {
            position: p,
            normal,
            velocity_ms: -normal * speed,
            mass_kg: 2. * energy / (speed * speed),
            shape: ImpactShape::Ice,
            timestamp_s: self.clock.time(),
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        flooding::{Compartment, DoorSeal, Opening, OpeningKind, Port},
        geometry::Point2D,
        hydrostatics::{IntegrationRule, MassProperties},
        RHO_SEAWATER,
    };
    fn world() -> ShipWorld {
        let mut h = Hull::barge("Короб", 4., 2., 2., 5);
        h.lofted_shell = Some(true);
        for f in &mut h.frames {
            f.section = [
                (0., 0.),
                (0.5, 0.),
                (1., 0.),
                (1., 0.5),
                (1., 1.),
                (1., 2.),
                (-1., 2.),
                (-1., 1.),
                (-1., 0.5),
                (-1., 0.),
                (-0.5, 0.),
            ]
            .map(|(x, y)| Point2D::new(x, y))
            .to_vec();
        }
        let mut net = FloodingNetwork::new(1.);
        net.spatial = true;
        net.add_compartment(Compartment::new("А", 2., 2., 0., 2.).at_x(-2.));
        net.add_compartment(Compartment::new("Б", 2., 2., 0., 2.).at_x(0.));
        ShipWorld::at_equilibrium(
            h,
            MassProperties::new(8200., 0.4),
            RHO_SEAWATER,
            1. / 120.,
            IntegrationRule::Trapezoid,
        )
        .unwrap()
        .with_flooding(net, ImpactMaterials::default())
        .with_structure(vec![])
        .unwrap()
    }
    fn hit() -> ImpactEvent {
        ImpactEvent {
            position: Vec3::new(0., 1., 1.),
            normal: Vec3::y(),
            velocity_ms: Vec3::new(0., -10., 0.),
            mass_kg: 100.,
            shape: ImpactShape::Ice,
            timestamp_s: 0.,
        }
    }
    #[test]
    fn elastic_hit_and_missing_plate_do_not_bend_the_frame() {
        let mut w = world();
        let tiny = ImpactEvent {
            mass_kg: 0.1,
            ..hit()
        };
        w.queue_impact(tiny).unwrap();
        w.step();
        assert!(w.shell_damage.dents.is_empty());
        assert!(w.flooding.as_ref().unwrap().openings.is_empty());
        let p = Vec3::new(-0.2, 1., 1.4);
        assert!(w.can_dent_skin(p, Vec3::y()));
        assert!(!w.can_dent_skin(p, -Vec3::y()));
        assert!(!w.can_dent_skin(Vec3::new(0., 0., 2.), Vec3::z()));
        w.hull.edit_sheet(1, 4, 1, 0.).unwrap();
        assert!(!w.can_dent_skin(p, Vec3::y()));
    }
    #[test]
    fn repeated_impacts_exhaust_local_work_without_weakening_the_opposite_side() {
        let mut w = world();
        let mut old = w.clone();
        old.plastic_skin = false;
        assert!(old
            .queue_impact(hit())
            .unwrap()
            .breaches
            .iter()
            .any(|b| b.primary));
        let geometry = w.hull.clone();
        assert!(w.queue_impact(hit()).unwrap().breaches.is_empty());
        w.step();
        let d = w.shell_damage.dents[0];
        let limit = w.structure.as_ref().unwrap().beam.stations[2]
            .material
            .yield_strength;
        assert!(limit < 250e6 && d.depth > 0. && d.rib_depth > 0.);
        for _ in 0..10 {
            w.step();
        }
        assert_eq!(
            limit,
            w.structure.as_ref().unwrap().beam.stations[2]
                .material
                .yield_strength
        );
        assert_eq!(w.hull, geometry);
        let mut other = w.clone();
        let mirror = ImpactEvent {
            position: Vec3::new(0., -1., 1.),
            normal: -Vec3::y(),
            velocity_ms: Vec3::y() * 10.,
            ..hit()
        };
        assert!(other.queue_impact(mirror).unwrap().breaches.is_empty());
        other.step();
        assert_eq!(other.shell_damage.dents.len(), 2);
        assert_eq!(other.shell_damage.dents[1].depth, d.depth);
        let mut broke = false;
        for _ in 0..6 {
            let result = w.queue_impact(hit()).unwrap();
            w.step();
            if result.breaches.iter().any(|b| b.primary) {
                broke = true;
                break;
            }
        }
        assert!(broke);
        assert_eq!(w.shell_damage.dents.len(), 1);
        assert!((w.shell_damage.dents[0].depth - 0.09).abs() < 1e-10);
        assert_eq!(
            w.structure.as_ref().unwrap().beam.stations[0]
                .material
                .yield_strength,
            250e6
        );
    }
    #[test]
    fn delayed_hit_jams_only_nearby_door_and_leak_conserves_water() {
        let mut w = world();
        let net = w.flooding.as_mut().unwrap();
        for left in [0., -1.] {
            let mut o = Opening::new(
                "Дверь",
                Port::Compartment(0),
                Port::Compartment(1),
                2.,
                1.,
                OpeningKind::Door,
            )
            .closed();
            o.span = 2.;
            o.xy = Some([0., left + 0.5]);
            o.door_seal = Some(DoorSeal::new(false, 1, [left, left + 1., 0., 2.]));
            net.add_opening(o);
        }
        net.compartments[0].water = 2.;
        w.queue_impact(ImpactEvent {
            timestamp_s: 2. / 120.,
            ..hit()
        })
        .unwrap();
        w.step();
        w.step();
        assert!(w.shell_damage.dents.is_empty());
        assert_eq!(w.flooding.as_ref().unwrap().compartments[1].water, 0.);
        w.step();
        let net = w.flooding.as_ref().unwrap();
        assert_eq!(w.shell_damage.jammed, 1);
        assert!(net.openings[0].door_seal.unwrap().jam_m > 0.);
        assert_eq!(net.openings[1].door_seal.unwrap().jam_m, 0.);
        assert!(net.compartments[1].water > 0.);
        assert!((net.compartments.iter().map(|c| c.water).sum::<f64>() - 2.).abs() < 1e-12);
    }
    #[test]
    fn bent_slit_moves_jet_and_landing_without_moving_water_again() {
        let mut w = world();
        let net = w.flooding.as_mut().unwrap();
        let k = net.breach(0, 0.0004, 1.);
        let o = &mut net.openings[k];
        o.xy = Some([-1., 1.]);
        o.moved = 0.0008;
        o.slit_length = 0.2;
        o.slit_frame = Some(Box::new([Vec3::y(), Vec3::x()]));
        let p = Vec3::new(-1., 1., 1.);
        w.shell_damage.dents.push(Dent {
            center: p,
            outward: Vec3::y(),
            radius: 0.5,
            depth: 0.04,
            rib_depth: 0.04,
        });
        let saved = w.clone();
        let mut jets = vec![];
        w.visible_streams(|_, jet| jets.extend(jet));
        assert_eq!(jets.len(), 1);
        let j = jets[0];
        assert!((j.lip - Vec3::new(-1., 0.96, 1.)).norm() < 1e-10);
        assert!((j.velocity + Vec3::y() * 2.).norm() < 1e-10);
        let fall = (2. / crate::GRAVITY).sqrt();
        assert!((j.landing() - Vec3::new(-1., 0.96 - 2. * fall, 0.)).norm() < 2e-6);
        assert_eq!(j.flow, 0.0008);
        let mesh = w.flood_mesh_vertices().unwrap();
        let lip = mesh.iter().filter(|v| v.uv[0] == 0. && v.uv[1] == 11.25);
        let mut n = 0;
        for v in lip {
            n += 1;
            assert!((v.position.y - j.lip.y).abs() < 1e-10);
        }
        assert!(n > 0);
        assert_eq!(w, saved);
        // Поворот кромки на склоне вмятины меняет направление, но не |Q|/A.
        w.shell_damage.dents[0].center.x -= 0.25;
        jets.clear();
        w.visible_streams(|_, jet| jets.extend(jet));
        assert_eq!(jets.len(), 1);
        assert!((jets[0].lip.y - 0.9775).abs() < 1e-10);
        let inward = Vec3::new(0.12, -1., 0.).normalize();
        assert!((jets[0].velocity - 2. * inward).norm() < 1e-5);
    }

    #[test]
    fn hard_quay_contact_leaves_one_dent_and_does_not_apply_force_twice() {
        let mut w = world();
        assert!(w.set_free_quay(&[[2.35, -3.], [2.35, 3.]]));
        let mut soft = w.clone();
        soft.body.velocity.x = 0.4;
        for _ in 0..6 {
            soft.step();
        }
        assert!(soft.shell_damage.dents.is_empty());
        w.body.velocity.x = 5.;
        let mut old = w.clone();
        old.plastic_skin = false;
        let mut same = w.clone();
        let mut uncoupled = w.clone();
        uncoupled.coupled_skin = false;
        let mut wet = false;
        for _ in 0..8 {
            w.step();
            same.step();
            old.step();
            uncoupled.step();
            assert_eq!(w.state_hash(), same.state_hash());
            // Само смятие не прикладывает второго импульса. Выделяем
            // отдельно первый шаг с уменьшенной силой Архимеда.
            assert_eq!(uncoupled.body.velocity, old.body.velocity);
            if !wet {
                assert_eq!(w.body.velocity.xy(), old.body.velocity.xy());
                wet = w.dent_volume() > 0.;
                if wet {
                    assert!(w.body.velocity.z < old.body.velocity.z);
                } else {
                    assert_eq!(w.body.velocity.z, old.body.velocity.z);
                }
            }
        }
        assert!(wet);
        assert_eq!(w.shell_damage.dents.len(), 1);
        assert!(old.shell_damage.dents.is_empty());
    }
    #[test]
    fn dent_removes_only_wet_volume_and_its_moment_once() {
        for rule in [IntegrationRule::Trapezoid, IntegrationRule::Simpson] {
            let mut w = world();
            w.rule = rule;
            let mut legacy = w.clone();
            legacy.coupled_skin = false;
            let impact = ImpactEvent {
                position: Vec3::new(0., 1., 0.5),
                ..hit()
            };
            for x in [&mut w, &mut legacy] {
                assert!(x.queue_impact(impact).unwrap().breaches.is_empty());
                x.tick_damage(1. / 120.);
                x.tick_structure();
            }
            let d = w.shell_damage.dents[0].depth;
            let expected = PI * 0.25 * d / 3.;
            let wet = w.dent_volume();
            assert!(
                (wet - expected).abs() < expected * 0.002,
                "{wet} / {expected}"
            );
            assert_eq!(legacy.dent_volume(), 0.);
            let (f, torque, h) = w.buoyancy_force_torque();
            let (base, _, original) = legacy.buoyancy_force_torque();
            assert!((original.volume - h.volume - wet).abs() < 1e-10);
            assert!((base.z - f.z - w.rho * crate::GRAVITY * wet).abs() < 1e-8);
            assert!(torque.x < 0. && h.cb.y < 0.);
            let mut twin = w.clone();
            let opposite = ImpactEvent {
                position: Vec3::new(0., -1., 0.5),
                normal: -Vec3::y(),
                velocity_ms: 10. * Vec3::y(),
                ..hit()
            };
            twin.queue_impact(opposite).unwrap();
            twin.tick_damage(1. / 120.);
            assert!((twin.dent_volume() - 2. * wet).abs() < 1e-9);
            assert!(twin.buoyancy_force_torque().1.x.abs() < 1e-7);
            let per: Vec<_> = w
                .structure
                .as_ref()
                .unwrap()
                .beam
                .stations
                .iter()
                .map(|s| s.buoyancy_per_m)
                .collect();
            let buoy = crate::hydrostatics::integrate(&w.hull.stations(), &per, rule).unwrap();
            assert!((buoy - f.z).abs() < 1e-7);
            assert!(w.flooding.as_ref().unwrap().openings.is_empty());
            w.water_level -= 0.5;
            assert!((w.dent_volume() - 0.5 * wet).abs() < 1e-8);
            w.water_level -= 0.5;
            assert_eq!(w.dent_volume(), 0.);
        }
    }

    #[test]
    fn failed_support_spans_two_bays_and_pressure_tears_thin_plate_first() {
        let mut w = world();
        w.hull.edit_sheet(1, 3, 1, 4.).unwrap();
        w.hull.edit_sheet(2, 3, 1, 5.).unwrap();
        let d = Dent {
            center: Vec3::new(0., 1., 0.6),
            outward: Vec3::y(),
            radius: 0.5,
            depth: 0.08,
            rib_depth: 0.08,
        };
        w.shell_damage.dents.push(d);
        let net = w.flooding.as_mut().unwrap();
        w.shell_damage.rebuild_supports(&w.hull, net);
        w.shell_damage.rebuild_supports(&w.hull, net);
        assert_eq!(w.shell_damage.breaks.len(), 1);
        assert_eq!(w.shell_damage.plates.len(), 2);
        let plates = &w.shell_damage.plates;
        assert_eq!(plates[0].span, 2.);
        assert!((plates[0].limit_pa() - 2000.).abs() < 1e-8);
        assert!((plates[1].limit_pa() - 3125.).abs() < 1e-8);
        for _ in 0..120 {
            assert!(!w.shell_damage.load_plates(net, 1. / 120., |_| -0.8));
        }
        assert_eq!(w.shell_damage.plates[0].damage, 0.);
        let mut thick = w.clone();
        thick.shell_damage.plates[0].gauge = 0.010;
        for _ in 0..100 {
            w.tick_damage(1. / 120.);
            thick.tick_damage(1. / 120.);
        }
        assert!(w.shell_damage.plates[0].opening.is_some());
        assert_eq!(w.shell_damage.plates[1].opening, None);
        assert_eq!(thick.shell_damage.plates[0].damage, 0.);
        for _ in 0..200 {
            w.tick_damage(1. / 120.);
        }
        assert!(w.shell_damage.plates[1].opening.is_some());
        let net = w.flooding.as_ref().unwrap();
        assert_eq!(net.openings.len(), 2);
        assert!(net.compartments.iter().all(|c| c.water > 0.));
        assert_eq!(net.openings[0].area, 0.0002);
    }

    fn locked_hit(v: f64, outlet: f64, old: bool) -> ShipWorld {
        let mut w = world();
        w.water_lock = !old;
        let n = w.flooding.as_mut().unwrap();
        n.compartments[0].water = v;
        if outlet > 0. {
            n.add_opening(Opening::new(
                "Сброс",
                Port::Compartment(0),
                Port::Sea,
                outlet,
                0.5,
                OpeningKind::Valve,
            ));
        }
        let mut e = hit();
        e.position.x = -1.;
        assert!(w.queue_impact(e).unwrap().breaches.is_empty());
        w.tick_damage(1. / 120.);
        w
    }

    #[test]
    fn flooded_hold_resists_the_plate_without_changing_the_weight_of_water() {
        let dry = locked_hit(0., 0., false);
        let wet = locked_hit(8., 0., false);
        let old = locked_hit(8., 0., true);
        assert_eq!(dry.shell_damage.dents, old.shell_damage.dents);
        assert_eq!(
            dry.shell_damage.dents,
            locked_hit(7., 0., false).shell_damage.dents
        );
        assert!(wet.shell_damage.dents[0].depth < dry.shell_damage.dents[0].depth);
        let n = wet.flooding.unwrap();
        assert_eq!(n.total_water(), 8.);
        assert_eq!(n.lock_pa(1), 0.);
        let swept = std::f64::consts::PI * 0.25 * wet.shell_damage.dents[0].depth / 3.;
        assert!((n.lock_pa(0) - 2.2e9 * swept / 8.).abs() < 40.);
        assert_eq!(old.flooding.unwrap().lock_report(), (0., 0.));
    }

    #[test]
    fn limited_relief_transfers_real_water_and_releases_the_pressure() {
        let closed = locked_hit(8., 0., false);
        let mut vent = locked_hit(8., 0.002, false);
        let wide = locked_hit(8., 0.1, false);
        let peak = |w: &ShipWorld| w.flooding.as_ref().unwrap().lock_report().1;
        assert!(peak(&closed) > peak(&vent) && peak(&vent) > peak(&wide));
        assert!(closed.shell_damage.dents[0].depth < vent.shell_damage.dents[0].depth);
        assert!(vent.shell_damage.dents[0].depth < wide.shell_damage.dents[0].depth);
        let n = vent.flooding.as_ref().unwrap();
        assert!(n.openings[0].moved > 0.);
        assert!((8. - n.total_water() - n.openings[0].moved / 120.).abs() < 1e-12);
        for _ in 0..160 {
            vent.tick_damage(1. / 120.);
            assert!(vent.flooding.as_ref().unwrap().balance.residual().abs() < 1e-10);
        }
        let n = vent.flooding.unwrap();
        assert_eq!(n.lock_report().0, 0.);
        assert!(n.shell_storage().0 > 0.);
    }

    #[test]
    fn only_live_pins_on_the_loaded_room_share_the_strip_reaction() {
        let mut w = world();
        for key in [15, 37] {
            w.hull.rivets.insert(
                key,
                crate::geometry::Rivets {
                    diameter_mm: 20,
                    pitch_mm: 240,
                    rows: 2,
                    strap_mm: 10,
                    v: 0.5,
                    spots: vec![],
                },
            );
        }
        let mut joints = w.hull.rivet_layout().unwrap();
        for j in &mut joints {
            j.prepare_grips(&w.hull);
        }
        let wet = locked_hit(8., 0., false);
        let n = wet.flooding.as_ref().unwrap();
        let g = joints[0].grips.as_mut().unwrap();
        g.pins[0].cut = true;
        g.remaining -= 1;
        super::super::slits::lock_load(&mut joints, n);
        let j = &joints[0];
        let g = j.grips.as_ref().unwrap();
        let load = n.lock_pa(0) * j.width;
        assert!(load > 0.);
        assert_eq!(g.pins[0].peel_n, 0.);
        assert!((g.pins[g.columns].peel_n - load / g.columns as f64).abs() < 1e-8);
        assert!((g.pins.iter().map(|p| p.peel_n).sum::<f64>() - load).abs() < 1e-8);
        assert!(joints[1]
            .grips
            .as_ref()
            .unwrap()
            .pins
            .iter()
            .all(|p| p.peel_n == 0.));
        let dry = locked_hit(0., 0., false);
        super::super::slits::lock_load(&mut joints, dry.flooding.as_ref().unwrap());
        assert!(joints[0]
            .grips
            .as_ref()
            .unwrap()
            .pins
            .iter()
            .all(|p| p.peel_n == 0.));
    }
}
