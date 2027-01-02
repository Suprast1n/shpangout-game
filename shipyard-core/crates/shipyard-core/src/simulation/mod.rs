//! Симуляция: детерминированный фиксированный шаг, твёрдое тело 6DOF,
//! плавучесть по сечениям. Уровень 1 по roadmap (без добавленной массы и
//! Фруд–Крылова — они приходят в Фазе 2/уровне 2).

mod added_inertia;
mod bar_trial;
mod blackbox;
mod body;
mod crush;
mod dent_volume;
mod rib_failure;
pub use rib_failure::{RibBreak, UnsupportedPlate};
pub use crush::{Dent, ShellDamage};
mod joints;
mod slits;
mod clock;
mod cape_moorings;
pub use cape_moorings::CapeMoorings;
mod coastal_current;
mod coastal_depth;
mod coastal_land;
mod debris;
mod free_quay;
mod orders;
mod passing;
mod port_trial;
mod propeller;
mod replay;
mod resistance;
mod rudder;
mod session;
mod seakeeping;
pub use seakeeping::Seakeeping;
pub mod steam;
mod slam_loads;
mod slamming;
mod strait;
pub use strait::{Strait, StraitOrder, StraitSpec, StraitStage};
pub mod traffic_wake;
mod wave_drag;
mod wave_side_load;
mod windage;
mod working_hold;
mod water;
pub use water::WakeRun;
mod world;

pub use added_inertia::AddedInertia;
pub use bar_trial::BarTrial;
pub use blackbox::{BlackBox, BlackBoxEvent, BlackBoxFrame};
pub use body::{box_inertia, RigidBody6};
pub use clock::FixedClock;
pub use coastal_current::CurrentChart;
pub use coastal_depth::{CoastalDepth, DepthChart, DepthSample};
pub use coastal_land::CoastalLand;
pub use debris::DebrisField;
pub use free_quay::{FreeQuay, QuayContact};
pub use orders::{Order, OrderRecord, ScheduledOrder};
pub use passing::{PassingLoad, PassingMode, PassingTarget, PassingVessel};
pub use port_trial::{PortSample, PortStage, PortTrial, DOCK_SPEED, FENDER_DEPTH, NEED_DOCK_SECONDS};
pub use propeller::{InstalledDrive, Propeller, PropellerSample};
pub use traffic_wake::TrafficWake;
pub use wave_drag::WaveDrag;
pub use wave_side_load::WaveSideLoad;
pub use replay::{record, replay, ReplayInput, ReplayLog, ReplayVerification, ScheduledInput};
pub use resistance::HullResistance;
pub use rudder::Rudder;
pub use session::{TrialSave, WorldRecipe};
pub use slam_loads::SlamLoads;
pub use slamming::SlamMonitor;
pub use windage::Windage;
pub use working_hold::{HoldKind, HoldLayout, HoldManifest, HoldOrder, HoldZones, WorkingHold};
pub use world::{
    Controls, Damping, HullSegment, ShipWorld, StepReport, StructuralEvent, StructureState,
};
