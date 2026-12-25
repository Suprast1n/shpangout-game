//! Общая оболочка падающей воды. Узлы нужны только для поиска изоповерхности
//! в одном кадре. Ни одно значение из меша не возвращается в решатель.
use super::{Floor, Vec3};
use crate::flooding::WaterVertex;

#[derive(Default, Clone, Copy)]
struct Sample {
    weight: f64,
    age: f64,
    gradient: Vec3,
    floor: f64,
    ceiling: f64,
    dominant: f64,
    tile: usize,
}

// Ядро с компактным носителем. Вниз вода растягивается при разгоне.
// Учитываем реальный объём, а не количество частиц в окрестности.
pub(super) fn draw(floor: &Floor, out: &mut Vec<WaterVertex>) {
    let mut lo = Vec3::repeat(f64::INFINITY);
    let mut hi = Vec3::repeat(f64::NEG_INFINITY);
    for (p, ..) in floor.cloud_sample() {
        lo = lo.inf(&p);
        hi = hi.sup(&p);
    }
    if !lo.x.is_finite() {
        return;
    }
    let mut dx = 0.065;
    let (origin, n, total) = loop {
        let start = lo.map(|x| (x / dx).floor() - 6.);
        let n: [usize; 3] = std::array::from_fn(|a| ((hi[a] / dx).ceil() - start[a] + 7.) as usize);
        let total = n[0].saturating_mul(n[1]).saturating_mul(n[2]);
        if total <= 580_000 {
            break (start * dx, n, total);
        }
        dx *= 1.5;
    };
    let stride = [1, n[0], n[0] * n[1]];
    let mut field = vec![Sample::default(); total];
    for (pos, v, age, bed, lip, tile) in floor.cloud_sample() {
        let p = (pos - origin) / dx;
        // По мере вытягивания струи уменьшаем поперечный радиус
        // сглаживания. Метровые размеры ядра не зависят от шага сетки.
        let fall = (lip - pos.z).max(0.);
        let stretch = fall / (0.65 + fall);
        let width = ((0.169 - 0.071 * stretch) / dx).max(1.35);
        let length = ((0.175 + 0.134 * stretch) / dx).max(1.8);
        let r = Vec3::new(width, width, length);
        // Плотный поток остаётся единым. При разрежении слабые края
        // соседних струй не должны создавать сплошную перемычку.
        let scale = 315. * v
            / (64. * std::f64::consts::PI * r.x * r.y * r.z * dx.powi(3))
            / (1. + 2.4 * stretch);
        if scale < 1e-8 {
            continue;
        }
        let bounds = |i: usize| (p[i] - r[i]).ceil() as usize..=(p[i] + r[i]).floor() as usize;
        for z in bounds(2) {
            for y in bounds(1) {
                for x in bounds(0) {
                    let dist = (Vec3::new(x as f64, y as f64, z as f64) - p).component_div(&r);
                    let h = 1. - dist.norm_squared();
                    if h <= 0. {
                        continue;
                    }
                    let s = &mut field[x + y * stride[1] + z * stride[2]];
                    let w = scale * h * h * h;
                    if w > s.dominant {
                        s.dominant = w;
                        s.tile = tile;
                    }
                    s.weight += w;
                    s.age += w * age;
                    s.floor += bed * w;
                    s.ceiling += lip * w;
                    s.gradient += dist.component_div(&r) * (scale * h * h);
                }
            }
        }
    }

    // Surface Nets: одна общая вершина для всех пересечений в кубе.
    // Два соседних ребра никогда не рисуют независимые ленты.
    const ISO: f64 = 0.012;
    let mut index = vec![usize::MAX; total];
    let mut vertices = vec![];
    let mut quads = vec![];
    for z in 0..n[2] - 1 {
        for y in 0..n[1] - 1 {
            for x in 0..n[0] - 1 {
                let k = x + y * stride[1] + z * stride[2];
                let ids: [usize; 8] = std::array::from_fn(|i| {
                    k + (i & 1) + ((i >> 1) & 1) * stride[1] + (i >> 2) * stride[2]
                });
                let inside = ids.map(|j| field[j].weight >= ISO);
                if inside.iter().all(|v| *v == inside[0]) {
                    continue;
                }
                let mut pos = Vec3::zeros();
                let mut normal = Vec3::zeros();
                let (mut count, mut age, mut low, mut high) = (0., 0., 0., 0.);
                for axis in 0..3 {
                    for a in 0..8 {
                        let b = a | (1 << axis);
                        if inside[a] == inside[b] {
                            continue;
                        }
                        let (u, w) = (&field[ids[a]], &field[ids[b]]);
                        let t = (ISO - u.weight) / (w.weight - u.weight);
                        let mut q =
                            Vec3::new((a & 1) as f64, ((a >> 1) & 1) as f64, (a >> 2) as f64);
                        q[axis] += t;
                        pos += q;
                        count += 1.;
                        normal += u.gradient * (1. - t) + w.gradient * t;
                        age += u.age * (1. - t) + w.age * t;
                        low += u.floor * (1. - t) + w.floor * t;
                        high += u.ceiling * (1. - t) + w.ceiling * t;
                        if a == 0 && x > 0 && y > 0 && z > 0 {
                            let s = stride[(axis + 1) % 3];
                            let r = stride[(axis + 2) % 3];
                            let mut quad = [k, k - s, k - s - r, k - r];
                            if !inside[0] {
                                quad.reverse();
                            }
                            quads.push(quad);
                        }
                    }
                }
                let mut position =
                    origin + dx * (Vec3::new(x as f64, y as f64, z as f64) + pos / count);
                position.z = position
                    .z
                    .max(low / (count * ISO))
                    .min(high / (count * ISO));
                // Радиус сглаживания не должен рисовать струю за стеной.
                // Границы берём у участка, давшего наибольший вклад.
                let anchor = ids
                    .iter()
                    .map(|&j| &field[j])
                    .max_by(|a, b| a.dominant.total_cmp(&b.dominant))
                    .unwrap();
                let tile = floor.tiles[anchor.tile];
                for axis in 0..2 {
                    let offset = position[axis] - tile.center[axis];
                    let half = tile.size[axis] * 0.5;
                    if offset.abs() <= half {
                        continue;
                    }
                    let next = tile.near[axis + if offset < 0. { 2 } else { 0 }];
                    if next == super::WALL || floor.tiles[next].center.z >= position.z {
                        position[axis] = tile.center[axis] + half * offset.signum();
                    }
                }
                index[k] = vertices.len();
                vertices.push(WaterVertex {
                    position,
                    normal: normal.try_normalize(1e-14).unwrap_or_else(Vec3::z),
                    uv: [(age / (count * ISO)) as f32, 20.],
                });
            }
        }
    }
    for q in quads {
        for i in [0, 1, 2, 0, 2, 3] {
            out.push(vertices[index[q[i]]]);
        }
    }
}
