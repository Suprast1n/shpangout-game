//! Силовой набор. Локальные оси профиля — длина, ширина полки, высота стенки.
//! Поворот переносит вместе с деталью и её сильную ось.
use super::{Block, Component, Stock};
use crate::{materials::Material, CoreError, Result};

#[derive(Debug, Clone, Copy)]
pub struct Profile {
    pub axes: [usize; 3],
    pub length: f64,
    pub width: f64,
    pub height: f64,
    pub area: f64,
    /// Моменты площади в локальных осях ширины и высоты, м⁴.
    pub iw: f64,
    pub ih: f64,
}
impl Stock {
    pub fn properties(self) -> Material {
        match self {
            Self::Wood => Material::WOOD,
            Self::Steel => Material::STEEL,
            Self::Aluminum => Material::ALUMINUM,
        }
    }
}

impl Component {
    pub fn is_member(self) -> bool {
        matches!(
            self,
            Self::Keel | Self::Girder | Self::Beam | Self::Webframe | Self::Pillar
        )
    }
}
impl Block {
    /// Металл — симметричный двутавр или коробчатый пиллерс. Дерево — брус.
    pub fn profile(&self) -> Result<Option<Profile>> {
        if !self.kind.is_member() {
            return Ok(None);
        }
        let axes = self
            .axes
            .map(|a| (a.unsigned_abs() as usize).wrapping_sub(1));
        let mut check = axes;
        check.sort();
        if check != [0, 1, 2] {
            return Err(CoreError::Invalid("неверная ориентация профиля"));
        }
        let dims = self.dimensions();
        let [mut length, width, height] = axes.map(|i| dims[i]);
        if self.tip != [0; 2] {
            length = length
                .hypot(f64::from(self.tip[0]) * 0.01)
                .hypot(f64::from(self.tip[1]) * 0.01);
        }
        let t = self.gauge_mm as f64 / 1000.;
        let mut p = Profile {
            axes,
            length,
            width,
            height,
            area: width * height,
            iw: width * height.powi(3) / 12.,
            ih: height * width.powi(3) / 12.,
        };
        if self.material != Stock::Wood {
            let tube = self.kind == Component::Pillar;
            if t <= 0. || height <= 2. * t || width <= if tube { 2. * t } else { t } {
                return Err(CoreError::Invalid(
                    "слишком толстая стенка для выбранного профиля",
                ));
            }
            let h = height - 2. * t;
            if tube {
                let b = width - 2. * t;
                p.area -= b * h;
                p.iw -= b * h.powi(3) / 12.;
                p.ih -= h * b.powi(3) / 12.;
            } else {
                p.area -= h * (width - t);
                p.iw -= (width - t) * h.powi(3) / 12.;
                p.ih = (2. * t * width.powi(3) + h * t.powi(3)) / 12.;
            }
        }
        Ok(Some(p))
    }
}

impl Profile {
    /// Диагональ тензора в центре призматической детали, в осях судна.
    pub fn inertia(&self, mass: f64) -> [f64; 3] {
        let [l, w, h] = self.axes;
        let mut diag = [0.; 3];
        let axial = self.length.powi(2) / 12.;
        diag[l] = mass * (self.iw + self.ih) / self.area;
        diag[w] = mass * (axial + self.iw / self.area);
        diag[h] = mass * (axial + self.ih / self.area);
        diag
    }
}
