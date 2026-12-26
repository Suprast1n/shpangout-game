//! Продольная правка обводов. Кривая задаёт изменение текущей формы,
//! поэтому нулевое положение сохраняет ручную работу на каждой станции.
use super::Hull;
use crate::{CoreError, Result};
use serde::Deserialize;

#[derive(Clone, Copy, Debug, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Line {
    Sheer,
    Breadth,
    Flare,
    Bilge,
}

#[derive(Clone, Copy, Debug, Deserialize)]
pub struct LinesEdit {
    pub line: Line,
    pub range: [usize; 2],
    /// Доля длины участка и приращение в метрах (седловатость) или процентах.
    pub handles: [[f64; 2]; 4],
}

impl LinesEdit {
    fn sample(&self, x: f64) -> f64 {
        let [a, b, c, d] = self.handles;
        if x <= 0. {
            return a[1];
        }
        if x >= 1. {
            return d[1];
        }
        let cubic = |t: f64, j: usize| {
            let u = 1. - t;
            u * u * u * a[j] + 3. * u * t * (u * b[j] + t * c[j]) + t * t * t * d[j]
        };
        // Ручки перемещаются и по X. Монотонный X(t) обращаем бисекцией.
        let (mut lo, mut hi) = (0., 1.);
        for _ in 0..48 {
            let mid = (lo + hi) * 0.5;
            if cubic(mid, 0) < x {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        cubic((lo + hi) * 0.5, 1)
    }
}

impl Hull {
    /// Возвращаем проверенный проект целиком. Неудачная примерка не меняет исходник.
    pub fn with_lines(&self, edit: LinesEdit) -> Result<Self> {
        self.validate()?;
        let [first, last] = edit.range;
        let h = edit.handles;
        let stride = 1 << self.lofted_refinements.unwrap_or(0).min(2);
        if self.lofted_shell.is_none()
            || self.frames[0].section.len() != 11 * stride
            || last >= self.frames.len()
            || first >= last
            || last - first < 2
            || h.iter().flatten().any(|v| !v.is_finite())
            || h[0][0] != 0.
            || h[3][0] != 1.
            || h.windows(2).any(|p| p[0][0] >= p[1][0])
            || (first > 0 && h[0][1] != 0.)
            || (last + 1 < self.frames.len() && h[3][1] != 0.)
            || h.iter().any(|p| p[1].abs() > 80.)
        {
            return Err(CoreError::Invalid(
                "Проверьте участок и порядок ручек кривой",
            ));
        }
        let start = self.frames[first].station;
        let length = self.frames[last].station - start;
        let mut next = self.clone();
        let top = 5 * stride;
        for f in &mut next.frames[first..=last] {
            let change = edit.sample((f.station - start) / length);
            if change.abs() < 1e-12 {
                continue;
            }
            let keel = f.section[0].y;
            let edge = f.section[top].y;
            for (j, p) in f.section.iter_mut().enumerate() {
                let row = j.min(11 * stride - j).min(top) as f64 / stride as f64;
                let weight = match edit.line {
                    Line::Sheer => {
                        // Низ набора неподвижен. Вершина наклонного носа
                        // поднимается целиком, иначе торец раскроется.
                        let w = if edge == keel {
                            1.
                        } else {
                            ((p.y - keel) / (edge - keel)).clamp(0., 1.)
                        };
                        p.y += change * w * w;
                        continue;
                    }
                    Line::Breadth => 1.,
                    Line::Flare => ((row - 3.) / 2.).max(0.),
                    Line::Bilge => (1. - (row - 2.).abs() / 2.).max(0.),
                };
                p.x *= 1. + change * 0.01 * weight;
            }
        }
        if matches!(edit.line, Line::Sheer) {
            let x0 = self.frames[0].station;
            let xn = self.frames[self.frames.len() - 1].station;
            for d in &mut next.decks {
                if !d.follow_hull || (d.x[0] - x0).abs() > 1e-8 || (d.x[1] - xn).abs() > 1e-8 {
                    continue;
                }
                // Подхватываем сквозной настил только при совпадении с линией борта.
                if !self
                    .frames
                    .iter()
                    .all(|f| (d.edge_height(f.station) - f.section[top].y).abs() < 1e-7)
                {
                    continue;
                }
                let mut profile: Vec<[f64; 2]> = next
                    .frames
                    .iter()
                    .map(|f| [(f.station - x0) / (xn - x0), f.section[top].y])
                    .collect();
                // Не стираем независимые опоры, поставленные игроком между сечениями.
                for [u, z] in d.controls() {
                    let i = profile
                        .partition_point(|p| p[0] < u)
                        .clamp(1, profile.len() - 1);
                    let a = &self.frames[i - 1];
                    let b = &self.frames[i];
                    let t = (x0 + u * (xn - x0) - a.station) / (b.station - a.station);
                    let linear = a.section[top].y * (1. - t) + b.section[top].y * t;
                    if (z - linear).abs() > 1e-7 {
                        return Err(CoreError::Invalid(
                            "Проверьте отдельные опоры верхней палубы на виде сбоку",
                        ));
                    }
                }
                // Редактор настила требует опору точно посередине, даже
                // при чётном числе сечений или неравномерной расстановке.
                let i = profile.partition_point(|p| p[0] < 0.5);
                let [a, b] = [profile[i - 1], profile[i]];
                let mid = a[1] + (b[1] - a[1]) * (0.5 - a[0]) / (b[0] - a[0]);
                if (b[0] - 0.5).abs() < 1e-10 {
                    profile[i][0] = 0.5;
                } else if (a[0] - 0.5).abs() < 1e-10 {
                    profile[i - 1][0] = 0.5;
                } else {
                    profile.insert(i, [0.5, mid]);
                }
                d.edge_z = [profile[0][1], mid, profile[profile.len() - 1][1]];
                d.profile = profile;
                d.straight = true;
            }
        }
        if next.bindings.is_empty() {
            next.validate()?;
        } else {
            next.refit_bound()?;
        }
        Ok(next)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::{is_watertight, loft};

    fn ladoga() -> Hull {
        Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/ladoga.json"
        ))
        .unwrap()
    }
    fn curve(line: Line) -> LinesEdit {
        LinesEdit {
            line,
            range: [0, 16],
            handles: [[0., 0.], [1. / 3., 0.], [2. / 3., 0.], [1., 1.]],
        }
    }

    #[test]
    fn displacement_follows_distance_and_not_station_number() {
        let mut h = ladoga();
        h.frames[8].station = 1.;
        let first = h.with_lines(curve(Line::Sheer)).unwrap();
        let delta = (25_f64 / 48.).powi(3);
        assert!((first.frames[8].section[5].y - 4.6 - delta).abs() < 1e-10);
        assert_eq!(first.decks[0], h.decks[0]);
        assert_eq!(first.frames[8].section[0], h.frames[8].section[0]);
        assert!(is_watertight(&first.decks[1].mesh_on(Some(&first))));
        for f in &first.frames {
            assert!((first.decks[1].edge_height(f.station) - f.section[5].y).abs() < 1e-10);
        }
        let second = first.with_lines(curve(Line::Sheer)).unwrap();
        assert!((second.decks[1].edge_z[2] - 6.6).abs() < 1e-10);
        let mut c = curve(Line::Breadth);
        c.handles = [[0., 0.], [0.12, 12.], [0.68, 68.], [1., 100.]];
        assert!((c.sample(0.7) - 70.).abs() < 1e-10);
    }

    #[test]
    fn local_section_weights_keep_ends_and_centerline() {
        let mut h = ladoga();
        for p in &mut h.frames[16].section {
            p.x = 0.;
        }
        h.refine_lofted_sections().unwrap();
        for (line, row) in [(Line::Flare, 10), (Line::Bilge, 4), (Line::Breadth, 6)] {
            let mut c = curve(line);
            c.range = [4, 12];
            c.handles = [[0., 0.], [0.25, 20.], [0.75, 20.], [1., 0.]];
            let out = h.with_lines(c).unwrap();
            assert_eq!(h.frames[..=4], out.frames[..=4]);
            assert_eq!(h.frames[12..], out.frames[12..]);
            let p = &out.frames[8].section;
            assert!((p[row].x / h.frames[8].section[row].x - 1.15).abs() < 1e-10);
            assert_eq!(p[row].x, -p[22 - row].x);
            if matches!(line, Line::Bilge) {
                assert_eq!(p[10], h.frames[8].section[10]);
            }
            assert!(is_watertight(&loft(&out, 24).unwrap()));
        }
        assert!(h.with_lines(curve(Line::Sheer)).unwrap().sharp_bow());
    }

    #[test]
    fn invalid_handles_and_collapsing_sheer_are_rejected() {
        let h = ladoga();
        let mut c = curve(Line::Sheer);
        c.handles[3][1] = -6.;
        assert!(h.with_lines(c).is_err());
        c.handles[1][0] = 0.8;
        c.handles[3][1] = 0.2;
        assert!(h.with_lines(c).is_err());
        c.range = [0, usize::MAX];
        assert!(h.with_lines(c).is_err());
        assert_eq!(h, ladoga());
    }
}
