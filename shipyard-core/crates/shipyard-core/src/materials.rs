//! Материалы MVP: дерево / сталь / алюминий (см. SCOPE MVP).
//! Значения — игровые, но инженерно правдоподобные; все напряжения в Па.

use serde::{Deserialize, Serialize};
use std::borrow::Cow;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Material {
    pub name: Cow<'static, str>,
    /// Плотность, кг/м³.
    pub density: f64,
    /// Предел текучести, Па (σ > yield → трещина).
    pub yield_strength: f64,
    /// Предел прочности, Па (σ > ultimate → разрыв).
    pub ultimate_strength: f64,
    /// Модуль Юнга, Па (для деформаций/прогиба, v2).
    pub young: f64,
}

impl Material {
    /// Дерево (сосна/дуб вдоль волокон, игровое усреднение).
    pub const WOOD: Material = Material {
        name: Cow::Borrowed("Дерево"),
        density: 650.0,
        yield_strength: 30e6,
        ultimate_strength: 50e6,
        young: 10e9,
    };
    /// Судостроительная сталь.
    pub const STEEL: Material = Material {
        name: Cow::Borrowed("Сталь"),
        density: 7850.0,
        yield_strength: 250e6,
        ultimate_strength: 400e6,
        young: 210e9,
    };
    /// Морской алюминий (5083).
    pub const ALUMINUM: Material = Material {
        name: Cow::Borrowed("Алюминий"),
        density: 2700.0,
        yield_strength: 145e6,
        ultimate_strength: 290e6,
        young: 70e9,
    };

    pub const MVP: [Material; 3] = [Self::WOOD, Self::STEEL, Self::ALUMINUM];

    /// Коэффициент запаса относительно текучести.
    #[inline]
    pub fn utilization(&self, sigma: f64) -> f64 {
        sigma.abs() / self.yield_strength
    }
}

impl Default for Material {
    fn default() -> Self {
        Self::STEEL
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn yield_below_ultimate_for_all_mvp_materials() {
        for m in &Material::MVP {
            assert!(m.yield_strength < m.ultimate_strength, "{}", m.name);
            assert!(m.density > 0.0);
        }
    }

    #[test]
    fn utilization_is_symmetric_in_tension_and_compression() {
        let s = Material::STEEL;
        assert!((s.utilization(125e6) - 0.5).abs() < 1e-12);
        assert!((s.utilization(-125e6) - 0.5).abs() < 1e-12);
    }
}
