//! Палубный настил — самостоятельный листовой объект, не крышка обшивки.
use super::{Hull, LoftMesh, Point2D};
use crate::{CoreError, Result};
use serde::{Deserialize, Serialize};

const NX: usize = 32;
const NY: usize = 8;
pub(crate) const FLOOD_NX: usize = 6;
pub(crate) const FLOOD_NY: usize = 4;
pub const MAX_DECKS: usize = 8;
pub const MAX_PROFILE_POINTS: usize = 129;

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

/// Декоративный салон на палубе; отделка хранится отдельно от размеров проёма.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PromenadeSaloon {
    pub at: u8,
    pub port_side: bool,
    pub panels: u8,
    pub handle: u8,
    pub color: [u8; 3],
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Deck {
    pub name: String,
    /// Продольные границы от кормы к носу, м.
    pub x: [f64; 2],
    /// Ширина прямого настила с центром на ДП, м; для обводов это база сетки.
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
    /// Незакрываемые вырезы. Номер в списке связывает обвязку с вырезом.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub shafts: Vec<DeckHatch>,
    /// Кромки идут по обоим бортам на заданной высоте.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub follow_hull: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub guardrails: bool,
    /// Деревянная отделка поверх несущего настила.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub planked: bool,
    /// Променад вдоль обеих кромок; пара процентов задаёт остекление от кормы.
    /// При равных границах весь променад открыт. Это не водонепроницаемая обшивка.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub promenade: Option<[u8; 2]>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub saloon: Option<PromenadeSaloon>,
}

impl Deck {
    pub fn openings(&self) -> impl Iterator<Item = &DeckHatch> {
        self.hatch.iter().chain(&self.shafts)
    }

    pub(super) fn opening(&self, slot: usize) -> Option<&DeckHatch> {
        if slot == 0 { self.hatch.as_ref() } else { self.shafts.get(slot-1) }
    }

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

    pub(crate) fn span(&self, hull: Option<&Hull>, x: f64) -> Option<(f64, f64)> {
        let eps = if self.follow_hull { 1e-8 } else { 0. };
        if x < self.x[0] - eps || x > self.x[1] + eps {
            return None;
        }
        if self.follow_hull {
            if let Some(hull) = hull {
                // На высоте верха настила. Тонкий стык перекрывает погрешность
                // аппроксимации линии пересечения между вершинами.
                let (lo, hi) = hull.deck_horizontal_span(x, self.edge_height(x))?;
                let lap = (0.25 * (hi - lo)).min(0.002);
                return Some((lo - lap, hi + lap));
            }
        }
        Some((-0.5 * self.width, 0.5 * self.width))
    }

    fn sample_x(&self, hull: Option<&Hull>, n: usize) -> Vec<f64> {
        let mut xs = self.samples(n);
        if self.follow_hull {
            if let Some(hull) = hull {
                xs.extend(
                    hull.frames
                        .iter()
                        .map(|f| f.station)
                        .filter(|&x| x > self.x[0] && x < self.x[1]),
                );
                xs.sort_by(f64::total_cmp);
                xs.dedup_by(|a, b| (*a - *b).abs() < 1e-8);
            }
        }
        xs
    }

    pub(crate) fn height_with_span(&self, x: f64, y: f64, span: (f64, f64)) -> f64 {
        if !self.follow_hull {
            return self.height(x, y);
        }
        let (lo, hi) = span;
        if hi <= lo {
            return self.edge_height(x);
        }
        let t = (2. * (y - lo) / (hi - lo) - 1.).clamp(-1., 1.);
        self.edge_height(x) + self.camber * (1. - t * t)
    }

    pub fn height_on(&self, hull: &Hull, x: f64, y: f64) -> f64 {
        self.span(Some(hull), x).map_or_else(
            || self.height(x, y),
            |span| self.height_with_span(x, y, span),
        )
    }

    pub fn outline(&self, hull: &Hull) -> Vec<[[f64; 3]; 2]> {
        self.mesh_axes(Some(hull))
            .0
            .into_iter()
            .filter_map(|x| {
                let (lo, hi) = self.span(Some(hull), x)?;
                Some([[x, lo, self.edge_height(x)], [x, hi, self.edge_height(x)]])
            })
            .collect()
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
            .chain(
                self.openings()
                    .flat_map(move |h| if axis == 0 { h.x } else { h.y }),
            )
    }

    fn grid_width(&self) -> f64 {
        // Ширина параметрической сетки для раскладки выреза, не предел обводов.
        if !self.follow_hull { return self.width; }
        self.openings().fold(self.width, |w,h| {
            w.max(2. * h.y[0].abs().max(h.y[1].abs()) + 0.1)
        })
    }

    fn mesh_axes(&self, hull: Option<&Hull>) -> (Vec<f64>, Vec<f64>) {
        let mut xs = self.sample_x(hull, if self.follow_hull { NX * 2 } else { NX });
        let mut ys: Vec<_> = (0..=NY)
            .map(|j| self.grid_width() * (j as f64 / NY as f64 - 0.5))
            .collect();
        for h in self.openings() {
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
        self.hatch_mesh_on(None)
    }

    pub fn hatch_mesh_on(&self, hull: Option<&Hull>) -> Option<LoftMesh> {
        let h = self.hatch.as_ref()?;
        let (mut xs, mut ys) = self.mesh_axes(hull);
        xs.retain(|&v| v >= h.x[0] && v <= h.x[1]);
        ys.retain(|&v| v >= h.y[0] && v <= h.y[1]);
        Some(self.mesh_grid(&xs, &ys, false, hull))
    }

    pub fn mesh(&self) -> LoftMesh {
        self.mesh_on(None)
    }

    pub fn mesh_on(&self, hull: Option<&Hull>) -> LoftMesh {
        let (xs, ys) = self.mesh_axes(hull);
        self.mesh_grid(&xs, &ys, true, hull)
    }

    fn mesh_grid(&self, xs: &[f64], ys: &[f64], cut: bool, hull: Option<&Hull>) -> LoftMesh {
        let stride = ys.len();
        let nx = xs.len() - 1;
        let ny = ys.len() - 1;
        let n = xs.len() * stride;
        let mut vertices = Vec::with_capacity(n * 2);
        let mut indices = Vec::new();
        for bottom in [false, true] {
            for &x in xs {
                let half = self.grid_width() * 0.5;
                let (lo, hi) = self.span(hull, x).unwrap_or((-half, half));
                // Все активные кромки, в том числе у двух шахт на одном X,
                // остаются в корабельных координатах. Тянутся только поля.
                let edges = self.openings().filter(|h| x>=h.x[0] && x<=h.x[1])
                    .map(|h| h.y).reduce(|a,b| [a[0].min(b[0]), a[1].max(b[1])]);
                for &y in ys {
                    let y = if self.follow_hull && hull.is_some() {
                        // Фиксируем границы люка в корабельных осях по всей
                        // длине выреза, а не растягиваем вместе с настилом.
                        if let Some([a,b]) = edges {
                            if y < a {
                                lo + (a - lo) * (y + half) / (a + half)
                            } else if y > b {
                                b + (hi - b) * (y - b) / (half - b)
                            } else {
                                y
                            }
                        } else {
                            lo + (hi - lo) * (y + half) / (2. * half)
                        }
                    } else {
                        y
                    };
                    let z = self.height_with_span(x, y, (lo, hi))
                        - if bottom { self.thickness } else { 0. };
                    vertices.push([x, y, z]);
                }
            }
        }
        let exists = |i: usize, j: usize| {
            i < nx
                && j < ny
                && !(cut
                    && self.openings().any(|h| {
                        h.contains((xs[i] + xs[i + 1]) * 0.5, (ys[j] + ys[j + 1]) * 0.5)
                    }))
        };
        let mut sides = Vec::new();
        // При нулевой ширине последнего ряда сходятся к одной вершине
        // верхней и одной вершине нижней поверхности палубы.
        let tip = nx * stride;
        let pointed = vertices[tip] == vertices[tip + ny];
        let weld = |k: usize| if pointed && k % n >= tip { k - k % stride } else { k };
        let mut triangle = |a, b, c| {
            let [a,b,c] = [a,b,c].map(weld);
            if a != b && b != c && c != a {
                indices.extend([a as u32, b as u32, c as u32]);
            }
        };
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
                if !exists(i, j.wrapping_sub(1)) {
                    sides.push((a, b));
                }
                if !exists(i + 1, j) {
                    sides.push((b, b + 1));
                }
                if !exists(i, j + 1) {
                    sides.push((b + 1, a + 1));
                }
                if !exists(i.wrapping_sub(1), j) {
                    sides.push((a + 1, a));
                }
            }
        }
        for (a, b) in sides {
            triangle(a, a + n, b + n);
            triangle(a, b + n, b);
        }
        LoftMesh {
            vertices,
            indices,
            sources: Vec::new(),
        }
    }

    pub fn load(&self) -> (f64, [f64; 3]) {
        self.load_on(None)
    }

    pub fn load_on(&self, hull: Option<&Hull>) -> (f64, [f64; 3]) {
        // Крышка изготовлена из того же листа, общая масса не зависит
        // от координат выреза, а её малое вращение не меняет центровку.
        let (xs, ys) = if self.follow_hull || !self.shafts.is_empty() {
            self.mesh_axes(hull)
        } else {
            (
                self.samples(NX),
                (0..=NY)
                    .map(|j| self.grid_width() * (j as f64 / NY as f64 - 0.5))
                    .collect(),
            )
        };
        let mesh = self.mesh_grid(&xs, &ys, false, hull);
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
            if !self.shafts.is_empty() {
                let mid=(a+b+c)/3.;
                if self.shafts.iter().any(|h| h.contains(mid.x,mid.y)) {continue;}
            }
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
                || (!d.follow_hull && d.width > self.breadth())
                || !(0. ..=0.6).contains(&d.camber)
                || d.camber > d.width * 0.20
                || !(0.003..=0.08).contains(&d.thickness)
                || d.edge_z.iter().any(|&z| z - d.thickness < floor || z > top)
            {
                return Err(CoreError::Invalid(
                    "проверьте длину, ширину, высоты и наклон палубы",
                ));
            }
            if d.promenade.is_some_and(|[lo, hi]| lo > hi || hi > 100) {
                return Err(CoreError::Invalid(
                    "границы остекления должны идти от кормы к носу, от 0 до 100%",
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
                    du < (if d.straight { 1e-8 } else { 0.01 }) || (p[1][1] - p[0][1]).abs() > 0.7 * du * (d.x[1] - d.x[0])
                })
            {
                return Err(CoreError::Invalid(
                    "проверьте порядок и уклон опорных точек палубы",
                ));
            }
            if let Some(saloon) = &d.saloon {
                let x = d.x[0] + (d.x[1] - d.x[0]) * f64::from(saloon.at) * 0.01;
                if d.promenade.is_none()
                    || !(5..=95).contains(&saloon.at)
                    || saloon.panels > 2
                    || saloon.handle > 2
                    || x - 2.9 < d.x[0]
                    || x + 2.9 > d.x[1]
                {
                    return Err(CoreError::Invalid(
                        "салону нужен променад и по 2,9 м свободной палубы до обоих концов",
                    ));
                }
                let (min_z, max_z) = (0..=12).fold((f64::INFINITY, f64::NEG_INFINITY), |(lo, hi), i| {
                    let z = d.edge_height(x - 2.85 + f64::from(i) * 0.475);
                    (lo.min(z), hi.max(z))
                });
                if max_z - min_z > 0.34 {
                    return Err(CoreError::Invalid("найдите для салона участок палубы с меньшим перепадом высоты"));
                }
                let span = |at| d.span(Some(self),at);
                let mut outer = if saloon.port_side { f64::NEG_INFINITY } else { f64::INFINITY };
                for k in -3..=3 {
                    let at=x+f64::from(k)*0.95;
                    let Some((lo,hi))=span(at).filter(|(lo,hi)| hi-lo>=6.8) else {
                        return Err(CoreError::Invalid("у салона нужна палуба шириной не менее 6,8 м"));
                    };
                    outer = if saloon.port_side { outer.max(lo) } else { outer.min(hi) };
                }
                // Наружная стена салона в 1,70 м от края, внутренняя в 4,65 м.
                let y = if saloon.port_side { [outer+1.70,outer+4.65] } else { [outer-4.65,outer-1.70] };
                if d.openings().any(|h|
                    h.x[0] < x+2.9 && h.x[1] > x-2.9 && h.y[0] < y[1]+0.12 && h.y[1] > y[0]-0.12)
                {
                    return Err(CoreError::Invalid("салон перекрывает грузовой люк; сдвиньте его вдоль палубы"));
                }
            }
            if d.shafts.len()>16 { return Err(CoreError::Invalid("На одном настиле допускается до 16 открытых шахт")); }
            for (i,h) in d.openings().enumerate() {
                if d.openings().take(i).any(|p| p.x[1]+0.049>h.x[0] && h.x[1]+0.049>p.x[0]
                    && p.y[1]+0.049>h.y[0] && h.y[1]+0.049>p.y[0]) {
                    return Err(CoreError::Invalid("Оставьте между проёмами не менее 5 см"));
                }
                let mut usable = h.x.iter().chain(&h.y).all(|v| v.is_finite())
                    && h.x[1] - h.x[0] >= 0.39
                    && h.y[1] - h.y[0] >= 0.39
                    && h.x[0] >= d.x[0] + 0.049
                    && h.x[1] <= d.x[1] - 0.049
                    && (d.follow_hull
                        || (h.y[0] >= -d.width * 0.5 + 0.049 && h.y[1] <= d.width * 0.5 - 0.049));
                if usable && d.follow_hull {
                    usable =
                        h.x.into_iter()
                            .chain(
                                d.sample_x(Some(self), NX * 2)
                                    .into_iter()
                                    .filter(|x| *x > h.x[0] && *x < h.x[1]),
                            )
                            .all(|x| {
                                d.span(Some(self), x).is_some_and(|(lo, hi)| {
                                    h.y[0] >= lo + 0.049 && h.y[1] <= hi - 0.049
                                })
                            });
                }
                if !usable {
                    return Err(CoreError::Invalid(
                        "люк должен целиком помещаться в настиле",
                    ));
                }
                if h.x
                    .into_iter()
                    .chain(
                        d.sample_x(Some(self), NX * 2)
                            .into_iter()
                            .filter(|x| *x > h.x[0] && *x < h.x[1]),
                    )
                    .any(|x| {
                        let (lo, hi) = d
                            .span(Some(self), x)
                            .unwrap_or((-d.width * 0.5, d.width * 0.5));
                        let y = ((lo + hi) * 0.5).clamp(h.y[0], h.y[1]);
                        d.height_with_span(x, y, (lo, hi)) > top - 0.02
                    })
                {
                    return Err(CoreError::Invalid(
                        "над люком нужно оставить место ниже верхней кромки борта",
                    ));
                }
            }
            // Проверяем обе кромки настила против действительных сечений.
            // Верхний настил может немного выгибаться над кромкой борта.
            for x in d.sample_x(Some(self), if d.follow_hull { NX * 2 } else { NX }) {
                if d.follow_hull {
                    let tapered = self.sharp_bow() && x > self.frames[self.frames.len()-2].station;
                    if d.span(Some(self), x)
                        .is_none_or(|(lo, hi)| !tapered && hi - lo < 0.05)
                    {
                        return Err(CoreError::Invalid(
                            "палуба не пересекает борта: измените её высоту или длину",
                        ));
                    }
                    continue;
                }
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
                let upper = a.height_on(self, lo, 0.) > b.height_on(self, lo, 0.);
                // Включаем добавленные пользователем узлы и вершины мешей,
                // даже если они лежат между равномерными отсчётами.
                let samples = [lo, hi]
                    .into_iter()
                    .chain(a.samples(NX))
                    .chain(b.samples(NX));
                for x in samples.filter(|&x| x >= lo && x <= hi) {
                    let Some((a_lo, a_hi)) = a.span(Some(self), x) else {
                        continue;
                    };
                    let Some((b_lo, b_hi)) = b.span(Some(self), x) else {
                        continue;
                    };
                    let (lo, hi) = (a_lo.max(b_lo), a_hi.min(b_hi));
                    if hi <= lo {
                        continue;
                    }
                    for i in 0..=4 {
                        let y = lo + (hi - lo) * i as f64 / 4.;
                        let (u, l) = if upper { (a, b) } else { (b, a) };
                        if u.height_on(self, x, y) - u.thickness <= l.height_on(self, x, y) + 0.01 {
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

    pub(super) fn deck_horizontal_span(&self, x: f64, z: f64) -> Option<(f64, f64)> {
        if self.frames.len() < 2 {
            return None;
        }
        let r = self
            .frames
            .partition_point(|f| f.station < x)
            .clamp(1, self.frames.len() - 1);
        let (a, b) = (&self.frames[r - 1], &self.frames[r]);
        let t = ((x - a.station) / (b.station - a.station)).clamp(0., 1.);
        if (x-b.station).abs() < 1e-8 && r+1 == self.frames.len() && self.sharp_bow() {
            let top = b.section[b.section.len()/11*5].y;
            return (z >= b.section[0].y - 1e-8 && z <= top + 1e-8).then_some((0.,0.));
        }
        let mut lo = f64::INFINITY;
        let mut hi = f64::NEG_INFINITY;
        let mut cross = |a: Point2D, b: Point2D| {
            if (a.y-z).abs() <= 1e-10 {
                lo = lo.min(a.x);
                hi = hi.max(a.x);
            }
            if (a.y < z && b.y >= z) || (b.y < z && a.y >= z) {
                let y = a.x + (b.x - a.x) * (z - a.y) / (b.y - a.y);
                lo = lo.min(y);
                hi = hi.max(y);
            }
        };
        let (a, b) = (a.section.as_slice(), b.section.as_slice());
        if a.len().min(b.len()) < 3 {
            return None;
        }
        let (ar, br);
        let (a, b) = if a.len() == b.len() {
            (a, b)
        } else {
            // В валидном лофте число точек всегда одинаково. Защита
            // для расчёта кромок по ещё не проверенному черновику.
            ar = super::loft::matched_section(a, NX);
            br = super::loft::matched_section(b, NX);
            (ar.as_slice(), br.as_slice())
        };
        let n = a.len();
        for j in 0..n {
            let k = (j + 1) % n;
            let p = a[j].lerp(b[j], t);
            let d = a[j].lerp(b[k], t);
            let q = a[k].lerp(b[k], t);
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
    fn saloon_finish_is_separate_from_geometry_and_cannot_cover_the_hatch() {
        let json = include_str!("../../../../../shipyard-godot/blueprints/cargo_steamer.json");
        let before = Hull::from_json(json).expect("корпус");
        let mut edited = before.clone();
        let original = &before.decks[0];
        let decorated = &mut edited.decks[0];
        decorated.promenade = Some([12, 60]);
        decorated.saloon = Some(PromenadeSaloon {
            at: 24,
            port_side: true,
            panels: 2,
            handle: 2,
            color: [84, 123, 147],
        });
        assert!(edited.check_decks().is_ok());
        let reload = Hull::from_json(&edited.to_json().unwrap()).expect("салон сохранён");
        assert_eq!(reload.decks[0].saloon, edited.decks[0].saloon);
        assert_eq!(original.load_on(Some(&before)), reload.decks[0].load_on(Some(&reload)));
        assert_eq!(original.hatch, reload.decks[0].hatch);
        edited.decks[0].saloon.as_mut().unwrap().at = 71;
        assert!(edited.check_decks().is_err());
        edited.decks[0].saloon.as_mut().unwrap().at = 24;
        edited.decks[0].profile = vec![[0.0, 9.0]];
        assert!(edited.check_decks().is_err());
    }

    #[test]
    fn promenade_roundtrips_without_altering_deck_geometry_or_loading() {
        let json = include_str!("../../../../../shipyard-godot/blueprints/cargo_steamer.json");
        let before = Hull::from_json(json).expect("корпус");
        let existing = &before.decks[0];
        let mut edited = before.clone();
        edited.decks[0].promenade = Some([18, 43]);
        assert!(edited.check_decks().is_ok());
        let reload = Hull::from_json(&edited.to_json().unwrap()).expect("променад сохранён");
        assert_eq!(reload.decks[0].promenade, Some([18, 43]));
        assert_eq!(existing.load_on(Some(&before)), reload.decks[0].load_on(Some(&reload)));
        assert_eq!(existing.outline(&before), reload.decks[0].outline(&reload));
        assert_eq!(existing.hatch, reload.decks[0].hatch);
        edited.decks[0].promenade = Some([80, 20]);
        assert!(edited.check_decks().is_err());
    }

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
            shafts: vec![],
            hatch: None,
            follow_hull: false,
            guardrails: false,
            planked: false,
            promenade: None,
            saloon: None,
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
            shafts: vec![],
            hatch: None,
            follow_hull: false,
            guardrails: false,
            planked: false,
            promenade: None,
            saloon: None,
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
    fn tapered_deck_and_lid_match_edited_frames() {
        let mut h = Hull::barge("Сужающийся корпус", 10., 4., 3., 5);
        h.lofted_shell = Some(true);
        for f in &mut h.frames {
            let taper = 1. - 0.12 * f.station.abs();
            for p in &mut f.section {
                p.x *= taper;
            }
        }
        let d = Deck {
            name: "По бортам".into(),
            x: [-5., 5.],
            width: 4.,
            edge_z: [2.; 3],
            profile: Vec::new(),
            straight: false,
            camber: 0.2,
            thickness: 0.02,
            shafts: vec![],
            hatch: Some(DeckHatch {
                x: [-1., 1.],
                y: [-0.75, 0.5],
            }),
            follow_hull: true,
            guardrails: true,
            planked: true,
            promenade: None,
            saloon: None,
        };
        h.decks.push(d);
        h.check_decks().unwrap();
        let d = &h.decks[0];
        let outline = d.outline(&h);
        assert!((outline[0][1][1] - 0.802).abs() < 1e-8);
        let mid = outline.iter().find(|row| row[1][0].abs() < 1e-8).unwrap();
        assert!((mid[1][1] - 2.002).abs() < 1e-8);
        assert!((mid[1][2] - 2.).abs() < 1e-8);
        let mesh = d.mesh_on(Some(&h));
        let lid = d.hatch_mesh_on(Some(&h)).unwrap();
        assert!(is_watertight(&mesh));
        assert!(is_watertight(&lid));
        for v in lid.vertices.iter().filter(|v| v[1] == -0.75 || v[1] == 0.5) {
            assert!(mesh.vertices.contains(v));
        }
        h.frames[2].section.iter_mut().for_each(|p| p.x *= 0.8);
        let changed = h.decks[0].outline(&h);
        let mid = changed.iter().find(|row| row[1][0].abs() < 1e-8).unwrap();
        assert!((mid[1][1] - 1.602).abs() < 1e-8);
        h.decks[0].hatch.as_mut().unwrap().y[1] = 2.1;
        assert!(h.check_decks().is_err());
    }

    #[test]
    fn preview_width_accepts_unmatched_draft_rings_without_indexing_past_end() {
        let mut h = Hull::barge("Черновик", 10., 4., 3., 2);
        h.frames[0].section.insert(1, Point2D::new(0., 0.));
        let (lo, hi) = h.deck_horizontal_span(0., 1.5).unwrap();
        assert!((lo + 2.).abs() < 1e-8 && (hi - 2.).abs() < 1e-8);
        h.frames.truncate(1);
        assert!(h.deck_horizontal_span(0., 1.5).is_none());
    }

    #[test]
    fn cargo_decks_follow_both_bulwarks() {
        let h = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/cargo_steamer.json"
        ))
        .unwrap();
        for d in &h.decks {
            let outline = d.outline(&h);
            assert!(d.follow_hull && is_watertight(&d.mesh_on(Some(&h))));
            let ends = [outline.first().unwrap(), outline.last().unwrap()];
            let mid = outline
                .iter()
                .min_by(|a, b| a[0][0].abs().total_cmp(&b[0][0].abs()))
                .unwrap();
            let breadth = |side: &[[f64; 3]; 2]| side[1][1] - side[0][1];
            assert!(ends
                .into_iter()
                .all(|edge| breadth(edge) + 0.5 < breadth(mid)));
        }
        assert!(FloodingNetwork::from_design(&h, 0.).is_ok());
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
            shafts: vec![],
            hatch: None,
            follow_hull: false,
            guardrails: false,
            planked: false,
            promenade: None,
            saloon: None,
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
