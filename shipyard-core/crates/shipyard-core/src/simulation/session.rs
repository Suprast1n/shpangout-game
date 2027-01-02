//! Сохранение испытания. Replay восстанавливает мир и позицию самописца
//! в ленте событий без сериализации внутренних структур физического движка.
use super::{BlackBox, ReplayInput, ReplayLog, ShipWorld};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WorldRecipe {
    pub blueprint_json: String,
    pub mass_kg: f64,
    pub kg: f64,
    pub flooding_json: Option<String>,
    pub cargo_json: Option<String>,
    pub breakup: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub progressive_rivets: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub plastic_skin: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub coupled_skin: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub skin_storage: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub water_lock: bool,
    // Старые файлы испытаний, где этого поля нет, сохраняют прежнюю динамику.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub hull_resistance: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub dynamic_resistance: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub distributed_resistance: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub wave_drag: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub wave_side: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub maneuvering: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub propeller: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub added_inertia: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub seakeeping: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub editable_drives: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub steam_plant: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub port_trial: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub storm_trial: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub slam_loads: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub end_waves: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub bar_trial: bool,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct TrialSave {
    pub version: u32,
    pub recipe: WorldRecipe,
    pub log: ReplayLog,
    pub stride: u64,
    pub frame_remainder: f64,
    pub current_hash: u64,
    pub last_impact: Option<String>,
}

impl TrialSave {
    pub const VERSION: u32 = 1;

    pub fn decode(json: &str) -> Result<Self, String> {
        let save: Self = serde_json::from_str(json).map_err(|e| format!("Файл испытания: {e}"))?;
        if save.version != Self::VERSION {
            return Err("Несовместимая версия испытания".into());
        }
        if save.recipe.mass_kg <= 0.0 || save.stride == 0 || save.frame_remainder < 0.0 {
            return Err("Неверные параметры испытания".into());
        }
        Ok(save)
    }

    pub fn restore(&self, mut world: ShipWorld) -> Result<(ShipWorld, BlackBox), String> {
        if self.frame_remainder > world.clock.dt * f64::from(world.clock.max_steps_per_frame) {
            return Err("Некорректный остаток времени".into());
        }
        let recorder = self.log.resume(&mut world, self.stride)?;
        if world.state_hash() != self.current_hash {
            return Err("Итоговое состояние испытания не совпало".into());
        }
        Ok((world, recorder))
    }
}

impl ReplayLog {
    /// Один проход по ленте. Команды на паузе после последнего шага
    /// относятся к текущему тику и не должны продвигать часы.
    pub fn resume(&self, world: &mut ShipWorld, stride: u64) -> Result<BlackBox, String> {
        if stride == 0 || world.clock.tick != 0 {
            return Err("Нужен новый мир и положительный шаг записи".into());
        }
        let mut recorder = BlackBox::new();
        let mut inputs = self.inputs.iter().peekable();
        for tick in 0..=self.hashes.len() {
            while let Some(item) = inputs.next_if(|item| item.tick == tick as u64) {
                if let ReplayInput::WaveSpectrum(spec) = &item.input {
                    if !(1..=32).contains(&spec.components) {
                        return Err("Недопустимый спектр волн".into());
                    }
                }
                if !item.input.apply(world) {
                    return Err(format!("Команда не принята на тике {tick}"));
                }
            }
            if let Some(expected) = self.hashes.get(tick) {
                world.step();
                if world.state_hash() != *expected {
                    return Err(format!("Расхождение на шаге {}", tick + 1));
                }
                if world.clock.tick % stride == 0 {
                    recorder.record(world);
                }
            }
        }
        if inputs.next().is_some() {
            return Err("Неверный порядок или время команд".into());
        }
        Ok(recorder)
    }
}
