//! Limited gameplay model for bottom panel loading. Not a scantling calculation.
use super::slamming::{Slam, AFT, STATIONS};
use crate::{
    flooding::FloodingNetwork, geometry::Hull, hydrostatics::Vec3, materials::Material, GRAVITY,
};
use serde::Serialize;

const PULSE_S: f64 = 0.08;

#[derive(Debug, Clone, Copy, PartialEq)]
struct Panel {
    area: f64,
    stress_per_pa: f64,
    yield_pa: f64,
    tear_pa: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
pub struct SlamAssessment {
    pub pressure_kpa: f64,
    pub stress_mpa: f64,
    pub utilization: f64,
    pub station_m: f64,
    pub peak_force_kn: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct SlamBreach {
    pub station_m: f64,
    pub time_s: f64,
    pub area_m2: f64,
    pub compartment: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct SlamLoads {
    panels: [Option<Panel>; STATIONS.len()],
    yielded: [bool; STATIONS.len()],
    torn: [bool; STATIONS.len()],
    breach_group: u64,
    pulse_left: f64,
    peak_n: f64,
    point: Vec3,
    pub last: Option<SlamAssessment>,
    pub last_time: f64,
    pub peak_kn: f64,
    pub breach_count: u32,
    pub last_breach: Option<SlamBreach>,
}

impl SlamLoads {
    pub fn new(hull: &Hull) -> Self {
        Self::at_end(hull, false)
    }

    pub fn at_end(hull: &Hull, stern: bool) -> Self {
        let stations = if stern { AFT } else { STATIONS };
        let start = hull.frames[0].station;
        let panels = stations.map(|f| {
            let x = start + f * hull.length();
            let i = hull.frames.partition_point(|p| p.station < x);
            let (a, b) = (&hull.frames[i - 1], &hull.frames[i]);
            let frame = if x - a.station <= b.station - x { a } else { b };
            let span = (b.station - a.station).clamp(0.35, 1.2);
            let area = span * (0.18 * hull.breadth()).clamp(0.35, 2.4);
            let joint = frame.weld_quality.clamp(0.25, 1.0);
            let panel = |t: f64, m: &Material| Panel {
                area,
                // Simply supported unit strip, uniform transverse pressure.
                stress_per_pa: 0.75 * (span / t.max(0.001)).powi(2),
                yield_pa: m.yield_strength * joint,
                tear_pa: m.ultimate_strength * joint,
            };
            let baseline = panel(frame.plate_thickness, &frame.material);
            if hull.lofted_shell != Some(true) {
                return Some(baseline);
            }
            [0, 10]
                .into_iter()
                .filter_map(|row| match hull.sheets.get(&((i - 1) * 11 + row)) {
                    Some(&(_, mm)) if mm <= 0.0 => None,
                    Some(&(mat, mm)) => Material::MVP.get(mat).map(|m| panel(mm * 0.001, m)),
                    None => Some(baseline),
                })
                .min_by(|a, b| {
                    (a.tear_pa / a.stress_per_pa).total_cmp(&(b.tear_pa / b.stress_per_pa))
                })
        });
        Self {
            panels,
            yielded: [false; STATIONS.len()],
            torn: [false; STATIONS.len()],
            breach_group: 0,
            pulse_left: 0.0,
            peak_n: 0.0,
            point: Vec3::zeros(),
            last: None,
            last_time: 0.,
            peak_kn: 0.,
            breach_count: 0,
            last_breach: None,
        }
    }

    /// Доля ширины контрольной полосы, вошедшая в воду к середине
    /// импульса. Пересекаем именно обводы данной станции.
    pub fn contact_fraction(hull: &Hull, point: Vec3, closing: f64) -> f64 {
        let width = (0.18 * hull.breadth()).clamp(0.35, 2.4);
        let z = point.z + (0.5 * PULSE_S * closing).min(0.5 * width);
        hull.deck_horizontal_span(point.x, z)
            .map_or(0., |(left, right)| {
                let lo = left.max(point.y - 0.5 * width);
                let hi = right.min(point.y + 0.5 * width);
                ((hi - lo) / width).clamp(0., 1.)
            })
    }

    pub(super) fn receive(
        &mut self,
        hit: Slam,
        group: u64,
        dry_mass: f64,
        net: Option<&mut FloodingNetwork>,
        shape: Option<&Hull>,
    ) {
        let Some(panel) = self.panels[hit.probe] else {
            return;
        };
        // Three times velocity head is a game pressure coefficient, not a class rule.
        let fraction = shape.map_or(1., |h| {
            Self::contact_fraction(h, hit.point, hit.closing_m_s)
        });
        // Усредняем давление по ширине панели один раз, до расчёта напряжений.
        let pressure_pa = 3000.0 * hit.velocity_head_kpa * fraction;
        let stress = pressure_pa * panel.stress_per_pa;
        let force = (pressure_pa * panel.area).min(0.18 * dry_mass * GRAVITY);
        if force >= self.peak_n * (self.pulse_left / PULSE_S) {
            self.peak_n = force;
            self.pulse_left = PULSE_S;
            self.point = hit.point;
        }
        let utilization = stress / panel.yield_pa;
        self.last_time = hit.time_s;
        self.peak_kn = self.peak_kn.max(force * 0.001);
        self.last = Some(SlamAssessment {
            pressure_kpa: pressure_pa * 0.001,
            stress_mpa: stress * 1.0e-6,
            utilization,
            station_m: hit.station_m,
            peak_force_kn: force * 0.001,
        });
        let Some(net) = net else { return };
        if utilization >= 1.0 && !std::mem::replace(&mut self.yielded[hit.probe], true) {
            net.history.push((
                hit.time_s,
                format!(
                    "Слемминг: перегрузка обшивки при X {:+.2} м (расчётное напряжение {:.0} МПа)",
                    hit.station_m,
                    stress * 1.0e-6
                ),
            ));
        }
        if stress < panel.tear_pa || self.breach_group == group || self.torn[hit.probe] {
            return;
        }
        // Only a cell over this position and adjacent to the keel. Do not send
        // water to the nearest room on another deck or across a bulkhead.
        let Some((cell, compartment)) = net
            .compartments
            .iter()
            .enumerate()
            .filter(|(_, c)| {
                c.x_start <= hit.point.x
                    && hit.point.x <= c.x_end()
                    && (c.y_center - hit.point.y).abs() <= 0.5 * c.breadth + 1e-6
                    && c.base_z <= hit.point.z + 0.05
                    && c.base_z + c.height > hit.point.z
            })
            .min_by(|(_, a), (_, b)| a.base_z.total_cmp(&b.base_z))
        else {
            return;
        };
        let area = (0.025 * panel.area * (stress / panel.tear_pa).clamp(1.0, 4.0)).min(0.4);
        let name = compartment.name.clone();
        let k = net.breach(cell, area, hit.point.z);
        net.openings[k].name = format!("Слемминг · X {:+.2} м", hit.point.x);
        net.openings[k].xy = Some([hit.point.x, hit.point.y]);
        net.history.push((
            hit.time_s,
            format!("Слемминг пробил днище: отсек «{name}», площадь {area:.3} м²"),
        ));
        self.torn[hit.probe] = true;
        self.breach_group = group;
        self.breach_count += 1;
        self.last_breach = Some(SlamBreach {
            station_m: hit.station_m,
            time_s: hit.time_s,
            area_m2: area,
            compartment: name,
        });
    }

    pub(super) fn advance_pulse(&mut self, dt: f64) -> (Vec3, f64) {
        let start = self.pulse_left;
        self.pulse_left = (start - dt).max(0.0);
        // Integrate the triangular envelope exactly over the current tick.
        let average = self.peak_n * (start * start - self.pulse_left * self.pulse_left)
            / (2.0 * PULSE_S * dt);
        (self.point, average)
    }

    pub(super) fn hash_into(&self, mut mix: impl FnMut(u64)) {
        mix(self.breach_count.into());
        mix(self.breach_group);
        mix(self.pulse_left.to_bits());
        mix(self.peak_n.to_bits());
        for v in self.point.iter() {
            mix(v.to_bits());
        }
        for (&y, &t) in self.yielded.iter().zip(&self.torn) {
            mix(u64::from(y) | (u64::from(t) << 1));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::Compartment;

    #[test]
    fn v_bottom_spreads_contact_in_time_and_can_save_the_plate() {
        use crate::geometry::Point2D;
        let flat = Hull::barge("Плоское днище", 20., 6., 3., 11);
        let mut v = flat.clone();
        for f in &mut v.frames {
            f.section = vec![
                Point2D::new(0., 0.),
                Point2D::new(3., 3.),
                Point2D::new(-3., 3.),
            ];
        }
        let hit = Slam {
            time_s: 1.,
            station_m: -2.4,
            closing_m_s: 2.5,
            velocity_head_kpa: 3.2,
            point: Vec3::new(-2.4, 0., 0.),
            probe: 0,
        };
        let mut forces = vec![];
        for (mut hull, leaks) in [(flat, 1), (v, 0)] {
            for frame in &mut hull.frames {
                frame.plate_thickness = 0.003;
            }
            let mut net = FloodingNetwork::new(1.);
            net.add_compartment(Compartment::new("Корма", 10., 6., 0., 1.).at_x(-10.));
            let mut loads = SlamLoads::at_end(&hull, true);
            loads.receive(hit, 1, 100000., Some(&mut net), Some(&hull));
            assert_eq!(net.openings.len(), leaks);
            forces.push(loads.peak_kn);
        }
        // При V 45° и погружении 0.1 м ширина 0.2 м вместо полной 1.08 м.
        assert!((forces[1] / forces[0] - 0.2 / 1.08).abs() < 1e-10);
    }

    #[test]
    fn same_contact_can_leave_thick_plate_intact_or_flood_thin_plate() {
        let mut hull = Hull::barge("test", 20., 6., 3., 9);
        let thick = SlamLoads::new(&hull);
        for f in &mut hull.frames {
            f.plate_thickness = 0.003;
        }
        let thin = SlamLoads::new(&hull);
        assert!(thin.panels[0].unwrap().stress_per_pa > thick.panels[0].unwrap().stress_per_pa);
        for (mut loads, expected) in [(thick, false), (thin, true)] {
            let mut net = FloodingNetwork::new(1.0);
            net.add_compartment(Compartment::new("Днище", 20., 6., 0., 1.).at_x(-10.0));
            let hit = Slam {
                time_s: 2.,
                station_m: 2.4,
                closing_m_s: 2.5,
                velocity_head_kpa: 3.2,
                point: Vec3::new(2.4, 0., 0.),
                probe: 0,
            };
            loads.receive(hit, 1, 50_000., Some(&mut net), None);
            let first = loads.advance_pulse(1.0 / 120.0).1;
            let second = loads.advance_pulse(1.0 / 120.0).1;
            assert!(first > second && second > 0.0);
            assert_eq!(net.openings.len(), usize::from(expected));
            loads.receive(hit, 1, 50_000., Some(&mut net), None);
            let next_probe = Slam { probe: 1, ..hit };
            loads.receive(next_probe, 1, 50_000., Some(&mut net), None);
            assert_eq!(net.openings.len(), usize::from(expected));
            net.step(0.1);
            assert_eq!(net.total_water() > 0.0, expected);
        }
    }
}
