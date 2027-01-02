//! Погружённая доля объёма, вытесненного внутрь вмятиной.
//! Поверхность берётся из лофта, без чтения меша Godot.
use super::{ShellDamage, ShipWorld};
use crate::{
    geometry::Hull,
    hydrostatics::{Hydrostatics, IntegrationRule, Vec3, WaterPlane},
    structure::BeamStation,
    GRAVITY,
};

#[derive(Clone, Debug, Default, PartialEq)]
pub(super) struct Swept(Vec<Strip>);

#[derive(Clone, Debug, PartialEq)]
struct Strip {
    bay: usize,
    p: Vec3,
    delta: Vec3,
    volume: f64,
}

#[derive(Default)]
pub(super) struct Loss {
    pub volume: f64,
    pub moment: Vec3,
}

impl Swept {
    pub fn build(h: &Hull, shape: &ShellDamage) -> Self {
        let mut out = Self::default();
        for (i, pair) in h.frames.windows(2).enumerate() {
            if !shape.dents.iter().any(|d| {
                d.center.x + d.radius > pair[0].station && d.center.x - d.radius < pair[1].station
            }) {
                continue;
            }
            let n = pair[0].section.len();
            if n < 3 || n != pair[1].section.len() {
                continue;
            }
            let v = |k: usize, j: usize| {
                let p = pair[k].section[j % n];
                Vec3::new(pair[k].station, p.x, p.y)
            };
            for j in 0..n {
                let (a, b, c, d) = (v(0, j), v(1, j), v(1, j + 1), v(0, j + 1));
                // Ориентация внутрь. Каждую грань обходим один раз, даже
                // когда пересекаются зоны нескольких ударов.
                out.patch(shape, i, [a, b, c], 0);
                out.patch(shape, i, [a, c, d], 0);
            }
        }
        out
    }

    fn patch(&mut self, shape: &ShellDamage, bay: usize, pts: [Vec3; 3], depth: u8) {
        let [a, b, c] = pts;
        let lo = a.inf(&b).inf(&c);
        let hi = a.sup(&b).sup(&c);
        let Some(d) = shape.dents.iter().find(|d| {
            let closest = d.center.sup(&lo).inf(&hi);
            (d.center - closest).norm_squared() < d.radius * d.radius
        }) else {
            return;
        };
        let lengths = [
            (a - b).norm_squared(),
            (b - c).norm_squared(),
            (c - a).norm_squared(),
        ];
        let k = if lengths[0] >= lengths[1].max(lengths[2]) {
            0
        } else if lengths[1] >= lengths[2] {
            1
        } else {
            2
        };
        if depth < 28 && lengths[k] > (0.075 * d.radius).powi(2) {
            let [u, v, w] = [pts[k], pts[(k + 1) % 3], pts[(k + 2) % 3]];
            let m = (u + v) * 0.5;
            self.patch(shape, bay, [u, m, w], depth + 1);
            self.patch(shape, bay, [m, v, w], depth + 1);
            return;
        }
        let p = (a + b + c) / 3.;
        let delta = shape.displacement(p);
        let volume = 0.5 * (b - a).cross(&(c - a)).dot(&delta);
        if volume.abs() > 1e-16 {
            self.0.push(Strip {
                bay,
                p,
                delta,
                volume,
            });
        }
    }

    pub(super) fn strips(&self) -> impl Iterator<Item = (Vec3, Vec3, f64)> + '_ {
        self.0.iter().map(|s| (s.p, s.delta, s.volume))
    }

    fn wet(
        &self,
        h: &Hull,
        plane: WaterPlane,
        eta: &[f64],
        slopes: Option<&[f64]>,
        mut stations: Option<&mut [f64]>,
    ) -> Loss {
        let mut loss = Loss::default();
        for strip in &self.0 {
            let i = strip.bay;
            let x0 = h.frames[i].station;
            let dx = h.frames[i + 1].station - x0;
            let head = |p: Vec3| {
                let level = |k: usize| eta[k] + slopes.map_or(0., |s| s[k] * p.y);
                let u = ((p.x - x0) / dx).clamp(0., 1.);
                plane.offset + (1. - u) * level(i) + u * level(i + 1) - plane.normal.dot(&p)
            };
            let a = head(strip.p);
            let b = head(strip.p + strip.delta);
            if a <= 0. && b <= 0. {
                continue;
            }
            let (fraction, mid) = if a >= 0. && b >= 0. {
                (1., 0.5)
            } else {
                let cut = a / (a - b);
                if a > 0. {
                    (cut, 0.5 * cut)
                } else {
                    (1. - cut, 0.5 * (1. + cut))
                }
            };
            let v = strip.volume * fraction;
            let p = strip.p + strip.delta * mid;
            loss.volume += v;
            loss.moment += p * v;
            if let Some(vol) = stations.as_deref_mut() {
                let u = ((p.x - x0) / dx).clamp(0., 1.);
                vol[i] += v * (1. - u);
                vol[i + 1] += v * u;
            }
        }
        loss
    }
}

impl ShipWorld {
    fn lost(&self, eta: &[f64], slopes: Option<&[f64]>, vol: Option<&mut [f64]>) -> Loss {
        self.shell_damage
            .swept
            .wet(&self.hull, self.plane_now(), eta, slopes, vol)
    }
    /// Потерянная часть погружённого объёма при текущей посадке, м³.
    pub fn dent_volume(&self) -> f64 {
        if self.shell_damage.swept.0.is_empty() {
            return 0.;
        }
        let (eta, slopes) = self.station_surface();
        self.lost(&eta, slopes.as_deref(), None).volume
    }
    pub(super) fn reduce_hydro(
        &self,
        mut h: Hydrostatics,
        eta: &[f64],
        slopes: Option<&[f64]>,
    ) -> Hydrostatics {
        if self.shell_damage.swept.0.is_empty() {
            return h;
        }
        let lost = self.lost(eta, slopes, None);
        if lost.volume == 0. {
            return h;
        }
        let volume = h.volume - lost.volume;
        if volume <= 1e-12 {
            return Hydrostatics::default();
        }
        h.cb = (h.cb * h.volume - lost.moment) / volume;
        h.volume = volume;
        h.kb = h.cb.z;
        // Контур самой ватерлинии пока проектный.
        h.bm_t = h.i_t / volume;
        h.bm_l = h.i_l / volume;
        h.km_t = h.kb + h.bm_t;
        h.km_l = h.kb + h.bm_l;
        h
    }
    pub(super) fn reduce_beam(&self, beam: &mut [BeamStation]) {
        if self.shell_damage.swept.0.is_empty() || beam.len() < 2 {
            return;
        }
        let n = beam.len();
        let mut per = vec![0.; n];
        let (eta, slopes) = self.station_surface();
        self.lost(&eta, slopes.as_deref(), Some(&mut per));
        let x = |i: usize| self.hull.frames[i].station;
        for (i, s) in beam.iter_mut().enumerate() {
            // Обратные веса того же интегратора, что в продольной балке.
            let weight = match self.rule {
                IntegrationRule::Trapezoid => {
                    (x((i + 1).min(n - 1)) - x(i.saturating_sub(1))) * 0.5
                }
                IntegrationRule::Simpson => {
                    let k = if i == 0 || i == n - 1 {
                        1.
                    } else if i % 2 == 1 {
                        4.
                    } else {
                        2.
                    };
                    k * (x(n - 1) - x(0)) / (3. * (n - 1) as f64)
                }
            };
            s.buoyancy_per_m -= self.rho * GRAVITY * per[i] / weight;
        }
    }
}
