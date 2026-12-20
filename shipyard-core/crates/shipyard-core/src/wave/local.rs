//! Локальная линеаризованная свободная поверхность. Давление в метрах водяного
//! столба. Пространственный оператор через БПФ, время — симплектический Эйлер.
use crate::{simulation::ShipWorld, GRAVITY};
use nalgebra::Complex;
use std::f64::consts::TAU;

pub const N: usize = 128;
pub const CELL: f64 = 4.;
const LEN: usize = N * N;
type C = Complex<f64>;

pub fn dispersion(k: f64, depth: f64) -> f64 {
    (GRAVITY * k * (k * depth).tanh()).sqrt()
}

fn fft(a: &mut [C], roots: &[C]) {
    for i in 0..N {
        let j = i.reverse_bits() >> (usize::BITS - N.ilog2());
        if j > i {
            a.swap(i, j);
        }
    }
    let mut m = 1;
    while m < N {
        for chunk in a.chunks_exact_mut(2 * m) {
            for j in 0..m {
                let t = roots[j * (N / (2 * m))] * chunk[j + m];
                chunk[j + m] = chunk[j] - t;
                chunk[j] += t;
            }
        }
        m *= 2;
    }
}

fn transform(a: &mut [C], roots: &[C]) {
    for _ in 0..2 {
        for row in a.chunks_exact_mut(N) {
            fft(row, roots);
        }
        for y in 0..N {
            for x in 0..y {
                a.swap(y * N + x, x * N + y);
            }
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct LocalWater {
    pub origin: [f64; 2],
    height: Vec<f64>,
    previous: Vec<f64>,
    pub blend: f64,
    velocity: Vec<f64>,
    work: Vec<C>,
    roots: Vec<C>,
    pub depth: f64,
    pub original: Option<super::WaveField>,
    pub added_monitor: bool,
    pub fingerprint: u64,
}

impl LocalWater {
    pub fn new(x: f64, y: f64) -> Self {
        Self {
            origin: [x, y].map(|v| CELL * ((v / CELL).round() - N as f64 / 2.)),
            height: vec![0.; LEN],
            previous: vec![0.; LEN],
            blend: 1.,
            velocity: vec![0.; LEN],
            work: vec![C::default(); LEN],
            roots: (0..N / 2)
                .map(|i| C::from_polar(1., -TAU * i as f64 / N as f64))
                .collect(),
            depth: 200.,
            original: None,
            added_monitor: false,
            fingerprint: 0,
        }
    }

    pub fn display(&self, i: usize) -> f64 {
        self.previous[i] + self.blend * (self.height[i] - self.previous[i])
    }

    pub fn sample(&self, x: f64, y: f64) -> f64 {
        let u = (x - self.origin[0]) / CELL;
        let v = (y - self.origin[1]) / CELL;
        let valid = 0.0..(N - 1) as f64;
        if !valid.contains(&u) || !valid.contains(&v) {
            return 0.;
        }
        let i = u as usize + N * v as usize;
        let row = |k: usize| self.display(k) + u.fract() * (self.display(k + 1) - self.display(k));
        row(i) + v.fract() * (row(i + N) - row(i))
    }

    // Перенос на целые ячейки. Никакого вращения за корпусом.
    fn center(&mut self, focus: [f64; 2]) {
        let shift: [isize; 2] = std::array::from_fn(|i| {
            ((focus[i] - self.origin[i]) / CELL).round() as isize - (N / 2) as isize
        });
        if shift.iter().all(|v| v.abs() < 6) {
            return;
        }
        for (o, s) in self.origin.iter_mut().zip(shift) {
            *o += s as f64 * CELL;
        }
        for field in [&mut self.height, &mut self.velocity] {
            let old = field.clone();
            for (i, p) in field.iter_mut().enumerate() {
                let x = (i % N).wrapping_add_signed(shift[0]);
                let y = (i / N).wrapping_add_signed(shift[1]);
                *p = if x < N && y < N { old[y * N + x] } else { 0. };
            }
        }
    }

    // Эквивалентное давление движущегося пятна. Распределяем по длине
    // согласно погружённой площади каждой пары соседних шпангоутов.
    fn source(&mut self, w: &ShipWorld) {
        let o = w.origin_world();
        let rel = w.body.velocity - w.current_at(o);
        let speed = rel.x.hypot(rel.y).min(24.);
        let draft = w.draft().clamp(0., w.hull.depth());
        if speed < 0.02 || draft < 0.01 {
            return;
        }
        let (sin, cos) = w.heading().sin_cos();
        let Ok(sections) = crate::hydrostatics::submerged_sections_with_profile(
            &w.hull,
            &w.plane_now(),
            &vec![0.; w.hull.frames.len()],
        ) else {
            return;
        };
        let beam = w.hull.breadth().max(0.5);
        let head = 0.34 * speed * speed / (2. * GRAVITY) * draft / (draft + 3.);
        for (pair, sec) in w.hull.frames.windows(2).zip(sections.windows(2)) {
            let length = pair[1].station - pair[0].station;
            let count = (length / (0.6 * CELL)).ceil().clamp(1., 256.) as usize;
            for j in 0..count {
                let f = (j as f64 + 0.5) / count as f64;
                let x = pair[0].station + length * f;
                let width =
                    ((sec[0].area() * (1. - f) + sec[1].area() * f) / draft).clamp(0., beam);
                let sigma = (width * 0.43).max(CELL);
                let a = head * width * length / (count as f64 * TAU * CELL * sigma);
                let px = (o.x + x * cos - self.origin[0]) / CELL;
                let py = (o.y + x * sin - self.origin[1]) / CELL;
                let r = (3.5 * sigma / CELL).ceil() as isize;
                for iy in (py as isize - r).max(0)..=(py as isize + r).min(N as isize - 1) {
                    for ix in (px as isize - r).max(0)..=(px as isize + r).min(N as isize - 1) {
                        let (u, v) = (ix as f64 - px, iy as f64 - py);
                        let q = (u * cos + v * sin).powi(2)
                            + ((v * cos - u * sin) * CELL / sigma).powi(2);
                        self.work[iy as usize * N + ix as usize].re += a * (-0.5 * q).exp();
                    }
                }
            }
        }
    }

    pub fn advance(&mut self, ship: &ShipWorld, other: Option<&ShipWorld>, depth: f64, dt: f64) {
        let o = ship.origin_world();
        let focus = other
            .filter(|_| ship.wake_run.is_some())
            .map_or([o.x, o.y], |w| {
                let p = w.origin_world();
                [
                    o.x + ((p.x - o.x) * 0.5).clamp(-112., 112.),
                    o.y + ((p.y - o.y) * 0.5).clamp(-112., 112.),
                ]
            });
        self.center(focus);
        self.previous.copy_from_slice(&self.height);
        self.depth = depth;
        for (z, h) in self.work.iter_mut().zip(&self.height) {
            *z = C::new(*h, 0.);
        }
        self.source(ship);
        if let Some(w) = other {
            self.source(w);
        }
        self.propagate(dt);
    }

    fn propagate(&mut self, dt: f64) {
        transform(&mut self.work, &self.roots);
        let dk = TAU / (N as f64 * CELL);
        for (i, z) in self.work.iter_mut().enumerate() {
            let k = |j: usize| j.min(N - j) as f64 * dk;
            let omega = dispersion(k(i % N).hypot(k(i / N)), self.depth);
            // Сопряжение перед повторным прямым БПФ даёт действительную часть обратного.
            *z = z.conj() * (-omega * omega / LEN as f64);
        }
        transform(&mut self.work, &self.roots);
        let mut hash = 0xcbf29ce484222325_u64
            ^ self.origin[0].to_bits()
            ^ self.origin[1].to_bits().rotate_left(13)
            ^ self.depth.to_bits();
        for (i, accel) in self.work.iter().enumerate() {
            let edge = |x: usize| x.min(N - 1 - x);
            let d = edge(i % N).min(edge(i / N));
            let sponge = (1. - d as f64 / 16.).max(0.);
            let loss = if d == 0 {
                0.
            } else {
                (-dt * (0.035 + 5. * sponge * sponge)).exp()
            };
            let v = (self.velocity[i] + dt * accel.re) * loss;
            let h = (self.height[i] + dt * v) * loss;
            self.height[i] = h;
            self.velocity[i] = v;
            hash = (hash ^ v.to_bits() ^ h.to_bits().rotate_left(17)).wrapping_mul(0x100000001b3);
        }
        self.fingerprint = hash;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn current_and_draft_control_the_source() {
        use crate::{
            geometry::Hull,
            hydrostatics::{IntegrationRule, MassProperties},
            RHO_SEAWATER,
        };
        let mut w = ShipWorld::at_equilibrium(
            Hull::barge("Течение", 20., 6., 3., 11),
            MassProperties::new(RHO_SEAWATER * 120., 1.4),
            RHO_SEAWATER,
            1. / 120.,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        w.enable_hull_resistance().unwrap();
        w.enable_port_trial();
        assert!(w.set_port_current(1., 0.));
        let flow = w.current_at(w.origin_world());
        assert!(flow.x > 0.);
        let peak = |w: &ShipWorld| {
            let mut g = LocalWater::new(0., 0.);
            g.source(w);
            g.work.iter().map(|z| z.re).fold(0., f64::max)
        };
        w.body.velocity = flow;
        assert_eq!(peak(&w), 0.);
        w.body.velocity.x += 2.;
        let first = peak(&w);
        assert!(first > 0.);
        w.body.velocity.x += 2.;
        assert!((peak(&w) / first - 4.).abs() < 1e-10);
        w.body.position.z += 4.;
        assert_eq!(peak(&w), 0.);
    }

    #[test]
    fn travelling_window_and_dispersive_acceleration() {
        let mut g = LocalWater::new(0., 0.);
        for (i, h) in g.height.iter_mut().enumerate() {
            *h = (TAU * 4. * (i % N) as f64 / N as f64).cos();
        }
        let dt = 1. / 15.;
        for (v, h) in g.work.iter_mut().zip(&g.height) {
            v.re = *h;
        }
        g.propagate(dt);
        let expected =
            -GRAVITY * TAU / 128. * (TAU * 200. / 128.).tanh() * dt * (-0.035_f64 * dt).exp();
        assert!((g.velocity[LEN / 2 + N / 2] - expected).abs() < 1e-10);
        let a = g.sample(2., -3.);
        g.center([36., -64.]);
        assert_eq!(a, g.sample(2., -3.));
        assert_eq!(g.sample(4000., 0.), 0.);
    }
}
