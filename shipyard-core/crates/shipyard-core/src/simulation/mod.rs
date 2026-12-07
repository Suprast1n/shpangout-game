//! Симуляция: детерминированный фиксированный шаг, твёрдое тело 6DOF,
//! плавучесть по сечениям. Уровень 1 по roadmap (без добавленной массы и
//! Фруд–Крылова — они приходят в Фазе 2/уровне 2).

mod body;
mod clock;
mod world;

pub use body::{box_inertia, RigidBody6};
pub use clock::FixedClock;
pub use world::{Controls, Damping, ShipWorld, StepReport};
