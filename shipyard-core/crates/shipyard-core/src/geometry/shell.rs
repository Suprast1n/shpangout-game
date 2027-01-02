//! Каркас по станциям и устанавливаемая стальная обшивка.
use super::{loft, loft_skin, Frame, Hull, Point2D};
use crate::{CoreError, Result};
use serde::Deserialize;

#[derive(Debug, Deserialize)]
pub struct ShellSeed {
    pub x0: f64,
    pub length: f64,
    pub z: f64,
    pub height: f64,
    pub stern: f64,
    pub beam: f64,
    pub bow: f64,
    pub count: usize,
}

impl Hull {
    /// Отдельный режим для нового каркаса. Существующие проектные корпуса
    /// сохраняют старую условную загрузку, а блочные — старый расчёт.
    pub fn shape_shell(&mut self, seed: ShellSeed) -> Result<()> {
        if !self.block_hull
            || self
                .workbench
                .as_ref()
                .map_or(true, |w| w.blocks.iter().any(|b| b.kind.is_solid()))
        {
            return Err(CoreError::Invalid(
                "форму начинают на стапеле без блочной обшивки",
            ));
        }
        let ShellSeed {
            x0,
            length,
            z,
            height,
            stern,
            beam,
            bow,
            count,
        } = seed;
        let w = self
            .workbench
            .as_ref()
            .ok_or(CoreError::Invalid("нет данных стапеля"))?;
        let [dx, dy, dz] = w.bounds.map(|x| f64::from(x) / 100.);
        if [x0, length, z, height, stern, beam, bow]
            .iter()
            .any(|x| !x.is_finite())
            || !(3..=128).contains(&count)
            || length < 0.4
            || height < 0.7
            || stern.min(beam).min(bow) < 0.1
            || stern.max(beam).max(bow) > dy
            || z < 0.
            || z + height > dz
            || x0 < -dx / 2.
            || x0 + length > dx / 2.
        {
            return Err(CoreError::Invalid(
                "проверьте размер и положение каркаса на стапеле",
            ));
        }
        self.frames = (0..count)
            .map(|i| {
                let t = i as f64 / (count - 1) as f64;
                let u = (2. * t - 1.).abs();
                let end = if t < 0.5 { stern } else { bow };
                let b = 0.5 * (beam + (end - beam) * u * u);
                let section = [
                    (0., 0.),
                    (0.50, 0.04),
                    (0.80, 0.15),
                    (0.96, 0.36),
                    (1., 0.66),
                    (0.98, 1.),
                    (-0.98, 1.),
                    (-1., 0.66),
                    (-0.96, 0.36),
                    (-0.80, 0.15),
                    (-0.50, 0.04),
                ]
                .into_iter()
                .map(|(y, h)| Point2D::new(y * b, z + h * height))
                .collect();
                Frame::new(x0 + t * length, section)
            })
            .collect();
        self.block_hull = false;
        self.lofted_shell = Some(false);
        self.validate()
    }

    /// Первые две станции по половине сечения, обведённой игроком.
    /// Шесть точек дают 11 рёбер: ряд 5 остаётся открытой кромкой палубы.
    pub fn trace_shell(&mut self, x0: f64, pitch: f64, half: &[Point2D]) -> Result<()> {
        let w = self
            .workbench
            .as_ref()
            .ok_or(CoreError::Invalid("нет данных стапеля"))?;
        if !self.block_hull
            || !self.frames.is_empty()
            || !w.blocks.is_empty()
            || !self.parts.is_empty()
        {
            return Err(CoreError::Invalid("сначала откройте пустой стапель"));
        }
        let [dx, dy, dz] = w.bounds.map(|x| f64::from(x) / 100.);
        if !x0.is_finite()
            || !pitch.is_finite()
            || pitch < 0.05
            || x0 < -dx / 2.
            || x0 + pitch > dx / 2.
        {
            return Err(CoreError::Invalid(
                "обе станции должны быть в пределах стапеля, шпация от 5 см",
            ));
        }
        if half.len() != 6
            || half[0].x != 0.
            || half
                .iter()
                .any(|p| !p.is_finite() || p.y < 0. || p.y > dz || p.x > dy / 2.)
            || half[1..].iter().any(|p| p.x <= 0.)
            || half
                .windows(2)
                .any(|p| p[1].y < p[0].y || (p[1] - p[0]).length() < 1e-8)
        {
            return Err(CoreError::Invalid("нужны 6 точек в пределах стапеля: от киля на осевой к верхней кромке правого борта"));
        }
        let section = super::mirror_starboard_half(half);
        let mut traced = self.clone();
        traced.frames = vec![
            Frame::new(x0, section.clone()),
            Frame::new(x0 + pitch, section),
        ];
        traced.block_hull = false;
        traced.lofted_shell = Some(false);
        traced.profiled_keel = true;
        traced.validate()?;
        *self = traced;
        Ok(())
    }

    /// Raise the floor at each station while keeping the deck edge fixed.
    pub fn profile_keel(&mut self, rise: &[f64]) -> Result<()> {
        if self.lofted_shell != Some(false)
            || rise.len() != self.frames.len()
            || rise.iter().any(|v| !(0.0..=0.95).contains(v))
            || self.frames.iter().any(|f| f.section.len() != 11)
        {
            return Err(CoreError::Invalid("проверьте профиль киля"));
        }
        for (f, &k) in self.frames.iter_mut().zip(rise) {
            let top = f.section[5].y;
            for p in &mut f.section {
                p.y += (top - p.y) * k;
            }
        }
        self.profiled_keel = true;
        self.validate()
    }

    pub fn even_frame_spacing(&mut self) -> Result<()> {
        if self.lofted_shell.is_none() || self.frames.len() < 3 {
            return Err(CoreError::Invalid(
                "для выравнивания нужно не меньше трёх шпангоутов",
            ));
        }
        let count = self.frames.len() - 1;
        let start = self.frames[0].station;
        let pitch = (self.frames[count].station - start) / count as f64;
        if pitch < 0.05 {
            return Err(CoreError::Invalid(
                "для этих шпангоутов не хватает длины корпуса",
            ));
        }
        for (i, f) in self.frames.iter_mut().enumerate().take(count).skip(1) {
            f.station = start + pitch * i as f64;
        }
        Ok(())
    }

    /// Автоматическая вставка в самый длинный пролёт, с интерполяцией
    /// обоих контуров. Повторное нажатие не дробит один и тот же пролёт.
    pub fn add_frame_in_largest_gap(&mut self) -> Result<()> {
        if self.frames.len() < 2 || self.frames.len() >= 128 {
            return Err(CoreError::Invalid(
                "нужно от 2 до 127 шпангоутов для вставки",
            ));
        }
        let i = (1..self.frames.len()).fold(1, |a, b| {
            let span = |j: usize| self.frames[j].station - self.frames[j - 1].station;
            if span(b) > span(a) + 1e-8 {
                b
            } else {
                a
            }
        });
        let x = (self.frames[i - 1].station + self.frames[i].station) * 0.5;
        self.insert_station(x)
    }

    /// Interpolate between stations or continue the nearest end as a parallel section.
    pub fn insert_station(&mut self, x: f64) -> Result<()> {
        if !x.is_finite() || !(2..128).contains(&self.frames.len()) {
            return Err(CoreError::Invalid(
                "проверьте координату и число шпангоутов",
            ));
        }
        let i = self.frames.partition_point(|f| f.station < x);
        if self
            .frames
            .iter()
            .any(|f| (f.station - x).abs() < 0.05 - 1e-9)
        {
            return Err(CoreError::Invalid("минимальная шпация 5 см"));
        }
        let mut f = self.frames[i.saturating_sub(1)].clone();
        if i == 0 || i == self.frames.len() {
            if let Some(w) = &self.workbench {
                if x.abs() > f64::from(w.bounds[0]) / 200. {
                    return Err(CoreError::Invalid("оконечность за пределами стапеля"));
                }
            }
        } else {
            let b = &self.frames[i];
            let t = (x - f.station) / (b.station - f.station);
            if f.section.len() != b.section.len() {
                return Err(CoreError::Invalid("разное число точек на сечениях"));
            }
            for (p, q) in f.section.iter_mut().zip(&b.section) {
                *p = p.lerp(*q, t);
            }
            f.plate_thickness += t * (b.plate_thickness - f.plate_thickness);
            f.weld_quality += t * (b.weld_quality - f.weld_quality);
        }
        f.station = x;
        if self.outlines.keys().any(|key| key / 11 + 1 == i) {
            return Err(CoreError::Invalid(
                "сначала сбросьте контур листа в этом пролёте",
            ));
        }
        if self.rivets.keys().any(|k| k / 11 + 1 == i) {
            return Err(CoreError::Invalid(
                "перед разрезом снимите крепёж в этом пролёте",
            ));
        }
        self.rivets = std::mem::take(&mut self.rivets)
            .into_iter()
            .map(|(k, v)| (if k / 11 >= i { k + 11 } else { k }, v))
            .collect();
        self.outlines = std::mem::take(&mut self.outlines)
            .into_iter()
            .map(|(key, v)| (if key / 11 >= i { key + 11 } else { key }, v))
            .collect();
        if !self.sheets.is_empty() {
            let old = std::mem::take(&mut self.sheets);
            for (key, v) in old {
                let bay = key / 11;
                if bay < i {
                    self.sheets.insert(key, v);
                }
                if bay + 1 >= i {
                    self.sheets.insert(key + 11, v);
                }
            }
        }
        self.frames.insert(i, f);
        Ok(())
    }

    /// Один мягкий проход лекалом по существующей геометрии, а не по нормалям.
    /// Концы, киль по высоте и кромка палубы остаются заданными проектировщиком.
    pub fn fair_lofted_shell(&mut self) -> Result<()> {
        self.validate()?;
        if self.lofted_shell.is_none() || self.frames.len() < 3 {
            return Err(CoreError::Invalid(
                "для сглаживания нужны минимум три шпангоута каркаса",
            ));
        }
        let original = self.frames.clone();
        let top_lo = 5 << self.lofted_refinements.unwrap_or(0);
        let top_hi = 6 << self.lofted_refinements.unwrap_or(0);
        let last = original.len() - 1;
        // Вычисляем все новые точки по одному снимку. Если пользователь
        // создал сложный контур, пробуем меньший сдвиг, не портя чертёж.
        for strength in [1., 0.5, 0.25, 0.125] {
            for i in 1..last {
                let (aft, f, fore) = (&original[i - 1], &original[i], &original[i + 1]);
                let t = (f.station - aft.station) / (fore.station - aft.station);
                let out = &mut self.frames[i];
                out.station =
                    f.station + ((aft.station + fore.station) * 0.5 - f.station) * 0.12 * strength;
                for (j, p) in f.section.iter().enumerate() {
                    if j == 0 || (top_lo..=top_hi).contains(&j) {
                        out.section[j] = *p;
                        continue;
                    }
                    let n = f.section.len();
                    let smooth_x = aft.section[j].lerp(fore.section[j], t);
                    let smooth_ring = f.section[(j + n - 1) % n].lerp(f.section[(j + 1) % n], 0.5);
                    out.section[j] = p
                        .lerp(smooth_x, 0.42 * strength)
                        .lerp(smooth_ring, 0.13 * strength);
                }
            }
            if self.validate().is_ok() && loft(self, 24).is_ok() {
                return Ok(());
            }
        }
        self.frames = original;
        Err(CoreError::Invalid(
            "контур слишком сложный для автоматического сглаживания",
        ))
    }

    pub fn refine_lofted_sections(&mut self) -> Result<()> {
        self.validate()?;
        let level = self.lofted_refinements.unwrap_or(0);
        if self.lofted_shell.is_none() || level >= 2 || self.frames[0].section.len() > 32 {
            return Err(CoreError::Invalid(
                "дополнительные точки доступны для каркаса, максимум 64 на сечение",
            ));
        }
        // Добавляем ручки на существующих рёбрах синхронно: каждый индекс
        // остаётся связан со своим рядом на соседних станциях.
        for f in &mut self.frames {
            let section = &f.section;
            f.section = (0..section.len())
                .flat_map(|i| {
                    let (a, b) = (section[i], section[(i + 1) % section.len()]);
                    [a, a.lerp(b, 0.5)]
                })
                .collect();
        }
        self.lofted_refinements = Some(level + 1);
        Ok(())
    }

    pub fn lofted_member_load(&self) -> (f64, [f64; 3]) {
        if self.lofted_shell.is_none() {
            return (0., [0.; 3]);
        }
        let mut mass = 0.;
        let mut moment = [0.; 3];
        let mut segment = |a: [f64; 3], b: [f64; 3], side: f64| {
            let a = crate::hydrostatics::Vec3::from(a);
            let b = crate::hydrostatics::Vec3::from(b);
            let m = (b - a).norm() * side * side * crate::materials::Material::STEEL.density;
            mass += m;
            for (sum, p) in moment.iter_mut().zip((a + b).iter()) {
                *sum += m * p * 0.5;
            }
        };
        for [a,b] in self.rib_lines() {
            segment(a,b,0.04);
        }
        for (i, f) in self.frames.iter().enumerate() {
            let pt = |p: Point2D| [f.station, p.x, p.y];
            if self.rib_runs.is_empty() && !self.has_arch() && !(i+1 == self.frames.len() && self.sharp_bow()) {
                for j in 0..f.section.len() {
                    segment(
                        pt(f.section[j]),
                        pt(f.section[(j + 1) % f.section.len()]),
                        0.04,
                    );
                }
            }
            if self.profiled_keel {
                let bottom = pt(f.section[0]);
                if i > 0 {
                    let aft = &self.frames[i - 1];
                    let p = aft.section[0];
                    segment([aft.station, p.x, p.y], bottom, 0.10);
                }
                if i == 0 || i + 1 == self.frames.len() {
                    let j = 5 << self.lofted_refinements.unwrap_or(0);
                    if let (Some(a), Some(b)) = (
                        f.section.get(j),
                        f.section
                            .get(j + (1 << self.lofted_refinements.unwrap_or(0))),
                    ) {
                        segment(bottom, pt(a.lerp(*b, 0.5)), 0.10);
                    }
                }
            }
            if self.lofted_stringers && i > 0 {
                let aft = &self.frames[i - 1];
                for row in [2, 4, 7, 9] {
                    let j = row << self.lofted_refinements.unwrap_or(0);
                    let (Some(a), Some(b)) = (aft.section.get(j), f.section.get(j)) else {
                        continue;
                    };
                    segment([aft.station, a.x, a.y], pt(*b), 0.035);
                }
            }
        }
        (mass, moment)
    }

    /// Площадь каждого треугольника фактической обшивки × толщина × плотность.
    /// Пропорции по станциям те же, что у оболочки в Godot, включая заглушки.
    pub fn lofted_shell_load(&self) -> (f64, [f64; 3]) {
        if self.lofted_shell != Some(true) {
            return (0., [0.; 3]);
        }
        let Ok(mesh) = loft_skin(self, 24) else {
            return (0., [0.; 3]);
        };
        let n = self.frames[0].section.len();
        let sigma = |i: usize| {
            let f = &self.frames[i / n];
            f.plate_thickness * f.material.density
        };
        let mut mass = 0.;
        let mut moment = [0.; 3];
        for (face, t) in mesh.indices.chunks_exact(3).enumerate() {
            let src = mesh
                .sources
                .get(face)
                .copied()
                .unwrap_or([t[0], t[1], t[2]]);
            let [ia, ib, ic] = [t[0], t[1], t[2]].map(|i| i as usize);
            let [a, b, c] = [ia, ib, ic].map(|i| crate::hydrostatics::Vec3::from(mesh.vertices[i]));
            let m = (b - a).cross(&(c - a)).norm()
                * 0.5
                * self.sheet_density(&src).unwrap_or_else(|| {
                    (sigma(src[0] as usize) + sigma(src[1] as usize) + sigma(src[2] as usize)) / 3.
                });
            mass += m;
            for (sum, p) in moment.iter_mut().zip((a + b + c).iter()) {
                *sum += m * p / 3.;
            }
        }
        if let Ok(items) = self.fixtures() {
            for f in items.values() {
                let density = match f.kind {
                    2 => 2500.,
                    3 => 7850.,
                    _ => 0.,
                } * f.mm
                    * 0.001;
                mass += density * f.area;
                for (sum, m) in moment.iter_mut().zip(f.moment.iter()) {
                    *sum += density * m;
                }
            }
        }
        if let Ok(joints) = self.rivet_layout() {
            for joint in joints {
                mass += joint.mass;
                for (sum, p) in moment.iter_mut().zip(joint.center) {
                    *sum += joint.mass * p;
                }
            }
        }
        // Тонкостенная оболочка; при различной толщине соседних станций
        // треугольник получает среднюю поверхностную плотность.
        (mass, moment)
    }
}

fn turn(a: Point2D, b: Point2D, c: Point2D) -> f64 {
    (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
}

pub(super) fn simple_ring(points: &[Point2D]) -> bool {
    let n = points.len();
    let on = |a: Point2D, b: Point2D, p: Point2D| {
        turn(a, b, p).abs() <= 1e-10
            && p.x >= a.x.min(b.x) - 1e-10
            && p.x <= a.x.max(b.x) + 1e-10
            && p.y >= a.y.min(b.y) - 1e-10
            && p.y <= a.y.max(b.y) + 1e-10
    };
    for i in 0..n {
        let j = (i + 1) % n;
        let (a, b) = (points[i], points[j]);
        if (b - a).length() < 1e-6 {
            return false;
        }
        for k in i + 1..n {
            let l = (k + 1) % n;
            if k == j || l == i {
                continue;
            }
            let (c, d) = (points[k], points[l]);
            // После дробления прямого пояса знаки почти нулевых
            // определителей ненадёжны. Разнесённые отрезки не пересекаются.
            if a.x.max(b.x) + 1e-10 < c.x.min(d.x)
                || c.x.max(d.x) + 1e-10 < a.x.min(b.x)
                || a.y.max(b.y) + 1e-10 < c.y.min(d.y)
                || c.y.max(d.y) + 1e-10 < a.y.min(b.y)
            {
                continue;
            }
            let (u, v, w, t) = (turn(a, b, c), turn(a, b, d), turn(c, d, a), turn(c, d, b));
            if ((u > 0.) != (v > 0.) && (w > 0.) != (t > 0.))
                || on(a, b, c)
                || on(a, b, d)
                || on(c, d, a)
                || on(c, d, b)
            {
                return false;
            }
        }
    }
    true
}

pub(super) fn cap(points: &[Point2D]) -> Result<Vec<[usize; 3]>> {
    let mut ring: Vec<usize> = (0..points.len()).collect();
    let mut triangles = Vec::new();
    while ring.len() > 3 {
        let n = ring.len();
        let Some(k) = (0..n).find(|&i| {
            let [a, b, c] = [ring[(i + n - 1) % n], ring[i], ring[(i + 1) % n]];
            turn(points[a], points[b], points[c]) > 1e-12
                && ring.iter().all(|&p| {
                    p == a
                        || p == b
                        || p == c
                        || (turn(points[a], points[b], points[p]) < -1e-12
                            || turn(points[b], points[c], points[p]) < -1e-12
                            || turn(points[c], points[a], points[p]) < -1e-12)
                })
        }) else {
            return Err(CoreError::Invalid("не удалось закрыть окончание корпуса"));
        };
        triangles.push([ring[(k + n - 1) % n], ring[k], ring[(k + 1) % n]]);
        ring.remove(k);
    }
    triangles.push([ring[0], ring[1], ring[2]]);
    Ok(triangles)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{flooding::FloodingNetwork, geometry::is_watertight, hydrostatics::design_float};

    #[test]
    fn trace_shell_makes_two_matching_frames_or_leaves_the_yard_unchanged() {
        let mut h = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/empty.json"
        ))
        .unwrap();
        let half = [
            Point2D::new(0., 0.),
            Point2D::new(0.7, 0.),
            Point2D::new(1.2, 0.25),
            Point2D::new(1.5, 0.65),
            Point2D::new(1.6, 1.2),
            Point2D::new(1.5, 2.),
        ];
        let before = h.clone();
        assert!(h.trace_shell(19., 2., &half).is_err());
        assert_eq!(h, before);
        assert!(h.trace_shell(0., 1., &half[..5]).is_err());
        assert_eq!(h, before);
        h.trace_shell(-2., 1.5, &half).unwrap();
        assert_eq!(h.stations(), [-2., -0.5]);
        assert_eq!(h.frames[0].section.len(), 11);
        assert_eq!(h.frames[0].section, h.frames[1].section);
        assert_eq!(h.frames[0].section[7], Point2D::new(-1.6, 1.2));
        assert_eq!(h.lofted_shell, Some(false));
        assert!(h.profiled_keel);
        assert!(!h.block_hull);
        assert!(h.trace_shell(0., 1., &half).is_err());
        h.validate().unwrap();
        h.add_frame_in_largest_gap().unwrap();
        assert_eq!(h.frames.len(), 3);
    }

    #[test]
    fn fairing_reduces_a_kink_in_the_shape_itself_and_keeps_reference_edges() {
        let mut h = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/empty.json"
        ))
        .unwrap();
        h.shape_shell(ShellSeed {
            x0: -6.,
            length: 12.,
            z: 0.3,
            height: 2.5,
            stern: 3.5,
            beam: 5.,
            bow: 0.7,
            count: 7,
        })
        .unwrap();
        h.lofted_shell = Some(true);
        h.frames[3].section[3].x += 0.75;
        h.frames[3].section[8].x -= 0.75;
        let old = h.frames.clone();
        let kink =
            |v: &[Frame]| (v[3].section[3].x - (v[2].section[3].x + v[4].section[3].x) * 0.5).abs();
        let volume = h.enclosed_volume();
        h.fair_lofted_shell().unwrap();
        assert_eq!(h.frames[0], old[0]);
        assert_eq!(h.frames[6], old[6]);
        for (f, before) in h.frames.iter().zip(&old) {
            for j in [0, 5, 6] {
                assert_eq!(f.section[j], before.section[j]);
            }
        }
        assert!(kink(&h.frames) < kink(&old));
        assert!((h.enclosed_volume() - volume).abs() > 1e-6);
        assert!(is_watertight(&loft(&h, 24).unwrap()));
    }

    #[test]
    fn more_control_points_keep_stations_volume_and_stringers() {
        let mut h = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/empty.json"
        ))
        .unwrap();
        h.shape_shell(ShellSeed {
            x0: -6.,
            length: 12.,
            z: 0.3,
            height: 2.5,
            stern: 3.5,
            beam: 5.,
            bow: 0.7,
            count: 7,
        })
        .unwrap();
        h.lofted_shell = Some(true);
        h.lofted_stringers = true;
        let stations = h.stations();
        let original = h.frames[3].section.clone();
        let original_volume = h.enclosed_volume();
        let original_structure = h.lofted_member_load().0;
        for level in 1..=2 {
            h.refine_lofted_sections().unwrap();
            let closed = loft(&h, 24).unwrap();
            let skin = loft_skin(&h, 24).unwrap();
            assert!(is_watertight(&closed));
            assert_eq!(
                closed.triangle_count() - skin.triangle_count(),
                2 * (h.frames.len() - 1) * (1 << level)
            );
            assert_eq!(h.frames[3].section.len(), original.len() << level);
            assert_eq!(h.stations(), stations);
            for (i, p) in original.iter().enumerate() {
                assert_eq!(*p, h.frames[3].section[i << level]);
            }
            assert!((h.lofted_member_load().0 - original_structure).abs() < 1e-8);
            assert!((h.enclosed_volume() - original_volume).abs() < 1e-8);
        }
        assert!(h.refine_lofted_sections().is_err());
    }

    #[test]
    fn missing_sheet_changes_mesh_mass_and_local_inflow() {
        let mut h = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/empty.json"
        ))
        .unwrap();
        h.shape_shell(ShellSeed {
            x0: -15.,
            length: 30.,
            z: 0.3,
            height: 2.5,
            stern: 0.8,
            beam: 5.,
            bow: 1.2,
            count: 21,
        })
        .unwrap();
        h.lofted_shell = Some(true);
        let full = loft_skin(&h, 24).unwrap().indices.len();
        let initial = h.lofted_shell_load().0;
        h.edit_sheet(9, 0, 1, 0.).unwrap();
        assert_eq!(loft_skin(&h, 24).unwrap().indices.len(), full - 6);
        assert!(h.lofted_shell_load().0 < initial);
        let mut net = FloodingNetwork::from_design(&h, 1.).unwrap();
        net.step(1. / 120.);
        assert!(net.total_water() > 0.);
        h.edit_sheet(9, 0, 1, 8.).unwrap();
        let steel = h.lofted_shell_load().0;
        h.edit_sheet(9, 0, 2, 8.).unwrap();
        assert!(h.lofted_shell_load().0 < steel);
        assert_eq!(loft_skin(&h, 24).unwrap().indices.len(), full);
        let mut closed = FloodingNetwork::from_design(&h, 1.).unwrap();
        closed.step(1. / 120.);
        assert_eq!(closed.total_water(), 0.);
        h.edit_sheet(9, 0, 1, 0.).unwrap();
        h.insert_station(-0.75).unwrap();
        assert_eq!(h.sheet_holes().unwrap().len(), 4);
        h.refine_lofted_sections().unwrap();
        assert_eq!(h.sheet_holes().unwrap().len(), 8);
    }

    #[test]
    fn keel_follows_stations_without_moving_deck() {
        let mut h = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/empty.json"
        ))
        .unwrap();
        h.shape_shell(ShellSeed {
            x0: -15.,
            length: 30.,
            z: 0.3,
            height: 2.5,
            stern: 0.8,
            beam: 5.,
            bow: 1.2,
            count: 21,
        })
        .unwrap();
        let old = h.clone();
        let mut rise = vec![0.; 21];
        rise[20] = 0.8;
        assert!(h.profile_keel(&rise[..20]).is_err());
        h.profile_keel(&rise).unwrap();
        assert_eq!(h.frames[20].section[5], old.frames[20].section[5]);
        assert!((h.frames[20].section[0].y - 2.3).abs() < 1e-8);
        assert!(h.enclosed_volume() < old.enclosed_volume());
        assert!(h.lofted_member_load().0 > old.lofted_member_load().0);
        assert!(
            Hull::from_json(&h.to_json().unwrap())
                .unwrap()
                .profiled_keel
        );
    }

    #[test]
    fn local_stations_preserve_neighbors_and_extend_either_end() {
        let mut h = Hull::barge("test", 10., 3., 2., 3);
        let old = h.frames.clone();
        h.insert_station(-6.).unwrap();
        h.insert_station(7.).unwrap();
        h.insert_station(1.25).unwrap();
        assert_eq!(h.stations(), vec![-6., -5., 0., 1.25, 5., 7.]);
        assert_eq!(h.frames[0].section, old[0].section);
        assert_eq!(h.frames[5].section, old[2].section);
        assert!(h.insert_station(1.26).is_err());
        assert!(h.insert_station(f64::NAN).is_err());
        assert_eq!(h.frames.len(), 6);
    }

    #[test]
    fn stations_can_be_redistributed_and_new_frames_fill_gaps() {
        let mut h = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/empty.json"
        ))
        .unwrap();
        h.shape_shell(ShellSeed {
            x0: -15.,
            length: 30.,
            z: 0.3,
            height: 2.5,
            stern: 0.8,
            beam: 5.,
            bow: 1.2,
            count: 21,
        })
        .unwrap();
        // Такой чертёж оставляла старая кнопка, делящая выбранный пролёт.
        h.frames[11].station = h.frames[10].station + 0.0001;
        let old = h.to_json().unwrap();
        let contours: Vec<_> = h.frames.iter().map(|f| f.section.clone()).collect();
        let mut loaded = Hull::from_json(&old).unwrap();
        loaded.even_frame_spacing().unwrap();
        assert_eq!(loaded.length(), 30.);
        for (i, f) in loaded.frames.iter().enumerate() {
            assert_eq!(f.station, -15. + 1.5 * i as f64);
            assert_eq!(f.section, contours[i]);
        }
        let left = loaded.frames[0].section[2];
        let right = loaded.frames[1].section[2];
        loaded.add_frame_in_largest_gap().unwrap();
        assert_eq!(loaded.frames[1].section[2], left.lerp(right, 0.5));
        assert_eq!(loaded.frames[1].station, -14.25);
        for _ in 0..19 {
            loaded.add_frame_in_largest_gap().unwrap();
        }
        assert!(loaded
            .stations()
            .windows(2)
            .all(|pair| (pair[1] - pair[0] - 0.75).abs() < 1e-10));
    }

    #[test]
    fn open_shell_takes_green_water_but_a_separate_deck_can_close_it() {
        use crate::geometry::{Part, Stock, Tool};
        let mut h = Hull::barge("Открытый корпус", 10., 4., 2., 3);
        h.lofted_shell = Some(true);
        let mut open = FloodingNetwork::from_design(&h, 2.2).unwrap();
        open.step(1. / 120.);
        assert!(
            open.total_water() > 0.,
            "вода должна идти через открытую кромку"
        );
        h.parts.push(Part {
            seam_rows: 0,
            gauge_mm: None,
            kind: Tool::Floor,
            a: [-5., -2., 2.],
            b: [5., 2., 2.],
            material: Stock::Steel,
        });
        let mut closed = FloodingNetwork::from_design(&h, 2.2).unwrap();
        closed.step(1. / 120.);
        assert!(closed.total_water() > 0.);
        assert!(closed.compartments.iter().all(|c| c.weather_deck || c.water == 0.));
        assert_eq!(loft_skin(&h, 24).unwrap(), {
            h.parts.clear();
            loft_skin(&h, 24).unwrap()
        });
    }

    #[test]
    fn open_skin_matches_analytic_area_and_weight_without_deck() {
        let mut h = Hull::barge("Листовой корпус", 10., 4., 2., 3);
        h.lofted_shell = Some(true);
        assert!(is_watertight(&loft(&h, 24).unwrap()));
        let analytic_area = 10. * 4. + 2. * (10. * 2. + 4. * 2.);
        let (mass, cg_times_mass) = h.lofted_shell_load();
        assert!((mass - analytic_area * 0.01 * 7850.).abs() < 1e-8);
        assert!((cg_times_mass[2] / mass - 56. / 96.).abs() < 1e-10);
        let skin = loft_skin(&h, 24).unwrap();
        assert!(!is_watertight(&skin));
        assert!(skin
            .indices
            .chunks_exact(3)
            .all(|t| !t
                .iter()
                .all(|&i| (skin.vertices[i as usize][2] - 2.).abs() < 1e-10)));
        assert!(cg_times_mass[0].abs() < 1e-8 && cg_times_mass[1].abs() < 1e-8);
    }

    #[test]
    fn shaped_shell_preserves_keel_and_controls_draft_and_flood_volume() {
        let mut h = Hull::from_json(include_str!(
            "../../../../../shipyard-godot/blueprints/empty.json"
        ))
        .unwrap();
        h.shape_shell(ShellSeed {
            x0: -6.,
            length: 12.,
            z: 0.3,
            height: 2.5,
            stern: 3.5,
            beam: 5.,
            bow: 0.7,
            count: 7,
        })
        .unwrap();
        assert_eq!(h.lofted_shell, Some(false));
        assert!(design_float(&h).is_err());
        assert_eq!(h.lofted_shell_load().0, 0.);
        h.lofted_shell = Some(true);
        assert!(is_watertight(&loft(&h, 24).unwrap()));
        let (float, mass) = design_float(&h).unwrap();
        let original = h.enclosed_volume();
        let before = FloodingNetwork::from_design(&h, float.sinkage)
            .unwrap()
            .compartments
            .iter()
            .map(|c| c.volume())
            .sum::<f64>();
        for section in &mut h.frames[5..=6] {
            for p in &mut section.section {
                p.x *= 0.55;
            }
        }
        let (edited, updated_mass) = design_float(&h).unwrap();
        let after = FloodingNetwork::from_design(&h, edited.sinkage)
            .unwrap()
            .compartments
            .iter()
            .map(|c| c.volume())
            .sum::<f64>();
        assert!(h.enclosed_volume() < original && after < before);
        assert_ne!(float.sinkage, edited.sinkage);
        assert_ne!(mass.mass, updated_mass.mass);
        let canonical = h.to_json().unwrap();
        assert_eq!(
            Hull::from_json(&canonical).unwrap().to_json().unwrap(),
            canonical
        );
        h.lofted_stringers = true;
        assert!(design_float(&h).unwrap().1.mass > updated_mass.mass);
        let n = h.frames[6].section.len();
        h.frames[6].section.swap(2, n - 2);
        assert!(h.validate().is_err());
    }
}
