//! Затопление как граф, а не HP-полоска.
//!
//! Узлы — отсеки (объём, вода, воздушный карман `p·V^γ = const`, свободная
//! поверхность). Рёбра — пробоины, двери, люки, клапаны, вентиляция, сорванные
//! переборки. Поток: `Q = Cd·A·√(2g·Δh)` (Торричелли), Δh — пьезометрический
//! напор с учётом подпора воздуха: `Δh = (z_a + p_a/ρg) − (z_b + p_b/ρg)`.
//!
//! MVP-упрощения (осознанные, зафиксированы в docs/physics_notes.md):
//! * прямоугольная форма уточняется по высоте у податливых переборок;
//! * отверстие — точечное на отметке z, частично погружённое отверстие
//!   интегрируется по высоте в Фазе 4;
//! * уровень моря один на судно (волновой профиль по длине — Фаза 4).

mod air;
mod bilge;
mod manifold;
pub use bilge::{bilge_flow, steam_per_m3, Bilge};
pub use manifold::{air_suction, suction_head, Intake};
mod bracing;
pub use bracing::{Brace, Bracing, SkinLayout};
mod build;
mod doors;
mod fatigue;
pub use fatigue::Weld;
mod flex;
mod seam_rivets;
pub use seam_rivets::SeamRivets;
mod repair;
pub use flex::SteelPanel;
mod deck_flow;
pub use deck_flow::levels::FlowLevel;
pub use deck_flow::reflection::wall_depth;
pub use deck_flow::meeting::meeting_state;
mod weather_deck;
mod deck_bands;
pub use doors::DoorSeal;
mod hold;
mod hydraulics;
mod impact;
mod jet;
pub use jet::WaterJet;
mod layers;
mod intrusion;
mod layout;
mod overflow;
mod profile;
mod rollover;
pub use rollover::Contact;
mod shallow;
mod sheet;
mod sides;
mod slosh;
mod solver;
mod surface;
mod view;
use crate::hydrostatics::Vec3;
pub use layout::Layout;
pub use surface::WaterSurface;
pub use view::WaterVertex;

pub(crate) use impact::compute_local_impact;
pub use impact::{
    apply_impacts, compute_impacts, Fragment, HullStatus, ImpactEvent, ImpactField,
    ImpactMaterials, ImpactOutcome, ImpactRecord, ImpactShape, ScheduledBreach,
    CRITICAL_RESERVE_FRACTION,
};
pub use solver::{
    analytic_drain_level, analytic_drain_time, fill_compartment, steady_head_for_pump,
    CompartmentStatus, FloodEvent, FloodEventKind,
};

use crate::{AIR_GAMMA, P_ATM, RHO_SEAWATER};
use serde::{Deserialize, Serialize};

/// Прямоугольный отсек MVP.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Compartment {
    pub name: String,
    /// Длина, м.
    pub length: f64,
    /// Ширина, м.
    pub breadth: f64,
    /// Отметка днища (корабельная Z), м.
    pub base_z: f64,
    /// Высота до палубы/подволока, м.
    pub height: f64,
    /// Объём воды, м³.
    pub water: f64,
    #[serde(default)]
    pub smoke_kg: f64,
    /// Сообщается с атмосферой (открытые люки/вентиляция).
    pub vented: bool,
    /// Показатель политропы воздуха (1.0 = изотерма, 1.4 = адиабата).
    pub gamma: f64,
    /// Начальный объём воздуха при атмосферном давлении, м³.
    pub air_volume0: f64,
    /// Продольная координата кормовой границы отсека в корабельной СК, м.
    /// Нужна `ImpactField`, чтобы сопоставить точку попадания с отсеком.
    /// По умолчанию 0.0 (обратная совместимость); задаётся билдером [`Compartment::at_x`].
    #[serde(default)]
    pub x_start: f64,
    /// Поперечная координата центра, правый борт положителен.
    #[serde(default)]
    pub y_center: f64,
    /// Служебное: событие «отсек заполнен» уже выдано.
    #[serde(default)]
    pub full_reported: bool,
    /// Ячейка настила за пределами расчётной обшивки.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub weather_deck: bool,
    /// Геометрия после прогиба. При повторе выводится заново из нагрузки.
    #[serde(skip)]
    layers: Option<Box<layers::Layers>>,
    /// Ширина на плане, до пересчёта по площади сечения у обшивки.
    #[serde(default, skip_serializing_if="Option::is_none")]
    plan_breadth: Option<f64>,
}

impl Compartment {
    pub fn new(
        name: impl Into<String>,
        length: f64,
        breadth: f64,
        base_z: f64,
        height: f64,
    ) -> Self {
        let volume = length * breadth * height;
        Self {
            name: name.into(),
            length,
            breadth,
            base_z,
            height,
            water: 0.0,
            smoke_kg: 0.,
            vented: true,
            gamma: AIR_GAMMA,
            air_volume0: volume,
            x_start: 0.0,
            y_center: 0.,
            full_reported: false,
            weather_deck: false,
            layers: None,
            plan_breadth: None,
        }
    }

    pub fn sealed(mut self) -> Self {
        self.vented = false;
        self
    }

    /// Задать продольную позицию отсека (кормовая граница в корабельной СК, м).
    /// Используется `ImpactField` для сопоставления точки попадания с отсеком.
    pub fn at_x(mut self, x_start: f64) -> Self {
        self.x_start = x_start;
        self
    }

    /// Продольная координата носовой границы отсека, м.
    #[inline]
    pub fn x_end(&self) -> f64 {
        self.x_start + self.length
    }

    /// Содержит ли отсек продольную координату `x` (кормовая граница включительно,
    /// носовая — исключительно, чтобы соседние отсеки не пересекались).
    #[inline]
    pub fn contains_x(&self, x: f64) -> bool {
        x >= self.x_start && x < self.x_end()
    }

    /// Радиус пробоины от энергии удара, м (ПАКЕТ 003, эмпирика «энергия → дыра»).
    ///
    /// Модель: кинетическая энергия `E = m·v²/2` расходуется на образование
    /// рваного отверстия площадью `A = π·r²` в обшивке толщиной `t` с пределом
    /// прочности `σ_u`. Удельная энергия разрушения `≈ σ_u·t` на единицу площади
    /// (срез по периметру), поэтому `E = k·σ_u·t·π·r²` → `r = √(E/(k·π·σ_u·t))`.
    /// `k` — безразмерный коэффициент формы/рваности (калибруется harness'ом).
    /// Это НЕ бронепробиваемость де Марра (v2.5), а энергетическая оценка для
    /// рифа/камня/осколка в MVP. Возвращает 0 при нулевой энергии/толщине.
    pub fn puncture_radius(
        energy_j: f64,
        material: &crate::materials::Material,
        thickness_m: f64,
        form_factor: f64,
    ) -> f64 {
        if energy_j <= 0.0 || thickness_m <= 0.0 || form_factor <= 0.0 {
            return 0.0;
        }
        let sigma_u = material.ultimate_strength.max(1.0);
        (energy_j / (form_factor * std::f64::consts::PI * sigma_u * thickness_m)).sqrt()
    }

    pub fn with_water(mut self, water: f64) -> Self {
        self.water = water.clamp(0.0, self.volume());
        self.air_volume0 = (self.volume() - self.water).max(1e-9);
        self
    }

    #[inline]
    pub fn plan_area(&self) -> f64 {
        self.length * self.breadth
    }

    #[inline]
    pub fn volume(&self) -> f64 {
        self.layers
            .as_ref()
            .map_or_else(|| self.plan_area() * self.height, |l| l.capacity)
    }

    /// Уровень воды в отсеке (корабельная Z), м.
    #[inline]
    pub fn level(&self) -> f64 {
        if let Some(l) = &self.layers {
            return l.level(self.water);
        }
        self.base_z + self.water / self.plan_area().max(1e-12)
    }

    #[inline]
    pub fn fill_fraction(&self) -> f64 {
        (self.water / self.volume().max(1e-12)).clamp(0.0, 1.0)
    }

    #[inline]
    pub fn air_volume(&self) -> f64 {
        (self.volume() - self.water).max(1e-9)
    }

    /// Давление воздуха в отсеке, Па.
    #[inline]
    pub fn air_pressure(&self, vented: bool) -> f64 {
        if vented {
            return P_ATM;
        }
        P_ATM * (self.air_volume0 / self.air_volume()).powf(self.gamma)
    }

    /// Подпор воздуха в метрах водяного столба.
    #[inline]
    pub fn air_head(&self, vented: bool, rho: f64) -> f64 {
        (self.air_pressure(vented) - P_ATM) / (rho * crate::GRAVITY)
    }

    /// Момент инерции свободной поверхности, м⁴.
    /// Полный (напорный) отсек свободной поверхности не имеет — поэтому
    /// контрзатопление «до полного» полезно для остойчивости.
    pub fn free_surface_inertia(&self) -> f64 {
        let f = self.fill_fraction();
        if f <= 1e-6 || f >= 1.0 - 1e-6 {
            0.0
        } else {
            crate::hydrostatics::rect_free_surface_inertia(self.length, self.breadth)
        }
    }

    /// Свободный объём до полного заполнения, м³.
    #[inline]
    pub fn free_volume(&self) -> f64 {
        (self.volume() - self.water).max(0.0)
    }

    /// Вода выше отметки отверстия, м³ (доступна для перетекания).
    #[inline]
    pub fn water_above(&self, z: f64) -> f64 {
        if let Some(l) = &self.layers {
            return (self.water - l.below(Vec3::z(), z)).max(0.);
        }
        ((self.level() - z).max(0.0) * self.plan_area()).min(self.water)
    }
}

/// Порт графа: море или отсек.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Port {
    Sea,
    Compartment(usize),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum OpeningKind {
    /// Пробоина от рифа/камня/торпеды.
    Breach,
    Door,
    Hatch,
    Valve,
    Vent,
    Window,
    Gunwale,
    Passage,
    /// Пролом сорванной переборки.
    BulkheadRupture,
    Scupper,
}

impl OpeningKind {
    /// Стабильное строковое имя для DTO/JSON-контракта с UI (ПАКЕТ 009).
    pub fn as_str(self) -> &'static str {
        match self {
            OpeningKind::Breach => "breach",
            OpeningKind::Door => "door",
            OpeningKind::Hatch => "hatch",
            OpeningKind::Valve => "valve",
            OpeningKind::Vent => "vent",
            OpeningKind::Window => "window",
            OpeningKind::Gunwale => "gunwale",
            OpeningKind::Scupper => "scupper",
            OpeningKind::Passage => "passage",
            OpeningKind::BulkheadRupture => "bulkhead_rupture",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Opening {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub span_index: Option<usize>,
    /// Одна крышка может соединять несколько пар расчётных ячеек.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub profile_hatch: Option<usize>,
    pub name: String,
    pub a: Port,
    pub b: Port,
    /// Площадь отверстия, м².
    pub area: f64,
    /// Коэффициент расхода Cd (0.6…0.9 для рваных пробоин).
    pub cd: f64,
    /// Отметка центра отверстия, м.
    pub z: f64,
    pub kind: OpeningKind,
    pub open: bool,
    /// Множитель эффективной площади (пластырь, ПАКЕТ 008): 1.0 = без пластыря,
    /// 0.0 = пробоина полностью заделана. Эффективная площадь = area * patch_factor.
    #[serde(default = "default_patch_factor")]
    pub patch_factor: f64,
    /// Центр прохода в плане. Если отсутствует, берём середину смежных ячеек.
    #[serde(default)]
    pub xy: Option<[f64; 2]>,
    /// Высота прямоугольного проёма вокруг z. Ноль — точечное отверстие.
    #[serde(default)]
    pub span: f64,
    /// Пороги трещины и разрушения остекления, Па. Без них это обычный проход.
    #[serde(default)]
    pub glazing_pa: Option<[f64; 2]>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub door_seal: Option<DoorSeal>,
    #[serde(default)]
    pub cracked: bool,
    #[serde(default)]
    pub operable: bool,
    #[serde(default)]
    pub shattered: bool,
    #[serde(default)]
    pub component_id: Option<u32>,
    #[serde(skip)]
    pub wave: f64,
    #[serde(skip)]
    pub seal_moved: [f64; 4],
    /// Длина освобождённой кромки, отрисовываемой вместо круглого пробоя.
    #[serde(skip)]
    pub slit_length: f64,
    /// Наружная нормаль листа и касательная к стыку для свободной струи.
    #[serde(skip)]
    pub(crate) slit_frame: Option<Box<[Vec3; 2]>>,
    #[serde(skip)]
    pub moved: f64,
    #[serde(skip)]
    pub first_flow: bool,
}

/// Значение `patch_factor` по умолчанию (без пластыря) для serde-совместимости.
fn default_patch_factor() -> f64 {
    1.0
}

impl Opening {
    pub fn new(
        name: impl Into<String>,
        a: Port,
        b: Port,
        area: f64,
        z: f64,
        kind: OpeningKind,
    ) -> Self {
        Self {
            span_index: None,
            profile_hatch: None,
            name: name.into(),
            a,
            b,
            area,
            cd: 0.7,
            z,
            kind,
            open: true,
            patch_factor: 1.0,
            xy: None,
            span: 0.,
            glazing_pa: None,
            door_seal: None,
            cracked: false,
            operable: false,
            shattered: false,
            component_id: None,
            wave: 0.,
            seal_moved: [0.; 4],
            slit_length: 0.,
            slit_frame: None,
            moved: 0.,
            first_flow: false,
        }
    }

    pub fn with_cd(mut self, cd: f64) -> Self {
        self.cd = cd;
        self
    }

    pub fn closed(mut self) -> Self {
        self.open = false;
        self
    }

    /// Эффективная площадь отверстия с учётом пластыря, м² (ПАКЕТ 008).
    pub fn effective_area(&self) -> f64 {
        if self.has_door_seal() {
            return self
                .door_leaks()
                .iter()
                .flatten()
                .map(|o| o.effective_area())
                .sum();
        }
        self.area
            * self.patch_factor
            * if self.cracked && !self.open {
                0.005
            } else {
                1.
            }
    }

    /// Билдер: множитель пластыря (доля остающейся площади, 0…1).
    pub fn with_patch_factor(mut self, factor: f64) -> Self {
        self.patch_factor = factor;
        self
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default, PartialOrd, Ord)]
pub enum BulkheadState {
    #[default]
    Intact,
    /// Напор > 70% предела: деформация, появилась течь.
    Deformed,
    /// Напор > предела: срыв, каскад затопления.
    Ruptured,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Bulkhead {
    pub name: String,
    pub a: usize,
    pub b: usize,
    /// Предельный напор, м водяного столба.
    pub limit_head: f64,
    /// Площадь течи при деформации, м².
    pub leak_area: f64,
    /// Площадь пролома при срыве, м².
    pub rupture_area: f64,
    /// Отметка пролома, м.
    pub z: f64,
    pub cd: f64,
    #[serde(default)]
    pub state: BulkheadState,
}

impl Bulkhead {
    pub fn new(name: impl Into<String>, a: usize, b: usize, limit_head: f64, z: f64) -> Self {
        Self {
            name: name.into(),
            a,
            b,
            limit_head,
            leak_area: 0.002,
            rupture_area: 0.5,
            z,
            cd: 0.7,
            state: BulkheadState::Intact,
        }
    }

    /// Эффективная площадь прохода при текущем состоянии, м².
    #[inline]
    pub fn effective_area(&self) -> f64 {
        match self.state {
            BulkheadState::Intact => 0.0,
            BulkheadState::Deformed => self.leak_area,
            BulkheadState::Ruptured => self.rupture_area,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Pump {
    pub name: String,
    pub from: usize,
    pub to: Port,
    /// Производительность, м³/с.
    pub capacity_m3s: f64,
    /// Потребляемая мощность, Вт.
    pub power_w: f64,
    pub on: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bilge: Option<Bilge>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub intakes: Vec<Intake>,
}

impl Pump {
    pub fn new(
        name: impl Into<String>,
        from: usize,
        to: Port,
        capacity_m3s: f64,
        power_w: f64,
    ) -> Self {
        Self {
            name: name.into(),
            from,
            to,
            capacity_m3s,
            power_w,
            on: false,
            bilge: None,
            intakes: Vec::new(),
        }
    }
}

/// Граф затопления судна.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FloodingNetwork {
    #[serde(skip)]
    pub balance: VolumeBalance,
    #[serde(skip)]
    intrusion: intrusion::Intrusion,
    pub compartments: Vec<Compartment>,
    /// Старые записи без геометрии проёмов воспроизводятся прежним решателем.
    #[serde(default)]
    pub spatial: bool,
    /// Флаг входит в рецепт испытания. Старые ленты остаются квазистатическими.
    #[serde(default)]
    pub inertial: bool,
    /// Старые записи содержат исходный граф без возбуждения от кромок.
    #[serde(default)]
    pub edge_inertia: bool,
    /// Включается для новых сборок. Старые ленты сохраняют прежние проходы.
    #[serde(default)]
    pub shallow_water: bool,
    /// Инерция воды только на наружных настилах. Старые записи сохраняют
    /// прежний расчёт через перепад давления.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub weather_flow: bool,
    /// Новые рейсы восстанавливают профиль у грани и учитывают сухой фронт.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub weather_front: bool,
    /// Отметка открытого настила новых рейсов. Отсутствует у прежних лент.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub flow_floor: Option<f64>,
    /// Дополнительные настилы и ступени. У старых рейсов список пуст.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub flow_levels: Vec<FlowLevel>,
    /// В рейсах до введения времени полёта перелив происходит за один подшаг.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub falling_streams: bool,
    /// Проступи под люком профильной палубы. Не делят корпус на новые отсеки.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub profile_steps: Vec<crate::geometry::Part>,
    /// В старых рецептах приёмник выбирался в момент отрыва.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub ballistic_hatch: bool,
    /// В прежних рейсах весь объём сразу оставался на месте удара.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub impact_spray: bool,
    /// Согласованные поперечные пульсации при отрыве от кромки.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub stream_breakup: bool,
    /// Двусторонняя реакция непроницаемых граней внутреннего настила.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub floor_reflection: bool,
    /// Отражение потока нагружает сталь только в новых рецептах рейса.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub floor_strikes: bool,
    /// Встречные скачки на детальном настиле новых рейсов.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub floor_meeting: bool,
    /// Инерция по реальному распределению воды вместо полного габарита помещения.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub distributed_inertia: bool,
    /// Напоры у общей переборки по фактической отметке воды с обеих сторон.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub local_heads: bool,
    /// Движение свободной поверхности после выхода за пределы мелкой воды.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub large_angles: bool,
    /// Движущийся слой и перенос импульса на смоченные грани при перевороте.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub wall_contact: bool,
    #[serde(skip)]
    contacts: Vec<Contact>,
    #[serde(skip)]
    pub(crate) turning: rollover::Turning,
    #[serde(skip)]
    meeting_peak: [f64; 4],
    #[serde(skip)]
    wall_loads: [f64; 3],
    #[serde(skip)]
    landing_n: f64,
    /// Следы пиллерсов [x0, y0, x1, y1] в метрах. None сохраняет прежний
    /// режим дверей и разбиение настила для уже начатых рейсов.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub floor_posts: Option<Vec<[f64; 4]>>,
    #[serde(skip)]
    pub(crate) deck_flow: deck_flow::Floor,
    /// Реакция корпуса на изменение относительного импульса воды.
    #[serde(default)]
    pub current_feedback: bool,
    #[serde(skip)]
    current_load: (Vec3, Vec3),
    #[serde(skip)]
    pub(crate) momentum: Vec<[f64; 2]>,
    #[serde(skip)]
    pub(crate) slosh: slosh::Slosh,
    #[serde(skip, default = "Vec3::z")]
    pub up: Vec3,
    #[serde(skip)]
    pub surfaces: Vec<WaterSurface>,
    #[serde(skip)]
    surface_keys: Vec<[u64; 4]>,
    #[serde(skip)]
    vent_cache: Vec<bool>,
    #[serde(skip)]
    pub history: Vec<(f64, String)>,
    /// Уровень моря в корабельной СК (Z), м.
    pub sea_level: f64,
    pub openings: Vec<Opening>,
    pub bulkheads: Vec<Bulkhead>,
    /// Местный изгиб стальных стен. В старых схемах состав пуст.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub panels: Vec<SteelPanel>,
    /// Старые записи не содержат податливых опор.
    #[serde(default, skip_serializing_if = "Bracing::is_empty")]
    pub bracing: Bracing,
    pub pumps: Vec<Pump>,
    /// Доступная электрическая мощность на насосы, Вт.
    pub power_budget_w: f64,
    pub rho: f64,
    /// Модельное время, с (детерминированное, накапливается шагами).
    pub time: f64,
    /// Израсходованная насосами энергия, Дж.
    pub energy_j: f64,
    /// Чистый приток по отсекам на последнем шаге, м³/с (для консоли).
    #[serde(default)]
    pub last_net_flow: Vec<f64>,
    /// Лента попаданий для HUD и «чёрного ящика» (ПАКЕТ 003).
    #[serde(default)]
    pub impact_log: Vec<ImpactRecord>,
}

/// Баланс за один шаг, м³. Перекачка между отсеками не меняет запас судна.
#[derive(Clone, Copy, PartialEq, Debug, Default)]
pub struct VolumeBalance {
    pub before: f64,
    pub received: f64,
    pub discharged: f64,
    pub pumped: f64,
    pub after: f64,
}

impl VolumeBalance {
    pub fn residual(&self) -> f64 {
        (self.after - self.before) - (self.received - self.discharged - self.pumped)
    }
}

impl FloodingNetwork {
    /// Fit a dry training layout to a hull, preserving connections and equipment.
    /// Each box has the integrated volume of its longitudinal slice.
    pub fn fit_dry_layout(
        &mut self,
        hull: &crate::geometry::Hull,
        draft: f64,
    ) -> crate::Result<()> {
        hull.validate()?;
        let base = hull.min_y();
        let height = hull.depth() - base;
        if self.compartments.is_empty()
            || height <= 0.0
            || self.compartments.iter().any(|c| c.water != 0.0)
        {
            return Err(crate::CoreError::Invalid(
                "нужна сухая схема отсеков и положительная высота",
            ));
        }
        let length = hull.length() / self.compartments.len() as f64;
        let sections: Vec<_> = hull
            .frames
            .iter()
            .map(|f| (f.station, crate::geometry::area(&f.section)))
            .collect();
        for (i, c) in self.compartments.iter_mut().enumerate() {
            let start = sections[0].0 + length * i as f64;
            let mut volume = 0.0;
            for pair in sections.windows(2) {
                let [(x0, a0), (x1, a1)] = [pair[0], pair[1]];
                let left = start.max(x0);
                let right = (start + length).min(x1);
                if right > left {
                    let area = |x| a0 + (a1 - a0) * (x - x0) / (x1 - x0);
                    volume += (right - left) * (area(left) + area(right)) * 0.5;
                }
            }
            *c = Compartment::new(
                c.name.clone(),
                length,
                volume / (length * height),
                base,
                height,
            )
            .at_x(start);
        }
        self.sea_level = draft;
        for opening in &mut self.openings {
            opening.z = base + opening.z.clamp(0.0, height);
        }
        for wall in &mut self.bulkheads {
            wall.z = base + wall.z.clamp(0.0, height);
        }
        self.validate()
    }

    pub fn new(sea_level: f64) -> Self {
        Self {
            balance: VolumeBalance::default(),
            intrusion: Default::default(),
            compartments: Vec::new(),
            spatial: false,
            inertial: false,
            edge_inertia: true,
            shallow_water: false,
            weather_flow: false,
            weather_front: false,
            flow_floor: None,
            flow_levels: vec![],
            falling_streams: false,
            profile_steps: vec![],
            ballistic_hatch: false,
            impact_spray: false,
            stream_breakup: false,
            floor_reflection: false,
            floor_strikes: false,
            floor_meeting: false,
            distributed_inertia: false,
            local_heads: false,
            large_angles: false,
            wall_contact: false,
            contacts: Vec::new(),
            turning: Default::default(),
            meeting_peak: [0.; 4],
            wall_loads: [0.; 3],
            landing_n: 0.,
            floor_posts: None,
            deck_flow: Default::default(),
            current_feedback: false,
            current_load: Default::default(),
            momentum: Vec::new(),
            slosh: Default::default(),
            up: Vec3::z(),
            surfaces: Vec::new(),
            surface_keys: Vec::new(),
            vent_cache: Vec::new(),
            history: Vec::new(),
            sea_level,
            openings: Vec::new(),
            bulkheads: Vec::new(),
            panels: Vec::new(),
            bracing: Bracing::default(),
            pumps: Vec::new(),
            power_budget_w: 50_000.0,
            rho: RHO_SEAWATER,
            time: 0.0,
            energy_j: 0.0,
            last_net_flow: Vec::new(),
            impact_log: Vec::new(),
        }
    }

    pub fn add_compartment(&mut self, c: Compartment) -> usize {
        self.compartments.push(c);
        self.last_net_flow.push(0.0);
        self.compartments.len() - 1
    }

    /// При удалении всех проёмов исчезают также их индексы в модели стен.
    pub(crate) fn clear_openings(&mut self) {
        self.clear_panels();
        self.openings.clear();
    }

    pub(crate) fn clear_panels(&mut self) {
        self.panels.clear();
        self.floor_strikes = false;
        self.bracing = Bracing::default();
    }

    pub fn add_opening(&mut self, o: Opening) -> usize {
        self.openings.push(o);
        self.openings.len() - 1
    }

    pub fn add_bulkhead(&mut self, b: Bulkhead) -> usize {
        self.bulkheads.push(b);
        self.bulkheads.len() - 1
    }

    pub fn add_pump(&mut self, p: Pump) -> usize {
        self.pumps.push(p);
        self.pumps.len() - 1
    }

    /// Пробоина в отсеке на отметке z площадью area.
    pub fn breach(&mut self, comp: usize, area: f64, z: f64) -> usize {
        self.add_opening(
            Opening::new(
                format!("Пробоина #{}", self.openings.len()),
                Port::Sea,
                Port::Compartment(comp),
                area,
                z,
                OpeningKind::Breach,
            )
            .with_cd(0.7),
        )
    }

    /// Пробоина в середине боковой грани ячейки. Отметка — центр, span — высота.
    pub fn side_breach(&mut self, cell: usize, area: f64, z: f64, span: f64, port: bool) -> Option<usize> {
        let c = self.compartments.get(cell)?;
        if !self.spatial || !area.is_finite() || area <= 0. || !z.is_finite()
            || !span.is_finite() || span < 0. || z - span * 0.5 < c.base_z - 1e-6
            || z + span * 0.5 > c.base_z + c.height + 1e-6 {
            return None;
        }
        let xy = [c.center().x, c.y_center + (if port { -0.5 } else { 0.5 }) * c.breadth];
        let k = self.breach(cell, area, z);
        self.openings[k].xy = Some(xy);
        self.openings[k].span = span;
        Some(k)
    }

    /// Приказ «закрыть дверь» (в геймплее приходит с задержкой ~5 с).
    pub fn set_opening_open(&mut self, name: &str, open: bool) -> bool {
        if let Some(k) = self.openings.iter().position(|o| o.name == name) {
            if self.panel_blocks_order(k, open) {
                return false;
            }
            let o = &mut self.openings[k];
            o.open = open;
            true
        } else {
            false
        }
    }

    pub fn set_pump_on(&mut self, name: &str, on: bool) -> bool {
        if let Some(p) = self.pumps.iter_mut().find(|p| p.name == name) {
            p.on = on;
            true
        } else {
            false
        }
    }

    /// Центр массы воды в связанных осях корпуса.
    pub fn water_center(&self) -> Option<Vec3> {
        let v = self.total_water();
        if v <= 0. {
            return None;
        }
        let mut moment = Vec3::zeros();
        for (i, c) in self.compartments.iter().enumerate() {
            moment += self.surface(i).centroid * c.water;
        }
        for (center, volume) in self.falling_water() {
            moment += center * volume;
        }
        Some(moment / v)
    }

    /// Суммарный объём воды в судне, м³.
    pub fn total_water(&self) -> f64 {
        self.compartments.iter().map(|c| c.water).sum::<f64>() + self.airborne_volume()
    }

    /// Сумма моментов инерции свободных поверхностей, м⁴ (для поправки GM).
    pub fn free_surface_moment_sum(&self) -> f64 {
        self.compartments
            .iter()
            .map(|c| c.free_surface_inertia())
            .sum()
    }

    /// Уровень/приток/напор для Damage Control Console.
    pub fn status(&self) -> Vec<CompartmentStatus> {
        self.compartments
            .iter()
            .enumerate()
            .map(|(i, c)| {
                let head = self.max_bulkhead_head_ratio(i);
                CompartmentStatus {
                    index: i,
                    name: c.name.clone(),
                    level: c.level(),
                    fill: c.fill_fraction(),
                    water: c.water,
                    net_flow: self.last_net_flow.get(i).copied().unwrap_or(0.0),
                    air_pressure: c.air_pressure(self.is_vented(i)),
                    bulkhead_head_ratio: head,
                }
            })
            .collect()
    }

    /// Максимальное отношение напора к пределу для переборок отсека.
    pub fn max_bulkhead_head_ratio(&self, comp: usize) -> f64 {
        self.bulkheads
            .iter()
            .enumerate()
            .filter(|(_, b)| b.a == comp || b.b == comp)
            .map(|(i, b)| {
                let dh = self.wall_head(i).abs();
                dh / b.limit_head.max(1e-9)
            })
            .fold(0.0, f64::max)
    }

    fn exposes_air(&self, o: &Opening) -> bool {
        o.open
            && matches!(
                o.kind,
                OpeningKind::Vent | OpeningKind::Hatch | OpeningKind::Window | OpeningKind::Gunwale
            )
            && (!self.spatial || self.sea_level + o.wave < self.sill(o) + o.span * self.up.z.abs())
    }

    /// Отсек вентилируется, если он сам открыт или есть открытый люк/вентиляция в море.
    pub fn is_vented(&self, comp: usize) -> bool {
        self.vent_cache.get(comp).copied().unwrap_or_else(|| {
            self.compartments[comp].vented
                || self.openings.iter().any(|o| {
                    ((o.a == Port::Compartment(comp) && o.b == Port::Sea)
                        || (o.b == Port::Compartment(comp) && o.a == Port::Sea))
                        && self.exposes_air(o)
                })
        })
    }

    /// Граф и внешнее море неизменны между гидравлическими подшагами.
    /// Вызываем после расчёта остекления, сбрасываем до выхода из step.
    fn cache_vents(&mut self) {
        self.vent_cache.clear();
        self.vent_cache
            .extend(self.compartments.iter().map(|c| c.vented));
        for o in &self.openings {
            if let (Port::Compartment(c), Port::Sea) | (Port::Sea, Port::Compartment(c)) =
                (o.a, o.b)
            {
                if !self.vent_cache[c] && self.exposes_air(o) {
                    self.vent_cache[c] = true;
                }
            }
        }
    }

    /// Прогноз времени до заполнения отсека при текущем притоке, с (None = не заполняется).
    pub fn time_to_full(&self, comp: usize) -> Option<f64> {
        let q = self.last_net_flow.get(comp).copied().unwrap_or(0.0);
        if q <= 1e-9 {
            return None;
        }
        Some(self.compartments[comp].free_volume() / q)
    }

    /// Структурная валидация графа перед подключением к миру (ПАКЕТ 009).
    ///
    /// Проверяет то, что иначе привело бы к панике или бессмыслице в решателе:
    /// индексы отсеков в отверстиях/переборках/насосах, положительные размеры и
    /// площади, диапазон `patch_factor`. Ошибки — человекочитаемые `CoreError`
    /// (конвенция «ошибки, не паники»); текст покажет UI.
    pub fn validate(&self) -> crate::Result<()> {
        use crate::CoreError;
        if self.compartments.is_empty() {
            return Err(CoreError::Invalid("граф затопления: нет отсеков"));
        }
        for step in &self.profile_steps {
            step.validate()?;
            if !self.falling_streams
                || self.flow_floor.is_none()
                || step.kind != crate::geometry::Tool::Floor
            {
                return Err(CoreError::Invalid("неверная проступь под люком"));
            }
        }
        if self.flow_floor.is_some_and(|z| !z.is_finite())
            || (!self.flow_levels.is_empty() && self.flow_floor.is_none())
            || self.flow_levels.iter().any(|l| !l.z.is_finite())
            || self.floor_posts.iter().chain(self.flow_levels.iter().map(|l| &l.posts))
                .any(|posts| self.flow_floor.is_none() || posts.iter().any(|p| {
                    p.iter().any(|v| !v.is_finite()) || p[0] >= p[2] || p[1] >= p[3]
                }))
        {
            return Err(CoreError::Invalid("неверная отметка настила или габарит пиллерса"));
        }
        let n = self.compartments.len();
        let port_ok = |p: Port| match p {
            Port::Sea => true,
            Port::Compartment(i) => i < n,
        };
        for c in &self.compartments {
            if !(c.length > 0.0 && c.breadth > 0.0 && c.height > 0.0)
                || !(c.length.is_finite() && c.breadth.is_finite() && c.height.is_finite())
            {
                return Err(CoreError::Invalid(
                    "размеры отсека должны быть конечны и > 0",
                ));
            }
            if !(c.x_start.is_finite()
                && c.y_center.is_finite()
                && c.base_z.is_finite()
                && c.smoke_kg.is_finite()
                && c.smoke_kg >= 0.
                && c.water >= 0.0
                && c.water.is_finite()
                && c.water <= c.volume() + 1e-9)
            {
                return Err(CoreError::Invalid(
                    "объём воды в отсеке должен быть конечен и >= 0",
                ));
            }
        }
        for o in &self.openings {
            if !o.z.is_finite()
                || !(o.span >= 0. && o.span.is_finite())
                || o.xy.is_some_and(|p| !p.iter().all(|v| v.is_finite()))
                || o.door_seal
                    .is_some_and(|s| o.kind != OpeningKind::Door || o.span <= 0. || !s.valid())
                || o.glazing_pa
                    .is_some_and(|[a, b]| !(a > 0. && b > a && b.is_finite()))
            {
                return Err(CoreError::Invalid(
                    "неверная геометрия проёма или прочность окна",
                ));
            }
            if !port_ok(o.a) || !port_ok(o.b) {
                return Err(CoreError::Invalid(
                    "отверстие ссылается на несуществующий отсек",
                ));
            }
            if o.a == o.b {
                return Err(CoreError::Invalid("отверстие соединяет порт сам с собой"));
            }
            if !(o.area > 0.0 && o.area.is_finite() && o.cd > 0.0 && o.cd.is_finite()) {
                return Err(CoreError::Invalid(
                    "площадь и Cd отверстия должны быть конечны и > 0",
                ));
            }
            if !(0.0..=1.0).contains(&o.patch_factor) {
                return Err(CoreError::Invalid(
                    "patch_factor отверстия должен быть в [0, 1]",
                ));
            }
        }
        self.validate_panels()?;
        self.bracing.validate(self)?;
        for b in &self.bulkheads {
            if b.a >= n || b.b >= n || b.a == b.b {
                return Err(CoreError::Invalid(
                    "переборка ссылается на несуществующий отсек",
                ));
            }
            if !(b.limit_head > 0.0 && b.limit_head.is_finite()) {
                return Err(CoreError::Invalid(
                    "предел напора переборки должен быть конечен и > 0",
                ));
            }
        }
        for p in &self.pumps {
            if p.from >= n || !port_ok(p.to) || p.to == Port::Compartment(p.from) {
                return Err(CoreError::Invalid(
                    "насос ссылается на несуществующий отсек",
                ));
            }
            if p.bilge.and_then(|b| b.junction_cm).is_some() != !p.intakes.is_empty()
                || p.intakes.len() > 16
                || p.intakes.iter().any(|t| !t.valid(n))
            {
                return Err(CoreError::Invalid("неверная ветвь осушения"));
            }
            if let Some(b) = &p.bilge {
                if !self.spatial || p.to != Port::Sea || p.power_w != 0. || !b.valid() {
                    return Err(CoreError::Invalid("неверная линия осушения"));
                }
            }
            if !(p.capacity_m3s > 0.0 && p.capacity_m3s.is_finite() && p.power_w >= 0.0) {
                return Err(CoreError::Invalid(
                    "производительность насоса должна быть > 0",
                ));
            }
        }
        if !(self.rho > 0.0 && self.power_budget_w >= 0.0) {
            return Err(CoreError::Invalid(
                "плотность воды должна быть > 0, энергобюджет >= 0",
            ));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn dry_layout_integrates_tapered_slices() {
        let mut hull = crate::geometry::Hull::barge("test", 12.0, 4.0, 2.0, 3);
        for p in &mut hull.frames[0].section {
            p.x *= 0.5;
        }
        let mut net = FloodingNetwork::new(0.0);
        net.compartments = vec![Compartment::new("test", 1., 1., 0., 1.); 3];
        net.fit_dry_layout(&hull, 0.7).unwrap();
        assert_eq!(net.compartments[0].x_start, -6.0);
        assert_eq!(net.compartments[2].x_end(), 6.0);
        assert!((net.compartments[0].volume() - 64.0 / 3.0).abs() < 1e-10);
        let volume: f64 = net.compartments.iter().map(Compartment::volume).sum();
        assert!((volume - hull.enclosed_volume()).abs() < 1e-10);
    }

    use super::*;

    /// Демонстрационный граф баржи 20×6×3 (ПАКЕТ 009): 3 отсека, переборки,
    /// дверь, клапан контрзатопления, два насоса.
    fn demo_network() -> FloodingNetwork {
        let mut net = FloodingNetwork::new(1.0);
        let l = 20.0 / 3.0;
        let aft = net.add_compartment(Compartment::new("Корма", l, 6.0, 0.0, 3.0).at_x(-10.0));
        let mid =
            net.add_compartment(Compartment::new("Средний", l, 6.0, 0.0, 3.0).at_x(-10.0 + l));
        let nose =
            net.add_compartment(Compartment::new("Нос", l, 6.0, 0.0, 3.0).at_x(-10.0 + 2.0 * l));
        net.add_bulkhead(Bulkhead::new("ПБ-1", aft, mid, 1.5, 0.0));
        net.add_bulkhead(Bulkhead::new("ПБ-2", mid, nose, 1.5, 0.0));
        net.add_opening(Opening::new(
            "Дверь в корму",
            Port::Compartment(mid),
            Port::Compartment(aft),
            0.4,
            0.1,
            OpeningKind::Door,
        ));
        net.add_opening(
            Opening::new(
                "Контрзатопление",
                Port::Sea,
                Port::Compartment(aft),
                0.05,
                0.2,
                OpeningKind::Valve,
            )
            .closed(),
        );
        net.add_pump(Pump::new("Носовой насос", nose, Port::Sea, 0.08, 6_000.0));
        net.add_pump(Pump::new("Средний насос", mid, Port::Sea, 0.08, 6_000.0));
        net
    }

    #[test]
    fn validate_accepts_demo_network() {
        assert!(demo_network().validate().is_ok());
    }

    #[test]
    fn validate_rejects_empty_compartments() {
        let net = FloodingNetwork::new(1.0);
        assert!(net.validate().is_err());
    }

    #[test]
    fn validate_rejects_bad_opening_port() {
        let mut net = demo_network();
        net.openings[0].b = Port::Compartment(99);
        assert!(net.validate().is_err());
        let mut net2 = demo_network();
        net2.openings[0].b = net2.openings[0].a; // порт сам с собой
        assert!(net2.validate().is_err());
    }

    #[test]
    fn validate_rejects_bad_bulkhead_and_pump_indices() {
        let mut net = demo_network();
        net.bulkheads[0].b = 99;
        assert!(net.validate().is_err());
        let mut net2 = demo_network();
        net2.pumps[0].from = 99;
        assert!(net2.validate().is_err());
        let mut net3 = demo_network();
        net3.pumps[0].to = Port::Compartment(net3.pumps[0].from); // качает сам в себя
        assert!(net3.validate().is_err());
    }

    #[test]
    fn validate_rejects_bad_patch_factor_and_dimensions() {
        let mut net = demo_network();
        net.openings[0].patch_factor = 1.5;
        assert!(net.validate().is_err());
        let mut net2 = demo_network();
        net2.compartments[0].length = 0.0;
        assert!(net2.validate().is_err());
        let mut net3 = demo_network();
        net3.openings[0].area = f64::NAN;
        assert!(net3.validate().is_err());
    }

    #[test]
    fn opening_kind_as_str_is_stable() {
        assert_eq!(OpeningKind::Breach.as_str(), "breach");
        assert_eq!(OpeningKind::Door.as_str(), "door");
        assert_eq!(OpeningKind::Hatch.as_str(), "hatch");
        assert_eq!(OpeningKind::Valve.as_str(), "valve");
        assert_eq!(OpeningKind::Vent.as_str(), "vent");
        assert_eq!(OpeningKind::BulkheadRupture.as_str(), "bulkhead_rupture");
    }

    #[test]
    fn compartment_geometry_and_levels() {
        let c = Compartment::new("Нос", 4.0, 6.0, 0.0, 3.0).with_water(24.0);
        assert!((c.volume() - 72.0).abs() < 1e-12);
        assert!((c.plan_area() - 24.0).abs() < 1e-12);
        assert!((c.level() - 1.0).abs() < 1e-12);
        assert!((c.fill_fraction() - 1.0 / 3.0).abs() < 1e-12);
        assert!((c.water_above(0.5) - 12.0).abs() < 1e-12);
        assert!((c.free_volume() - 48.0).abs() < 1e-12);
    }

    /// Эталон: свободная поверхность есть только у частично заполненного отсека.
    #[test]
    fn free_surface_inertia_only_when_slack() {
        let empty = Compartment::new("a", 6.0, 4.0, 0.0, 3.0);
        assert_eq!(empty.free_surface_inertia(), 0.0);
        let slack = empty.clone().with_water(10.0);
        assert!((slack.free_surface_inertia() - 6.0 * 4.0_f64.powi(3) / 12.0).abs() < 1e-12);
        let full = empty.clone().with_water(empty.volume());
        assert_eq!(full.free_surface_inertia(), 0.0);
    }

    /// Эталон: закон Бойля–Мариотта/адиабата p·V^γ = const.
    #[test]
    fn air_compression_follows_polytropic_law() {
        let mut c = Compartment::new("a", 4.0, 5.0, 0.0, 3.0).sealed();
        let v0 = c.volume();
        c.water = v0 * 0.5;
        let p = c.air_pressure(false);
        let expected = P_ATM * (v0 / (v0 * 0.5)).powf(AIR_GAMMA);
        assert!((p - expected).abs() < 1e-6);
        assert!(p > P_ATM);
        // Вентилируемый отсек — всегда атмосфера.
        assert!((c.air_pressure(true) - P_ATM).abs() < 1e-9);
    }

    #[test]
    fn bulkhead_effective_area_by_state() {
        let mut b = Bulkhead::new("ПБ-1", 0, 1, 2.0, 0.0);
        assert_eq!(b.effective_area(), 0.0);
        b.state = BulkheadState::Deformed;
        assert_eq!(b.effective_area(), b.leak_area);
        b.state = BulkheadState::Ruptured;
        assert_eq!(b.effective_area(), b.rupture_area);
    }
}
