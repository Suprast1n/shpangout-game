//! `Frame` (шпангоут) и `Hull` (корпус как набор сечений).
//!
//! Физика считает по сечениям; лофтинг между ними — только для рендера (Godot).

use super::{Point2D, SectionProperties};
use crate::error::{CoreError, Result};
use crate::materials::Material;
use serde::{Deserialize, Serialize};

pub type CompartmentId = usize;

/// Одно поперечное сечение корпуса.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Frame {
    /// Продольная координата станции X, м (0 — мидель).
    pub station: f64,
    /// Замкнутый контур сечения (срединная линия обшивки), ≥ 3 точек.
    pub section: Vec<Point2D>,
    /// Толщина обшивки, м.
    pub plate_thickness: f64,
    pub material: Material,
    /// Принадлежность отсеку (MVP: одно сечение — один основной отсек).
    pub compartment: Option<CompartmentId>,
    /// Качество шва 0..1 (влияет на локальную прочность).
    pub weld_quality: f64,
}

impl Frame {
    pub fn new(station: f64, section: Vec<Point2D>) -> Self {
        Self {
            station,
            section,
            plate_thickness: 0.010,
            material: Material::STEEL,
            compartment: None,
            weld_quality: 1.0,
        }
    }

    pub fn with_material(mut self, m: Material) -> Self {
        self.material = m;
        self
    }

    pub fn with_thickness(mut self, t: f64) -> Self {
        self.plate_thickness = t;
        self
    }

    pub fn with_compartment(mut self, id: CompartmentId) -> Self {
        self.compartment = Some(id);
        self
    }

    pub fn properties(&self) -> SectionProperties {
        super::section_properties(&self.section)
    }
}

/// Корпус однокорпусного судна (MVP).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Hull {
    #[serde(default, skip_serializing_if = "std::collections::BTreeMap::is_empty")]
    pub rivets: std::collections::BTreeMap<usize, super::Rivets>,
    #[serde(default, skip_serializing_if = "std::collections::BTreeMap::is_empty")]
    pub outlines: std::collections::BTreeMap<usize, super::Outline>,
    #[serde(default, skip_serializing_if = "is_fresh")]
    pub steel_wear: u8,
    #[serde(default, skip_serializing_if = "std::collections::BTreeMap::is_empty")]
    pub sheets: std::collections::BTreeMap<usize, (usize, f64)>,
    pub name: String,
    /// Шпангоуты, отсортированы по возрастанию `station`.
    pub frames: Vec<Frame>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub parts: Vec<super::Part>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workbench: Option<super::Workbench>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub block_hull: bool,
    /// None — старый чертёж, Some(false) — каркас, Some(true) — стальная оболочка.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lofted_shell: Option<bool>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub rib_runs: Vec<[f64;3]>,
    #[serde(default, skip_serializing_if="Vec::is_empty")]
    pub bindings: Vec<super::Binding>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub fit_walls: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub lofted_stringers: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub profiled_keel: bool,
    /// Число делений сетки контура пополам; сечения сохраняют соответствие.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lofted_refinements: Option<u8>,
    /// Два цвета: верх корпуса и подводная часть. Не участвуют в физике.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub shell_paint: Option<[String; 2]>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub decks: Vec<super::Deck>,
    /// Водоотводные створки в низких фальшбортах плоских открытых настилов.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub deck_scuppers: bool,
}

fn is_fresh(wear: &u8) -> bool {
    *wear == 0
}
impl Hull {
    pub fn new(name: impl Into<String>, mut frames: Vec<Frame>) -> Self {
        frames.sort_by(|a, b| a.station.total_cmp(&b.station));
        Self {
            name: name.into(),
            frames,
            parts: Vec::new(),
            workbench: None,
            block_hull: false,
            lofted_shell: None,
            rib_runs: vec![],
            bindings: vec![],
            fit_walls: false,
            lofted_stringers: false,
            profiled_keel: false,
            steel_wear: 0,
            rivets: Default::default(),
            outlines: Default::default(),
            sheets: Default::default(),
            lofted_refinements: None,
            shell_paint: None,
            decks: Vec::new(),
            deck_scuppers: false,
        }
    }

    /// На последней станции борта могут встретиться на ДП по линии
    /// форштевня или в вершине наклонного носа. Внутренние рамы остаются
    /// простыми кольцами положительной площади.
    pub fn sharp_bow(&self) -> bool {
        let Some(f) = self.frames.last() else { return false };
        let row = 1usize << self.lofted_refinements.unwrap_or(0).min(2);
        let p = &f.section;
        if self.lofted_shell.is_none() || p.len() != 11 * row
            || !p.iter().all(|v| v.x == 0. && v.y.is_finite())
        {
            return false;
        }
        let top = 5 * row;
        p.iter().all(|v| v.y == p[0].y)
            || (p[..=top].windows(2).all(|w| w[1].y > w[0].y)
                && p[top..=6 * row].iter().all(|q| q.y == p[top].y)
                && (1..=top).all(|i| (p[i].y - p[p.len()-i].y).abs() <= 1e-10))
    }

    /// Проверка чертежа. Ошибки формулируются так, чтобы UI показал их человеку.
    pub fn validate(&self) -> Result<()> {
        self.validate_for_water()?;
        self.rivet_layout()?;
        Ok(())
    }

    /// Крепёж проверен при загрузке и не изменяет обводы. Внутреннему
    /// шагу гидростатики не нужна повторная раскладка всех стержней.
    pub(crate) fn validate_for_water(&self) -> Result<()> {
        self.validate_base(false)?;
        self.check_rails()?;
        self.deck_beams()?;
        Ok(())
    }

    pub(super) fn validate_base(&self, refitting: bool) -> Result<()> {
        if self.outlines.iter().any(|(key, o)| {
            self.lofted_shell != Some(true)
                || key / 11 >= self.frames.len().saturating_sub(1)
                || key % 11 == 5
                || self.sheets.get(key).is_some_and(|s| s.1 == 0.)
                || !o.valid()
        }) {
            return Err(CoreError::Invalid(
                "нужен выпуклый лист и вырез строго внутри него",
            ));
        }
        if self.steel_wear > 100 {
            return Err(CoreError::Invalid("износ от 0 до 100"));
        }
        if self.sheets.iter().any(|(key, (mat, mm))| {
            self.lofted_shell != Some(true)
                || key / 11 >= self.frames.len().saturating_sub(1)
                || key % 11 == 5
                || !(1..=2).contains(mat)
                || !(0.0..=100.).contains(mm)
        }) {
            return Err(CoreError::Invalid("некорректная обшивка"));
        }
        if self.shell_paint.as_ref().is_some_and(|paint| {
            paint
                .iter()
                .any(|c| c.len() != 6 || !c.bytes().all(|b| b.is_ascii_hexdigit()))
        }) {
            return Err(CoreError::Invalid(
                "цвет корпуса должен содержать шесть цифр RGB",
            ));
        }
        if let Some(w) = &self.workbench {
            // Меняем сразу обе стороны стыка. Проверяем пересечения после подгонки.
            if refitting { w.validate_members()?; } else { w.validate()?; }
        }
        self.check_bindings()?;
        self.rib_stations()?;
        if self.fit_walls && self.lofted_shell.is_none() {return Err(CoreError::Invalid("Для подгонки стен нужны согласованные обводы"));}
        for part in &self.parts {
            part.validate()?;
        }
        if self.frames.len() < 2 {
            return Err(CoreError::TooFewPoints {
                need: 2,
                got: self.frames.len(),
            });
        }
        for w in self.frames.windows(2) {
            if !(w[1].station > w[0].station) {
                return Err(CoreError::StationsNotSorted);
            }
        }
        if self.lofted_shell.is_some()
            && (self.block_hull
                || self.lofted_refinements.unwrap_or(0) > 2
                || self.frames.len() > 128
                || self.frames[0].section.len() > 64
                || self.frames.iter().enumerate().any(|(i,f)| {
                    f.section.len() != self.frames[0].section.len()
                        || f.section.len() < 3
                        || !f.station.is_finite()
                        || !f.plate_thickness.is_finite()
                        || (!(i + 1 == self.frames.len() && self.sharp_bow())
                            && (super::signed_area(&f.section) <= 1e-8
                                || !super::shell::simple_ring(&f.section)))
                }))
        {
            return Err(CoreError::Invalid(
                "контур должен быть замкнутым, без самопересечений",
            ));
        }
        for f in &self.frames {
            if f.section.len() < 3 {
                return Err(CoreError::TooFewPoints {
                    need: 3,
                    got: f.section.len(),
                });
            }
            if f.section.iter().any(|p| !p.is_finite()) {
                return Err(CoreError::Invalid("контур шпангоута содержит NaN/inf"));
            }
            if !(f.plate_thickness > 0.0) {
                return Err(CoreError::Invalid("толщина обшивки должна быть > 0"));
            }
            if !(0.0..=1.0).contains(&f.weld_quality) {
                return Err(CoreError::Invalid(
                    "качество шва должно быть в диапазоне 0..1",
                ));
            }
        }
        if refitting && !self.rivets.is_empty() {
            self.rivet_layout()?;
        }
        self.check_decks()?;
        self.check_plant(None)
    }

    pub fn stations(&self) -> Vec<f64> {
        self.frames.iter().map(|f| f.station).collect()
    }

    /// Длина по расчётным станциям, м.
    pub fn length(&self) -> f64 {
        match (self.frames.first(), self.frames.last()) {
            (Some(a), Some(b)) => b.station - a.station,
            _ => 0.0,
        }
    }

    /// Наибольшая ширина сечения, м.
    pub fn breadth(&self) -> f64 {
        self.frames
            .iter()
            .map(|f| super::bounds(&f.section).width())
            .fold(0.0, f64::max)
    }

    /// Наибольшая высота борта (от базовой линии), м.
    pub fn depth(&self) -> f64 {
        self.frames
            .iter()
            .map(|f| super::bounds(&f.section).max.y)
            .fold(0.0, f64::max)
    }

    pub fn min_y(&self) -> f64 {
        self.frames
            .iter()
            .map(|f| super::bounds(&f.section).min.y)
            .fold(f64::INFINITY, f64::min)
    }

    /// Полный замкнутый объём корпуса (запас плавучести), м³, правило трапеций.
    pub fn enclosed_volume(&self) -> f64 {
        let xs = self.stations();
        let areas: Vec<f64> = self
            .frames
            .iter()
            .map(|f| super::area(&f.section))
            .collect();
        crate::hydrostatics::integrate(&xs, &areas, crate::hydrostatics::IntegrationRule::Trapezoid)
            .unwrap_or(0.0)
    }

    /// Прямоугольная баржа — эталонный объект всех differential-тестов.
    /// `stations` — число расчётных станций (равномерно от −L/2 до +L/2).
    pub fn barge(name: &str, length: f64, breadth: f64, depth: f64, stations: usize) -> Self {
        let n = stations.max(2);
        let section = vec![
            Point2D::new(-breadth / 2.0, 0.0),
            Point2D::new(breadth / 2.0, 0.0),
            Point2D::new(breadth / 2.0, depth),
            Point2D::new(-breadth / 2.0, depth),
        ];
        let frames = (0..n)
            .map(|i| {
                let t = i as f64 / (n - 1) as f64;
                let x = -length / 2.0 + length * t;
                Frame::new(x, section.clone())
            })
            .collect();
        Self::new(name, frames)
    }

    /// Чертеж → JSON (save) и обратно (load). Формат стабилен с Фазы 0.
    pub fn to_json(&self) -> serde_json::Result<String> {
        serde_json::to_string_pretty(self)
    }

    pub fn from_json(s: &str) -> serde_json::Result<Self> {
        let mut hull: Self = serde_json::from_str(s)?;
        hull.rebuild_blocks().map_err(serde::de::Error::custom)?;
        Ok(hull)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn barge_geometry_matches_input() {
        let h = Hull::barge("Баржа", 20.0, 6.0, 3.0, 11);
        h.validate().unwrap();
        assert_eq!(h.frames.len(), 11);
        assert!((h.length() - 20.0).abs() < 1e-12);
        assert!((h.breadth() - 6.0).abs() < 1e-12);
        assert!((h.depth() - 3.0).abs() < 1e-12);
        // Эталон: полный объём баржи = L·B·D.
        assert!((h.enclosed_volume() - 20.0 * 6.0 * 3.0).abs() < 1e-9);
    }

    #[test]
    fn validate_rejects_bad_blueprints() {
        let mut h = Hull::barge("x", 10.0, 4.0, 2.0, 3);
        h.frames[1].station = h.frames[0].station;
        assert_eq!(h.validate(), Err(CoreError::StationsNotSorted));

        let mut h2 = Hull::barge("x", 10.0, 4.0, 2.0, 3);
        h2.frames[0].plate_thickness = 0.0;
        assert!(h2.validate().is_err());

        let h3 = Hull::new("пусто", vec![]);
        assert!(h3.validate().is_err());
    }

    #[test]
    fn json_roundtrip_is_lossless() {
        let h = Hull::barge("Баржа-1", 20.0, 6.0, 3.0, 5);
        let json = h.to_json().unwrap();
        let back = Hull::from_json(&json).unwrap();
        assert_eq!(h, back);
    }
}
