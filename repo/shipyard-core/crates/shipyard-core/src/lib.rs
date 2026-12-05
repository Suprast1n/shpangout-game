#![deny(unsafe_code)]
#![warn(missing_debug_implementations)]
//! # shipyard-core — физическое ядро «Шпангоут: Корпус и катастрофа»
//!
//! Движконезависимое, детерминированное ядро. Никакого рендера, никакого времени
//! системы, никакого `rand` без seed. Один тик = один и тот же результат на любой
//! машине (при одинаковом порядке операций и одинаковых f64).
//!
//! ## Системы координат (ADR-0001)
//! Корабельная СК, правая, метры:
//! * `X` — вдоль ДП в нос (носовая перпендикулярная сторона `+X`),
//! * `Y` — на правый борт,
//! * `Z` — вверх от основной плоскости (киль/базовая линия `Z = 0`).
//!
//! Сечение (шпангоут) живёт в плоскости `X = station` и описывается типом
//! [`geometry::Point2D`], где **`x` = корабельный `Y` (на правый борт),
//! `y` = корабельный `Z` (вверх)**. Т.е. точка сечения `(p.x, p.y)` на станции `s`
//! — это корабельная точка `(s, p.x, p.y)`.
//!
//! ## Единицы
//! СИ: м, м², м³, кг, Н, Н·м, Па, рад. Водоизмещение в [`hydrostatics`] — сила (Н),
//! масса — кг. Углы — радианы (в UI конвертируются в градусы).
//!
//! ## Философия верификации
//! Каждая формула покрыта тестом против аналитического эталона
//! (прямоугольная баржа, wall-sided формула, Торричелли, теория балки).
//! См. `crates/shipyard-harness` — differential harness, который печатает
//! таблицу «численно vs эталон» и падает при выходе за допуск.

pub mod error;
pub mod export;
pub mod flooding;
pub mod geometry;
pub mod hydrostatics;
pub mod materials;
pub mod simulation;
pub mod structure;
pub mod wave;

pub use error::{CoreError, Result};
pub use geometry::{loft, LoftMesh};
pub use geometry::{Frame, Hull, Point2D, SectionProperties};
pub use hydrostatics::{Hydrostatics, MassProperties, WaterPlane};
pub use wave::{Spectrum, SpectrumModel, WaveComponent, WaveField, WaveUniforms};

/// Стандартное ускорение свободного падения, м/с².
pub const GRAVITY: f64 = 9.80665;
/// Плотность морской воды, кг/м³.
pub const RHO_SEAWATER: f64 = 1025.0;
/// Плотность пресной воды, кг/м³.
pub const RHO_FRESHWATER: f64 = 1000.0;
/// Атмосферное давление, Па.
pub const P_ATM: f64 = 101_325.0;
/// Показатель адиабаты для воздушных карманов (сжатие p·V^γ = const).
pub const AIR_GAMMA: f64 = 1.4;

/// Общие константы численных методов.
pub mod numeric {
    /// Относительная погрешность сравнения геометрических величин.
    pub const GEOM_EPS: f64 = 1e-9;
    /// Максимум итераций бисекции (детерминированный лимит).
    pub const MAX_BISECT_ITERS: usize = 200;
}

pub mod prelude {
    pub use crate::error::{CoreError, Result};
    pub use crate::flooding::{Compartment, FloodingNetwork, Opening, OpeningKind, Port, Pump};
    pub use crate::geometry::{
        area, centroid, clip_half_plane, loft, section_properties, HalfPlane, LoftMesh, Point2D,
        SectionProperties,
    };
    pub use crate::hydrostatics::{
        compute, solve_float, solve_heel, solve_sinkage, Hydrostatics, IntegrationRule,
        MassProperties, SeaSurface, WaterPlane,
    };
    pub use crate::materials::Material;
    pub use crate::simulation::{FixedClock, RigidBody6, ShipWorld};
    pub use crate::structure::{BeamModel, PointLoad};
    pub use crate::wave::{Spectrum, SpectrumModel, WaveComponent, WaveField, WaveUniforms};
    pub use crate::{Frame, Hull, GRAVITY, RHO_SEAWATER};
}
