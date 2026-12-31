//! Масса накладок остаётся на корпусе и после потери совместной работы.
use super::{AnalysisReport, BeamModel, BeamStation, StructuralProperties};
use crate::{geometry::Joint, hydrostatics::IntegrationRule, materials::Material, Result};

impl Joint {
    /// Вклад пролёта в соседние станции по половинам грузовых длин.
    pub(crate) fn stiffen(&self, stations: &mut [BeamStation]) {
        if self.failed_at.is_some() || self.net_area == 0. {
            return;
        }
        let i = self.key / 11;
        let length = stations[i + 1].x - stations[i].x;
        for side in 0..2 {
            let k = i + side;
            let share = length
                / (stations[(k + 1).min(stations.len() - 1)].x - stations[k.saturating_sub(1)].x);
            let area = self.net_area * share * Material::STEEL.young / stations[k].material.young;
            // Тонкая полоса. Собственной инерцией в плоскости листа пренебрегаем.
            stations[k]
                .structural
                .include(self.ends[side], area, 0., 0., 0.);
        }
    }

    /// Усилие передачи вдоль накладки по более нагруженному концу.
    pub fn demand(&self, beam: &BeamModel, report: &AnalysisReport) -> (usize, f64) {
        let mut worst = (0, 0.);
        for side in 0..2 {
            let k = self.key / 11 + side;
            let s = &beam.stations[k];
            let props = s.structural;
            let z = self.ends[side][2];
            let stress = if z > props.centroid.y {
                report.sigma_deck[k] * (z - props.centroid.y)
                    / (props.y_max - props.centroid.y).max(1e-12)
            } else {
                report.sigma_keel[k] * (props.centroid.y - z)
                    / (props.centroid.y - props.y_min).max(1e-12)
            };
            let force = stress.abs() * self.net_area * Material::STEEL.young / s.material.young;
            if force > worst.1 {
                worst = (side, force);
            }
        }
        worst
    }
}

impl BeamModel {
    /// Все перегруженные соединения одного прохода отказывают одновременно.
    /// Пересчёт не создаёт дополнительных шагов движения судна или воды.
    pub(crate) fn analyze_joints(
        &mut self,
        rule: IntegrationRule,
        bare: &[StructuralProperties],
        joints: &mut [Joint],
        time: f64,
        holes: &mut Vec<([f64; 3], f64)>,
    ) -> Result<AnalysisReport> {
        if joints.is_empty() {
            return self.analyze(rule);
        }
        loop {
            for (s, base) in self.stations.iter_mut().zip(bare) {
                s.structural = *base;
            }
            for j in joints.iter() {
                j.stiffen(&mut self.stations);
            }
            let report = self.analyze(rule)?;
            let mut lost = false;
            for j in joints.iter_mut().filter(|j| j.failed_at.is_none()) {
                let (side, force) = j.demand(self, &report);
                j.force_n = force;
                if j.impact_at.is_some_and(|t| t <= time + 1e-12) {
                    j.failed_at = Some(time);
                    lost = true;
                } else if force >= j.limit_n {
                    j.failed_at = Some(time);
                    lost = true;
                    // Первый вырванный крепёж на перегруженном конце.
                    // Разрыв самой накладки по нетто-сечению не пробивает борт.
                    if j.limit_n < j.net_area * Material::STEEL.ultimate_strength {
                        let p = j.pins[if side == 0 { 0 } else { j.regular - 1 }][0];
                        holes.push((p, std::f64::consts::PI * j.diameter * j.diameter / 4.));
                    }
                }
            }
            if !lost {
                return Ok(report);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        flooding::{Compartment, FloodingNetwork, ImpactEvent, ImpactMaterials, ImpactShape},
        geometry::{Hull, Point2D, Rivets},
        hydrostatics::{MassProperties, SeaSurface, Vec3, WaterPlane},
        simulation::ShipWorld,
        RHO_SEAWATER,
    };
    const RULE: IntegrationRule = IntegrationRule::Trapezoid;
    const KEY: usize = 15;
    fn hull() -> Hull {
        let mut h = Hull::barge("Клёпка", 4., 2., 2., 5);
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
        h.rivets.insert(
            KEY,
            Rivets {
                diameter_mm: 20,
                pitch_mm: 240,
                rows: 1,
                strap_mm: 10,
                v: 0.5,
                spots: vec![],
            },
        );
        h.validate().unwrap();
        h
    }

    #[test]
    fn layout_follows_station_and_preserves_a_single_pin() {
        let mut h = hull();
        let spot = h.rivets.get_mut(&KEY).unwrap();
        spot.rows = 0;
        spot.strap_mm = 0;
        spot.spots.push([0.3, 0.65]);
        let pin = |h: &Hull| h.rivet_layout().unwrap()[0].pins[0];
        let first = pin(&h);
        assert_eq!(first, [[-0.7, 1., 1.65], [0., 1., 0.]]);
        h.refine_lofted_sections().unwrap();
        assert_eq!(first, pin(&h));
        h.insert_station(-1.5).unwrap();
        assert_eq!(first, pin(&h));
        assert!(h.insert_station(-0.5).is_err());
        assert_eq!(Hull::from_json(&h.to_json().unwrap()).unwrap(), h);
        h.edit_sheet(2, 4, 1, 0.).unwrap();
        assert!(h.rivets.is_empty());
    }
    #[test]
    fn extra_heads_only_rise_over_the_actual_strap() {
        let mut h = hull();
        h.rivets.get_mut(&KEY).unwrap().spots = vec![[0.25, 0.5], [0.25, 0.2]];
        let j = &h.rivet_layout().unwrap()[0];
        assert_eq!(j.through_strap, vec![j.regular]);
        h.rivets.get_mut(&KEY).unwrap().spots.push([0.75, 0.54]);
        assert!(h.validate().is_err());
    }

    #[test]
    fn invalid_or_duplicate_rivets_never_grant_capacity() {
        let mut h = hull();
        let r = h.rivets.get_mut(&KEY).unwrap();
        r.spots.push([0.14, 0.5]);
        assert!(h.validate().is_err());
        h.rivets.get_mut(&KEY).unwrap().spots.clear();
        h.rivets.get_mut(&KEY).unwrap().pitch_mm = 10;
        assert!(h.validate().is_err());
        h.edit_sheet(1, 4, 2, 10.).unwrap();
        assert!(h.rivets.is_empty());
        h.rivets.insert(KEY, hull().rivets[&KEY].clone());
        assert!(h.validate().is_err());
    }
    #[test]
    fn overload_returns_bending_to_bare_section_once_without_losing_weight() {
        let mut h = hull();
        h.edit_sheet(1, 4, 1, 3.).unwrap();
        let mut joints = h.rivet_layout().unwrap();
        let beam = |h: &Hull| {
            BeamModel::from_hull(
                h,
                &WaterPlane::upright(1.),
                &SeaSurface::Calm,
                &[],
                RHO_SEAWATER,
                RULE,
            )
            .unwrap()
        };
        let mut loaded = beam(&h);
        h.rivets.clear();
        let bare = beam(&h)
            .stations
            .iter()
            .map(|s| s.structural)
            .collect::<Vec<_>>();
        let mut holes = vec![];
        loaded.stations[2].weight_per_m += 5e6;
        let low = loaded
            .analyze_joints(RULE, &bare, &mut joints, 0., &mut holes)
            .unwrap();
        assert!(joints[0].failed_at.is_none() && low.sigma_deck[2].abs() > 1e6);
        loaded.stations[2].weight_per_m += 35e6;
        let before = loaded.analyze(RULE).unwrap();
        let weight = loaded.total_weight_n(RULE).unwrap();
        let after = loaded
            .analyze_joints(RULE, &bare, &mut joints, 1., &mut holes)
            .unwrap();
        assert!(before.sigma_deck[2].abs() < after.sigma_deck[2].abs());
        assert_eq!(joints[0].failed_at, Some(1.));
        assert_eq!(loaded.stations[2].structural, bare[2]);
        assert_eq!(loaded.total_weight_n(RULE).unwrap(), weight);
        loaded
            .analyze_joints(RULE, &bare, &mut joints, 2., &mut holes)
            .unwrap();
        assert_eq!(holes.len(), 1);
        assert!((holes[0].1 - std::f64::consts::PI * 1e-4).abs() < 1e-14);
    }

    #[test]
    fn local_hit_releases_only_the_loaded_side_and_preserves_replay() {
        let mut h = hull();
        h.rivets.insert(17, h.rivets[&KEY].clone());
        let mut net = FloodingNetwork::new(1.);
        net.spatial = true;
        net.add_compartment(Compartment::new("Трюм", 4., 2., 0., 2.).at_x(-2.));
        let mut world = ShipWorld::at_equilibrium(
            h,
            MassProperties::new(8200., 0.4),
            RHO_SEAWATER,
            1. / 120.,
            RULE,
        )
        .unwrap()
        .with_flooding(net, ImpactMaterials::default())
        .with_structure(vec![])
        .unwrap();
        let hit = ImpactEvent {
            position: Vec3::new(-0.86, 1., 1.5),
            normal: Vec3::new(0., 1., 0.),
            velocity_ms: Vec3::new(0., -10., 0.),
            mass_kg: 2000.,
            shape: ImpactShape::Rock,
            timestamp_s: 0.,
        };
        let primary = |w: &mut ShipWorld, event| {
            w.queue_impact(event)
                .unwrap()
                .breaches
                .into_iter()
                .find(|b| b.primary)
                .unwrap()
        };
        let mut same = world.clone();
        let mut away = world.clone();
        let mut row = world.clone();
        let row_joint = &mut row.structure.as_mut().unwrap().joints[0];
        row_joint.thickness = 0.;
        row_joint.faces.clear();
        let mut weak = row.clone();
        let mut bare = world.clone();
        bare.structure.as_mut().unwrap().joints.clear();
        let unprotected = primary(&mut bare, hit).area_m2;
        let fastened = primary(&mut row, hit).area_m2;
        let soft = ImpactEvent { mass_kg: 1., ..hit };
        assert!(weak.queue_impact(soft).unwrap().breaches.is_empty());
        weak.step();
        assert!(weak.structure.as_ref().unwrap().joints[0]
            .failed_at
            .is_none());
        let q = primary(&mut world, hit);
        assert!(q.area_m2 < fastened && fastened < unprotected);
        assert!(
            q.area_m2
                < primary(
                    &mut away,
                    ImpactEvent {
                        position: Vec3::new(-0.86, 1., 0.4),
                        ..hit
                    }
                )
                .area_m2
        );
        assert_eq!(q.xy, Some([-0.86, 1.]));
        assert_eq!(primary(&mut same, hit), q);
        for w in [&mut world, &mut same] {
            w.step();
            let joints = &w.structure.as_ref().unwrap().joints;
            assert!(joints[0].failed_at.is_some() && joints[1].failed_at.is_none());
            assert_eq!(w.flooding.as_ref().unwrap().openings[0].xy, q.xy);
            let again = primary(w, hit);
            assert_eq!(again.xy, q.xy);
            assert_eq!(again.compartment, q.compartment);
            assert_eq!(again.area_m2, unprotected);
        }
        assert_eq!(world.state_hash(), same.state_hash());
    }
}
