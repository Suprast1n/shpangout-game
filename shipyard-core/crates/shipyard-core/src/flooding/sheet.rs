//! Непрерывное восстановление поверхности для осмотра. Соседи делят
//! высоты в углах только через свободную грань. Объём каждой ячейки
//! сохраняется, даже когда фронт волны выходит на сухой пол.
use super::{Compartment, FloodingNetwork, Opening, OpeningKind, Port, Vec3, WaterVertex};

#[derive(Default, Clone, Copy)]
struct Sample {
    sum: f64,
    count: usize,
    dry: bool,
}

#[derive(Default, Clone, Copy)]
pub(crate) struct Sheet {
    corners: [f64; 4],
    shared: [bool; 4],
    inner: f64,
    scale: f64,
}

// Углы в порядке обхода против часовой стрелки, начиная от (xmin,ymin).
const EDGES: [(usize, usize); 4] = [(0, 1), (1, 2), (2, 3), (3, 0)];

pub(super) fn root(parent: &mut [usize], mut i: usize) -> usize {
    while parent[i] != i {
        parent[i] = parent[parent[i]];
        i = parent[i];
    }
    i
}

#[derive(Clone, Copy)]
pub(super) struct Face {
    pub width: f64,
    pub sign: f64,
    pub left: usize,
    pub right: usize,
    pub axis: usize,
}

impl FloodingNetwork {
    // Только смежные грани на одном полу, полностью открытые по ширине.
    // Щели, ступени и проёмы с затопленной притолокой сохраняют перепад.
    pub(super) fn channel(&self, o: &Opening) -> Option<Face> {
        self.channel_at(o, false)
    }

    pub(super) fn channel_at(&self, o: &Opening, profile: bool) -> Option<Face> {
        if !self.spatial
            || self.up.z < 0.5
            || !o.open
            || o.span <= 0.
            || !matches!(o.kind, OpeningKind::Passage | OpeningKind::Door)
        {
            return None;
        }
        let (Port::Compartment(a), Port::Compartment(b)) = (o.a, o.b) else {
            return None;
        };
        let xy = o.xy?;
        let (p, r) = (&self.compartments[a], &self.compartments[b]);
        let close = |x: f64, y: f64| (x - y).abs() < 1e-7;
        let d = r.center() - p.center();
        let k = usize::from(d.y.abs() > d.x.abs());
        let s = [p.length, p.breadth];
        let t = [r.length, r.breadth];
        let width = s[1 - k];
        let sill = if profile { p.base_z.max(r.base_z) } else { p.base_z };
        if (!profile && !close(p.base_z, r.base_z))
            || !close(sill, o.z - o.span * 0.5)
            || !close(d[1 - k], 0.)
            || !close(width, t[1 - k])
            || !close(width, o.effective_area() / o.span)
            || !close(d[k].abs(), (s[k] + t[k]) * 0.5)
            || !close(xy[k], p.center()[k] + d[k].signum() * 0.5 * s[k])
            || !close(xy[1 - k], p.center()[1 - k])
        {
            return None;
        }
        for i in [a, b] {
            let c = &self.compartments[i];
            if c.free_volume() <= 1e-10 {
                return None;
            }
            let n = self.surface_normal(i);
            let mut lintel = self.opening_center(o);
            lintel.z += 0.5 * o.span;
            if self.surface(i).elevation + 0.5 * width * n[1 - k].abs() > n.dot(&lintel) {
                return None;
            }
        }
        let (left, right) = if d[k] > 0. { (a, b) } else { (b, a) };
        Some(Face {
            width,
            sign: d[k].signum(),
            left,
            right,
            axis: k,
        })
    }

    pub(crate) fn sheets(&self) -> Vec<Sheet> {
        if !self.spatial || self.up.z < 0.5 {
            return Vec::new();
        }
        let n = self.compartments.len();
        let mut sheets = vec![Sheet::default(); n];
        let mut parent: Vec<_> = (0..4 * n).collect();
        for f in self.openings.iter().filter_map(|o| self.channel(o)) {
            let (a, b) = if f.axis == 0 { (1, 3) } else { (2, 0) };
            let (l, r) = (f.left, f.right);
            sheets[l].shared[a] = true;
            sheets[r].shared[b] = true;
            for (p, q) in [(EDGES[a].0, EDGES[b].1), (EDGES[a].1, EDGES[b].0)] {
                let x = root(&mut parent, 4 * l + p);
                let y = root(&mut parent, 4 * r + q);
                parent[x] = y;
            }
        }
        let mut samples = vec![Sample::default(); 4 * n];
        for (i, _) in sheets.iter().enumerate().filter(|(_, s)| s.active()) {
            let c = &self.compartments[i];
            let normal = self.surface_normal(i);
            let head = self.surface(i).elevation;
            for (k, v) in floor(c).into_iter().enumerate() {
                let a = &mut samples[root(&mut parent, 4 * i + k)];
                a.sum += ((head - normal.dot(&v)) / normal.z).clamp(0., c.height);
                a.count += 1;
                a.dry |= c.water <= 0.;
            }
        }
        for (i, s) in sheets.iter_mut().enumerate().filter(|(_, s)| s.active()) {
            let c = &self.compartments[i];
            for (k, z) in s.corners.iter_mut().enumerate() {
                let a = samples[root(&mut parent, 4 * i + k)];
                *z = if a.dry { 0. } else { a.sum / a.count as f64 };
            }
            // У подвижной стенки глубину задаёт изменившаяся вместимость.
            let mean = if c.layers.is_some() {
                c.level() - c.base_z
            } else {
                c.water / c.plan_area()
            };
            let rim = s.corners.iter().sum::<f64>() * 0.25;
            // При обычном наклоне хватает четырёх треугольников.
            // Если вершина вышла за пределы трюма, расширяем её до
            // внутреннего прямоугольника. Доля внешних высот в интеграле
            // равна (2-s-s²)/3, где s — масштаб этого прямоугольника.
            let mut weight = 2. / 3.;
            if rim > mean {
                weight = f64::min(weight, mean / rim);
            }
            if rim < mean {
                weight = f64::min(weight, (c.height - mean) / (c.height - rim));
            }
            s.scale = ((9. - 12. * weight).sqrt() - 1.) * 0.5;
            s.inner = ((mean - weight * rim) / (1. - weight)).clamp(0., c.height);
        }
        sheets
    }
}

fn floor(c: &Compartment) -> [Vec3; 4] {
    let a = c.y_center - 0.5 * c.breadth;
    let b = a + c.breadth;
    [
        (c.x_start, a),
        (c.x_end(), a),
        (c.x_end(), b),
        (c.x_start, b),
    ]
    .map(|(x, y)| Vec3::new(x, y, c.base_z))
}

impl Sheet {
    pub(crate) fn active(&self) -> bool {
        self.shared.contains(&true)
    }

    /// Разрез Y = Y центра. Точки расположены от кормы к носу.
    pub(crate) fn profile(&self, c: &Compartment) -> Vec<[f64; 2]> {
        let z = c.base_z;
        let mut out = vec![
            [0., z + 0.5 * (self.corners[0] + self.corners[3])],
            [0.5 - 0.5 * self.scale, z + self.inner],
        ];
        if self.scale > 0. {
            out.push([0.5 + 0.5 * self.scale, z + self.inner]);
        }
        out.push([1., z + 0.5 * (self.corners[1] + self.corners[2])]);
        out
    }

    pub(super) fn draw(&self, c: &Compartment, out: &mut Vec<WaterVertex>) {
        let base = floor(c);
        let rim: [Vec3; 4] = std::array::from_fn(|i| base[i] + Vec3::z() * self.corners[i]);
        let center = (base[0] + base[2]) * 0.5;
        let inner = base.map(|p| center + (p - center) * self.scale + Vec3::z() * self.inner);
        let mut triangle = |a: Vec3, b: Vec3, d: Vec3, depth: [f64; 3], top: bool| {
            let Some(normal) = (b - a).cross(&(d - a)).try_normalize(1e-14) else {
                return;
            };
            for (position, h) in [a, b, d].into_iter().zip(depth) {
                out.push(WaterVertex {
                    position,
                    normal,
                    uv: [
                        if top {
                            (position.z - c.base_z).max(0.) as f32
                        } else {
                            h as f32
                        },
                        if top { 1. } else { 0. },
                    ],
                });
            }
        };
        for (k, (i, j)) in EDGES.into_iter().enumerate() {
            triangle(rim[i], rim[j], inner[j], [0.; 3], true);
            triangle(rim[i], inner[j], inner[i], [0.; 3], true);
            if !self.shared[k] {
                let (a, b) = (self.corners[i], self.corners[j]);
                triangle(base[i], base[j], rim[j], [a, b, 0.], false);
                triangle(base[i], rim[j], rim[i], [a, 0., 0.], false);
            }
        }
        for (i, j) in [(1, 2), (2, 3)] {
            triangle(inner[0], inner[i], inner[j], [0.; 3], true);
            triangle(
                base[0],
                base[j],
                base[i],
                [self.corners[0], self.corners[j], self.corners[i]],
                false,
            );
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::DoorSeal;

    fn pair(axis: usize) -> FloodingNetwork {
        let mut net = FloodingNetwork::new(0.);
        net.spatial = true;
        for i in 0..2 {
            let mut c = Compartment::new("Каюта", 2., 2., 0., 2.);
            c.x_start = if axis == 0 { 2. * i as f64 - 2. } else { -1. };
            c.y_center = if axis == 1 { 2. * i as f64 - 1. } else { 0. };
            c.water = [4., 1.][i];
            net.add_compartment(c);
        }
        let mut o = Opening::new(
            "Дверь",
            Port::Compartment(1),
            Port::Compartment(0),
            4.,
            1.,
            OpeningKind::Door,
        );
        o.span = 2.;
        o.xy = Some([0., 0.]);
        o.door_seal = Some(DoorSeal::new(false, axis, [-1., 1., 0., 2.]));
        net.add_opening(o);
        net
    }

    #[test]
    fn common_rim_has_no_inner_wall_and_preserves_each_volume() {
        for axis in 0..2 {
            let mut n = pair(axis);
            n.up = Vec3::new(0.06, -0.03, 1.).normalize();
            for v in [0., 1e-5, 0.07, 1., 3., 5.] {
                n.compartments[1].water = v;
                let mut volumes = [0.; 2];
                let mut seams = [Vec::new(), Vec::new()];
                for t in n.water_triangles().chunks(3) {
                    let [a, b, c] = [0, 1, 2].map(|i| t[i].position);
                    assert!([a, b, c].iter().any(|p| p[axis].abs() > 1e-10));
                    let side = usize::from((a + b + c)[axis] > 0.);
                    volumes[side] += a.dot(&b.cross(&c)) / 6.;
                    if t[0].uv[1] == 1. {
                        for p in [a, b, c] {
                            if p[axis].abs() < 1e-10 {
                                seams[side].push(p);
                            }
                        }
                    }
                }
                assert!(
                    (volumes[0] - 4.).abs() < 1e-8 && (volumes[1] - v).abs() < 1e-8,
                    "{volumes:?}"
                );
                if v > 0. {
                    assert!(seams[0].len() >= 2);
                    for p in &seams[0] {
                        assert!(seams[1].contains(p));
                    }
                }
            }
        }
    }

    #[test]
    fn door_state_controls_surface_but_gap_only_transfers_water() {
        let mut n = pair(0);
        let s = n.sheets();
        assert_eq!(
            s[0].profile(&n.compartments[0]).last().unwrap()[1],
            s[1].profile(&n.compartments[1])[0][1]
        );
        n.openings[0].open = false;
        n.run(1., 1. / 120.);
        assert_eq!(n.compartments[1].water, 1.);
        n.openings[0].door_seal.as_mut().unwrap().obstruction_m = 0.06;
        n.run(1., 1. / 120.);
        assert!(n.compartments[1].water > 1. && n.compartments[1].water < 2.);
        assert!((n.total_water() - 5.).abs() < 1e-10);
        assert!(n.sheets().iter().all(|s| !s.active()));
        n.openings[0].open = true;
        assert!(n.sheets().iter().all(Sheet::active));
    }

    #[test]
    fn real_sill_and_submerged_lintel_keep_separate_surfaces() {
        let mut n = pair(0);
        n.openings[0].span = 1.5;
        n.openings[0].area = 3.;
        n.openings[0].z = 1.25;
        assert!(n.channel(&n.openings[0]).is_none());
        n.openings[0].z = 0.75;
        assert!(n.channel(&n.openings[0]).is_some());
        n.compartments[0].water = 7.;
        assert!(n.channel(&n.openings[0]).is_none());
    }
}
