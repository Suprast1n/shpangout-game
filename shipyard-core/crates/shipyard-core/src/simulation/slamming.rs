//! Повторный вход днища в воду и накрытие гребнем кромок борта.
use crate::{geometry::Hull, hydrostatics::Vec3};
use serde::Serialize;

pub(super) const STATIONS: [f64; 5] = [0.62, 0.70, 0.78, 0.86, 0.94];
pub(super) const AFT: [f64; 5] = [0.38, 0.30, 0.22, 0.14, 0.06];
const MERGE_SECONDS: f64 = 0.55;

#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
pub struct Slam {
    pub time_s: f64,
    pub(super) station_m: f64,
    pub closing_m_s: f64,
    pub velocity_head_kpa: f64,
    #[serde(skip)]
    pub(super) point: Vec3,
    #[serde(skip)]
    pub(super) probe: usize,
}

/// Render-only snapshot at contact; it does not participate in the physics hash.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct SlamVisual {
    pub time_s: f64,
    pub point_world: Vec3,
    pub forward_world: Vec3,
    pub half_beam: f64,
    pub closing_m_s: f64,
}

/// Глубина над кромкой — местное превышение гребня, не объём в трюме.
#[derive(Debug, Default, Clone, Copy, PartialEq, Serialize)]
pub struct Exposure {
    pub peak_m: f64,
    pub wet_s: f64,
    pub station_m: f64,
    pub side_m: f64,
    pub time_s: f64,
}

fn edge(hull: &Hull, x: f64, right: bool) -> Vec3 {
    let i = hull.frames.partition_point(|p| p.station < x);
    let (a, b) = (&hull.frames[i - 1], &hull.frames[i]);
    let corner = |frame: &crate::geometry::Frame| {
        let ring = &frame.section;
        let split = ring.len() / 11;
        if hull.lofted_shell.is_some() && split > 0 && ring.len() == 11 * split {
            return ring[if right { 5 } else { 6 } * split];
        }
        let sign = if right { 1. } else { -1. };
        ring.iter()
            .copied()
            .max_by(|a, b| {
                a.y.total_cmp(&b.y)
                    .then_with(|| (sign * a.x).total_cmp(&(sign * b.x)))
            })
            .unwrap_or(ring[0])
    };
    let p = corner(a).lerp(corner(b), (x - a.station) / (b.station - a.station));
    Vec3::new(x, p.x, p.y)
}

#[derive(Debug, Clone, PartialEq)]
pub struct SlamMonitor {
    edges: Option<[[Vec3; 2]; STATIONS.len()]>,
    pub exposure: Exposure,
    probes: [Vec3; STATIONS.len()],
    half_beams: [f64; STATIONS.len()],
    pub visuals: [Option<SlamVisual>; 3],
    previous: [Option<f64>; STATIONS.len()],
    armed: [bool; STATIONS.len()],
    dry_margin: f64,
    min_closing: f64,
    first_contact_s: f64,
    pub count: u64,
    pub latest: Option<Slam>,
    pub strongest: Option<Slam>,
}

impl SlamMonitor {
    pub fn new(hull: &Hull) -> Self {
        Self::at(hull, STATIONS, false)
    }

    pub fn at_end(hull: &Hull, stern: bool) -> Self {
        Self::at(hull, if stern { AFT } else { STATIONS }, true)
    }

    fn at(hull: &Hull, stations: [f64; 5], shaped: bool) -> Self {
        let start = hull.frames[0].station;
        let nodes = stations.map(|f| {
            let x = start + f * hull.length();
            let i = hull.frames.partition_point(|p| p.station < x);
            let (a, b) = (&hull.frames[i - 1], &hull.frames[i]);
            let keel = |p: &crate::geometry::Frame| {
                p.section.iter().map(|v| v.y).fold(f64::INFINITY, f64::min)
            };
            let za = keel(a);
            let t = (x - a.station) / (b.station - a.station);
            let z = za + (keel(b) - za) * t;
            let half = |p: &crate::geometry::Frame| {
                p.section.iter().map(|v| v.x.abs()).fold(0.0, f64::max)
            };
            let beam = half(a) + t * (half(b) - half(a));
            (Vec3::new(x, 0.0, z), beam)
        });
        Self {
            edges: shaped
                .then(|| nodes.map(|(p, _)| [edge(hull, p.x, false), edge(hull, p.x, true)])),
            exposure: Exposure::default(),
            probes: nodes.map(|(p, _)| p),
            half_beams: nodes.map(|(_, half)| half),
            visuals: [None; 3],
            previous: [None; STATIONS.len()],
            armed: [false; STATIONS.len()],
            dry_margin: (0.008 * hull.depth()).clamp(0.025, 0.18),
            min_closing: (0.05 * (9.81 * hull.length()).sqrt()).max(0.65),
            first_contact_s: f64::NEG_INFINITY,
            count: 0,
            latest: None,
            strongest: None,
        }
    }

    pub(super) fn note_visual(&mut self, hit: Slam, point_world: Vec3, forward_world: Vec3) {
        self.visuals.rotate_right(1);
        self.visuals[0] = Some(SlamVisual {
            time_s: hit.time_s,
            point_world,
            forward_world,
            half_beam: self.half_beams[hit.probe],
            closing_m_s: hit.closing_m_s,
        });
    }

    pub fn reset_contact(&mut self) {
        self.previous.fill(None);
        self.armed.fill(false);
    }

    pub fn sample(
        &mut self,
        time: f64,
        dt: f64,
        rho: f64,
        clearance: impl Fn(Vec3) -> f64,
    ) -> Option<Slam> {
        if let Some(edges) = &self.edges {
            let mut wet = false;
            for &p in edges.iter().flatten() {
                let depth = -clearance(p);
                wet |= depth > 0.;
                if depth > self.exposure.peak_m {
                    self.exposure.peak_m = depth;
                    self.exposure.station_m = p.x;
                    self.exposure.side_m = p.y;
                    self.exposure.time_s = time;
                }
            }
            if wet {
                self.exposure.wet_s += dt;
            }
        }
        let mut best: Option<Slam> = None;
        for (i, probe) in self.probes.iter().enumerate() {
            let gap = clearance(*probe);
            let prior = self.previous[i].replace(gap);
            if gap >= self.dry_margin {
                self.armed[i] = true;
            }
            if gap > 0.0 || !std::mem::take(&mut self.armed[i]) {
                continue;
            }
            let Some(old) = prior.filter(|old| *old > 0.0) else {
                continue;
            };
            // Relative vertical speed of the hull and wave, including forward motion.
            let closing = (old - gap) / dt;
            if closing < self.min_closing {
                continue;
            }
            let hit = Slam {
                time_s: time - dt * (-gap) / (old - gap),
                station_m: probe.x,
                closing_m_s: closing,
                velocity_head_kpa: 0.0005 * rho * closing * closing,
                point: *probe,
                probe: i,
            };
            if best.is_none_or(|b| hit.closing_m_s > b.closing_m_s) {
                best = Some(hit);
            }
        }
        let hit = best?;
        if hit.time_s - self.first_contact_s >= MERGE_SECONDS {
            self.first_contact_s = hit.time_s;
            self.count += 1;
            self.latest = Some(hit);
        } else if self.latest.is_none_or(|b| hit.closing_m_s > b.closing_m_s) {
            self.latest = Some(hit);
        }
        if self
            .strongest
            .is_none_or(|b| hit.closing_m_s > b.closing_m_s)
        {
            self.strongest = Some(hit);
        }
        Some(hit)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn both_ends_track_their_own_contacts_and_wet_time() {
        let hull = Hull::barge("Баржа", 20., 6., 3., 11);
        let mut bow = SlamMonitor::at_end(&hull, false);
        let mut stern = SlamMonitor::at_end(&hull, true);
        for m in [&mut bow, &mut stern] {
            m.sample(0., 0.02, 1025., |p| p.z + 0.1);
            // У кормы удар днищем, в носу гребень над правым бортом.
            m.sample(0.02, 0.02, 1025., |p| {
                if p.x < 0. {
                    p.z - 0.1
                } else if p.y > 0. {
                    p.z - 3.5
                } else {
                    p.z + 0.1
                }
            });
        }
        assert_eq!((bow.count, stern.count), (0, 1));
        assert!(stern.latest.unwrap().station_m < 0.);
        assert_eq!(stern.exposure.wet_s, 0.);
        assert_eq!(bow.exposure.wet_s, 0.02);
        assert_eq!(bow.exposure.side_m, 3.);
        assert_eq!(bow.exposure.peak_m, 0.5);
        // Пять станций одной оконечности дают один интервал.
        bow.sample(0.04, 0.02, 1025., |p| p.z - 3.25);
        assert_eq!(bow.exposure.wet_s, 0.04);
        assert_eq!(bow.exposure.peak_m, 0.5);
    }

    #[test]
    fn reentry_not_continuous_contact_or_gentle_wetting() {
        let mut m = SlamMonitor::new(&Hull::barge("test", 20., 6., 3., 9));
        let dt = 0.02;
        for i in 0..500 {
            let _ = m.sample(i as f64 * dt, dt, 1000., |_| -0.5);
        }
        let _ = m.sample(10., dt, 1000., |_| 0.05);
        let _ = m.sample(10.02, dt, 1000., |_| 0.001);
        let _ = m.sample(10.04, dt, 1000., |_| -0.001);
        assert_eq!(m.count, 0);
        let _ = m.sample(11., dt, 1000., |_| 0.2);
        let _ = m.sample(11.02, dt, 1000., |p| if p.x < 4. { -0.02 } else { 0.2 });
        let _ = m.sample(11.04, dt, 1000., |_| -0.04);
        assert_eq!(m.count, 1, "one slam, not one per station");
        assert!(m.latest.unwrap().velocity_head_kpa > 60.);
        m.reset_contact();
        let _ = m.sample(12., dt, 1000., |_| -1.);
        assert_eq!(
            m.count, 1,
            "changing weather does not create fictitious impacts"
        );
    }

    #[test]
    fn repeat_entries_require_emergence_each_wave() {
        let mut m = SlamMonitor::new(&Hull::barge("test", 20., 6., 3., 9));
        let dt = 0.01;
        let wave = crate::wave::WaveField::monochromatic(12.0, std::f64::consts::PI, 0.9, 0.0, 0.0);
        let mut second = m.clone();
        let still_wet = &mut second;
        for i in 1..=1400 {
            let time = f64::from(i) * dt;
            let _ = m.sample(time, dt, 1025., |p| -0.25 - wave.elevation(p.x, p.y, time));
            let _ = still_wet.sample(time, dt, 1025., |p| -1.0 - wave.elevation(p.x, p.y, time));
        }
        assert!(m.count >= 4);
        assert!(m.latest.unwrap().time_s > 9.);
        assert_eq!(still_wet.count, 0, "deeper keel never leaves this wave");
    }
}
