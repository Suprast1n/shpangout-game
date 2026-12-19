//! Симуляция: детерминированный фиксированный шаг, твёрдое тело 6DOF,
//! плавучесть по сечениям. Уровень 1 по roadmap (без добавленной массы и
//! Фруд–Крылова — они приходят в Фазе 2/уровне 2).

mod added_inertia;
mod blackbox;
mod body;
mod clock;
mod debris;
mod orders;
mod passing;
mod propeller;
mod replay;
mod resistance;
mod rudder;
mod session;
mod wave_drag;
mod windage;
mod world;

pub use added_inertia::AddedInertia;
pub use blackbox::{BlackBox, BlackBoxEvent, BlackBoxFrame};
pub use body::{box_inertia, RigidBody6};
pub use clock::FixedClock;
pub use debris::DebrisField;
pub use orders::{Order, OrderRecord, ScheduledOrder};
pub use passing::{PassingLoad, PassingMode, PassingTarget, PassingVessel};
pub use propeller::{InstalledDrive, Propeller, PropellerSample};
pub use wave_drag::WaveDrag;
pub use replay::{record, replay, ReplayInput, ReplayLog, ReplayVerification, ScheduledInput};
pub use resistance::HullResistance;
pub use rudder::Rudder;
pub use session::{TrialSave, WorldRecipe};
pub use windage::Windage;
pub use world::{
    Controls, Damping, HullSegment, ShipWorld, StepReport, StructuralEvent, StructureState,
};
