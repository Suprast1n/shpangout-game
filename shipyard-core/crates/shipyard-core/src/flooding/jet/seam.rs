//! Раскладка уже перенесённой воды по открытым участкам нижнего шва.
//! Геометрия струй и координаты ряби используют один обход.
use super::{FloodingNetwork, Opening, Vec3, WaterJet, WaterVertex};
use crate::flooding::{SeamRivets, SteelPanel};
use crate::geometry::{Hull, Point2D};

// Низ подогнанной стенки в точке вдоль шва. При нескольких полостях
// берём первую, в которой есть металл в пределах высоты этого листа.
fn sill(edges: &[[Point2D; 2]], u: f64, base: f64, roof: f64) -> Option<f64> {
    let mut hits = Vec::new();
    for &[a, b] in edges {
        if (a.x < u) != (b.x < u) {
            hits.push(a.y + (b.y - a.y) * ((u - a.x) / (b.x - a.x)));
        }
    }
    hits.sort_by(f64::total_cmp);
    hits.chunks_exact(2).find_map(|s| {
        let low = base.max(s[0]);
        (low < s[1].min(roof)).then_some(low)
    })
}

impl FloodingNetwork {
    pub(super) fn seam_streams(
        &self,
        opening: &Opening,
        panel: &SteelPanel,
        pins: &SeamRivets,
        hull: Option<&Hull>,
        mut visit: impl FnMut(&Opening, Option<WaterJet>),
    ) {
        let Some(center) = opening.xy else { return };
        let axis = panel.axis;
        let along = 1 - axis;
        let width = opening.area / opening.span;
        let count = SeamRivets::columns(width);
        let step = width / count as f64;
        let base = opening.z - opening.span * 0.5;
        let gap = SeamRivets::local_gap(panel.bow_m).min(opening.span);
        let edges = hull
            .filter(|h| h.fit_walls)
            .map(|h| h.wall_edges(axis, center[axis]));
        let edge = |u| match &edges {
            Some(list) => sill(list, u, base, base + panel.height_m),
            None => Some(base),
        };
        let mut streams = Vec::new();
        let mut area = 0.;
        let source = usize::from(opening.moved < 0.);
        for i in 0..count {
            if !pins.released(i) {
                continue;
            }
            let left = center[along] - 0.5 * width + i as f64 * step;
            let right = left + step;
            // Внутри колонки может проходить киль или скула. Соседние
            // полосы должны сходиться точно на изломе, а не срезать его.
            let mut cuts = vec![left, right];
            if let Some(list) = &edges {
                for p in list.iter().flatten() {
                    if p.x > left && p.x < right {
                        cuts.push(p.x);
                    }
                }
                cuts.sort_by(f64::total_cmp);
                cuts.dedup_by(|a, b| (*a - *b).abs() < 1e-8);
            }
            for cut in cuts.windows(2) {
                let (left, right) = (cut[0], cut[1]);
                let step = right - left;
                let Some(z) = edge(left + 0.5 * step) else {
                    continue;
                };
                let mut slot = opening.clone();
                let mut xy = center;
                xy[along] = left + 0.5 * step;
                slot.xy = Some(xy);
                slot.z = z + 0.5 * gap;
                slot.span = gap;
                slot.area = gap * step;
                slot.patch_factor = 1.;
                let wet = if self.up.z.abs() < 1e-10 {
                    gap
                } else {
                    (self.opening_heads(&slot)[source].0 / self.up.z.abs()).clamp(0., gap)
                };
                if wet <= 1e-9 {
                    continue;
                }
                let mut tangent = Vec3::zeros();
                tangent[along] = step;
                tangent.z = edge(right - 1e-8).unwrap_or(z) - edge(left + 1e-8).unwrap_or(z);
                slot.slit_length = tangent.norm();
                let cross = tangent / slot.slit_length;
                let local = wet * step;
                area += local;
                streams.push((slot, cross, local, z));
            }
        }
        // Делим расход только между смоченными со стороны источника
        // участками. Подводная доля не переходит в видимые воздушные струи.
        for (mut slot, tangent, local, bed) in streams {
            slot.moved = opening.moved * (local / area);
            let wall = self
                .skin_lip(panel.seam, self.opening_center(&slot))
                .unwrap_or((axis, 0.));
            let mut jet = self.jet_at(&slot, Some(wall));
            if let Some(j) = &mut jet {
                // На скуле под струёй находится наклонная обшивка, а не
                // плоскость киля. Вдоль короткой струи продолжаем касательную.
                let mut normal = Vec3::z();
                normal[along] = -tangent.z / tangent[along];
                let down = -normal.dot(&j.gravity);
                if down > 1e-8 {
                    let end = (2. * (j.lip.z - bed).max(0.) / down).sqrt();
                    if end < j.seconds {
                        j.seconds = end;
                        j.impact_normal = normal.normalize();
                    }
                }
            }
            // Для отрисовки выбираем прямоугольное сечение полосы.
            // Направление уже определено получателем, а не нормалью борта.
            let mut normal = Vec3::zeros();
            normal[axis] = 1.;
            slot.slit_frame = Some(Box::new([normal, tangent]));
            visit(&slot, jet);
        }
    }
}

// У самой палубы видна верхняя сторона тонкого потока. Непрерывная
// кромка контакта заменяет отдельные круглые всплески под каждым шагом.
impl WaterJet {
    pub(in crate::flooding) fn draw_seam(&self, out: &mut Vec<WaterVertex>, edge: Vec3) {
        let marker = if edge.y.abs() > edge.x.abs() {
            32.
        } else {
            34.
        };
        let mut last: Option<[WaterVertex; 2]> = None;
        for i in 0..=8 {
            let t = i as f64 / 8.;
            let age = t * self.seconds;
            let velocity = self.velocity + self.gravity * age;
            let cross = edge.cross(&velocity);
            // Площадь в сечении струи равна |Q|/|v|. В месте встречи с
            // приёмником поверхность переходит в зеркало без торца.
            let thickness = self.flow.abs() / cross.z.abs().max(1e-10);
            let top = self.point(age) + Vec3::z() * (0.5 * thickness * (1. - t.powi(4)));
            let normal = cross * (cross.z.signum() / cross.norm().max(1e-10));
            let pair = [-0.5, 0.5].map(|s| WaterVertex {
                position: top + edge * s,
                normal,
                uv: [age as f32, marker + t as f32],
            });
            if let Some([a, b]) = last {
                out.extend([a, b, pair[0], pair[0], b, pair[1]]);
            }
            last = Some(pair);
        }
    }
}
