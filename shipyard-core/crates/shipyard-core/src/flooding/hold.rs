//! Зеркало грузового трюма. Данные решателя только читаем.
//! Между разными напорами оставляем короткий переход с общим ребром.
//! Внутри каждой площадки сохраняем горизонт и интеграл глубины.
use super::{
    sheet::root, Compartment, FloodingNetwork, Opening, OpeningKind, Port, Vec3, WaterVertex,
};

const EDGES: [[usize; 4]; 4] = [
    [0, 1, 2, 3],
    [3, 7, 11, 15],
    [15, 14, 13, 12],
    [12, 8, 4, 0],
];

pub(super) struct Join {
    pub ids: [usize; 2],
    pub sides: [usize; 2],
    pub widths: [f64; 2],
}

pub(super) fn floor_link(net: &FloodingNetwork, o: &Opening, floor: f64) -> Option<Join> {
    let (Port::Compartment(a), Port::Compartment(b)) = (o.a, o.b) else {
        return None;
    };
    if !o.open
        || o.patch_factor != 1.
        || o.span <= 0.
        || !matches!(o.kind, OpeningKind::Passage | OpeningKind::Door)
    {
        return None;
    }
    let close = |x: f64, y: f64| (x - y).abs() < 1e-7;
    let (p, q) = (&net.compartments[a], &net.compartments[b]);
    let multiple = !net.flow_levels.is_empty();
    let sill = if multiple { p.base_z.max(q.base_z) } else { floor };
    let allowed = |z| if multiple { net.posts_at(z).is_some() } else { close(z, floor) };
    if !close(o.z - o.span * 0.5, sill)
        || [p, q]
            .iter()
            .any(|c| c.weather_deck || !allowed(c.base_z) || c.free_volume() <= 1e-10)
    {
        return None;
    }
    let [x, y] = o.xy?;
    let width = o.effective_area() / o.span;
    let across_x = close(p.y_center, q.y_center);
    // В build::face записана полная ширина прохода. У борта
    // breadth меньше неё, так как равна вместимости, делённой на L·H.
    let (sides, widths) = if across_x {
        if !close(y, p.y_center) || width + 1e-7 < p.breadth.max(q.breadth) {
            return None;
        }
        let sides = if close(x, p.x_end()) && close(x, q.x_start) {
            [1, 3]
        } else if close(x, q.x_end()) && close(x, p.x_start) {
            [3, 1]
        } else {
            return None;
        };
        (sides, [width; 2])
    } else {
        if ![p, q]
            .iter()
            .all(|c| close(x, c.center().x) && close(width, c.length))
            || (p.y_center - y) * (q.y_center - y) >= 0.
        {
            return None;
        }
        (
            if p.y_center < y { [2, 0] } else { [0, 2] },
            [p, q].map(|c| 2. * (c.y_center - y).abs()),
        )
    };
    for (c, w) in [p, q].into_iter().zip(widths) {
        if w + 1e-7 < c.breadth || (o.kind == OpeningKind::Door && !close(w, c.breadth)) {
            return None;
        }
    }
    Some(Join {
        ids: [a, b],
        sides,
        widths,
    })
}

fn join(net: &FloodingNetwork, o: &Opening, floor: f64, up: Vec3) -> Option<Join> {
    let link = floor_link(net, o, floor)?;
    let [a, b] = link.ids;
    let (p, q) = (&net.compartments[a], &net.compartments[b]);
    // Резервный меш одного настила не сглаживает ступень при
    // отключении подробного расчёта из-за размера чертежа.
    if (p.base_z - floor).abs() > 1e-7 || (q.base_z - floor).abs() > 1e-7 {
        return None;
    }
    if p.water <= 0. && q.water <= 0. {
        return None;
    }
    let [x, y] = o.xy?;
    let width = o.effective_area() / o.span;
    let across_x = link.sides[0] % 2 == 1;
    for c in [p, q] {
        let lintel = up.dot(&Vec3::new(x, y, floor + o.span))
            - 0.5 * width * up[usize::from(across_x)].abs();
        if c.water > 0. && c.water_surface(up).elevation >= lintel {
            return None;
        }
    }
    Some(link)
}

#[derive(Default, Clone, Copy)]
struct Sample {
    sum: f64,
    count: usize,
    dry: bool,
}

struct Patch {
    base: [Vec3; 16],
    shared: [bool; 4],
    fixed: [Option<f64>; 16],
    head: f64,
}

fn axis(lo: f64, size: f64) -> [f64; 4] {
    let inset = (0.24 * size).min(1.65);
    [lo, lo + inset, lo + size - inset, lo + size]
}

impl Patch {
    fn new(c: &Compartment, width: f64, up: Vec3) -> Self {
        let x = axis(c.x_start, c.length);
        let y = axis(c.y_center - width * 0.5, width);
        let base = std::array::from_fn(|i| Vec3::new(x[i % 4], y[i / 4], c.base_z));
        let mut shape = c.clone();
        shape.breadth = width;
        Self {
            base,
            shared: [false; 4],
            fixed: [None; 16],
            head: shape.water_surface(up).elevation,
        }
    }
}

pub(super) struct Hold {
    patches: Vec<Option<Box<Patch>>>,
    passages: Vec<bool>,
    up: Vec3,
}

impl Hold {
    pub fn new(net: &FloodingNetwork, floor: f64, up: Vec3) -> Self {
        let n = net.compartments.len();
        let mut result = Self {
            patches: (0..n).map(|_| None).collect(),
            passages: vec![false; net.openings.len()],
            up,
        };
        if !net.spatial || up.z < 0.5 {
            return result;
        }
        let mut links = Vec::new();
        let mut ids = Vec::new();
        for (index, o) in net.openings.iter().enumerate() {
            let Some(link) = join(net, o, floor, up) else {
                continue;
            };
            for (&i, w) in link.ids.iter().zip(link.widths) {
                result.patches[i].get_or_insert_with(|| {
                    ids.push(i);
                    Box::new(Patch::new(&net.compartments[i], w, up))
                });
            }
            links.push((index, link));
        }
        if links.is_empty() {
            return result;
        }
        let mut parent: Vec<_> = (0..16 * n).collect();
        let mut samples = vec![Sample::default(); 16 * n];
        for (index, link) in links {
            let [a, b] = link.ids;
            let [l, r] = link.sides;
            let (Some(p), Some(q)) = (&result.patches[a], &result.patches[b]) else {
                continue;
            };
            let pairs = EDGES[l].into_iter().zip(EDGES[r].into_iter().rev());
            if pairs
                .clone()
                .any(|(i, j)| (p.base[i] - q.base[j]).norm() > 1e-6)
            {
                continue;
            }
            let low = EDGES[l]
                .map(|i| up.dot(&p.base[i]))
                .into_iter()
                .fold(f64::INFINITY, f64::min)
                .min(p.head.max(q.head));
            // Если один фронт ещё не дошёл до стыка, берём нулевую
            // глубину у нижнего края, а не отрицательную толщину воды.
            let (ha, hb) = (p.head.max(low), q.head.max(low));
            let dry = net.compartments[a].water == 0. || net.compartments[b].water == 0.;
            for (i, j) in pairs {
                let x = root(&mut parent, 16 * a + i);
                let y = root(&mut parent, 16 * b + j);
                if x != y {
                    parent[x] = y;
                    samples[y].sum += samples[x].sum;
                    samples[y].count += samples[x].count;
                    samples[y].dry |= samples[x].dry;
                }
                samples[y].sum += if dry { low } else { 0.5 * (ha + hb) };
                samples[y].count += 1;
                samples[y].dry |= dry;
            }
            for (i, s) in link.ids.into_iter().zip(link.sides) {
                if let Some(p) = &mut result.patches[i] {
                    p.shared[s] = true;
                }
            }
            result.passages[index] = true;
        }
        for i in ids {
            let Some(p) = &mut result.patches[i] else {
                continue;
            };
            for (j, h) in p.fixed.iter_mut().enumerate() {
                let s = samples[root(&mut parent, 16 * i + j)];
                if s.count > 0 {
                    let head = s.sum / s.count as f64;
                    *h = Some(if s.dry {
                        head.min(up.dot(&p.base[j]))
                    } else {
                        head
                    });
                }
            }
        }
        result
    }

    pub fn joined(&self, index: usize) -> bool {
        self.passages.get(index) == Some(&true)
    }

    pub fn draw(&self, i: usize, c: &Compartment, out: &mut Vec<WaterVertex>) -> bool {
        let Some(p) = self.patches[i]
            .as_ref()
            .filter(|p| p.shared.contains(&true))
        else {
            return false;
        };
        p.draw(c, self.up, out);
        true
    }
}

// Среднее положительной части линейной глубины на треугольнике.
// Один мокрый угол даёт подобный треугольник, два — дополнение сухого.
fn positive([a, b, c]: [f64; 3]) -> f64 {
    let (a, b) = (a.min(b), a.max(b));
    let (b, c) = (b.min(c), b.max(c));
    let (a, b) = (a.min(b), a.max(b));
    if c <= 0. {
        0.
    } else if a >= 0. {
        (a + b + c) / 3.
    } else if b <= 0. {
        c * c * c / (3. * (c - a) * (c - b))
    } else {
        (a + b + c - a * a * a / ((b - a) * (c - a))) / 3.
    }
}

// Разбиваем полосу у границы, не дробя ровную середину.
// Коэффициенты плавного перехода применяются к мировым отметкам,
// а не к толщине слоя. При едином напоре сохраняется точная плоскость.
const STEPS: usize = 6;
const N: usize = 2 * STEPS + 2;
fn sample(i: usize) -> (usize, f64) {
    if i <= STEPS {
        (0, i as f64 / STEPS as f64)
    } else {
        (2, (i - STEPS - 1) as f64 / STEPS as f64)
    }
}

fn triangles() -> impl Iterator<Item = [usize; 3]> {
    (0..N - 1).flat_map(|y| {
        (0..N - 1).flat_map(move |x| {
            let i = y * N + x;
            // В каждом треугольнике нужна хотя бы одна свободная вершина.
            if (x < STEPS) != (y < STEPS) {
                [[i, i + 1, i + N], [i + 1, i + N + 1, i + N]]
            } else {
                [[i, i + 1, i + N + 1], [i, i + N + 1, i + N]]
            }
        })
    })
}

impl Patch {
    fn draw(&self, c: &Compartment, up: Vec3, out: &mut Vec<WaterVertex>) {
        let floors = self.base.map(|v| up.dot(&v));
        let mut base = [Vec3::zeros(); N * N];
        let mut bias = [0.; N * N];
        let mut weight = [0.; N * N];
        for i in 0..N * N {
            let (x, u) = sample(i % N);
            let (y, v) = sample(i / N);
            let j = x + 4 * y;
            base[i] = self.base[j]
                + (self.base[j + 1] - self.base[j]) * u
                + (self.base[j + 4] - self.base[j]) * v;
            // Замедляем спад у прохода, чтобы на почти сухой стороне
            // фронт не обрывался сразу за общим ребром.
            let smooth = |t: f64| t * t * t * (4. - 3. * t);
            let ramp = |i, t| {
                if i == 0 {
                    smooth(t)
                } else {
                    1. - smooth(1. - t)
                }
            };
            let (u, v) = (ramp(x, u), ramp(y, v));
            bias[i] = -up.dot(&base[i]);
            for (k, w) in [
                (j, (1. - u) * (1. - v)),
                (j + 1, u * (1. - v)),
                (j + 4, (1. - u) * v),
                (j + 5, u * v),
            ] {
                if let Some(h) = self.fixed[k] {
                    bias[i] += w * h;
                } else {
                    weight[i] += w;
                }
            }
        }
        let depths =
            |h: f64| -> [f64; N * N] { std::array::from_fn(|i| (bias[i] + weight[i] * h) / up.z) };
        let faces: Vec<_> = triangles()
            .map(|t| {
                let [a, b, e] = t.map(|i| base[i]);
                (t, 0.5 * (b - a).cross(&(e - a)).z)
            })
            .collect();
        let volume = |h: f64| {
            let d = depths(h);
            faces
                .iter()
                .map(|&(t, area)| {
                    let h = t.map(|i| d[i]);
                    if h.iter().all(|&z| z <= 0.) {
                        return 0.;
                    }
                    let cap = if h.iter().any(|&z| z > c.height) {
                        positive(h.map(|z| z - c.height))
                    } else {
                        0.
                    };
                    area * (positive(h) - cap)
                })
                .sum::<f64>()
        };
        // Ребро закреплено. Меняется только отметка свободных вершин.
        // Отрицательные глубины задают положение уреза, в объём не входят.
        let mut lo = floors.into_iter().fold(f64::INFINITY, f64::min);
        let mut hi = floors.into_iter().fold(f64::NEG_INFINITY, f64::max) + c.height * up.z;
        let mut step = hi - lo;
        for _ in 0..40 {
            if volume(lo) > c.water {
                lo -= step;
            } else if volume(hi) < c.water {
                hi += step;
            } else {
                break;
            }
            step *= 2.;
        }
        for _ in 0..44 {
            let mid = 0.5 * (lo + hi);
            let v = volume(mid);
            if (v - c.water).abs() < 1e-12 {
                lo = mid;
                hi = mid;
                break;
            }
            if v < c.water {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        let d = depths(0.5 * (lo + hi));
        let top = |i: usize| base[i] + Vec3::z() * d[i];
        let roof = c.base_z + c.height;
        for (t, _) in faces {
            if t.iter().all(|&i| d[i] <= 0.) {
                continue;
            }
            let wet = clip(&t.map(top), c.base_z, true);
            if wet.len() < 3 {
                continue;
            }
            let mut bottom = wet.clone();
            for p in &mut bottom {
                p.z = c.base_z;
            }
            bottom.reverse();
            super::view::fan(out, &bottom, Vec3::z(), c.base_z, c.base_z, 0.);
            let lid = clip(&wet, roof, false);
            let first = out.len();
            super::view::fan(out, &lid, Vec3::z(), 0., c.base_z, 1.);
            if t.iter().any(|&i| weight[i] < 1. - 1e-12) {
                for v in &mut out[first..] {
                    v.uv[1] = 1.125;
                }
            }
            if wet.iter().any(|v| v.z > roof) {
                let mut cap = clip(&wet, roof, true);
                for p in &mut cap {
                    p.z = roof;
                }
                super::view::fan(out, &cap, Vec3::z(), roof, c.base_z, 0.);
            }
        }
        for k in 0..4 {
            let edge: [usize; N] = std::array::from_fn(|i| match k {
                0 => i,
                1 => (i + 1) * N - 1,
                2 => N * N - 1 - i,
                _ => (N - 1 - i) * N,
            });
            if self.shared[k] {
                continue;
            }
            for pair in edge.windows(2) {
                let (i, j) = (pair[0], pair[1]);
                if d[i].max(d[j]) <= 0. {
                    continue;
                }
                let (mut a, mut b) = (top(i), top(j));
                if d[i] < 0. {
                    a = a.lerp(&b, -d[i] / (d[j] - d[i]));
                }
                if d[j] < 0. {
                    b = b.lerp(&a, -d[j] / (d[i] - d[j]));
                }
                let foot = |mut p: Vec3| {
                    p.z = c.base_z;
                    p
                };
                let side = clip(&[foot(a), foot(b), b, a], roof, false);
                let mut normal = Vec3::z();
                let axis = usize::from(k % 2 == 0);
                normal[axis] = (a.z - b.z) / (b[axis] - a[axis]);
                super::view::fan(out, &side, normal, normal.dot(&a), c.base_z, 0.);
            }
        }
    }
}

fn clip(poly: &[Vec3], z: f64, above: bool) -> Vec<Vec3> {
    let mut out = Vec::with_capacity(5);
    let Some(&last) = poly.last() else { return out };
    let mut a = last;
    for &b in poly {
        if (a.z < z && b.z > z) || (a.z > z && b.z < z) {
            let mut v = a.lerp(&b, (z - a.z) / (b.z - a.z));
            v.z = z;
            out.push(v);
        }
        if b.z == z || (b.z > z) == above {
            out.push(b);
        }
        a = b;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::DoorSeal;

    fn cargo() -> FloodingNetwork {
        let mut net = FloodingNetwork::new(0.);
        net.spatial = true;
        for (x, l, w, v) in [(-13., 13., 2.131, 0.006424), (0., 10., 2.127, 0.018514)] {
            let mut c = Compartment::new("Трюм", l, w, 4.86, 4.)
                .at_x(x)
                .with_water(v);
            c.y_center = -7.1;
            net.add_compartment(c);
        }
        let mut o = Opening::new(
            "Стык",
            Port::Compartment(1),
            Port::Compartment(0),
            8.8,
            6.86,
            OpeningKind::Passage,
        );
        o.xy = Some([0., -7.1]);
        o.span = 4.;
        o.moved = 0.0045;
        net.add_opening(o);
        net
    }

    #[test]
    fn tilted_join_has_no_partition_and_integrates_each_side() {
        let mut net = cargo();
        for v in [0., 1e-7, 0.001, 0.006424, 0.1, 10.] {
            net.compartments[0].water = v;
            for up in [
                Vec3::z(),
                Vec3::new(0.007, 0.06, 1.).normalize(),
                Vec3::new(-0.005, -0.05, 1.).normalize(),
            ] {
                let mesh =
                    net.projected_triangles(None::<fn(Vec3) -> f64>, |_| None, Some((4.86, up)), None, None);
                let mut volumes = [0.; 2];
                let mut seam = [Vec::new(), Vec::new()];
                for t in mesh.chunks_exact(3) {
                    let [a, b, c] = [0, 1, 2].map(|i| t[i].position);
                    assert!(t[0].uv[1] < 2., "Ложный водопад на проходе");
                    assert!(
                        [a, b, c].iter().any(|p| p.x.abs() > 1e-10),
                        "Вертикальная стенка"
                    );
                    if t[0].uv[1] < 1. {
                        continue;
                    }
                    let side = usize::from((a + b + c).x > 0.);
                    // Независимая квадратура готовых обрезанных треугольников.
                    volumes[side] +=
                        (b - a).cross(&(c - a)).z * ((a.z + b.z + c.z) / 3. - 4.86) * 0.5;
                    if t[0].uv[1] == 1. {
                        assert!((up.dot(&(a - b))).abs() < 1e-9 && (up.dot(&(c - b))).abs() < 1e-9);
                    }
                    for p in [a, b, c] {
                        if p.x.abs() < 1e-10 && p.z > 4.86 + 1e-8 {
                            seam[side].push(p);
                        }
                    }
                }
                for i in 0..2 {
                    assert!(
                        (volumes[i] - net.compartments[i].water).abs() < 1e-9,
                        "{volumes:?}, {v}"
                    );
                    for p in &seam[i] {
                        assert!(seam[1 - i].iter().any(|q| (p - q).norm() < 1e-8));
                    }
                }
                if v > 0. && up == Vec3::z() {
                    assert!(!seam[0].is_empty());
                }
            }
        }
    }

    #[test]
    fn real_barriers_and_door_leaks_do_not_merge() {
        let mut net = cargo();
        for c in &mut net.compartments {
            c.breadth = 2.2;
        }
        let linked = |n: &FloodingNetwork| Hold::new(n, 4.86, Vec3::z()).joined(0);
        assert!(linked(&net));
        net.openings[0].z += 0.1;
        assert!(!linked(&net));
        net.openings[0].z = 6.86;
        net.openings[0].kind = OpeningKind::Door;
        net.openings[0].door_seal = Some(DoorSeal::new(false, 0, [-8.2, -6., 4.86, 8.86]));
        net.openings[0].open = false;
        assert!(!linked(&net));
        net.openings[0].door_seal.as_mut().unwrap().obstruction_m = 0.04;
        assert!(!linked(&net));
        net.openings[0].open = true;
        assert!(linked(&net));
        net.openings[0].area = 1.;
        assert!(!linked(&net));
        net.openings.clear();
        assert!(!linked(&net));
    }

    #[test]
    fn four_way_intersection_at_rest_and_with_a_dry_corner() {
        let mut net = FloodingNetwork::new(0.);
        net.spatial = true;
        let up = Vec3::new(0.03, -0.05, 1.).normalize();
        let head = 0.4 * up.z;
        for i in 0..4 {
            let mut c =
                Compartment::new("Трюм", 2., 2., 0., 2.).at_x(if i % 2 == 0 { -2. } else { 0. });
            c.y_center = if i < 2 { -1. } else { 1. };
            c.water = c.plan_area() * (head - up.x * c.center().x - up.y * c.center().y) / up.z;
            net.add_compartment(c);
        }
        for (a, b, xy) in [
            (0, 1, [0., -1.]),
            (2, 3, [0., 1.]),
            (0, 2, [-1., 0.]),
            (1, 3, [1., 0.]),
        ] {
            let mut o = Opening::new(
                "Проход",
                Port::Compartment(a),
                Port::Compartment(b),
                4.,
                1.,
                OpeningKind::Passage,
            );
            o.xy = Some(xy);
            o.span = 2.;
            net.add_opening(o);
        }
        for at_rest in [true, false] {
            if !at_rest {
                net.compartments[1].water = 0.;
                net.compartments[2].water = 1e-5;
            }
            let mesh = net.projected_triangles(None::<fn(Vec3) -> f64>, |_| None, Some((0., up)), None, None);
            let mut volumes = [0.; 4];
            for t in mesh.chunks_exact(3).filter(|t| t[0].uv[1] >= 1.) {
                let [a, b, c] = [0, 1, 2].map(|i| t[i].position);
                if at_rest {
                    for p in [a, b, c] {
                        assert!((up.dot(&p) - head).abs() < 1e-8);
                    }
                }
                let s = a + b + c;
                volumes[usize::from(s.x > 0.) + 2 * usize::from(s.y > 0.)] +=
                    (b - a).cross(&(c - a)).z * s.z / 6.;
            }
            for (c, v) in net.compartments.iter().zip(volumes) {
                assert!((c.water - v).abs() < 1e-9, "{v} вместо {}", c.water);
            }
        }
    }
}
