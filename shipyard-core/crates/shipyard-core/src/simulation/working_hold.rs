//! Один рейсовый груз в трюме: масса и инерция остаются в ядре.
use super::ShipWorld;
use crate::geometry::Hull;
use crate::hydrostatics::{buoyancy_per_meter, MassProperties, Vec3};
use crate::structure::{BeamModel, PointLoad};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum HoldKind {
    Steel,
    Coal,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum HoldLayout {
    Balanced,
    Fore,
    Aft,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub enum HoldOrder {
    Load { kind: HoldKind, layout: HoldLayout },
    Stow(HoldLayout),
    Unload { delivered: bool },
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
pub struct HoldZones {
    pub hatch_index: usize,
    pub aft_x: f64,
    pub fore_x: f64,
    pub floor_z: f64,
    pub cargo_z: f64,
}

impl HoldZones {
    /// Люк над нижним настилом с двумя разнесёнными местами укладки.
    pub fn for_hull(hull: &Hull) -> Option<Self> {
        for (hatch_index, deck) in hull.decks.iter().enumerate() {
            let Some(hatch) = &deck.hatch else { continue };
            let x = 0.5 * (hatch.x[0] + hatch.x[1]);
            let hatch_z = deck.edge_height(x);
            for floor in &hull.decks {
                let floor_z = floor.height_on(hull, x, 0.);
                if x < floor.x[0]
                    || x > floor.x[1]
                    || floor.x[1] - floor.x[0] < 30.
                    || !(2.5..=12.0).contains(&(hatch_z - floor_z))
                {
                    continue;
                }
                let length = floor.x[1] - floor.x[0];
                let aft_x = floor.x[0] + 0.24 * length;
                let candidate = floor.x[1] - 0.24 * length;
                // Не перекрываем нижний конец трапа под грузовым люком.
                let fore_x = if (candidate - x).abs() < 11. && floor.x[1] - x >= 15. {
                    floor.x[1] - 6.
                } else {
                    candidate
                };
                if [aft_x, fore_x].into_iter().any(|at| {
                    floor
                        .span(Some(hull), at)
                        .map_or(true, |(lo, hi)| lo > -3. || hi < 3.)
                }) {
                    continue;
                }
                return Some(Self {
                    hatch_index,
                    aft_x,
                    fore_x,
                    floor_z,
                    cargo_z: floor_z + 0.65,
                });
            }
        }
        None
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
pub struct HoldManifest {
    pub kind: HoldKind,
    pub layout: HoldLayout,
    pub kg: f64,
}

impl HoldManifest {
    fn loads(self, zones: HoldZones) -> [(f64, Vec3); 2] {
        let fore = match self.layout {
            HoldLayout::Balanced => 0.5,
            HoldLayout::Fore => 1.,
            HoldLayout::Aft => 0.,
        };
        [
            (
                self.kg * (1. - fore),
                Vec3::new(zones.aft_x, 0., zones.cargo_z),
            ),
            (self.kg * fore, Vec3::new(zones.fore_x, 0., zones.cargo_z)),
        ]
    }
}

#[derive(Debug, Clone, PartialEq)]
struct DryReference {
    mass: MassProperties,
    inertia: Vec3,
    cargo: Vec<PointLoad>,
    dry_weight: Vec<f64>,
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct WorkingHold {
    pub manifest: Option<HoldManifest>,
    pub earnings: u32,
    dry: Option<DryReference>,
}

impl WorkingHold {
    pub(super) fn hash_into(&self, mut add: impl FnMut(u64)) {
        if let Some(m) = self.manifest {
            add(0x686f6c64);
            add(m.kind as u64);
            add(m.layout as u64);
            add(m.kg.to_bits());
        }
        if self.earnings > 0 {
            add(0x63726564);
            add(u64::from(self.earnings));
        }
    }
}

fn parallel(r: Vec3, mass: f64) -> Vec3 {
    (Vec3::repeat(r.norm_squared()) - r.component_mul(&r)) * mass
}

impl ShipWorld {
    /// Команда терминала: положение киля и ориентация не прыгают при смене ЦТ.
    /// Возможность грузовой операции у данного пирса проверяет интерфейс рейса.
    pub fn order_working_hold(&mut self, order: HoldOrder) -> bool {
        use super::StraitStage::{CoalOnboard, SteelOnboard};
        if self.strait.as_ref().is_some_and(|s| matches!(s.stage,CoalOnboard|SteelOnboard)) {
            return false;
        }
        self.apply_hold_order(order)
    }

    pub(super) fn apply_hold_order(&mut self, order: HoldOrder) -> bool {
        if self.debris.is_some()
            || self
                .flooding
                .as_ref()
                .is_some_and(|net| net.total_water() > 0.05)
            || self.structure.is_none()
        {
            return false;
        }
        let Some(zones) = HoldZones::for_hull(&self.hull) else {
            return false;
        };
        let Some(st) = &self.structure else {
            return false;
        };
        let dry = self
            .working_hold
            .dry
            .clone()
            .unwrap_or_else(|| DryReference {
                mass: self.mass,
                inertia: self.body.inertia_body,
                cargo: st.cargo.clone(),
                dry_weight: st.dry_weight_per_m.clone(),
            });
        let (manifest, award) = match (self.working_hold.manifest, order) {
            (None, HoldOrder::Load { kind, layout }) => {
                let max_kg: f64 = match kind {
                    HoldKind::Steel => 320_000.,
                    HoldKind::Coal => 200_000.,
                };
                let kg = max_kg.min((dry.mass.mass * 0.12 / 1000.).floor() * 1000.);
                if kg < 1_000. {
                    return false;
                }
                (Some(HoldManifest { kind, layout, kg }), 0)
            }
            (Some(mut m), HoldOrder::Stow(layout)) if m.layout != layout => {
                m.layout = layout;
                (Some(m), 0)
            }
            (Some(m), HoldOrder::Unload { delivered }) => {
                let rate = match m.kind {
                    HoldKind::Steel => 5.,
                    HoldKind::Coal => 3.,
                };
                (
                    None,
                    if delivered {
                        (m.kg * 0.001 * rate) as u32
                    } else {
                        0
                    },
                )
            }
            _ => return false,
        };
        let Some((mass, inertia, cargo, beam)) = self.prepare_hold(&dry, manifest, zones) else {
            return false;
        };
        // Сохраняем скорость в начале корабельной СК, а не в старом ЦТ.
        let shift = self
            .body
            .orientation
            .transform_vector(&(mass.cg() - self.mass.cg()));
        self.body.position += shift;
        self.body.velocity += self.body.angular_velocity.cross(&shift);
        self.body.mass = mass.mass;
        self.body.inertia_body = inertia;
        self.mass = mass;
        if let Some(st) = self.structure.as_mut() {
            st.cargo = cargo;
            st.dry_weight_per_m = beam.stations.iter().map(|s| s.weight_per_m).collect();
            st.beam = beam;
        }
        self.working_hold.dry = manifest.map(|_| dry);
        self.working_hold.manifest = manifest;
        self.working_hold.earnings = self.working_hold.earnings.saturating_add(award);
        true
    }

    fn prepare_hold(
        &self,
        dry: &DryReference,
        manifest: Option<HoldManifest>,
        zones: HoldZones,
    ) -> Option<(MassProperties, Vec3, Vec<PointLoad>, BeamModel)> {
        let st = self.structure.as_ref()?;
        let sections = self.current_sections().ok()?;
        let mut cargo = dry.cargo.clone();
        let Some(m) = manifest else {
            let mut beam = st.beam.clone();
            for ((station, w), b) in beam
                .stations
                .iter_mut()
                .zip(&dry.dry_weight)
                .zip(buoyancy_per_meter(&sections, self.rho))
            {
                station.weight_per_m = *w;
                station.buoyancy_per_m = b;
            }
            return Some((dry.mass, dry.inertia, cargo, beam));
        };
        let parcels = m.loads(zones);
        let total = dry.mass.mass + m.kg;
        let center = (parcels[0].0 * parcels[0].1
            + parcels[1].0 * parcels[1].1
            + dry.mass.mass * dry.mass.cg())
            / total;
        let mut inertia = dry.inertia + parallel(center - dry.mass.cg(), dry.mass.mass);
        for (kg, p) in parcels {
            if kg > 0. {
                inertia += parallel(p - center, kg);
                cargo.push(PointLoad::from_mass(p.x, kg));
            }
        }
        let mut beam =
            BeamModel::from_sections(&self.hull, &sections, &cargo, self.rho, self.rule).ok()?;
        for (new, old) in beam.stations.iter_mut().zip(&st.beam.stations) {
            new.damage = old.damage;
        }
        Some((
            MassProperties {
                mass: total,
                lcg: center.x,
                tcg: center.y,
                kg: center.z,
            },
            inertia,
            cargo,
            beam,
        ))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hydrostatics::{design_float, IntegrationRule};
    use crate::simulation::{record, replay, Damping, ReplayInput, ScheduledInput};
    use crate::{GRAVITY, RHO_SEAWATER};

    fn freighter() -> ShipWorld {
        let hull = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/cargo_steamer.json"
        ))
        .unwrap();
        let (_, mass) = design_float(&hull).unwrap();
        let rule = IntegrationRule::for_stations(&hull.stations());
        let heave =
            Damping::heave_fraction(mass.mass, RHO_SEAWATER, hull.length() * hull.breadth(), 0.6);
        let mut world = ShipWorld::at_equilibrium(hull, mass, RHO_SEAWATER, 1. / 120., rule)
            .unwrap()
            .with_structure(vec![])
            .unwrap();
        world.damping.linear.z = heave;
        world.damping.angular = Vec3::repeat(world.mass.mass * 55.);
        world
    }

    #[test]
    fn tow_freighter_with_same_steel_in_different_holds() {
        let mut cargo = freighter();
        let mut results = Vec::new();
        for layout in [None, Some(HoldLayout::Balanced), Some(HoldLayout::Fore), Some(HoldLayout::Aft)] {
            if let Some(place) = layout {
                let order = if cargo.working_hold.manifest.is_none() {
                    HoldOrder::Load { kind: HoldKind::Steel, layout: place }
                } else {
                    HoldOrder::Stow(place)
                };
                assert!(cargo.order_working_hold(order));
            }
            // Одна скорость буксировки после установления статической посадки.
            let mut w = ShipWorld::at_equilibrium(
                cargo.hull.clone(), cargo.mass, RHO_SEAWATER, 1./120., cargo.rule,
            ).unwrap();
            w.enable_dynamic_resistance().unwrap();
            // При одновременных крене и дифференте проекция продольной
            // оси на горизонт отклоняется от мировой X. Буксируем по курсу.
            let bow = w.body.orientation.transform_vector(&Vec3::x());
            let course = Vec3::new(bow.x, bow.y, 0.).normalize();
            w.body.velocity = course * 5.;
            let (force, area) = w.resistance_reading().unwrap();
            println!("{layout:?}: T={:.4} м, дифферент={:.4}°, S={area:.3} м², R={force:.2} Н",
                w.draft(), w.attitude().1.to_degrees());
            w.enable_distributed_resistance().unwrap();
            let (_, straight, _) = w.resistance_load(w.last_hydro.volume).unwrap();
            assert!((straight.norm() - force).abs() < 1e-6);
            w.body.velocity = Vec3::z().cross(&course);
            let (_, f, moment) = w.resistance_load(w.last_hydro.volume).unwrap();
            println!("Снос 1 м/с, сила {:.2} Н, кренящий момент {:.2} Н·м, рыскание {:.2} Н·м",
                f.y, moment.x, moment.z);
            assert!(f.y < 0.);
            results.push((w.mass.mass, force, area, moment.z));
        }
        assert_eq!(results[1].0, results[2].0);
        assert_eq!(results[2].0, results[3].0);
        assert!(results[1].2 > results[0].2 && results[1].1 > results[0].1);
        assert!((results[2].1 - results[3].1).abs() > 1.);
        assert!((results[2].3 - results[3].3).abs() > 1.);
    }

    #[test]
    fn cargo_mass_trim_and_inertia_follow_position_without_teleport() {
        let mut w = freighter();
        let empty = w.clone();
        let z = HoldZones::for_hull(&w.hull).unwrap();
        assert!(w.order_working_hold(HoldOrder::Load {
            kind: HoldKind::Steel,
            layout: HoldLayout::Fore
        }));
        let kg = 320_000.0;
        assert_eq!(w.mass.mass, empty.mass.mass + kg);
        let expected = (empty.mass.cg().x * empty.mass.mass + z.fore_x * kg) / w.mass.mass;
        assert!((w.mass.lcg - expected).abs() < 1e-10);
        assert!(w.body.inertia_body.y > empty.body.inertia_body.y);
        assert!((w.origin_world() - empty.origin_world()).norm() < 1e-11);
        let step = w.step();
        assert!(
            (step.force_z - (-kg * GRAVITY)).abs() < 1.0,
            "{}",
            step.force_z
        );
        w.run(24.);
        let (_, fore_trim) = w.attitude();
        assert!(w.draft() > empty.draft() + 0.08 && fore_trim > empty.attitude().1 + 0.001);
        assert!(w.order_working_hold(HoldOrder::Stow(HoldLayout::Aft)));
        w.run(24.);
        assert!(w.attitude().1 < empty.attitude().1 - 0.001);
        assert_eq!(w.working_hold.earnings, 0);
        assert!(w.order_working_hold(HoldOrder::Unload { delivered: true }));
        assert_eq!(w.mass, empty.mass);
        assert_eq!(w.body.inertia_body, empty.body.inertia_body);
        assert_eq!(w.working_hold.earnings, 1600);
        assert!(!w.order_working_hold(HoldOrder::Unload { delivered: true }));
    }

    #[test]
    fn working_hold_replay_credits_once() {
        let order = |tick, o| ScheduledInput {
            tick,
            input: ReplayInput::WorkingHold(o),
        };
        let mut w = freighter();
        let log = record(
            &mut w,
            90,
            &[
                order(
                    4,
                    HoldOrder::Load {
                        kind: HoldKind::Coal,
                        layout: HoldLayout::Balanced,
                    },
                ),
                order(26, HoldOrder::Stow(HoldLayout::Aft)),
                order(61, HoldOrder::Unload { delivered: true }),
            ],
        );
        assert_eq!(w.working_hold.earnings, 600);
        assert!(replay(freighter, &log).ok);
    }
}
