//! Прочность: корпус как балка переменного сечения (20–50 расчётных станций).
//!
//! Иерархия: глобальная балка → конструктивные зоны → разрушаемые соединения.
//! Никакого FEM по каждому шпангоуту: тонкостенное сечение + теория балки.
//!
//! Конвенция знаков (ADR-0002):
//! * погонная нагрузка `u(x) = плавучесть − вес`, Н/м, вверх положительна;
//! * `V(x) = ∫₀ˣ u ds` — срезающая сила;
//! * `M(x) = ∫₀ˣ V ds` — изгибающий момент, **M > 0 = провис (sagging)**,
//!   M < 0 = перегиб (hogging);
//! * `σ_палуба = −M/Z_палуба`, `σ_киль = +M/Z_киль`, растяжение положительно.

mod beam;
mod framing;
mod joints;
mod fasteners;
pub use fasteners::{Fasteners, Slit};
#[cfg(test)]
mod framing_tests;
pub use framing::MemberCheck;
mod section;

pub use beam::{
    balance_load, distribute_point_loads, shear_moment, AnalysisReport, BeamModel, BeamStation,
    DamageEvent, DamageKind, PointLoad, SectionDamage,
};
pub use section::{thin_wall_properties, thin_wall_uniform, StructuralProperties};
