//! Крепёж по координатам листа. Контур, масса и расчёт опираются на один чертёж.
use super::Hull;
use crate::{hydrostatics::Vec3, materials::Material, CoreError, Result};
use serde::{Deserialize, Serialize};
use std::f64::consts::PI;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Rivets {
    pub diameter_mm: u16,
    pub pitch_mm: u16,
    pub rows: u8,
    pub strap_mm: u8,
    /// Поперёк пояса от начала ребра к концу, от 0 до 1.
    pub v: f64,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub spots: Vec<[f64; 2]>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Joint {
    #[serde(skip)]
    pub grips: Option<Box<crate::structure::Fasteners>>,
    pub key: usize,
    pub diameter: f64,
    pub plate: f64,
    pub thickness: f64,
    pub width: f64,
    pub ends: [[f64; 3]; 2],
    pub center: [f64; 3],
    pub net_area: f64,
    pub mass: f64,
    pub pin_n: f64,
    pub limit_n: f64,
    /// Позиция и наружная нормаль. Одиночные точки идут после рядов.
    pub pins: Vec<[[f64; 3]; 2]>,
    pub regular: usize,
    /// Индексы дополнительных стержней, проходящих и сквозь накладку.
    pub through_strap: Vec<usize>,
    pub faces: Vec<[[f64; 3]; 3]>,
    pub force_n: f64,
    pub failed_at: Option<f64>,
    pub impact_at: Option<f64>,
}

impl Hull {
    pub fn rivet_layout(&self) -> Result<Vec<Joint>> {
        let mut result = Vec::new();
        let mut count = 0;
        for (&key, design) in &self.rivets {
            let item = design.layout(self, key)?;
            count += item.pins.len();
            if count > 100_000 {
                return Err(CoreError::Invalid(
                    "более 100 000 заклёпок на одном корпусе",
                ));
            }
            result.push(item);
        }
        Ok(result)
    }
}

impl Rivets {
    pub fn layout(&self, h: &Hull, key: usize) -> Result<Joint> {
        let bay = key / 11;
        let row = key % 11;
        let bad = CoreError::Invalid("для клёпки нужен целый стальной лист без вырезов");
        if h.lofted_shell != Some(true)
            || row == 5
            || bay >= h.frames.len().saturating_sub(1)
            || h.outlines.contains_key(&key)
        {
            return Err(bad);
        }
        let stride = 1usize << h.lofted_refinements.unwrap_or(0).min(2);
        let a = &h.frames[bay];
        let b = &h.frames[bay + 1];
        if a.section.len() != stride * 11 || b.section.len() != stride * 11 {
            return Err(bad);
        }
        let plate = match h.sheets.get(&key) {
            Some(&(1, mm)) if mm > 0. => mm * 0.001,
            None if a.material == Material::STEEL && b.material == Material::STEEL => {
                a.plate_thickness.min(b.plate_thickness)
            }
            _ => return Err(bad),
        };
        let rows = self.rows as usize;
        if !(16..=28).contains(&self.diameter_mm)
            || !(80..=250).contains(&self.pitch_mm)
            || self.pitch_mm < 3 * self.diameter_mm
            || rows > 5
            || !(0. ..=1.).contains(&self.v)
            || !matches!(self.strap_mm, 0 | 6 | 10 | 14)
            || self.spots.len() > 128
            || (rows == 0 && (self.spots.is_empty() || self.strap_mm != 0))
        {
            return Err(CoreError::Invalid(
                "проверьте диаметр, шаг, ряды и толщину накладки",
            ));
        }
        let d = f64::from(self.diameter_mm) * 0.001;
        let pitch = f64::from(self.pitch_mm) * 0.001;
        let t = f64::from(self.strap_mm) * 0.001;
        let length = b.station - a.station;
        let point = |side: usize, j: usize| {
            let f = &h.frames[bay + side];
            let p = f.section[(row * stride + j) % f.section.len()];
            Vec3::new(f.station, p.x, p.y)
        };
        // Равным долям v на уточнённом листе соответствуют разные длины.
        // В самом узком месте оставляем две толщины стержня до края.
        let mut narrow = f64::INFINITY;
        for k in 0..stride {
            for side in 0..2 {
                narrow = narrow.min((point(side, k + 1) - point(side, k)).norm() * stride as f64);
            }
        }
        let width = if rows == 0 {
            0.
        } else {
            (1. + 3. * rows as f64) * d
        };
        if narrow < width.max(4. * d) - 1e-10 || length < 4. * d || length > 2000. {
            return Err(CoreError::Invalid(
                "слишком узкий участок для выбранного крепежа",
            ));
        }
        let half = (0.5 * width / narrow).min(0.5);
        let middle = self.v.clamp(half, 1. - half);
        // Та же диагональ, что у loft_skin, в том числе на искривлённом борту.
        let sample = |u: f64, v: f64| {
            let along = v * stride as f64;
            let k = (along as usize).min(stride - 1);
            let f = along - k as f64;
            let origin = point(0, k);
            let (dx, dy) = if f >= u {
                (point(1, k + 1) - point(0, k + 1), point(0, k + 1) - origin)
            } else {
                (point(1, k) - origin, point(1, k + 1) - point(1, k))
            };
            [origin + u * dx + f * dy, dy.cross(&dx).normalize()]
        };
        let mut pins = Vec::new();
        let mut anchor = [0usize; 2];
        let n = 1 + ((length - 4. * d) / pitch + 1e-9).floor() as usize;
        if t > 0. && n < 2 {
            return Err(CoreError::Invalid(
                "накладке нужны крепления у обоих концов",
            ));
        }
        for r in 0..rows {
            let v = middle + (r as f64 - 0.5 * (rows - 1) as f64) * 3. * d / narrow;
            for x in 0..n {
                let u = 0.5 + (x as f64 - 0.5 * (n - 1) as f64) * pitch / length;
                pins.push(sample(u, v).map(Into::into));
                if x < n / 2 {
                    anchor[0] += 1;
                } else if x >= n.div_ceil(2) {
                    anchor[1] += 1;
                }
            }
        }
        let regular = pins.len();
        let mut through_strap = Vec::new();
        for &[u, v] in &self.spots {
            if !(0. ..=1.).contains(&u)
                || !(0. ..=1.).contains(&v)
                || u.min(1. - u) * length < 1.5 * d
                || v.min(1. - v) * narrow < 1.5 * d
            {
                return Err(CoreError::Invalid("сместите заклёпку от кромки листа"));
            }
            let p = sample(u, v);
            if pins
                .iter()
                .any(|q: &[[f64; 3]; 2]| (p[0] - Vec3::from(q[0])).norm() < 2.5 * d)
            {
                return Err(CoreError::Invalid("заклёпки слишком близко друг к другу"));
            }
            let margin = width * 0.5 - (v - middle).abs() * narrow;
            if t > 0. && margin.abs() < 1.5 * d - 1e-10 {
                return Err(CoreError::Invalid("сместите заклёпку от кромки накладки"));
            }
            if t > 0. && margin > 0. {
                through_strap.push(pins.len());
                anchor[usize::from(u >= 0.5)] += 1;
            }
            pins.push(p.map(Into::into));
        }
        let mut faces = Vec::new();
        let mut area = 0.;
        let mut moment = Vec3::zeros();
        if t > 0. {
            for k in 0..stride {
                let lo = (middle - half).max(k as f64 / stride as f64);
                let hi = (middle + half).min((k + 1) as f64 / stride as f64);
                if lo >= hi {
                    continue;
                }
                let edge = |v: f64| [0., v * stride as f64 - k as f64, 1.].map(|u| sample(u, v)[0]);
                let (p, q) = (edge(lo), edge(hi));
                for j in 0..2 {
                    for tri in [[p[j], q[j], q[j + 1]], [p[j], q[j + 1], p[j + 1]]] {
                        let [x, y, z] = tri;
                        let da = 0.5 * (y - x).cross(&(z - x)).norm();
                        if da < 1e-12 {
                            continue;
                        }
                        area += da;
                        moment += (x + y + z) * (da / 3.);
                        faces.push(tri.map(Into::into));
                    }
                }
            }
        }
        let steel = Material::STEEL;
        let shank = PI * d * d / 4.;
        // Стержень замещает металл в отверстии. Дополнительная масса двух головок.
        let heads = 1.6 * shank * d;
        let volume = area * t + heads * pins.len() as f64;
        moment *= t;
        for p in &pins {
            moment += heads * Vec3::from(p[0]);
        }
        let bearing = if t > 0. { t.min(plate) } else { plate };
        let pin_n =
            (0.6 * steel.ultimate_strength * shank).min(steel.ultimate_strength * d * bearing);
        let net_area = t * (width - rows as f64 * d);
        let limit_n = if t > 0. {
            (pin_n * anchor[0].min(anchor[1]) as f64).min(steel.ultimate_strength * net_area)
        } else {
            pin_n * pins.len() as f64
        };
        Ok(Joint {
            grips: None,
            key,
            diameter: d,
            plate,
            thickness: t,
            width,
            ends: [0., 1.].map(|u| sample(u, middle)[0].into()),
            center: (moment / volume).into(),
            net_area,
            mass: volume * steel.density,
            pin_n,
            limit_n,
            pins,
            regular,
            through_strap,
            faces,
            force_n: 0.,
            failed_at: None,
            impact_at: None,
        })
    }
}
