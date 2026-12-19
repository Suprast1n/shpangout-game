//! Палубный настил — самостоятельный листовой объект, не крышка обшивки.
use super::{Hull, LoftMesh, Point2D};
use crate::{CoreError, Result};
use serde::{Deserialize, Serialize};

const NX: usize = 32;
const NY: usize = 8;
pub(crate) const FLOOD_NX: usize = 6;
pub(crate) const FLOOD_NY: usize = 4;
pub const MAX_DECKS: usize = 8;
pub const MAX_PROFILE_POINTS: usize = 17;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DeckHatch {
    /// Границы выреза, метры в корабельных осях.
    pub x: [f64; 2],
    pub y: [f64; 2],
}

impl DeckHatch {
    pub fn contains(&self, x: f64, y: f64) -> bool {
        self.x[0] <= x && x < self.x[1] && self.y[0] <= y && y < self.y[1]
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Deck {
    pub name: String,
    /// Продольные границы от кормы к носу, м.
    pub x: [f64; 2],
    /// Ширина настила с центром на ДП, м.
    pub width: f64,
    /// Высоты кромки борта: корма, середина настила, нос.
    pub edge_z: [f64; 3],
    /// Дополнительные ручки: [доля длины от кормы, высота линии борта].
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub profile: Vec<[f64; 2]>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub straight: bool,
    /// Подъём над кромкой по ДП, м.
    pub camber: f64,
    pub thickness: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub hatch: Option<DeckHatch>,
}

impl Deck {
    pub fn controls(&self) -> impl Iterator<Item = [f64; 2]> + '_ {
        let base = [
            [0., self.edge_z[0]],
            [0.5, self.edge_z[1]],
            [1., self.edge_z[2]],
        ];
        base.into_iter()
            .filter(|_| self.profile.is_empty())
            .chain(self.profile.iter().copied())
    }

    fn slope(points: &[[f64; 2]], i: usize) -> f64 {
        let [u, z] = points[i];
        if i == 0 {
            return (points[1][1] - z) / (points[1][0] - u);
        }
        let h0 = u - points[i - 1][0];
        let d0 = (z - points[i - 1][1]) / h0;
        if i + 1 == points.len() {
            return d0;
        }
        let h1 = points[i + 1][0] - u;
        let d1 = (points[i + 1][1] - z) / h1;
        if d0 * d1 <= 0. {
            return 0.;
        }
        let a = 2. * h1 + h0;
        let b = h1 + 2. * h0;
        (a + b) / (a / d0 + b / d1)
    }

    pub fn edge_height(&self, x: f64) -> f64 {
        let base = [
            [0., self.edge_z[0]],
            [0.5, self.edge_z[1]],
            [1., self.edge_z[2]],
        ];
        let points = if self.profile.is_empty() {
            &base[..]
        } else {
            &self.profile[..]
        };
        let u = ((x - self.x[0]) / (self.x[1] - self.x[0])).clamp(0., 1.);
        let i = points
            .partition_point(|p| p[0] < u)
            .clamp(1, points.len() - 1)
            - 1;
        let ([a, y0], [b, y1]) = (points[i], points[i + 1]);
        let h = b - a;
        let t = (u - a) / h;
        if self.straight {
            return y0 + (y1 - y0) * t;
        }
        // Монотонная интерполяция. На концах используем наклон соседнего
        // участка, а не обнуляем его, как это делал smoothstep.
        let (m0, m1) = (Self::slope(points, i), Self::slope(points, i + 1));
        y0 + t * ((y1 - y0) * (3. - 2. * t) * t + h * (1. - t) * (m0 * (1. - t) - m1 * t))
    }

    pub fn height(&self, x: f64, y: f64) -> f64 {
        let y = (y * 2. / self.width).clamp(-1., 1.);
        self.edge_height(x) + self.camber * (1. - y * y)
    }

    fn samples(&self, n: usize) -> Vec<f64> {
        let mut u: Vec<f64> = (0..=n).map(|i| i as f64 / n as f64).collect();
        u.extend(self.controls().map(|p| p[0]));
        u.sort_by(f64::total_cmp);
        u.dedup_by(|a, b| (*a - *b).abs() < 1e-8);
        u.into_iter()
            .map(|t| self.x[0] + (self.x[1] - self.x[0]) * t)
            .collect()
    }

    pub(crate) fn covers(&self, x: f64, y: f64) -> bool {
        x >= self.x[0] && x <= self.x[1] && y.abs() <= self.width * 0.5
    }

    pub(crate) fn cuts(&self, axis: usize) -> impl Iterator<Item = f64> + '_ {
        let custom = if axis == 0
            && self
                .controls()
                .any(|p| (p[1] - self.edge_z[0]).abs() > 1e-8)
        {
            self.samples(FLOOD_NX)
        } else {
            Vec::new()
        };
        let transverse = if self.camber > 1e-8 { FLOOD_NY } else { 1 };
        let count = if !custom.is_empty() {
            0
        } else if axis == 0 {
            self.x.len()
        } else {
            transverse + 1
        };
        (0..count)
            .map(move |i| {
                if axis == 0 {
                    self.x[i]
                } else {
                    self.width * (i as f64 / transverse as f64 - 0.5)
                }
            })
            .chain(custom)
            .chain(self.hatch.iter().flat_map(move |h| if axis == 0 { h.x } else { h.y }))
    }

    fn mesh_axes(&self) -> (Vec<f64>, Vec<f64>) {
        let mut xs = self.samples(NX);
        let mut ys: Vec<_> = (0..=NY)
            .map(|j| self.width * (j as f64 / NY as f64 - 0.5))
            .collect();
        if let Some(h) = &self.hatch {
            for (points, bounds) in [(&mut xs, h.x), (&mut ys, h.y)] {
                // Отдаём приоритет точной кромке выреза.
                points.retain(|p| bounds.iter().all(|q| (*p - q).abs() > 1e-8));
                points.extend(bounds);
                points.sort_by(f64::total_cmp);
            }
        }
        (xs, ys)
    }

    pub fn hatch_mesh(&self) -> Option<LoftMesh> {
        let h = self.hatch.as_ref()?;
        let (mut xs, mut ys) = self.mesh_axes();
        xs.retain(|&v| v >= h.x[0] && v <= h.x[1]);
        ys.retain(|&v| v >= h.y[0] && v <= h.y[1]);
        Some(self.mesh_grid(&xs, &ys, false))
    }

    pub fn mesh(&self) -> LoftMesh {
        let (xs, ys) = self.mesh_axes();
        self.mesh_grid(&xs, &ys, true)
    }

    fn mesh_grid(&self, xs: &[f64], ys: &[f64], cut: bool) -> LoftMesh {
        let stride = ys.len();
        let nx = xs.len() - 1;
        let ny = ys.len() - 1;
        let n = xs.len() * stride;
        let mut vertices = Vec::with_capacity(n * 2);
        let mut indices = Vec::new();
        for bottom in [false, true] {
            for &x in xs {
                for &y in ys {
                    let z = self.height(x, y) - if bottom { self.thickness } else { 0. };
                    vertices.push([x, y, z]);
                }
            }
        }
        let exists = |i: usize, j: usize| {
            i < nx && j < ny && !(cut && self.hatch.as_ref().is_some_and(|h| {
                h.contains((xs[i] + xs[i + 1]) * 0.5, (ys[j] + ys[j + 1]) * 0.5)
            }))
        };
        let mut sides = Vec::new();
        let mut triangle = |a, b, c| indices.extend([a as u32, b as u32, c as u32]);
        for i in 0..nx {
            for j in 0..ny {
                if !exists(i, j) {
                    continue;
                }
                let a = i * stride + j;
                let b = a + stride;
                triangle(a, b, b + 1);
                triangle(a, b + 1, a + 1);
                triangle(n + a, n + b + 1, n + b);
                triangle(n + a, n + a + 1, n + b + 1);
                if !exists(i, j.wrapping_sub(1)) { sides.push((a, b)); }
                if !exists(i + 1, j) { sides.push((b, b + 1)); }
                if !exists(i, j + 1) { sides.push((b + 1, a + 1)); }
                if !exists(i.wrapping_sub(1), j) { sides.push((a + 1, a)); }
            }
        }
        for (a, b) in sides {
            triangle(a, a + n, b + n);
            triangle(a, b + n, b);
        }
        LoftMesh { vertices, indices, sources: Vec::new() }
    }

    pub fn load(&self) -> (f64, [f64; 3]) {
        // Крышка изготовлена из того же листа, общая масса не зависит
        // от координат выреза, а её малое вращение не меняет центровку.
        let xs = self.samples(NX);
        let ys: Vec<_> = (0..=NY)
            .map(|j| self.width * (j as f64 / NY as f64 - 0.5))
            .collect();
        let mesh = self.mesh_grid(&xs, &ys, false);
        let top_vertices = (mesh.vertices.len() / 2) as u32;
        let mut mass = 0.;
        let mut moment = [0.; 3];
        for t in mesh
            .indices
            .chunks_exact(3)
            .filter(|t| t.iter().all(|&i| i < top_vertices))
        {
            let [a, b, c] = [t[0], t[1], t[2]]
                .map(|i| crate::hydrostatics::Vec3::from(mesh.vertices[i as usize]));
            let m = (b - a).cross(&(c - a)).norm()
                * 0.5
                * self.thickness
                * crate::materials::Material::STEEL.density;
            mass += m;
            let mut center = (a + b + c) / 3.;
            center.z -= self.thickness * 0.5;
            for (p, value) in moment.iter_mut().zip(center.iter()) {
                *p += m * value;
            }
        }
        (mass, moment)
    }
}

impl Hull {
    pub(super) fn check_decks(&self) -> Result<()> {
        if self.decks.is_empty() {
            return Ok(());
        }
        if self.lofted_shell.is_none() || self.decks.len() > MAX_DECKS {
            return Err(CoreError::Invalid(
                "до восьми отдельных палуб на корпусе по шпангоутам",
            ));
        }
        let first = self.frames[0].station;
        let last = self.frames[self.frames.len() - 1].station;
        let top = self.depth();
        let floor = self.min_y();
        for d in &self.decks {
            if d.x
                .iter()
                .chain(&d.edge_z)
                .chain([&d.width, &d.camber, &d.thickness])
                .any(|v| !v.is_finite())
                || d.x[0] < first
                || d.x[1] > last
                || d.x[1] - d.x[0] < 1.
                || d.width < 0.7
                || d.width > self.breadth()
                || !(0. ..=0.6).contains(&d.camber)
                || d.camber > d.width * 0.20
                || !(0.003..=0.08).contains(&d.thickness)
                || d.edge_z.iter().any(|&z| z - d.thickness < floor || z > top)
            {
                return Err(CoreError::Invalid(
                    "проверьте длину, ширину, высоты и наклон палубы",
                ));
            }
            let points: Vec<_> = d.controls().collect();
            if !(3..=MAX_PROFILE_POINTS).contains(&points.len())
                || points[0][0] != 0.
                || points[points.len() - 1][0] != 1.
                || [0., 0.5, 1.]
                    .into_iter()
                    .zip(d.edge_z)
                    .any(|(t, z)| !points.iter().any(|p| p[0] == t && (p[1] - z).abs() < 1e-8))
                || points.iter().any(|p| {
                    !p[0].is_finite()
                        || !p[1].is_finite()
                        || p[1] - d.thickness < floor
                        || p[1] > top
                })
                || points.windows(2).any(|p| {
                    let du = p[1][0] - p[0][0];
                    du < 0.01 || (p[1][1] - p[0][1]).abs() > 0.7 * du * (d.x[1] - d.x[0])
                })
            {
                return Err(CoreError::Invalid(
                    "проверьте порядок и уклон опорных точек палубы",
                ));
            }
            if let Some(h) = &d.hatch {
                let usable = h.x.iter().chain(&h.y).all(|v| v.is_finite())
                    && h.x[1] - h.x[0] >= 0.39 && h.y[1] - h.y[0] >= 0.39
                    && h.x[0] >= d.x[0] + 0.049 && h.x[1] <= d.x[1] - 0.049
                    && h.y[0] >= -d.width * 0.5 + 0.049 && h.y[1] <= d.width * 0.5 - 0.049;
                if !usable {
                    return Err(CoreError::Invalid("люк должен целиком помещаться в настиле"));
                }
                let y = 0_f64.clamp(h.y[0], h.y[1]);
                if h.x.into_iter().chain(d.samples(NX).into_iter().filter(|x| *x > h.x[0] && *x < h.x[1]))
                    .any(|x| d.height(x, y) > top - 0.02)
                {
                    return Err(CoreError::Invalid("над люком нужно оставить место ниже верхней кромки борта"));
                }
            }
            // Проверяем обе кромки настила против действительных сечений.
            // Верхний настил может немного выгибаться над кромкой борта.
            for x in d.samples(NX) {
                let y = d.width * 0.5;
                let z = d.height(x, y);
                let bound = self.deck_horizontal_span(x, z - d.thickness * 0.5);
                if bound.map_or(true, |(a, b)| -y < a - 0.01 || y > b + 0.01) {
                    return Err(CoreError::Invalid(
                        "край палубы выходит за борт: уменьшите ширину или длину",
                    ));
                }
            }
        }
        for (i, a) in self.decks.iter().enumerate() {
            for b in &self.decks[i + 1..] {
                let (lo, hi) = (a.x[0].max(b.x[0]), a.x[1].min(b.x[1]));
                if hi <= lo {
                    continue;
                }
                let y = a.width.min(b.width) * 0.5;
                let upper = a.height(lo, 0.) > b.height(lo, 0.);
                // Включаем добавленные пользователем узлы и вершины мешей,
                // даже если они лежат между равномерными отсчётами.
                let samples = [lo, hi]
                    .into_iter()
                    .chain(a.samples(NX))
                    .chain(b.samples(NX));
                for x in samples.filter(|&x| x >= lo && x <= hi) {
                    for y in [0., y] {
                        let (u, l) = if upper { (a, b) } else { (b, a) };
                        if u.height(x, y) - u.thickness <= l.height(x, y) + 0.01 {
                            return Err(CoreError::Invalid(
                                "настилы пересекаются: разнесите их по высоте",
                            ));
                        }
                    }
                }
            }
        }
        Ok(())
    }

    fn deck_horizontal_span(&self, x: f64, z: f64) -> Option<(f64, f64)> {
        let r = self
            .frames
            .partition_point(|f| f.station < x)
            .clamp(1, self.frames.len() - 1);
        let (a, b) = (&self.frames[r - 1], &self.frames[r]);
        let t = ((x - a.station) / (b.station - a.station)).clamp(0., 1.);
        let mut lo = f64::INFINITY;
        let mut hi = f64::NEG_INFINITY;
        let mut cross = |a: Point2D, b: Point2D| {
            if (a.y < z && b.y >= z) || (b.y < z && a.y >= z) {
                let y = a.x + (b.x - a.x) * (z - a.y) / (b.y - a.y);
                lo = lo.min(y);
                hi = hi.max(y);
            }
        };
        let n = a.section.len();
        for j in 0..n {
            let k = (j + 1) % n;
            let p = a.section[j].lerp(b.section[j], t);
            let d = a.section[j].lerp(b.section[k], t);
            let q = a.section[k].lerp(b.section[k], t);
            cross(p, d);
            cross(d, q);
        }
        (lo < hi).then_some((lo, hi))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{flooding::FloodingNetwork, geometry::is_watertight};

    #[test]
    fn deck_profile_has_independent_sheer_camber_and_mass() {
        let d = Deck {
            name: "Верхняя".into(),
            x: [-5., 5.],
            width: 4.,
            edge_z: [1.2, 1., 1.5],
            profile: Vec::new(),
            straight: false,
            camber: 0.15,
            thickness: 0.02,
            hatch: None,
        };
        assert_eq!(d.height(-5., 2.), 1.2);
        assert_eq!(d.height(5., -2.), 1.5);
        assert_eq!(d.height(0., 0.), 1.15);
        assert_eq!(d.height(0., 1.), 1.1125);
        assert!(is_watertight(&d.mesh()));
        let mut flat = d.clone();
        flat.edge_z = [0.6; 3];
        flat.camber = 0.;
        let (mass, moment) = flat.load();
        assert!((mass - 10. * 4. * 0.02 * 7850.).abs() < 1e-8);
        assert!((moment[2] / mass - 0.59).abs() < 1e-10);
        assert!(d.load().0 > mass);
    }

    #[test]
    fn bow_slope_is_not_flattened_and_straight_segment_survives_an_insert() {
        let mut d = Deck {
            name: "Профиль".into(),
            x: [0., 8.],
            width: 2.,
            edge_z: [1., 1., 1.4],
            profile: Vec::new(),
            straight: false,
            camber: 0.,
            thickness: 0.02,
            hatch: None,
        };
        assert!((d.edge_height(8.) - d.edge_height(7.99)) / 0.01 > 0.095);
        d.straight = true;
        let expected = d.edge_height(7.);
        d.profile = vec![[0., 1.], [0.5, 1.], [0.75, d.edge_height(6.)], [1., 1.4]];
        assert!((d.edge_height(7.) - expected).abs() < 1e-12);
        assert!(((d.edge_height(8.) - d.edge_height(7.9)) / 0.1 - 0.1).abs() < 1e-12);
        d.profile[2][1] += 0.09;
        assert!(d.edge_height(7.) > expected);
        assert!(is_watertight(&d.mesh()));
    }

    #[test]
    fn sloping_floor_keeps_water_on_its_own_side_between_cells() {
        let mut h = Hull::barge("Прямые борта", 10., 4., 3., 5);
        h.lofted_shell = Some(true);
        h.decks.push(Deck {
            name: "Настил".into(),
            x: [-5., 5.],
            width: 4.,
            edge_z: [1.2, 1.0, 1.65],
            profile: Vec::new(),
            straight: false,
            camber: 0.12,
            thickness: 0.02,
            hatch: None,
        });
        let mut n = FloodingNetwork::from_design(&h, 0.).unwrap();
        let lower: Vec<_> = n
            .compartments
            .iter()
            .enumerate()
            .filter(|(_, c)| c.base_z == 0.)
            .map(|(i, _)| i)
            .collect();
        let i = n.compartments.iter().position(|c| c.base_z > 0.9).unwrap();
        assert!(!lower.is_empty());
        n.compartments[i].water = 0.3;
        n.run(1., 1. / 120.);
        for i in lower {
            assert_eq!(n.compartments[i].water, 0.);
        }
        assert!((n.total_water() - 0.3).abs() < 1e-8);
        assert_eq!(
            Hull::from_json(&h.to_json().unwrap()).unwrap().decks,
            h.decks
        );
        let mut overlap = h.decks[0].clone();
        overlap.edge_z = [1.0, 1.2, 1.65];
        h.decks.push(overlap);
        assert!(h.validate().is_err());
    }
}
