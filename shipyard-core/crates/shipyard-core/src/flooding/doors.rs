//! Щели в закрытой двери — пересечения прямоугольных полос с расчётным
//! срезом проёма. Разбиение сетки не создаёт лишних косяков.
use super::{FloodingNetwork, Opening};
use crate::GRAVITY;
use serde::{Deserialize, Serialize};

const SILL_GAP: f64 = 0.012;
const FRAME_GAP: f64 = 0.003;
const JAM_PRESSURE_PA: f64 = 25_000.;
const JAM_GAP_M: f64 = 0.015;

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct DoorSeal {
    pub cabin: bool,
    pub axis: usize,
    /// Края полотна: левый, правый, нижний, верхний.
    pub frame: [f64; 4],
    #[serde(default)]
    pub obstruction_m: f64,
    #[serde(default)]
    pub jam_m: f64,
}

impl DoorSeal {
    pub fn new(cabin: bool, axis: usize, frame: [f64; 4]) -> Self {
        Self {
            cabin,
            axis,
            frame,
            obstruction_m: 0.,
            jam_m: 0.,
        }
    }

    pub(super) fn valid(self) -> bool {
        self.axis < 2
            && self.frame.iter().all(|v| v.is_finite())
            && self.frame[0] < self.frame[1]
            && self.frame[2] < self.frame[3]
            && (0. ..=0.2).contains(&self.obstruction_m)
            && (0. ..=0.2).contains(&self.jam_m)
    }

    pub fn gap_m(self) -> f64 {
        self.obstruction_m.max(self.jam_m)
    }
}

impl Opening {
    pub(super) fn has_door_seal(&self) -> bool {
        !self.open && self.door_seal.is_some()
    }

    pub(super) fn door_leaks(&self) -> [Option<Opening>; 4] {
        let none = [None, None, None, None];
        let (Some(seal), Some(xy)) = (self.door_seal, self.xy) else {
            return none;
        };
        if self.span <= 0. || !seal.valid() {
            return none;
        }
        let [left, right, bottom, top] = seal.frame;
        let width = self.area / self.span;
        let x = xy[seal.axis];
        let low = if seal.cabin { SILL_GAP } else { seal.gap_m() };
        let high = if seal.cabin { FRAME_GAP } else { 0. };
        let jamb = if seal.cabin {
            FRAME_GAP.min((right - left) * 0.5)
        } else {
            0.
        };
        let low_end = (bottom + low).min(top);
        let high_start = (top - high).max(low_end);
        [
            [left, right, bottom, low_end],
            [left, right, high_start, top],
            [left, left + jamb, low_end, high_start],
            [right - jamb, right, low_end, high_start],
        ]
        .map(|[a, b, lo, hi]| {
            let a = a.max(x - width * 0.5);
            let b = b.min(x + width * 0.5);
            let lo = lo.max(self.z - self.span * 0.5);
            let hi = hi.min(self.z + self.span * 0.5);
            if b - a <= 1e-10 || hi - lo <= 1e-10 {
                return None;
            }
            let mut leak = self.clone();
            leak.door_seal = None;
            leak.open = true;
            let mut center = xy;
            center[seal.axis] = (a + b) * 0.5;
            leak.xy = Some(center);
            leak.area = (b - a) * (hi - lo);
            leak.z = (hi + lo) * 0.5;
            leak.span = hi - lo;
            Some(leak)
        })
    }
}

impl FloodingNetwork {
    pub(super) fn update_door_strain(&mut self) {
        for k in 0..self.openings.len() {
            let o = &self.openings[k];
            let Some(seal) = o.door_seal else {
                continue;
            };
            if o.open || seal.cabin || seal.jam_m > 0. || self.panel_door(k) {
                continue;
            }
            let point = self.opening_center(o);
            let z = self.sill(o);
            let (a, pa) = self.heads(o.a, z, o.wave, point);
            let (b, pb) = self.heads(o.b, z, o.wave, point);
            let pressure = self.rho * GRAVITY * (a - b + pa - pb).abs();
            if pressure < JAM_PRESSURE_PA {
                continue;
            }
            let id = o.component_id;
            self.history.push((
                self.time,
                format!(
                    "Дверь «{}»: перекос при {:.1} кПа",
                    o.name,
                    pressure * 0.001
                ),
            ));
            for (i, o) in self.openings.iter_mut().enumerate() {
                if i == k || (id.is_some() && o.component_id == id) {
                    if let Some(seal) = &mut o.door_seal {
                        seal.jam_m = JAM_GAP_M;
                    }
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::{Compartment, OpeningKind, Port};

    fn room(cabin: bool) -> FloodingNetwork {
        let mut net = FloodingNetwork::new(0.);
        net.spatial = true;
        net.add_compartment(Compartment::new("А", 2., 2., 0., 4.));
        net.add_compartment(Compartment::new("Б", 2., 2., 0., 4.).at_x(2.));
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
        o.xy = Some([2., 0.]);
        o.door_seal = Some(DoorSeal::new(cabin, 1, [-0.5, 0.5, 0., 2.]));
        net.add_opening(o);
        net
    }

    #[test]
    fn cabin_perimeter_matches_underwater_orifice_and_conserves_water() {
        let mut net = room(true);
        // Полностью затопленная рамка: 1 м × (12 + 3) мм, плюс косяки без углов.
        let area = 0.015 + 2. * 0.003 * 1.985;
        let o = &net.openings[0];
        assert!((o.effective_area() - area).abs() < 1e-14);
        net.compartments[0].water = 12.;
        net.compartments[1].water = 8.;
        let expected = 0.7 * area * (2. * GRAVITY).sqrt();
        assert!((net.opening_flow(o) - expected).abs() < 1e-12);
        net.compartments[0].water = 0.;
        net.compartments[1].water = 0.04;
        let q = net.opening_flow(&net.openings[0]);
        assert!(q < 0.);
        let bands = net.openings[0].door_leaks();
        assert_eq!(net.opening_flow(bands[1].as_ref().unwrap()), 0.);
        assert_eq!(net.opening_flow(bands[2].as_ref().unwrap()), 0.);
        net.step(1. / 120.);
        let mut streams = Vec::new();
        net.visit_streams(|slot, _| streams.push((slot.z,slot.moved)));
        assert_eq!(streams.len(),1);
        assert!(streams[0].0<0.01 && streams[0].1<0.);
        assert_eq!(streams[0].1,net.openings[0].moved);
        net.run(1., 1. / 120.);
        assert!(net.compartments[0].water > 0.);
        assert!((net.total_water() - 0.04).abs() < 1e-12);
    }

    #[test]
    fn obstruction_and_pressure_jam_differ_from_intact_seal() {
        let mut net = room(false);
        net.compartments[0].water = 4.;
        net.step(0.1);
        assert_eq!(net.compartments[1].water, 0.);
        net.openings[0].door_seal.as_mut().unwrap().obstruction_m = 0.08;
        net.step(0.1);
        assert!(net.compartments[1].water > 0.);
        net.openings[0].door_seal.as_mut().unwrap().obstruction_m = 0.;
        net.compartments[0].water = 12.;
        net.step(0.1);
        assert_eq!(net.openings[0].door_seal.unwrap().jam_m, JAM_GAP_M);
        assert_eq!(
            net.history
                .iter()
                .filter(|(_, s)| s.contains("перекос"))
                .count(),
            1
        );
        net.compartments[0].water = 4.;
        net.step(0.1);
        assert!(net.opening_flow(&net.openings[0]) > 0.);
    }
}
