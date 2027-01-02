//! `ShipSim` — узел Godot, оборачивающий `ShipWorld` из ядра.
//!
//! Принцип (AGENTS.md, v9): **L1 авторитетно, мост не считает физику**. Узел только
//! читает DTO ядра, строит меш из `geometry::loft` и передаёт `Controls` обратно.
//!
//! Конверсия осей (ADR-0001 → Godot): корабельная `(X в нос, Y на правый борт,
//! Z вверх)` → Godot `(x = X, y = Z, z = −Y)`. Это единственное место конверсии.

use godot::builtin::{
    Array, PackedFloat32Array, PackedFloat64Array, PackedInt32Array, PackedStringArray,
    PackedVector3Array, Variant,
};
use godot::classes::{ArrayMesh, Engine, Node3D};
use godot::prelude::*;
use shipyard_core::export;
use shipyard_core::hydrostatics::{FloatState, SeaSurface};
use shipyard_core::prelude::*;
use shipyard_core::simulation::{Controls, Damping, PassingMode, TrialSave, WorldRecipe};
use std::time::{Duration, Instant};
// Spectrum/SpectrumModel/WaveField приходят из shipyard_core::prelude::*.

// Индексы массивов Mesh (стабильные константы Godot; ArrayType в gdext — newtype
// с приватным ord, поэтому берём числовые значения напрямую).
const ARRAY_VERTEX: usize = 0;
const ARRAY_NORMAL: usize = 1;
const ARRAY_TEX_UV: usize = 4;
const ARRAY_TEX_UV2: usize = 5;
const ARRAY_INDEX: usize = 12;
const ARRAY_MAX: usize = 13;
const LIVE_FRAME_BUDGET: Duration = Duration::from_millis(6);

// xyz — центр пробоины в Godot, w — поперечная координата листа под ним.
// Отсеки, уровень и расход при проекции не меняются.
fn projected_side(o: &shipyard_core::flooding::Opening, points: &[Vector4]) -> Option<f64> {
    if points.is_empty() || o.kind != shipyard_core::flooding::OpeningKind::Breach {
        return None;
    }
    if o.slit_length > 0. {
        return None;
    }
    let [x, y] = o.xy?;
    points.iter().find(|p| p.x == x as f32 && p.y == o.z as f32 && p.z == -y as f32)
        .map(|p| -f64::from(p.w))
}

#[derive(GodotClass)]
#[class(base = Node3D)]
pub struct ShipSim {
    base: Base<Node3D>,
    world: Option<ShipWorld>,
    /// «Нарезчик» кадров. ВАЖНО: `FixedClock::advance()` инкрементирует свой tick,
    /// и `ShipWorld::step()` тоже инкрементирует `world.clock.tick`. Чтобы не
    /// удвоить тики, кадры нарезаются ОТДЕЛЬНЫМИ часами, а тики мира считает только
    /// `step()`. (Пример в docs/godot_integration.md содержал эту ошибку.)
    frame_clock: FixedClock,
    live_frame: u64,
    live_work: Duration,
    last_error: String,
    /// JSON последнего `ImpactOutcome` (ПАКЕТ 009): лента пробоев/«время смерти».
    last_impact: Option<String>,
    /// Бортовой самописец (ПАКЕТ 010): кадры + события каждого шага.
    blackbox: BlackBox,
    /// Шаг записи самописца в тиках (1 — каждый тик; 12 — 10 Гц для длинных сессий).
    blackbox_stride: u64,
    comparison: Option<crate::storm_comparison::StormMetrics>,
    /// Рецепт мира для replay (ПАКЕТ 010): чертёж/масса/граф/груз/разлом.
    recipe: Option<WorldRecipe>,
    /// Входы сессии по тикам (удары/тяга/приказы/груз/море) — запись replay.
    replay_inputs: Vec<ScheduledInput>,
    /// `state_hash` после каждого шага сессии — покадровая сверка replay.
    replay_hashes: Vec<u64>,
    /// Последние записанные тяга/руль: greybox шлёт их каждый тик, пишем только смену.
    last_controls: Option<Controls>,
}

#[godot_api]
impl INode3D for ShipSim {
    fn init(base: Base<Node3D>) -> Self {
        Self {
            base,
            world: None,
            frame_clock: FixedClock::new(1.0 / 120.0),
            live_frame: 0,
            live_work: Duration::ZERO,
            last_error: String::new(),
            last_impact: None,
            blackbox: BlackBox::new(),
            blackbox_stride: 1,
            comparison: None,
            recipe: None,
            replay_inputs: Vec::new(),
            replay_hashes: Vec::new(),
            last_controls: None,
        }
    }

    fn physics_process(&mut self, delta: f64) {
        let n = self.frame_clock.advance(delta);
        if n == 0 || self.world.is_none() {
            return;
        }
        // Godot может вызвать physics_process несколько раз перед отрисовкой
        // одного кадра. Не догоняем реальное время ценой зависания интерфейса.
        let frame = Engine::singleton().get_process_frames();
        if self.live_frame != frame {
            self.live_frame = frame;
            self.live_work = Duration::ZERO;
        }
        if self.live_work >= LIVE_FRAME_BUDGET {
            return;
        }
        let start = Instant::now();
        for _ in 0..n {
            self.step_recorded();
            if self.live_work + start.elapsed() >= LIVE_FRAME_BUDGET {
                break;
            }
        }
        self.live_work += start.elapsed();
        if let Some(w) = self.world.as_ref() {
            let tr = Self::world_transform(w);
            self.base_mut().set_transform(tr);
        }
    }
}

#[godot_api]
impl ShipSim {
    #[func]
    fn begin_storm_comparison(&mut self, json: GString) -> bool {
        self.comparison = None;
        if !self.load_storm_design(json) || !self.attach_build() || !self.attach_structure("[]".into())
            || !self.set_directed_spectrum("jonswap".into(),24.0,125000.0,613,0.0) {
            return false;
        }
        self.set_blackbox_stride(30);
        self.comparison = self.world.as_ref().map(crate::storm_comparison::StormMetrics::new);
        self.comparison.is_some()
    }

    #[func]
    fn advance_storm_comparison(&mut self, ticks: i64, budget_us: i64) -> i64 {
        let start = Instant::now();
        let mut done = 0;
        while done < ticks.clamp(0, 960) {
            if self.comparison.as_ref().is_none_or(|m| !m.stop.is_empty()) { break; }
            self.step_recorded();
            if let (Some(m), Some(w)) = (&mut self.comparison, &self.world) {
                m.sample(w);
            }
            done += 1;
            if start.elapsed() >= Duration::from_micros(budget_us.max(0) as u64) { break; }
        }
        done
    }

    #[func]
    fn storm_comparison_initial(&self) -> PackedFloat64Array {
        let Some(w) = &self.world else { return PackedFloat64Array::new(); };
        PackedFloat64Array::from(&[w.hull.length(), w.hull.breadth(), w.draft(), w.mass.mass*0.001][..])
    }

    #[func]
    fn storm_comparison_stopped(&self) -> bool {
        self.comparison.as_ref().is_none_or(|m| !m.stop.is_empty())
    }

    #[func]
    fn storm_comparison_metrics(&self) -> GString {
        let (Some(m),Some(w)) = (&self.comparison,&self.world) else { return "{}".into(); };
        let report = self.impact_summary();
        let strongest = &report["strongest"];
        let stamp = format!("{:016x}",w.state_hash());
        let data = serde_json::json!({
            "heel":m.heel, "trim":m.trim, "water_peak":m.water_peak,"water":m.water_now,
            "stop":m.stop, "seconds":w.clock.time(), "hash":stamp,
            "hits":report["count"], "breaches":report["breach_count"],
            "bow_force":report["bow_force_kn"], "stern_force":report["stern_force_kn"],
            "bow_over":report["bow"]["peak_m"], "stern_over":report["stern"]["peak_m"],
            "bow_wet":report["bow"]["wet_s"], "stern_wet":report["stern"]["wet_s"],
            "head":strongest["velocity_head_kpa"].as_f64().unwrap_or(0.0),
            "contact_speed":strongest["closing_m_s"].as_f64().unwrap_or(0.0),
        });
        GString::from(data.to_string().as_str())
    }

    /// JSON читается только в Rust, чтобы Godot не округлил 64-битные хеши.
    #[func]
    fn trial_save(&mut self) -> GString {
        self.last_error.clear();
        let (Some(recipe), Some(world)) = (&self.recipe, &self.world) else {
            self.last_error = "Нет активного испытания".into();
            return GString::new();
        };
        let save = TrialSave {
            version: TrialSave::VERSION,
            recipe: recipe.clone(),
            log: ReplayLog {
                inputs: self.replay_inputs.clone(),
                hashes: self.replay_hashes.clone(),
            },
            stride: self.blackbox_stride,
            frame_remainder: self.frame_clock.accumulator,
            current_hash: world.state_hash(),
            last_impact: self.last_impact.clone(),
        };
        match serde_json::to_string(&save) {
            Ok(json) => GString::from(json.as_str()),
            Err(e) => {
                self.last_error = e.to_string();
                GString::new()
            }
        }
    }

    /// При ошибке загрузки живой мир должен остаться без изменений.
    #[func]
    fn load_trial(&mut self, json: GString) -> bool {
        self.last_error.clear();
        let result = TrialSave::decode(&json.to_string()).and_then(|save| {
            let (world, recorder) = save.restore(Self::build_world(&save.recipe)?)?;
            Ok((save, world, recorder))
        });
        let (save, world, recorder) = match result {
            Ok(data) => data,
            Err(e) => {
                self.last_error = e;
                return false;
            }
        };
        self.frame_clock = FixedClock::new(world.clock.dt);
        self.frame_clock.accumulator = save.frame_remainder;
        self.blackbox = recorder;
        self.blackbox_stride = save.stride;
        self.last_impact = save.last_impact;
        self.recipe = Some(save.recipe);
        self.replay_inputs = save.log.inputs;
        self.replay_hashes = save.log.hashes;
        self.last_controls = self.replay_inputs.iter().rev().find_map(|item| match &item.input {
            ReplayInput::Controls(c) => Some(*c),
            _ => None,
        });
        let tr = Self::world_transform(&world);
        self.world = Some(world);
        self.base_mut().set_transform(tr);
        true
    }

    #[func]
    fn trial_blueprint(&self) -> GString {
        self.recipe.as_ref().map(|r| GString::from(r.blueprint_json.as_str())).unwrap_or_default()
    }

    #[func]
    fn simulation_time(&self) -> f64 {
        self.world.as_ref().map(|w| w.clock.time()).unwrap_or_default()
    }

    #[func]
    fn active_weather(&self) -> GString {
        if let Some(w) = &self.world {
            if w.wave_field.is_none() && w.wind_world.norm() > 0.001 {
                let degrees = w.wind_world.y.atan2(w.wind_world.x).to_degrees().rem_euclid(360.0);
                return GString::from(serde_json::json!({
                    "wind": w.wind_world.norm(), "direction": degrees, "wind_only": true
                }).to_string().as_str());
            }
        }
        let Some(field) = self.world.as_ref().and_then(|w| w.wave_field.as_ref()) else {
            return "{}".into();
        };
        for item in self.replay_inputs.iter().rev() {
            if let ReplayInput::WaveSpectrum(spec) = &item.input {
                return GString::from(serde_json::json!({
                    "wind": spec.wind_speed, "direction": spec.mean_direction.to_degrees(),
                    "seed": spec.seed.to_string(), "height": field.significant_height()
                }).to_string().as_str());
            }
        }
        "{}".into()
    }

    /// Загрузка чертежа (JSON-строка) и постановка в равновесие.
    /// Возвращает false при ошибке; текст ошибки — в `last_error()`.
    /// Новая сессия: самописец и запись replay начинаются с нуля (ПАКЕТ 010).
    #[func]
    fn load_blueprint(&mut self, json: GString, mass_kg: f64, kg: f64) -> bool {
        self.start_blueprint(json, mass_kg, kg, false, "")
    }

    fn start_blueprint(&mut self, json: GString, mass_kg: f64, kg: f64, hull_resistance: bool, scenario: &str) -> bool {
        self.last_error.clear();
        let recipe = WorldRecipe {
            blueprint_json: json.to_string(),
            mass_kg,
            kg,
            flooding_json: None,
            cargo_json: None,
            breakup: false,
            progressive_rivets: true,
            plastic_skin: true,
            coupled_skin: true,
            skin_storage: true,
            water_lock: true,
            hull_resistance,
            dynamic_resistance: hull_resistance,
            distributed_resistance: hull_resistance,
            wave_drag: hull_resistance,
            wave_side: hull_resistance,
            maneuvering: hull_resistance,
            propeller: hull_resistance,
            added_inertia: hull_resistance,
            seakeeping: hull_resistance,
            editable_drives: hull_resistance,
            steam_plant: hull_resistance,
            port_trial: scenario == "port",
            storm_trial: matches!(scenario, "storm" | "storm_bar"),
            slam_loads: hull_resistance,
            end_waves: hull_resistance,
            bar_trial: matches!(scenario, "bar" | "storm_bar"),
        };
        match Self::build_world(&recipe) {
            Ok(world) => {
                self.frame_clock = FixedClock::new(world.clock.dt);
                let tr = Self::world_transform(&world);
                self.world = Some(world);
                self.recipe = Some(recipe);
                self.blackbox = BlackBox::new();
                self.replay_inputs.clear();
                self.replay_hashes.clear();
                self.last_controls = None;
                self.last_impact = None;
                self.base_mut().set_transform(tr);
                true
            }
            Err(e) => {
                self.last_error = e;
                false
            }
        }
    }

    /// Use exactly the design mass and KG for both the probe and the trial.
    #[func]
    fn load_design(&mut self, json: GString) -> bool {
        self.start_design(json, false, "")
    }

    #[func]
    fn load_trial_design(&mut self, json: GString) -> bool {
        self.start_design(json, true, "")
    }

    #[func]
    fn load_port_design(&mut self, json: GString) -> bool {
        self.start_design(json, true, "port")
    }

    #[func]
    fn load_storm_design(&mut self, json: GString) -> bool {
        self.start_design(json, true, "storm")
    }

    #[func]
    fn load_bar_design(&mut self, json: GString) -> bool {
        self.start_design(json, true, "bar")
    }

    #[func]
    fn load_storm_bar_design(&mut self, json: GString) -> bool {
        self.start_design(json, true, "storm_bar")
    }

    #[func]
    fn bar_trial_report(&self) -> GString {
        let Some(w) = self.world.as_ref() else { return "{}".into(); };
        let Some(b) = &w.bar_trial else { return "{}".into(); };
        let position = w.origin_world();
        let bed: Vec<f64> = (0..=48).map(|i| {
            let x = b.entry + f64::from(i) / 48.0 * (b.exit - b.entry);
            b.water_level - b.bed(x, position.y)
        }).collect();
        serde_json::json!({
            "length": b.length, "entry": b.entry, "crest": b.crest, "exit": b.exit,
            "center_z": -b.center_y, "half_channel": b.half_channel, "water_y": b.water_level,
            "fairway": b.fairway, "deep": b.deep, "bed": bed,
            "x": position.x, "lateral": position.y - b.center_y,
            "bow_x": b.sample.bow_x, "stern_x": b.sample.stern_x,
            "gap": b.sample.gap, "gap_x": b.sample.point.x,
            "minimum": b.minimum, "minimum_x": b.minimum_point.x,
            "stage": b.stage, "contacts": b.contacts, "elapsed": b.elapsed,
        }).to_string().as_str().into()
    }

    /// Render packet: [time, world X/Y/Z in Godot, forward X/Z, local half beam, closing speed].
    #[func]
    fn slam_visual_events(&self) -> PackedFloat64Array {
        let mut events = PackedFloat64Array::new();
        if let Some(w) = &self.world {
            let mut recent: Vec<_> = w.slam_monitor.iter().chain(&w.stern_monitor)
                .flat_map(|m| m.visuals.iter().flatten()).collect();
            recent.sort_by(|a,b| b.time_s.total_cmp(&a.time_s));
            for event in recent.into_iter().take(3) {
                let p = event.point_world;
                let d = event.forward_world;
                for v in [event.time_s, p.x, p.z, -p.y, d.x, -d.y, event.half_beam, event.closing_m_s] {
                    events.push(v);
                }
            }
        }
        events
    }

    #[func]
    fn is_storm_trial(&self) -> bool {
        self.recipe.as_ref().is_some_and(|r| r.storm_trial)
    }

    #[func]
    fn slamming_report(&self) -> GString {
        self.impact_summary().to_string().as_str().into()
    }

    fn impact_summary(&self) -> serde_json::Value {
        let Some(w) = &self.world else { return serde_json::json!({}); };
        let Some(m) = &w.slam_monitor else { return serde_json::json!({}); };
        let monitors = w.slam_monitor.iter().chain(&w.stern_monitor);
        let latest = monitors.clone().filter_map(|s| s.latest)
            .max_by(|a,b| a.time_s.total_cmp(&b.time_s));
        let strongest = monitors.clone().filter_map(|s| s.strongest)
            .max_by(|a,b| a.closing_m_s.total_cmp(&b.closing_m_s));
        let loads = w.slam_loads.iter().chain(&w.stern_loads);
        let last = loads.clone().filter(|l| l.last.is_some())
            .max_by(|a,b| a.last_time.total_cmp(&b.last_time));
        let mut data = serde_json::json!({
            "count": monitors.map(|s| s.count).sum::<u64>(), "latest": latest, "strongest": strongest,
            "loads_enabled": w.slam_loads.is_some(),
            "load": last.and_then(|l| l.last),
            "breach_count": loads.clone().map(|l| l.breach_count).sum::<u32>(),
            "last_breach": loads.filter_map(|l| l.last_breach.as_ref())
                .max_by(|a,b| a.time_s.total_cmp(&b.time_s))
        });
        if let Some(stern) = &w.stern_monitor {
            data["bow"] = serde_json::json!(m.exposure);
            data["stern"] = serde_json::json!(stern.exposure);
            data["bow_hits"] = m.count.into();
            data["stern_hits"] = stern.count.into();
            data["bow_force_kn"] = w.slam_loads.as_ref().map_or(0., |l| l.peak_kn).into();
            data["stern_force_kn"] = w.stern_loads.as_ref().map_or(0., |l| l.peak_kn).into();
        }
        data
    }

    fn start_design(&mut self, json: GString, hull_resistance: bool, scenario: &str) -> bool {
        let design = Self::parse_hull(&json.to_string()).and_then(|hull| {
            shipyard_core::hydrostatics::design_float(&hull).map_err(|e| e.to_string())
        });
        match design {
            Ok((_, mp)) => self.start_blueprint(json, mp.mass, mp.kg, hull_resistance, scenario),
            Err(e) => {
                self.last_error = e;
                false
            }
        }
    }

    /// Считывается вместе с мешем даже при ускоренной перемотке между отчётами HUD.
    #[func]
    fn flood_volume_m3(&self) -> f64 {
        self.world
            .as_ref()
            .and_then(|w| w.flooding.as_ref())
            .map_or(0.0, |net| net.total_water())
    }

    /// Неизменные локальные границы воздушных и водяных ячеек для маски моря.
    /// Пары углов в осях Godot; включаются и сухие ячейки.
    #[func]
    fn flood_render_boxes(&self) -> PackedVector3Array {
        let Some(net) = self.world.as_ref().and_then(|w| w.flooding.as_ref()) else {
            return PackedVector3Array::new();
        };
        let mut points = Vec::with_capacity(net.compartments.len() * 2);
        for c in &net.compartments {
            points.push(Vector3::new(
                c.x_start as f32,
                c.base_z as f32,
                (-c.y_center - c.breadth * 0.5) as f32,
            ));
            points.push(Vector3::new(
                c.x_end() as f32,
                (c.base_z + c.height) as f32,
                (-c.y_center + c.breadth * 0.5) as f32,
            ));
        }
        PackedVector3Array::from(points.as_slice())
    }

    #[func]
    fn deck_scupper_lps(&self) -> f64 {
        use shipyard_core::flooding::OpeningKind;
        self.world.as_ref().and_then(|w| w.flooding.as_ref()).map_or(0.0, |net|
            1000. * net.openings.iter().filter(|o| o.kind == OpeningKind::Scupper)
                .map(|o| o.moved.max(0.0)).sum::<f64>())
    }

    #[func]
    fn deck_water_m3(&self) -> f64 {
        self.world.as_ref().and_then(|w| w.flooding.as_ref()).map_or(0.0, |net| {
            net.compartments.iter().filter(|c| c.weather_deck).map(|c| c.water).sum()
        })
    }

    /// Вода на открытой палубе. Масса (кг), ЦТ (м), средняя скорость
    /// вдоль и поперёк судна (м/с), приток, слив и передача внутрь (м³/с).
    #[func]
    fn deck_water_report(&self) -> PackedFloat64Array {
        use shipyard_core::flooding::Port;
        let Some(n) = self.world.as_ref().and_then(|w| w.flooding.as_ref())
            .filter(|n| n.weather_flow) else { return PackedFloat64Array::new(); };
        let mut data = [0.; 9];
        for (i,c) in n.compartments.iter().enumerate().filter(|(_,c)| c.weather_deck && c.water>0.) {
            let p = n.surface(i).centroid;
            let [u,v] = n.current(i);
            data[0] += c.water;
            for (dst, x) in data[1..6].iter_mut().zip([p.x,p.y,p.z,u,v]) {
                *dst += c.water*x;
            }
        }
        let volume = data[0];
        if volume > 0. {
            for x in &mut data[1..6] { *x /= volume; }
        }
        data[0] *= n.rho;
        let on_deck = |p| matches!(p,Port::Compartment(i) if n.compartments[i].weather_deck);
        for o in n.openings.iter().filter(|o| o.moved != 0.) {
            let (src,dst) = if o.moved>0. {(o.a,o.b)} else {(o.b,o.a)};
            if on_deck(src) == on_deck(dst) {continue;}
            if src == Port::Sea {data[6] += o.moved.abs();}
            else if dst == Port::Sea {data[7] += o.moved.abs();}
            else if on_deck(src) {data[8] += o.moved.abs();}
            else {data[8] -= o.moved.abs();}
        }
        PackedFloat64Array::from(&data[..])
    }

    /// Геометрия последнего шага в локальной СК корабля. Пустой трюм
    /// возвращает null. Вызов не изменяет мир и журнал повторов.
    #[func]
    fn flood_mesh(&self) -> Option<Gd<ArrayMesh>> {
        self.flood_mesh_at(PackedVector4Array::new())
    }

    #[func]
    fn flood_mesh_at(&self, points: PackedVector4Array) -> Option<Gd<ArrayMesh>> {
        let w = self.world.as_ref()?;
        let data = w.projected_flood_mesh(|o| projected_side(o, points.as_slice()))?;
        if data.is_empty() {
            return None;
        }
        let convert = |p: &shipyard_core::hydrostatics::Vec3| {
            Vector3::new(p.x as f32, p.z as f32, -p.y as f32)
        };
        let mut positions = Vec::with_capacity(data.len());
        let mut normals = Vec::with_capacity(data.len());
        let mut uv = Vec::with_capacity(data.len());
        for tri in data.chunks(3) {
            for i in [0, 2, 1] {
                let v = &tri[i];
                positions.push(convert(&v.position));
                normals.push(convert(&v.normal));
                uv.push(Vector2::new(v.uv[0], v.uv[1]));
            }
        }
        let mut arrays = Array::<Variant>::new();
        arrays.resize_default(ARRAY_MAX);
        arrays.set(ARRAY_VERTEX, &PackedVector3Array::from(positions.as_slice()).to_variant());
        arrays.set(ARRAY_NORMAL, &PackedVector3Array::from(normals.as_slice()).to_variant());
        arrays.set(
            ARRAY_TEX_UV,
            &godot::builtin::PackedVector2Array::from(uv.as_slice()).to_variant(),
        );
        let mut mesh = ArrayMesh::new_gd();
        mesh.add_surface_from_arrays(godot::classes::mesh::PrimitiveType::TRIANGLES, &arrays);
        Some(mesh)
    }

    /// Проба одной детали с нагрузкой Н/м. Не изменяет симуляцию.
    #[func]
    fn member_report(&mut self, json:GString, id:i64, line_load:f64)->GString {
        let result=Self::parse_hull(&json.to_string()).and_then(|h|{
            h.check_member(id as u32,line_load).map_err(|e|e.to_string())
        });
        match result {
            Ok(report)=>GString::from(export::to_json(&report).as_str()),
            Err(e)=>{self.last_error=e;"{}".into()}
        }
    }

    /// Серый меш корпуса из лофта ядра. Конверсия осей + наружные нормали.
    /// Развёртка крепежа на действительных треугольниках листа, координаты судовые.
    #[func]
    fn rivet_layout(&self, json: GString) -> GString {
        let Ok(h) = Self::parse_hull(&json.to_string()) else {
            return "[]".into();
        };
        let Ok(items) = h.rivet_layout() else {
            return "[]".into();
        };
        export::to_json(&items).as_str().into()
    }

    /// На ходу передаём только ключ пролёта, усилие, предел и время срыва.
    #[func]
    fn rivet_report(&self) -> PackedFloat64Array {
        let mut data = PackedFloat64Array::new();
        if let Some(st) = self.world.as_ref().and_then(|w| w.structure.as_ref()) {
            for j in &st.joints {
                for v in [
                    j.key as f64,
                    j.force_n,
                    j.limit_n,
                    j.failed_at.unwrap_or(-1.),
                ] {
                    data.push(v);
                }
            }
        }
        data
    }

    #[func]
    fn can_dent_skin(&self, point: Vector3, normal: Vector3) -> bool {
        let local = |v: Vector3| {
            shipyard_core::hydrostatics::Vec3::new(v.x as f64, -(v.z as f64), v.y as f64)
        };
        self.world.as_ref().is_some_and(|w| w.can_dent_skin(local(point), local(normal)))
    }

    /// Пары в системе Godot. Центр и радиус, наружная нормаль и остаточная стрелка.
    #[func]
    fn skin_dents(&self) -> PackedVector4Array {
        let mut data = PackedVector4Array::new();
        if let Some(w) = &self.world {
            for d in &w.shell_damage.dents {
                for (p, value) in [(d.center, d.radius), (d.outward, d.depth)] {
                    data.push(Vector4::new(p.x as f32, p.z as f32, -p.y as f32, value as f32));
                }
            }
        }
        data
    }

    #[func]
    fn skin_damage(&self) -> PackedFloat64Array {
        let Some(w) = &self.world else { return PackedFloat64Array::new() };
        if !w.plastic_skin || w.hull.lofted_shell != Some(true) {
            return PackedFloat64Array::new();
        }
        let d = &w.shell_damage;
        PackedFloat64Array::from(&[
            d.dents.len() as f64,
            d.dents.iter().map(|x| x.depth).fold(0., f64::max),
            d.dents.iter().map(|x| x.rib_depth).fold(0., f64::max),
            d.jammed as f64,
        ][..])
    }

    /// Текущая потеря погружённого объёма, участки рам, пролёты и их перегрузка.
    #[func]
    fn crush_report(&self) -> GString {
        let Some(w) = &self.world else {return "{}".into()};
        if !w.coupled_skin {return "{}".into();}
        let d = &w.shell_damage;
        let plates: Vec<_> = d.plates.iter().map(|p| serde_json::json!({
            "x": p.point.x, "span": p.span, "t": p.gauge, "load": p.pressure,
            "limit": p.limit_pa(), "damage": p.damage, "opening":p.opening
        })).collect();
        let mut report = serde_json::json!({
            "lost_m3": w.dent_volume(), "broken":d.breaks.len(), "plates":plates
        });
        if w.skin_storage {
            if let Some(net) = &w.flooding {
                let (volume, rise) = net.shell_storage();
                report["capacity_loss_m3"] = volume.into();
                report["level_rise_m"] = rise.into();
                if w.water_lock {
                    let (now, peak) = net.lock_report();
                    report["lock_pa"] = now.into();
                    report["peak_lock_pa"] = peak.into();
                }
            }
        }
        GString::from(report.to_string().as_str())
    }

    #[func]
    fn rib_breaks(&self) -> PackedVector4Array {
        let mut data = PackedVector4Array::new();
        if let Some(w) = &self.world {
            for b in &w.shell_damage.breaks {
                let p=b.point;
                data.push(Vector4::new(p.x as f32,p.z as f32,-p.y as f32,b.radius as f32));
            }
        }
        data
    }

    /// Индексы фактически срезанных стержней по листам, без пересылки всего чертежа.
    #[func]
    fn rivet_cuts(&self) -> PackedInt32Array {
        let mut cuts = PackedInt32Array::new();
        if let Some(st) = self.world.as_ref().and_then(|w| w.structure.as_ref()) {
            for j in &st.joints {
                let Some(g) = &j.grips else {
                    // В старых повторах вместе с накладкой исчезала вся группа.
                    if j.failed_at.is_some() {
                        for i in 0..j.pins.len() {
                            cuts.push(j.key as i32);
                            cuts.push(i as i32);
                        }
                    }
                    continue;
                };
                if g.remaining == g.pins.len() {
                    continue;
                }
                for (i, _) in g.pins.iter().enumerate().filter(|(_, p)| p.cut) {
                    cuts.push(j.key as i32);
                    cuts.push(i as i32);
                }
            }
        }
        cuts
    }

    /// Число целых, наибольшая нагрузка на стержень, предел, длина щели,
    /// проходная площадь, фактический расход и признак примыкания к стыку.
    #[func]
    fn rivet_detail(&self, key: i64) -> PackedFloat64Array {
        let mut data = PackedFloat64Array::new();
        let Some(w) = &self.world else { return data };
        let Some(st) = &w.structure else { return data };
        let Some(j) = st.joints.iter().find(|j| j.key == key as usize) else {
            return data;
        };
        let Some(g) = &j.grips else { return data };
        let (mut length, mut area, mut flow) = (0., 0., 0.);
        if let Some(net) = &w.flooding {
            for o in g
                .lips
                .iter()
                .flat_map(|e| &e.parts)
                .filter_map(|part| net.openings.get(part.opening))
            {
                length += o.slit_length;
                area += o.effective_area();
                flow += o.moved;
            }
        }
        let peak = g.pins.iter().map(|p| p.load_n).fold(0., f64::max);
        for value in [
            g.remaining as f64,
            peak,
            j.pin_n,
            length,
            area,
            flow,
            g.lips.len() as f64,
        ] {
            data.push(value);
        }
        data
    }

    /// Отрезки раскрытых кромок в локальных координатах Godot. Концы,
    /// полуширина щели после ремонта и номер проёма для консоли живучести.
    #[func]
    fn rivet_slits(&self) -> PackedVector4Array {
        let mut data = PackedVector4Array::new();
        let Some(w) = &self.world else { return data };
        let Some(net) = &w.flooding else {return data};
        // Щель в пролёте использует ту же маску, струю и пластырь, что кромка.
        for plate in &w.shell_damage.plates {
            if !plate.torn {continue;}
            let Some(k) = plate.opening else {continue};
            let Some(o) = net.openings.get(k) else {continue};
            let arm = plate.tangent * (0.5 * o.slit_length);
            let half = (0.5 * o.effective_area() / o.slit_length) as f32;
            for (p,value) in [(plate.point-arm,half),(plate.point+arm,k as f32)] {
                data.push(Vector4::new(p.x as f32,p.z as f32,-p.y as f32,value));
            }
        }
        let Some(st) = &w.structure else {return data};
        for g in st.joints.iter().filter_map(|j| j.grips.as_ref()) {
            if g.remaining == g.pins.len() {
                continue;
            }
            for edge in g.lips.iter().flat_map(|e| &e.parts) {
                let k = edge.opening;
                let Some(o) = net.openings.get(k) else {
                    continue;
                };
                let half = (0.5 * o.effective_area() / o.slit_length) as f32;
                for (p, value) in [(edge.a, half), (edge.b, k as f32)] {
                    data.push(Vector4::new(p[0] as f32, p[2] as f32, -p[1] as f32, value));
                }
            }
        }
        data
    }

    #[func]
    fn design_mesh(&mut self, json:GString)->Option<Gd<ArrayMesh>>{
        let hull=Self::parse_hull(&json.to_string()).ok()?;
        Self::mesh_from_hull(&hull,32)
    }

    fn plan_beams(hull: &Hull, edit: &serde_json::Value)
        -> std::result::Result<(Hull, shipyard_core::geometry::RunReport), String> {
        let run = serde_json::from_value(edit.clone()).map_err(|_| "Проверьте параметры бимсов".to_string())?;
        hull.with_beam_run(run).map_err(|e| e.to_string())
    }

    fn plan_longitudinal(hull: &Hull, edit: &serde_json::Value)
        -> std::result::Result<(Hull, shipyard_core::geometry::longitudinal::LongReport), String> {
        let run = serde_json::from_value(edit.clone()).map_err(|_| "Проверьте параметры продольного набора".to_string())?;
        hull.with_long_run(run).map_err(|e| e.to_string())
    }

    #[func]
    fn preview_beam_run(&mut self, json: GString, edit_json: GString) -> GString {
        let result = Self::parse_hull(&json.to_string()).and_then(|h| {
            let edit: serde_json::Value = serde_json::from_str(&edit_json.to_string()).map_err(|e| e.to_string())?;
            if edit.get("kind").and_then(|v| v.as_str()) == Some("long_run") {
                let (_, report) = Self::plan_longitudinal(&h, &edit)?;
                return serde_json::to_string(&report).map_err(|e| e.to_string());
            }
            let (_, report) = Self::plan_beams(&h, &edit)?;
            serde_json::to_string(&report).map_err(|e| e.to_string())
        });
        match result {
            Ok(j) => GString::from(j.as_str()),
            Err(e) => { self.last_error = e; GString::new() }
        }
    }

    /// Посадка полок стойки по обводам. Прямоугольник и результат в см.
    #[func]
    fn wall_post_seat(&self, json: GString, index: i64, footprint: Vector4i) -> PackedInt32Array {
        let Ok(h) = Self::parse_hull(&json.to_string()) else {
            return PackedInt32Array::new();
        };
        let Some(w) = h.parts.get(index as usize).filter(|w| w.steel_wall()) else {
            return PackedInt32Array::new();
        };
        let rect =
            [footprint.x, footprint.y, footprint.z, footprint.w].map(|v| f64::from(v) * 0.01);
        h.wall_post_seat(w, [rect[0], rect[1]], [rect[2], rect[3]])
            .map_or_else(PackedInt32Array::new, |v| PackedInt32Array::from(&v[..]))
    }

    /// Пролёты по геометрии чертежа, до запуска расчёта затопления.
    #[func]
    fn wall_support_report(&self, json: GString, index: i64) -> GString {
        let Ok(h) = Self::parse_hull(&json.to_string()) else {
            return GString::new();
        };
        let Some(wall) = h.parts.get(index as usize).filter(|w| w.steel_wall()) else {
            return GString::new();
        };
        let report = h.wall_layouts(std::slice::from_ref(wall));
        serde_json::to_string(&report[0])
            .map_or_else(|_| GString::new(), |s| GString::from(s.as_str()))
    }

    #[func]
    fn yard_geometry(&self, json: GString) -> GString {
        let Ok(h) = Self::parse_hull(&json.to_string()) else { return "{}".into(); };
        let data = serde_json::json!({
            "stations":h.rib_stations().unwrap_or_default(),
            "ribs":h.rib_lines(),
            "walls":h.wall_triangles(),
            "beams":h.deck_beams().unwrap_or_default()
        });
        GString::from(data.to_string().as_str())
    }

    #[func]
    fn span_layout(&mut self, json: GString) -> GString {
        let Ok(hull) = Self::parse_hull(&json.to_string()) else { return "[]".into(); };
        let Some(w) = hull.workbench else { return "[]".into(); };
        serde_json::to_string(&w.span_boxes().unwrap_or_default()).unwrap_or_default().as_str().into()
    }

    #[func]
    fn deck_mesh(&mut self, json: GString, index: i64) -> Option<Gd<ArrayMesh>> {
        let hull = Self::parse_hull(&json.to_string()).ok()?;
        let deck = hull.decks.get(usize::try_from(index).ok()?)?;
        Self::array_mesh(deck.mesh_on(Some(&hull)), None)
    }

    #[func]
    fn deck_outline(&self, json: GString, index: i64) -> PackedVector3Array {
        let Ok(hull) = Self::parse_hull(&json.to_string()) else { return PackedVector3Array::new(); };
        let Some(deck) = usize::try_from(index).ok().and_then(|i| hull.decks.get(i)) else {
            return PackedVector3Array::new();
        };
        let vertices: Vec<_> = deck.outline(&hull).into_iter().flatten()
            .map(|[x, y, z]| Vector3::new(x as f32, z as f32, -y as f32)).collect();
        PackedVector3Array::from(vertices.as_slice())
    }

    #[func]
    fn deck_hatch_hinge(&self, json: GString, index: i64) -> PackedVector3Array {
        let Ok(hull) = Self::parse_hull(&json.to_string()) else { return PackedVector3Array::new(); };
        let Some(deck) = usize::try_from(index).ok().and_then(|i| hull.decks.get(i)) else {
            return PackedVector3Array::new();
        };
        let Some(h) = &deck.hatch else { return PackedVector3Array::new(); };
        let x = h.x[0];
        let hinge = [h.y[1], h.y[0]].map(|y| Vector3::new(x as f32, deck.height_on(&hull, x, y) as f32, -y as f32));
        PackedVector3Array::from(hinge.as_slice())
    }

    #[func]
    fn deck_hatch_mesh(&self, json: GString, index: i64) -> Option<Gd<ArrayMesh>> {
        let hull = Self::parse_hull(&json.to_string()).ok()?;
        let deck = hull.decks.get(usize::try_from(index).ok()?)?;
        Self::array_mesh(deck.hatch_mesh_on(Some(&hull))?, None)
    }

    #[func]
    fn build_mesh(&self, samples: i64) -> Option<Gd<ArrayMesh>> {
        let w = self.world.as_ref()?;
        Self::mesh_from_hull(&w.hull, samples)
    }

    /// Меш обломка (ПАКЕТ 005/010): лофт под-корпуса фрагмента в его локальных
    /// корабельных осях. Ставится узлом с трансформом `debris_transform(index)`.
    /// Неверный индекс / корпус цел → null.
    #[func]
    fn debris_mesh(&self, index: i64, samples: i64) -> Option<Gd<ArrayMesh>> {
        let w = self.world.as_ref()?;
        let f = w.debris.as_ref()?.fragments.get(index as usize)?;
        Self::mesh_from_hull(&f.hull, samples)
    }

    /// Трансформ узла обломка в осях Godot (ПАКЕТ 010). Неверный индекс → identity.
    #[func]
    fn debris_transform(&self, index: i64) -> Transform3D {
        let Some(w) = self.world.as_ref() else {
            return Transform3D::IDENTITY;
        };
        match w.debris.as_ref().and_then(|f| f.fragments.get(index as usize)) {
            Some(f) => Self::world_transform(f),
            None => Transform3D::IDENTITY,
        }
    }

    /// JSON-снимок гидростатики для HUD (динамическое состояние, не равновесие).
    #[func]
    fn hydro_report(&self) -> GString {
        let Some(w) = self.world.as_ref() else {
            return "{}".into();
        };
        let (heel, trim) = w.attitude();
        let hydro = w.last_hydro;
        let st = FloatState {
            sinkage: w.draft() * heel.cos() * trim.cos(),
            heel,
            trim,
            hydro,
            gm: hydro.gm(w.mass.kg),
        };
        // ПАКЕТ 010: свободные поверхности затопления входят в gm_fluid_m /
        // free_surface_loss_gm_m отчёта (сырой gm_m не меняется — контракт Фазы 2).
        let fs_sum = w
            .flooding
            .as_ref()
            .map(|n| n.free_surface_moment_sum())
            .unwrap_or(0.0);
        let snap = export::hydro_snapshot(&w.hull, &w.loaded_mass(), &st, fs_sum, w.rho);
        GString::from(export::to_json(&snap).as_str())
    }

    /// JSON состояния тела (tick, time, position, quaternion, state_hash) для HUD/replay.
    #[func]
    fn state_report(&self) -> GString {
        let Some(w) = self.world.as_ref() else {
            return "{}".into();
        };
        GString::from(export::to_json(&export::ship_state(w)).as_str())
    }

    /// Временная тяга для ходовой пробы, пока игрок не устанавливает движитель.
    #[func]
    fn trial_thrust_limit(&self) -> f64 {
        self.world.as_ref().map_or(20_000.0, |w| {
            w.propeller.map_or_else(|| w.nominal_trial_thrust(), |p| p.max_thrust)
        })
    }

    #[func]
    fn dynamic_resistance(&self) -> bool {
        self.recipe.as_ref().is_some_and(|r| r.dynamic_resistance && r.hull_resistance)
    }

    /// Скорость (м/с), сопротивление горизонтальному движению (Н), смоченная
    /// поверхность (м²). Старые испытания используют прежнее демпфирование.
    #[func]
    fn resistance_report(&self) -> PackedFloat64Array {
        let Some(w) = self.world.as_ref() else {
            return PackedFloat64Array::new();
        };
        let Some((drag, area)) = w.resistance_reading() else {
            return PackedFloat64Array::new();
        };
        let v = w.body.velocity;
        PackedFloat64Array::from(&[
            v.x.hypot(v.y),
            drag,
            area,
        ][..])
    }

    /// Расширенные показания для панели. Четвёртый канал в новых
    /// рейсах — момент сопротивления вокруг мировой вертикали, Н·м.
    #[func]
    fn resistance_detail(&self) -> PackedFloat64Array {
        let Some(w) = self.world.as_ref().filter(|w| w.distributed_resistance()) else {
            return self.resistance_report();
        };
        let Some((model, force, moment)) = w.resistance_load(w.last_hydro.volume) else {
            return PackedFloat64Array::new();
        };
        let v = w.body.velocity;
        PackedFloat64Array::from(&[v.x.hypot(v.y), force.norm(), model.wetted_area, moment.z][..])
    }

    /// Продольная скорость относительно воды без вертикальной качки.
    #[func]
    fn forward_water_speed(&self) -> f64 {
        let Some(w) = self.world.as_ref().filter(|w| w.debris.is_none()) else { return 0.; };
        let axis = w.body.orientation.transform_vector(&shipyard_core::hydrostatics::Vec3::x());
        let horizontal = axis.x.hypot(axis.y);
        if horizontal < 0.1 {
            0.
        } else {
            let v = w.velocity_through_water();
            (v.x * axis.x + v.y * axis.y) / horizontal
        }
    }

    #[func]
    fn wave_side_load_n(&self) -> f64 {
        self.world.as_ref().and_then(|w| w.wave_side.as_ref()).map_or(0.0, |side| side.last_side_n)
    }

    #[func]
    fn wave_drag_n(&self) -> f64 {
        self.world.as_ref().map_or(0.0, |w| w.wave_drag_force(w.last_hydro.volume).norm())
    }

    #[func]
    fn rudder_report(&self) -> PackedFloat64Array {
        let Some(w) = self.world.as_ref().filter(|w| w.debris.is_none()) else {
            return PackedFloat64Array::new();
        };
        let Some(r) = w.rudder else { return PackedFloat64Array::new(); };
        let (force, torque) = w.rudder_load(w.last_hydro.volume);
        PackedFloat64Array::from(&[r.angle.to_degrees(), force.norm(), torque.z][..])
    }

    #[func]
    fn windage_report(&self) -> PackedFloat64Array {
        let Some(w) = self.world.as_ref().filter(|w| w.debris.is_none()) else {
            return PackedFloat64Array::new();
        };
        let Some(wind) = w.windage else { return PackedFloat64Array::new(); };
        let (force, torque) = w.windage_load();
        PackedFloat64Array::from(&[wind.area[0], wind.area[1], force.norm(), torque.x, torque.z][..])
    }

    #[func]
    fn propeller_report(&self) -> PackedFloat64Array {
        let Some(w) = self.world.as_ref().filter(|w| w.debris.is_none()) else {
            return PackedFloat64Array::new();
        };
        if let Some(drives) = &w.installed_drives {
            let mut selected = None;
            let mut thrust = 0.0;
            let mut strongest = -1.0;
            for drive in drives.iter().filter(|d| d.shaft_id.is_some()) {
                let load = w.drive_sample(drive,w.last_hydro.volume);
                thrust += load.thrust;
                if load.thrust.abs() > strongest {
                    strongest = load.thrust.abs();
                    selected = Some((drive, load));
                }
            }
            let Some((drive, load)) = selected else { return PackedFloat64Array::new(); };
            let p = drive.propeller;
            let origin = w.origin_world() + w.body.orientation.transform_vector(&p.center);
            let heading = w.body.orientation.transform_vector(&drive.axis);
            return PackedFloat64Array::from(&[60.0*p.rps, thrust, load.jet_delta, load.wet, p.diameter,
                (strongest/p.max_thrust).clamp(0.0,1.0), origin.x, -origin.y, heading.x, -heading.y, load.thrust][..]);
        }
        let Some(p) = w.propeller else { return PackedFloat64Array::new(); };
        let load = w.propeller_sample(w.last_hydro.volume);
        let origin = w.origin_world() + w.body.orientation.transform_vector(&p.center);
        let heading = w.body.orientation.transform_vector(&shipyard_core::hydrostatics::Vec3::x());
        PackedFloat64Array::from(&[
            60.0 * p.rps, load.thrust, load.jet_delta, load.wet, p.diameter,
            (load.thrust.abs() / p.max_thrust).clamp(0.0, 1.0),
            origin.x, -origin.y, heading.x, -heading.y,
        ][..])
    }

    /// Оценки периодов при спуске в секундах, затем масса по вертикали в кг.
    #[func]
    fn seakeeping_report(&self) -> PackedFloat64Array {
        let Some(w) = self.world.as_ref().filter(|w| w.debris.is_none()) else {
            return PackedFloat64Array::new();
        };
        let Some(water) = w.seakeeping else { return PackedFloat64Array::new(); };
        let t = water.periods();
        PackedFloat64Array::from(&[t.x, t.y, t.z, water.at_cg(w.mass.cg())[(0, 0)]][..])
    }

    #[func]
    fn added_inertia_report(&self) -> PackedFloat64Array {
        let Some(w) = self.world.as_ref().filter(|w| w.debris.is_none()) else {
            return PackedFloat64Array::new();
        };
        let Some(a) = w.added_inertia else { return PackedFloat64Array::new(); };
        let comparison = a.compare(&w.body, w.mass.cg().x);
        PackedFloat64Array::from(&[a.sway_kg, a.yaw_center_kg_m2,
            comparison[0], comparison[1], comparison[2], comparison[3]][..])
    }

    /// По одному ряду на винт: ID, ID вала (−1 если нет), обороты для
    /// изображения (с учётом руки винта), тяга и доля диска под водой.
    #[func]
    fn installed_drive_report(&self) -> PackedFloat64Array {
        let mut result = PackedFloat64Array::new();
        let Some(w) = self.world.as_ref().filter(|w| w.debris.is_none()) else { return result; };
        let Some(drives) = &w.installed_drives else { return result; };
        for d in drives {
            let sample = w.drive_sample(d,w.last_hydro.volume);
            for v in [f64::from(d.id),d.shaft_id.map_or(-1.,f64::from),
                d.propeller.rps*60.0*if d.left_hand {-1.0} else {1.0},
                sample.thrust,sample.wet] {
                result.push(v);
            }
        }
        result
    }

    /// Лёгкий снимок для анимации, без повторного расчёта упора.
    #[func]
    fn drive_motion(&self) -> PackedFloat64Array {
        let mut result = PackedFloat64Array::new();
        if let Some(drives) = self.world.as_ref().filter(|w| w.debris.is_none())
            .and_then(|w| w.installed_drives.as_ref())
        {
            for d in drives {
                for v in [f64::from(d.id), d.shaft_id.map_or(-1., f64::from), d.angle,
                    d.propeller.rps * 60. * if d.left_hand { -1. } else { 1. }] {
                    result.push(v);
                }
            }
        }
        result
    }

    /// Выбросы в мировых координатах Godot. Порядок полей см. SteamPlant::plume.
    #[func]
    fn stack_plume(&self) -> PackedFloat64Array {
        let mut result = PackedFloat64Array::new();
        if let Some(plant) = self.world.as_ref().filter(|w| w.debris.is_none())
            .and_then(|w| w.steam.as_ref())
        {
            for (id, time, age, p, diameter, rate) in plant.plume() {
                result.extend([f64::from(id), time, age, p.x, p.z, -p.y, diameter, rate]);
            }
        }
        result
    }

    #[func]
    fn steam_report(&self) -> GString {
        let Some(p) = self.world.as_ref().filter(|w| w.debris.is_none()).and_then(|w|w.steam.as_ref()) else {
            return "{}".into();
        };
        p.report().to_string().as_str().into()
    }

    #[func]
    fn header_order(&mut self, engine: i64, open: bool) -> bool {
        let (Ok(engine), Some(world)) = (u32::try_from(engine), self.world.as_mut()) else {
            return false;
        };
        if !world.header_order(engine, open) {
            return false;
        }
        self.record_input(ReplayInput::Header { engine, open });
        true
    }

    #[func]
    fn pipe_order(&mut self, boiler: i64, engine: i64, action: i64) -> bool {
        let (Ok(boiler),Ok(engine),Ok(action))=(u32::try_from(boiler),u32::try_from(engine),u8::try_from(action)) else { return false; };
        let Some(w)=self.world.as_mut() else { return false; };
        if !w.pipe_order(boiler,engine,action) {return false;}
        self.record_input(ReplayInput::Pipe { boiler,engine,action });
        true
    }

    #[func]
    fn stoke(&mut self, mode: i64) -> bool {
        let Ok(mode) = u8::try_from(mode) else {return false;};
        let Some(w) = self.world.as_mut() else { return false; };
        if !w.stoke(mode) {return false;}
        self.record_input(ReplayInput::Stoke { mode });
        true
    }

    #[func]
    fn set_telegraph(&mut self, independent: bool, port: f64, center: f64, starboard: f64) -> bool {
        let Some(w) = self.world.as_mut() else { return false; };
        let request = independent.then_some([port, center, starboard]);
        if w.telegraph == request { return true; }
        if !w.set_telegraph(request) { return false; }
        self.record_input(ReplayInput::Telegraph(request));
        true
    }

    /// [Раздельно, три задания, три числа активных валов, три суммы
    /// тяг, три средних оборота]. Порядок: левый, средний, правый.
    #[func]
    fn telegraph_report(&self) -> PackedFloat64Array {
        let Some(w) = self.world.as_ref().filter(|w| w.debris.is_none()) else {
            return PackedFloat64Array::new();
        };
        let Some(drives) = &w.installed_drives else { return PackedFloat64Array::new(); };
        let mut data = [0.0; 13];
        data[0] = if w.telegraph.is_some() {1.0} else {0.0};
        data[1..4].copy_from_slice(&w.telegraph.unwrap_or([0.0; 3]));
        for d in drives.iter().filter(|d| d.shaft_id.is_some()) {
            let i = d.channel;
            data[4+i] += 1.0;
            data[7+i] += w.drive_sample(d,w.last_hydro.volume).thrust;
            data[10+i] += 60.0*d.propeller.rps;
        }
        for i in 0..3 {
            data[10+i] /= data[4+i].max(1.0);
        }
        PackedFloat64Array::from(&data[..])
    }

    #[func]
    fn design_shaft(&self, json: GString, prop_id: i64) -> i64 {
        Self::parse_hull(&json.to_string()).ok().and_then(|h| {
            let bench = h.workbench?;
            let prop = bench.blocks.iter().find(|b| i64::from(b.id) == prop_id)?;
            bench.shaft_for(prop).map(|s| i64::from(s.id))
        }).unwrap_or(-1)
    }

    /// Контуры X/Z переданы исходной геометрией района, не слоем карты.
    #[func]
    fn set_coastal_land(&mut self, polygons: GString) -> bool {
        if polygons.len()>8192 { return false; }
        let Ok(mut shores) = serde_json::from_str::<Vec<Vec<[f64; 2]>>>(&polygons.to_string()) else {
            return false;
        };
        for point in shores.iter_mut().flatten() {
            point[1] = -point[1];
        }
        let Some(world) = self.world.as_mut() else { return false; };
        if !world.set_coastal_land(&shores) { return false; }
        self.record_input(ReplayInput::CoastalLand(shores));
        true
    }

    #[func]
    fn has_coastal_land(&self) -> bool {
        self.world.as_ref().is_some_and(|w| w.coastal_land.is_some())
    }

    #[func]
    fn set_traffic_wake(&mut self, start: Vector2, heading: Vector2, length: f64, speed: f64) -> bool {
        let route = shipyard_core::simulation::TrafficWake {
            start: [f64::from(start.x), -f64::from(start.y)],
            direction: [f64::from(heading.x), -f64::from(heading.y)],
            length,
            speed,
        };
        let Some(w) = self.world.as_mut() else { return false };
        if !w.set_traffic_wake(route) {
            return false;
        }
        self.record_input(ReplayInput::TrafficWake(route));
        true
    }

    #[func]
    fn has_traffic_wake(&self) -> bool {
        self.world.as_ref().is_some_and(|w| w.traffic_wake.is_some())
    }

    /// Маршрут, локальное время, положение и параметры одной и той же волны для Godot.
    #[func]
    fn traffic_wake_report(&self) -> PackedFloat64Array {
        use shipyard_core::simulation::traffic_wake::*;
        let Some(w) = self.world.as_ref() else { return PackedFloat64Array::new() };
        let Some(route) = w.traffic_wake else { return PackedFloat64Array::new() };
        let t = w.clock.time();
        let position = route.vessel_position(t);
        let at = w.origin_world();
        let [x,y] = position.unwrap_or([
            route.start[0] + route.direction[0] * route.length,
            route.start[1] + route.direction[1] * route.length,
        ]);
        PackedFloat64Array::from(&[route.start[0], -route.start[1], route.direction[0], -route.direction[1],
            route.length, route.speed, route.local_time(t), x, -y, if position.is_some() { 1. } else { 0. },
            LATERAL_SPEED, WAVELENGTH, PACKET_HALF, WAKE_HALF, SOURCE_HEIGHT,
            if w.local_water.is_some(){w.local_height(at.x,at.y)}else{route.height(at.x, at.y, t)}, w.water_level][..])
    }

    #[func]
    fn traffic_wake_height_at(&self, x: f64, z: f64) -> f64 {
        let Some(w) = self.world.as_ref() else { return 0. };
        if !x.is_finite() || !z.is_finite() { return 0.; }
        if w.local_water.is_some() {
            return w.local_height(x, -z);
        }
        w.traffic_wake.map_or(0., |r| r.height(x, -z, w.clock.time()))
    }

    #[func]
    fn set_coastal_current(&mut self, json: GString) -> bool {
        if json.len() > 4096 {
            return false;
        }
        let Ok(mut flow) = serde_json::from_str::<shipyard_core::simulation::CurrentChart>(
            &json.to_string(),
        ) else {
            return false;
        };
        flow.center[1] = -flow.center[1];
        flow.peak[1] = -flow.peak[1];
        let Some(w) = self.world.as_mut() else { return false };
        if !w.set_coastal_current(flow) {
            return false;
        }
        self.record_input(ReplayInput::CoastalCurrent(flow));
        true
    }

    #[func]
    fn has_coastal_current(&self) -> bool {
        self.world.as_ref().is_some_and(|w| w.coastal_current.is_some())
    }

    #[func]
    fn water_current_at(&self, x: f64, z: f64) -> Vector2 {
        let Some(w) = self.world.as_ref() else { return Vector2::ZERO };
        if !x.is_finite() || !z.is_finite() {
            return Vector2::ZERO;
        }
        let v = w.current_at(shipyard_core::hydrostatics::Vec3::new(x, -z, 0.));
        Vector2::new(v.x as f32, -v.y as f32)
    }

    /// X/Z течения и скорость судна относительно берега (м/с).
    #[func]
    fn coastal_current_report(&self) -> PackedFloat64Array {
        let Some(w) = self.world.as_ref().filter(|w| w.debris.is_none()) else {
            return PackedFloat64Array::new();
        };
        let Some(flow) = w.coastal_current else { return PackedFloat64Array::new() };
        let v = flow.at(w.body.position);
        if v.x.hypot(v.y) < 0.04 {
            return PackedFloat64Array::new();
        }
        let u = w.body.velocity;
        PackedFloat64Array::from(&[v.x, -v.y, u.x.hypot(u.y)][..])
    }

    #[func]
    fn set_coastal_depth(&mut self, json: GString) -> bool {
        if json.len() > 4096 {
            return false;
        }
        let Ok(mut chart) = serde_json::from_str::<shipyard_core::simulation::DepthChart>(
            &json.to_string(),
        ) else {
            return false;
        };
        // Координаты карты Godot X/Z. В ядре поперечная ось направлена обратно.
        chart.center[1] = -chart.center[1];
        chart.channel[0] = -chart.channel[0];
        let Some(w) = self.world.as_mut() else { return false };
        if !w.set_coastal_depth(chart) {
            return false;
        }
        self.record_input(ReplayInput::CoastalDepth(chart));
        true
    }

    #[func]
    fn has_coastal_depth(&self) -> bool {
        self.world.as_ref().is_some_and(|w| w.coastal_depth.is_some())
    }

    /// Глубина от спокойной воды. Вне картированного подхода отметок нет.
    #[func]
    fn coastal_sounding(&self, x: f64, z: f64) -> f64 {
        use shipyard_core::hydrostatics::Vec3;
        let Some(w) = self.world.as_ref() else { return -1.; };
        if !x.is_finite() || !z.is_finite() { return -1.; }
        let p = Vec3::new(x, -z, 0.);
        [w.coastal_depth.as_ref(), w.strait.as_ref().map(|s| &s.depth)]
            .into_iter().flatten().filter(|d| d.chart.nearby(p,90.))
            .map(|d| d.chart.depth(x,-z)).min_by(f64::total_cmp).unwrap_or(-1.)
    }

    /// Глубина, зазор под самой низкой пробой, N касаний и текущее касание.
    #[func]
    fn coastal_depth_report(&self) -> PackedFloat64Array {
        let Some(w) = self.world.as_ref().filter(|w| w.debris.is_none()) else {
            return PackedFloat64Array::new();
        };
        let o = w.origin_world();
        let best = [w.coastal_depth.as_ref(), w.strait.as_ref().map(|s| &s.depth)]
            .into_iter().flatten()
            .filter_map(|d| d.measure(&w.body,o,w.water_level).map(|p| (p,d.contacts)))
            .min_by(|(a,_),(b,_)| a.clearance.total_cmp(&b.clearance));
        let Some((sample, contacts)) = best else { return PackedFloat64Array::new() };
        PackedFloat64Array::from(&[sample.depth, sample.clearance, f64::from(contacts),
            if sample.touching { 1. } else { 0. }][..])
    }

    #[func]
    fn has_strait(&self) -> bool {
        self.world.as_ref().is_some_and(|w| w.strait.is_some())
    }

    #[func]
    fn set_strait(&mut self, json: GString) -> bool {
        use shipyard_core::simulation::StraitSpec;
        if json.len()>4096 { return false; }
        let Ok(mut spec) = serde_json::from_str::<StraitSpec>(&json.to_string()) else { return false; };
        for p in spec.shores.iter_mut().flatten().chain(spec.berths.iter_mut()) { p[1] = -p[1]; }
        spec.bank.center[1] = -spec.bank.center[1];
        spec.bank.channel[0] = -spec.bank.channel[0];
        let Some(w) = self.world.as_mut() else { return false; };
        if !w.set_strait(spec.clone()) { return false; }
        self.record_input(ReplayInput::Strait(spec));
        true
    }

    #[func]
    fn order_strait(&mut self, action: i64, layout: i64) -> bool {
        use shipyard_core::simulation::{HoldLayout, StraitOrder};
        let order = match action {
            0 => StraitOrder::Load(match layout {
                0 => HoldLayout::Balanced, 1 => HoldLayout::Fore, 2 => HoldLayout::Aft,
                _ => return false,
            }),
            1 => StraitOrder::Deliver, 2 => StraitOrder::Cancel,
            _ => return false,
        };
        let Some(w) = self.world.as_mut() else { return false; };
        if !w.order_strait(order) { return false; }
        self.record_input(ReplayInput::StraitOrder(order));
        true
    }

    #[func]
    fn strait_berth_report(&self) -> PackedInt32Array {
        let Some(w) = self.world.as_ref().filter(|w| w.debris.is_none()) else {
            return PackedInt32Array::new();
        };
        let Some(s) = &w.strait else { return PackedInt32Array::new(); };
        let berth = s.alongside(w).map_or(-1, |i| i as i32);
        PackedInt32Array::from(&[s.stage as i32, berth, s.completed.min(i32::MAX as u32) as i32,
            i32::from(w.strait_hatch_open())][..])
    }

    /// Контуры X/Z переданы исходной геометрией океанского мира, не слоем карты.
    #[func]
    fn set_coastal_atlas(&mut self, polygons: GString) -> bool {
        if polygons.len()>16384 { return false; }
        let Ok(mut shores) = serde_json::from_str::<Vec<Vec<[f64; 2]>>>(&polygons.to_string()) else {
            return false;
        };
        for point in shores.iter_mut().flatten() {
            point[1] = -point[1];
        }
        let Some(world) = self.world.as_mut() else { return false; };
        if !world.set_coastal_atlas(&shores) { return false; }
        self.record_input(ReplayInput::CoastalAtlas(shores));
        true
    }

    #[func]
    fn has_coastal_atlas(&self) -> bool {
        self.world.as_ref().is_some_and(|w| w.coastal_atlas.is_some())
    }

    /// Края кранцев в мировых осях Godot X/Z. В записи используются оси ядра X/Y.
    #[func]
    fn set_free_quay(&mut self, points: PackedVector2Array) -> bool {
        if !(2..=25).contains(&points.len()) {
            return false;
        }
        let edge: Vec<[f64; 2]> = points.as_slice().iter()
            .map(|p| [f64::from(p.x), -f64::from(p.y)]).collect();
        let Some(world) = self.world.as_mut() else { return false; };
        if !world.set_free_quay(&edge) {
            return false;
        }
        self.record_input(ReplayInput::FreeQuay(edge));
        true
    }

    /// Зазор в метрах и сила в ньютонах (вне зоны зазор бесконечен).
    #[func]
    fn free_quay_report(&self) -> PackedFloat64Array {
        let Some(w) = self.world.as_ref() else { return PackedFloat64Array::new(); };
        let Some(quay) = &w.free_quay else { return PackedFloat64Array::new(); };
        let c = quay.contact(&w.body, w.origin_world());
        PackedFloat64Array::from(&[c.gap, c.force.norm()][..])
    }

    #[func]
    fn working_hold_report(&self) -> GString {
        use shipyard_core::simulation::HoldZones;
        let Some(w) = self.world.as_ref().filter(|w| w.debris.is_none()) else {
            return "{}".into();
        };
        let Some(zones) = HoldZones::for_hull(&w.hull) else {
            return "{}".into();
        };
        let v = w.body.velocity;
        let hatches: Vec<_> = w.flooding.iter().flat_map(|n| n.openings.iter().enumerate())
            .filter_map(|(i, o)| o.profile_hatch.map(|deck| serde_json::json!({
                "index": i, "profile_hatch": deck, "open": o.open, "name": o.name,
            }))).collect();
        serde_json::json!({
            "zones": zones,
            "hatches": hatches,
            "manifest": w.working_hold.manifest,
            "earnings": w.working_hold.earnings,
            "speed": v.x.hypot(v.y),
            "flooded": w.flooding.as_ref().is_some_and(|net| net.total_water() > 0.05),
            "draft": w.draft(),
            "trim": w.attitude().1.to_degrees(),
        }).to_string().as_str().into()
    }

    #[func]
    fn order_working_hold(&mut self, action: i64, kind: i64, layout: i64) -> bool {
        use shipyard_core::simulation::{HoldKind, HoldLayout, HoldOrder};
        let layout = match layout {
            0 => HoldLayout::Balanced,
            1 => HoldLayout::Fore,
            2 => HoldLayout::Aft,
            _ => return false,
        };
        let order = match action {
            0 => {
                let kind = match kind {
                    0 => HoldKind::Steel,
                    1 => HoldKind::Coal,
                    _ => return false,
                };
                HoldOrder::Load { kind, layout }
            }
            1 => HoldOrder::Stow(layout),
            2 | 3 => HoldOrder::Unload { delivered: action == 3 },
            _ => return false,
        };
        let Some(w) = self.world.as_mut() else { return false };
        if !w.order_working_hold(order) {
            return false;
        }
        self.record_input(ReplayInput::WorkingHold(order));
        true
    }

    #[func]
    fn set_port_current(&mut self, east: f64, godot_z: f64) -> bool {
        let Some(w) = self.world.as_mut() else { return false; };
        let vy = -godot_z;
        if !w.set_port_current(east, vy) { return false; }
        self.record_input(ReplayInput::PortCurrent { vx: east, vy });
        true
    }

    #[func]
    fn port_current_at(&self, x: f64, z: f64) -> Vector2 {
        let Some(p) = self.world.as_ref().and_then(|w| w.port_trial.as_ref()) else {
            return Vector2::ZERO;
        };
        if !x.is_finite() || !z.is_finite() {
            return Vector2::ZERO;
        }
        let flow = p.current_at(shipyard_core::hydrostatics::Vec3::new(x, -z, 0.));
        Vector2::new(flow.x as f32, -flow.y as f32)
    }

    #[func]
    fn has_cape_berth(&self) -> bool {
        self.world.as_ref().is_some_and(|w| w.cape_moorings.is_some())
    }

    #[func]
    fn set_cape_berth(&mut self, point: Vector2) -> bool {
        let Some(w) = self.world.as_mut() else { return false; };
        let center = [f64::from(point.x), -f64::from(point.y)];
        if !w.set_cape_berth(center) { return false; }
        self.record_input(ReplayInput::CapeBerth(center));
        true
    }

    #[func]
    fn set_cape_mooring(&mut self, end: i64, secure: bool) -> bool {
        let Ok(end) = usize::try_from(end) else { return false; };
        let Some(w) = self.world.as_mut() else { return false; };
        if !w.set_cape_mooring(end, secure) { return false; }
        self.record_input(ReplayInput::CapeMooring { end, secure });
        true
    }

    #[func]
    fn set_coal_mooring(&mut self, end: i64, secure: bool) -> bool {
        let Ok(end) = usize::try_from(end) else { return false; };
        let Some(w) = self.world.as_mut() else { return false; };
        if !w.set_coal_mooring(end, secure) { return false; }
        self.record_input(ReplayInput::CoalMooring { end, secure });
        true
    }

    #[func]
    fn cape_mooring_report(&self) -> GString {
        self.harbor_mooring_report(false)
    }

    #[func]
    fn coal_mooring_report(&self) -> GString {
        self.harbor_mooring_report(true)
    }

    fn harbor_mooring_report(&self, coal: bool) -> GString {
        let Some(w) = self.world.as_ref() else { return "{}".into(); };
        let dock = if coal { w.strait.as_ref().map(|s| &s.coal_moorings) } else { w.cape_moorings.as_ref() };
        let Some(dock) = dock else { return "{}".into(); };
        let origin = w.origin_world();
        if w.debris.is_some() || (!dock.attached() && !dock.nearby(origin)) { return "{}".into(); }
        let godot = |v: shipyard_core::hydrostatics::Vec3| [v.x,v.z,-v.y];
        let lines = dock.samples(&w.body,origin).map(|s| serde_json::json!({
            "from":godot(s.fairlead),"to":godot(s.bollard),
            "rest":s.rest_length,"tension":s.tension,"available":s.available,
        }));
        serde_json::json!({"lines":lines,"length":w.hull.length()}).to_string().as_str().into()
    }

    #[func]
    fn set_port_mooring(&mut self, end: i64, secure: bool) -> bool {
        let Ok(end) = usize::try_from(end) else { return false; };
        let Some(w) = self.world.as_mut() else { return false; };
        if !w.set_port_mooring(end, secure) { return false; }
        self.record_input(ReplayInput::PortMooring { end, secure });
        true
    }

    #[func]
    fn port_trial_report(&self) -> GString {
        let Some(w) = self.world.as_ref() else { return "{}".into(); };
        let Some(p) = &w.port_trial else { return "{}".into(); };
        let s = p.sample(&w.body,w.origin_world());
        let cfg = p.configured_current();
        let flow = p.current_at(w.body.position);
        let water_speed = w.velocity_through_water();
        let godot = |v: shipyard_core::hydrostatics::Vec3| [v.x,v.z,-v.y];
        let bollards = p.mooring_bollards(w.water_level).map(godot);
        let lines = p.mooring_samples(&w.body,w.origin_world(),w.water_level).map(|s| serde_json::json!({
            "from":godot(s.fairlead), "to":godot(s.bollard), "rest":s.rest_length,
            "tension":s.tension,"available":s.available,
        }));
        let data = serde_json::json!({
            "berth_x":p.berth_x, "x_min":p.x_min, "x_max":p.x_max,
            "shore_z":-p.quay_y, "outer_z":-p.y_min,
            "length":p.length, "breadth":p.breadth, "dock_gap":p.dock_gap, "turn_gap":p.turn_gap,
            "stage":p.stage as u8, "gap":s.gap, "along":s.along, "speed":s.speed,
            "side_speed":s.lateral, "error_deg":s.heading_cos.abs().acos().to_degrees(),
            "hold":p.dock_time, "elapsed":p.elapsed, "contacts":p.contacts, "touching":p.touching,
            "done_hold":shipyard_core::simulation::NEED_DOCK_SECONDS,
            "dock_speed":shipyard_core::simulation::DOCK_SPEED,
            "broken":w.debris.is_some(), "water_y":w.water_level,
            "current_setting":[cfg.x,-cfg.y], "current_here":[flow.x,-flow.y],
            "through_water":water_speed.x.hypot(water_speed.y), "bollards":bollards, "moorings":lines
        });
        GString::from(data.to_string().as_str())
    }

    #[func]
    fn set_passing_trial(&mut self, mode: i64) -> bool {
        let mode = match mode {
            0 => PassingMode::Stop,
            1 => PassingMode::NearDeep,
            2 => PassingMode::FarDeep,
            3 => PassingMode::NearShallow,
            _ => return false,
        };
        let Some(w) = self.world.as_mut() else { return false; };
        if !w.set_passing(mode) { return false; }
        self.record_input(ReplayInput::Passing(mode));
        true
    }

    /// Положение и курс соседа преобразуются в оси Godot только в мосте.
    #[func]
    fn passing_report(&self) -> PackedFloat64Array {
        let Some(w) = self.world.as_ref().filter(|w| w.debris.is_none()) else {
            return PackedFloat64Array::new();
        };
        let Some(p) = w.passing else {
            return PackedFloat64Array::new();
        };
        let world_pos = p.position(w.clock.tick, w.clock.dt);
        let load = w.passing_load();
        let direction = shipyard_core::hydrostatics::Vec3::z().cross(&p.forward);
        PackedFloat64Array::from(&[
            world_pos.x, w.water_level - p.draft, -world_pos.y,
            p.forward.x, -p.forward.y, p.length, p.depth, f64::from(p.end),
            load.gap, load.force.dot(&direction), load.yaw, p.speed,
        ][..])
    }

    #[func]
    fn passing_mesh(&self) -> Option<Gd<ArrayMesh>> {
        let hull = shipyard_core::geometry::preset("Лайнер · 270 м")?;
        Self::mesh_from_hull(&hull, 24)
    }

    /// Тяга (Н, вдоль ДП в нос) и руль (рад, + вправо).
    /// В replay записывается только смена значений (greybox шлёт их каждый тик).
    #[func]
    fn set_controls(&mut self, thrust_n: f64, rudder_rad: f64) {
        let Some(w) = self.world.as_mut() else {
            return;
        };
        let c = Controls { thrust_n, rudder_rad };
        if self.last_controls != Some(c) {
            self.last_controls = Some(c);
            let tick = w.clock.tick;
            self.replay_inputs.push(ScheduledInput {
                tick,
                input: ReplayInput::Controls(c),
            });
        }
        w.controls = c;
    }

    /// Простая волна MVP: η(x) = a·cos(2πx/λ + phase) — тот же источник, что физика.
    #[func]
    fn set_wave(&mut self, amplitude: f64, length: f64, phase: f64) {
        let sea = SeaSurface::Sine { amplitude, length, phase };
        let Some(w) = self.world.as_mut() else {
            return;
        };
        w.sea = sea;
        self.record_input(ReplayInput::Sea(sea));
    }

    #[func]
    fn set_beam_wave(&mut self, period: f64, amplitude: f64) -> bool {
        if !self.world.as_mut().is_some_and(|w| w.set_beam_wave(period, amplitude)) {
            return false;
        }
        self.record_input(ReplayInput::BeamWave { period, amplitude });
        true
    }

    /// Крен (рад), объёмы ЛБ / ПБ (м³), Y центра воды (м), поправка
    /// к моменту веса из-за плескания (Н·м), момент течений по X (Н·м),
    /// Z центра воды от основной плоскости корпуса (м).
    #[func]
    fn transverse_water(&self) -> PackedFloat64Array {
        let Some(w) = self.world.as_ref() else { return PackedFloat64Array::new() };
        let Some(n) = w.flooding.as_ref() else { return PackedFloat64Array::new() };
        let [port, starboard] = n.water_by_side();
        let center = n.water_center().unwrap_or_default();
        let m = n.current_load_at(w.mass.cg()).1.x;
        PackedFloat64Array::from(
            &[
                w.attitude().0,
                port,
                starboard,
                center.y,
                n.slosh_roll_nm(),
                m,
                center.z,
            ][..],
        )
    }

    /// Контакты слоя при перевороте. По 8 чисел на грань — помещение, грань,
    /// координаты в осях корпуса, площадь, добавочное давление и сила в СИ.
    #[func]
    fn turning_contacts(&self) -> PackedFloat64Array {
        let Some(w) = self.world.as_ref() else {
            return PackedFloat64Array::new();
        };
        let Some(n) = w.flooding.as_ref() else {
            return PackedFloat64Array::new();
        };
        let hits = n.turning_contacts();
        let mut data = Vec::with_capacity(hits.len() * 8);
        for x in hits {
            data.extend_from_slice(&[
                x.room as f64,
                x.face as f64,
                x.point.x,
                x.point.y,
                x.point.z,
                x.area,
                x.pressure,
                x.impulse / w.clock.dt,
            ]);
        }
        PackedFloat64Array::from(data.as_slice())
    }

    #[func]
    fn set_calm(&mut self) {
        let Some(w) = self.world.as_mut() else {
            return;
        };
        w.sea = SeaSurface::Calm;
        self.record_input(ReplayInput::Sea(SeaSurface::Calm));
    }

    #[func]
    fn coupled_water(&self) -> bool {
        self.world.as_ref().is_some_and(|w| w.local_water.is_some())
    }

    #[func]
    fn set_coupled_water(&mut self, on: bool) -> bool {
        let Some(w) = self.world.as_mut() else { return false };
        if on != w.local_water.is_some() {
            w.switch_water(on);
            self.record_input(ReplayInput::CoupledWater(on));
        }
        true
    }

    #[func]
    fn detailed_water(&self) -> bool {
        self.world.as_ref().and_then(|w| w.local_water.as_ref()).is_some_and(|g| g.detail.is_some())
    }

    #[func]
    fn set_detailed_water(&mut self, on: bool) -> bool {
        let changed = on != self.detailed_water();
        let Some(w) = self.world.as_mut() else { return false; };
        if changed {
            w.switch_detailed_water(on);
            self.record_input(ReplayInput::DetailedWater(on));
        }
        true
    }

    #[func]
    fn detail_patch(&self) -> Vector4 {
        use shipyard_core::wave::local::N;
        let Some(g)=self.world.as_ref().and_then(|w|w.local_water.as_ref()).and_then(|g|g.detail.as_ref()) else {return Vector4::ZERO;};
        Vector4::new(g.origin[0] as f32,-(g.origin[1]+g.cell*(N-1) as f64) as f32,g.cell as f32,N as f32)
    }

    #[func]
    fn detail_heights(&self) -> PackedFloat32Array {
        use shipyard_core::wave::local::N;
        let Some(g)=self.world.as_ref().and_then(|w|w.local_water.as_ref()).and_then(|g|g.detail.as_ref()) else {return PackedFloat32Array::new();};
        let data:Vec<f32>=(0..N*N).map(|i|g.display((N-1-i/N)*N+i%N) as f32).collect();
        PackedFloat32Array::from(data.as_slice())
    }

    #[func]
    fn start_wake_run(&mut self, depth: f64, speed: f64) -> bool {
        let Some(w)=self.world.as_mut() else {return false;};
        if !w.start_wake_run(depth,speed) { return false; }
        self.record_input(ReplayInput::WakeRun{depth,speed});
        true
    }

    #[func]
    fn traffic_water_pose(&self) -> Transform3D {
        self.world.as_ref().and_then(|w|w.water_traffic.as_ref())
            .map_or(Transform3D::IDENTITY,|w|Self::world_transform(w))
    }

    #[func]
    fn receiver_pose(&self) -> Transform3D {
        self.world.as_ref().and_then(|w|w.wake_run.as_ref())
            .map_or(Transform3D::IDENTITY,|run|Self::world_transform(&run.receiver))
    }

    #[func]
    fn wake_observations(&self) -> PackedFloat64Array {
        let mut out=PackedFloat64Array::new();
        if let Some(w)=self.world.as_ref(){
            if let Some(r)=&w.wake_run {
                for v in [r.arrival.unwrap_or(-1.),r.max_heel.to_degrees(),r.max_height,r.elevation,
                    r.receiver.attitude().0.to_degrees(),w.body.velocity.x.hypot(w.body.velocity.y),
                    r.depth,r.speed,w.heading(),w.attitude().0.to_degrees()] {out.push(v);}
            }
        }
        out
    }

    // Переставляем строки из +Y в +Z Godot. Начало соответствует центру текселя.
    #[func]
    fn local_patch(&self) -> Vector4 {
        use shipyard_core::wave::local::{N,CELL};
        let Some(g)=self.world.as_ref().and_then(|w|w.local_water.as_ref()) else {return Vector4::ZERO;};
        Vector4::new(g.origin[0] as f32,-(g.origin[1]+CELL*(N-1) as f64) as f32,CELL as f32,N as f32)
    }

    #[func]
    fn local_heights(&self) -> PackedFloat32Array {
        use shipyard_core::wave::local::N;
        let Some(g)=self.world.as_ref().and_then(|w|w.local_water.as_ref()) else {return PackedFloat32Array::new();};
        let data:Vec<f32>=(0..N*N).map(|i|g.display((N-1-i/N)*N+i%N) as f32).collect();
        PackedFloat32Array::from(data.as_slice())
    }

    /// Heights at Godot world X/Z. Read-only game objects can follow the same sea.
    #[func]
    fn wave_surface_heights(&self, points: PackedVector2Array) -> PackedFloat64Array {
        let mut heights = PackedFloat64Array::new();
        let Some(w) = &self.world else { return heights; };
        let time = w.clock.time();
        for p in points.as_slice() {
            let (x, y) = (f64::from(p.x), -f64::from(p.y));
            let elevation = if w.local_water.is_some() {
                w.surface_at(x,y,time)
            } else {
                w.wave_field.as_ref().map_or_else(|| w.sea.elevation(x), |waves| waves.elevation(x, y, time))
            };
            heights.push(w.water_level + elevation);
        }
        heights
    }

    /// Параметры волны для шейдера: [amplitude, length, phase]. Единый источник — SeaSurface.
    #[func]
    fn wave_params(&self) -> PackedFloat64Array {
        let mut a = PackedFloat64Array::new();
        let (amp, len, phase) = match self.world.as_ref().map(|w| w.sea) {
            Some(SeaSurface::Sine { amplitude, length, phase }) => (amplitude, length, phase),
            _ => (0.0, 1.0, 0.0),
        };
        a.push(amp);
        a.push(len);
        a.push(phase);
        a
    }

    /// Задать волновое поле из спектра: model = "pm" | "jonswap". Единый источник истины
    /// для физики и шейдера; один seed → один и тот же набор компонент (детерминизм реплея).
    #[func]
    fn set_wave_spectrum(&mut self, model: GString, wind_speed: f64, fetch: f64, seed: i64) -> bool {
        self.set_directed_spectrum(model, wind_speed, fetch, seed, 0.0)
    }

    #[func]
    fn set_directed_spectrum(&mut self, model: GString, wind_speed: f64, fetch: f64, seed: i64, degrees: f64) -> bool {
        self.last_error.clear();
        if !wind_speed.is_finite() || !fetch.is_finite() || !degrees.is_finite() {
            self.last_error = "Проверьте параметры волнения".into();
            return false;
        }
        let Some(w) = self.world.as_mut() else {
            self.last_error = "мир не загружен".to_string();
            return false;
        };
        let m = match model.to_string().to_lowercase().as_str() {
            "jonswap" | "jonswap_lite" => SpectrumModel::JonswapLite,
            _ => SpectrumModel::PiersonMoskowitz,
        };
        let mut spec = Spectrum::new(m, wind_speed, fetch, seed as u64);
        spec.mean_direction = degrees.to_radians();
        w.set_spectrum(&spec);
        self.record_input(ReplayInput::WaveSpectrum(spec));
        true
    }

    #[func]
    fn set_wind_only(&mut self, speed: f64, degrees: f64) -> bool {
        let radians = degrees.to_radians();
        let Some(w) = self.world.as_mut() else { return false; };
        if !w.set_wind_only(speed, radians) { return false; }
        self.record_input(ReplayInput::WindOnly { speed, radians });
        true
    }

    /// Вернуться к упрощённой поверхности sea (Calm/Sine), отключив волновое поле.
    #[func]
    fn clear_wave_field(&mut self) {
        let Some(w) = self.world.as_mut() else {
            return;
        };
        w.clear_wave_field();
        self.record_input(ReplayInput::ClearWaveField);
    }

    /// Число компонент Герстнера в активном волновом поле (0 — поле не задано).
    #[func]
    fn wave_count(&self) -> i64 {
        self.world
            .as_ref()
            .and_then(|w| w.wave_field.as_ref())
            .map(|f| f.components.len() as i64)
            .unwrap_or(0)
    }

    /// Юниформы шейдера waves_a = (dir.x, dir.y, A, Q), по 4 f32 на компоненту (v6 §9.7).
    #[func]
    fn wave_uniforms_a(&self) -> PackedFloat32Array {
        let mut a = PackedFloat32Array::new();
        if let Some(f) = self.world.as_ref().and_then(|w| w.wave_field.as_ref()) {
            for v in f.to_uniforms().waves_a {
                a.push(v);
            }
        }
        a
    }

    /// Юниформы шейдера waves_b = (k, ω, φ, 0), по 4 f32 на компоненту (v6 §9.7).
    #[func]
    fn wave_uniforms_b(&self) -> PackedFloat32Array {
        let mut a = PackedFloat32Array::new();
        if let Some(f) = self.world.as_ref().and_then(|w| w.wave_field.as_ref()) {
            for v in f.to_uniforms().waves_b {
                a.push(v);
            }
        }
        a
    }

    /// JSON-контракт юниформов волнового поля (отладка/реплей). "{}" — поле не задано.
    #[func]
    fn wave_uniforms_json(&self) -> GString {
        match self.world.as_ref().and_then(|w| w.wave_field.as_ref()) {
            Some(f) => GString::from(f.to_json().as_str()),
            None => GString::from("{}"),
        }
    }

    /// Сдвинуть груз (кг) на dy (м, + правый борт) — демо крена. Физика крена — в ядре.
    #[func]
    fn shift_cargo(&mut self, weight_kg: f64, dy_m: f64) {
        let Some(w) = self.world.as_mut() else {
            return;
        };
        if w.working_hold.manifest.is_some() {
            return;
        }
        w.mass = w.mass.shift_cargo_transverse(weight_kg, dy_m);
        self.record_input(ReplayInput::ShiftCargo { weight_kg, dy_m });
    }

    /// Прогнать ровно N тиков (детерминированно, для headless-приёмки).
    #[func]
    fn advance_ticks(&mut self, ticks: i64) -> i64 {
        if self.world.is_none() {
            return 0;
        }
        let n = ticks.max(0);
        for _ in 0..n {
            self.step_recorded();
        }
        if let Some(w) = self.world.as_ref() {
            let tr = Self::world_transform(w);
            self.base_mut().set_transform(tr);
        }
        n
    }

    /// Перемотка в пользовательском интерфейсе. Ограничиваем работу на кадр,
    /// но не пропускаем модельные тики. Хотя бы один тик выполняется всегда.
    #[func]
    fn advance_ticks_budgeted(&mut self, ticks: i64, budget_us: i64) -> i64 {
        if self.world.is_none() {
            return 0;
        }
        let start = Instant::now();
        let budget = Duration::from_micros(budget_us.max(0) as u64);
        let mut done = 0;
        while done < ticks {
            self.step_recorded();
            done += 1;
            if start.elapsed() >= budget {
                break;
            }
        }
        if let Some(w) = self.world.as_ref() {
            let tr = Self::world_transform(w);
            self.base_mut().set_transform(tr);
        }
        done
    }

    /// Прогнать `seconds` модельного времени (округление до тиков).
    #[func]
    fn advance_seconds(&mut self, seconds: f64) -> i64 {
        let Some(w) = self.world.as_mut() else {
            return 0;
        };
        let ticks = (seconds / w.clock.dt).round() as i64;
        self.advance_ticks(ticks)
    }

    #[func]
    fn draft(&self) -> f64 {
        self.world.as_ref().map(|w| w.draft()).unwrap_or(0.0)
    }

    #[func]
    fn tick(&self) -> i64 {
        self.world.as_ref().map(|w| w.clock.tick as i64).unwrap_or(0)
    }

    /// u64-хеш как hex-строка: GDScript int — i64, а JSON-число теряет точность > 2^53.
    #[func]
    fn state_hash(&self) -> GString {
        GString::from(
            self.world
                .as_ref()
                .map(|w| format!("{:016x}", w.state_hash()))
                .unwrap_or_default()
                .as_str(),
        )
    }

    // ============ ПАКЕТ 009: Damage Control Console (Фаза 4) ============
    // Мост не считает физику: передаёт граф/удары/приказы в ядро и возвращает DTO.

    /// Разбить корпус на помещения до начала записи.
    #[func]
    fn attach_design_layout(&mut self, template: GString) -> bool {
        self.attach_template(template, false)
    }

    #[func]
    fn attach_build(&mut self) -> bool {
        self.compile_deck(FloodingNetwork::DECK_DIVISIONS)
    }

    /// Задать запас воды для отдельной пробы на верфи. Тот же JSON
    /// станет начальным состоянием записи. Чертёж судна не меняется.
    #[func]
    fn start_hold_water(&mut self, index: i64, cubic_m: f64, full: bool) -> bool {
        let Some(w) = self.world.as_ref().filter(|w| w.clock.tick == 0) else {
            self.last_error = "Начальный запас воды можно задать только до спуска".into();
            return false;
        };
        let Some(mut net) = w.flooding.clone() else {
            self.last_error = "Сначала соберите помещения корпуса".into();
            return false;
        };
        let Some(c) = net.compartments.get_mut(index as usize).filter(|c| !c.weather_deck) else {
            self.last_error = "Выберите помещение под палубой".into();
            return false;
        };
        let v = if full { c.volume() } else { cubic_m };
        if !v.is_finite() || !(0.0..=c.volume()).contains(&v) {
            self.last_error = format!("Допустимый запас воды от 0 до {:.3} м³", c.volume());
            return false;
        }
        *c = c.clone().with_water(v);
        match serde_json::to_string(&net) {
            Ok(json) => self.attach_flooding(GString::from(json.as_str())),
            Err(e) => { self.last_error=e.to_string(); false }
        }
    }

    #[func]
    fn hold_capacities(&self) -> PackedFloat64Array {
        let mut result = PackedFloat64Array::new();
        if let Some(net) = self.world.as_ref().and_then(|w| w.flooding.as_ref()) {
            for c in &net.compartments {
                result.push(if c.weather_deck { 0. } else { c.volume() });
            }
        }
        result
    }

    /// Только до запуска времени. Нужна для проверки одного чертежа в Godot.
    #[func]
    fn attach_deck_probe(&mut self, divisions: i64) -> bool {
        if self.world.as_ref().is_some_and(|w| w.clock.tick != 0) {
            self.last_error = "Уточнить настил можно только перед началом рейса".into();
            return false;
        }
        self.compile_deck(usize::try_from(divisions).unwrap_or(0))
    }

    fn compile_deck(&mut self, divisions: usize) -> bool {
        let Some(world) = self.world.as_ref() else {
            self.last_error = "мир не загружен".into();
            return false;
        };
        let net = match FloodingNetwork::with_deck_divisions(&world.hull, world.draft(), divisions) {
            Ok(n) => n,
            Err(e) => { self.last_error=e.to_string(); return false; }
        };
        if net.compartments.is_empty() {return true;}
        match serde_json::to_string(&net).map_err(|e|e.to_string()) {
            Ok(json) => self.attach_flooding(GString::from(json.as_str())),
            Err(e) => { self.last_error=e; false }
        }
    }

    #[func]
    fn attach_template(&mut self, template: GString, sandbox: bool) -> bool {
        let Some(world) = self.world.as_ref() else {
            self.last_error = "мир не загружен".into();
            return false;
        };
        let layout = serde_json::from_str::<FloodingNetwork>(&template.to_string())
            .map_err(|e| e.to_string())
            .and_then(|mut net| {
                if sandbox {
                    net.fit_interior(&world.hull,world.draft(),shipyard_core::flooding::Layout::Passages)
                } else {
                    net.fit_dry_layout(&world.hull,world.draft())
                }.map_err(|e|e.to_string())?;
                serde_json::to_string(&net).map_err(|e| e.to_string())
            });
        match layout {
            Ok(json) => self.attach_flooding(GString::from(json.as_str())),
            Err(e) => {
                self.last_error = e;
                false
            }
        }
    }

    /// Подключить граф затопления из JSON (`FloodingNetwork` ядра, ПАКЕТ 009).
    /// Уровень моря выставляется по текущей осадке (`with_flooding`).
    /// Повторный вызов заменяет граф. Ошибка → false + `last_error()`.
    #[func]
    fn attach_flooding(&mut self, net_json: GString) -> bool {
        self.last_error.clear();
        let Some(w) = self.world.take() else {
            self.last_error = "мир не загружен".to_string();
            return false;
        };
        let net: FloodingNetwork = match serde_json::from_str(&net_json.to_string()) {
            Ok(n) => n,
            Err(e) => {
                self.last_error = format!("JSON графа затопления: {e}");
                self.world = Some(w);
                return false;
            }
        };
        if let Err(e) = net.validate() {
            self.last_error = format!("граф затопления: {e}");
            self.world = Some(w);
            return false;
        }
        self.world = Some(w.with_flooding(net, ImpactMaterials::default()));
        if let Some(r) = self.recipe.as_mut() {
            r.flooding_json = Some(net_json.to_string());
        }
        true
    }

    #[func]
    fn has_flooding(&self) -> bool {
        self.world
            .as_ref()
            .map(|w| w.flooding.is_some())
            .unwrap_or(false)
    }

    #[func]
    fn compartment_count(&self) -> i64 {
        self.world
            .as_ref()
            .and_then(|w| w.flooding.as_ref())
            .map(|n| n.compartments.len() as i64)
            .unwrap_or(0)
    }

    #[func]
    fn opening_count(&self) -> i64 {
        self.world
            .as_ref()
            .and_then(|w| w.flooding.as_ref())
            .map(|n| n.openings.len() as i64)
            .unwrap_or(0)
    }

    #[func]
    fn pump_count(&self) -> i64 {
        self.world
            .as_ref()
            .and_then(|w| w.flooding.as_ref())
            .map(|n| n.pumps.len() as i64)
            .unwrap_or(0)
    }

    /// Удар по корпусу (ПАКЕТЫ 003/009). `position`/`normal` — в осях GODOT
    /// (x = X в нос, y = Z вверх, z = −Y); мост конвертирует в корабельную СК
    /// (ADR-0001) — это единственное место конверсии. Скорость ударника =
    /// −normal·speed_ms (внутрь обшивки). `shape`: "rock" | "ice" | "shell" |
    /// "fragment" ("" = rock). Момент удара = текущее модельное время.
    /// Результат (пробои, «время смерти», потеря GM) — в `last_impact_report()`.
    #[func]
    fn queue_impact(
        &mut self,
        mass_kg: f64,
        speed_ms: f64,
        position: Vector3,
        normal: Vector3,
        shape: GString,
    ) -> bool {
        self.last_error.clear();
        let Some(w) = self.world.as_mut() else {
            self.last_error = "мир не загружен".to_string();
            return false;
        };
        if w.flooding.is_none() {
            self.last_error = "нет графа затопления: сначала attach_flooding".to_string();
            return false;
        }
        if !(mass_kg > 0.0 && mass_kg.is_finite() && speed_ms > 0.0 && speed_ms.is_finite()) {
            self.last_error = "масса и скорость ударника должны быть конечны и > 0".to_string();
            return false;
        }
        let n_len = normal.length();
        if !(n_len > 1e-9 && n_len.is_finite()) {
            self.last_error = "нормаль обшивки вырождена".to_string();
            return false;
        }
        let sh = match shape.to_string().to_lowercase().as_str() {
            "" | "rock" => ImpactShape::Rock,
            "ice" => ImpactShape::Ice,
            "shell" => ImpactShape::Shell,
            "fragment" => ImpactShape::Fragment,
            other => {
                self.last_error = format!("неизвестная форма ударника: {other}");
                return false;
            }
        };
        // Godot → корабельная СК: (x, y, z)_godot → (X, Y, Z) = (x, −z, y).
        let to_ship = |v: Vector3| {
            shipyard_core::hydrostatics::Vec3::new(v.x as f64, -(v.z as f64), v.y as f64)
        };
        let p_ship = to_ship(position);
        if !(p_ship.x.is_finite() && p_ship.y.is_finite() && p_ship.z.is_finite()) {
            self.last_error = "точка попадания не конечна".to_string();
            return false;
        }
        let n_ship = to_ship(normal).normalize();
        let ev = ImpactEvent {
            position: p_ship,
            normal: n_ship,
            velocity_ms: n_ship * (-speed_ms),
            mass_kg,
            shape: sh,
            timestamp_s: w.clock.time(),
        };
        let distributed = matches!(sh, ImpactShape::Ice) && w.can_dent_skin(p_ship, n_ship);
        let outcome = w.queue_impact(ev);
        match outcome {
            Some(outcome) => {
                let mut report = serde_json::to_value(&outcome).unwrap_or_default();
                if let Some(fields)=report.as_object_mut() {
                    if distributed {
                        fields.insert("plastic_skin".into(), serde_json::json!(true));
                    }
                    fields.insert("hit_m".into(), serde_json::json!([p_ship.x,p_ship.y,p_ship.z]));
                    fields.insert("energy_j".into(), serde_json::json!(0.5*mass_kg*speed_ms*speed_ms));
                }
                self.last_impact = Some(report.to_string());
                self.record_input(ReplayInput::Impact(ev));
                true
            }
            None => {
                self.last_error = "удар не принят (корпус разломлен?)".to_string();
                false
            }
        }
    }

    /// JSON последнего результата удара (`ImpactOutcome`): пробои, осколки,
    /// начальный приток, запас плавучести, потеря GM. "{}" — ударов не было.
    #[func]
    fn last_impact_report(&self) -> GString {
        GString::from(self.last_impact.as_deref().unwrap_or("{}"))
    }

    /// Пробоина напрямую (сценарии/отладка, ПАКЕТ 009): отсек, площадь м²,
    /// отметка центра Z (корабельная СК). Тонкая обёртка `FloodingNetwork::breach`
    /// (Cd 0.7). Возвращает индекс отверстия в графе (для приказов) или −1.
    #[func]
    fn smoke_test(&mut self, index:i64)->bool {
        let cell=index as usize;
        if !self.world.as_mut().and_then(|w|w.flooding.as_mut()).is_some_and(|net|net.smoke_test(cell)){return false;}
        self.record_input(ReplayInput::SmokeTest{cell});
        true
    }

    #[func]
    fn make_side_breach(&mut self, compartment: i64, area: f64, z: f64, span: f64, port: bool) -> i64 {
        self.last_error.clear();
        let cell = compartment as usize;
        let Some(k) = self.world.as_mut().and_then(|w| w.flooding.as_mut())
            .and_then(|n| n.side_breach(cell, area, z, span, port)) else {
            self.last_error = "Проверьте отсек, высоту и площадь бортового проёма".into();
            return -1;
        };
        self.record_input(ReplayInput::SideBreach { cell, area, z, span, port });
        k as i64
    }

    /// Объёмы за последний шаг (м³): запас, приход, сток, помпы за борт, итог, невязка.
    #[func]
    fn flood_balance(&self) -> PackedFloat64Array {
        let Some(net) = self.world.as_ref().and_then(|w| w.flooding.as_ref()) else {
            return PackedFloat64Array::new();
        };
        let b = net.balance;
        PackedFloat64Array::from(&[b.before,b.received,b.discharged,b.pumped,b.after,b.residual()][..])
    }

    /// Вода в полёте (м³), торможение на приёме (Н вниз), суммарная
    /// поправка к весу от перемены импульса (Н вверх по нормали).
    #[func]
    fn falling_water_sample(&self) -> PackedFloat64Array {
        let Some(net) = self.world.as_ref().and_then(|w| w.flooding.as_ref()) else {
            return PackedFloat64Array::new();
        };
        let reaction = net.current_load_at(Default::default()).0.z;
        PackedFloat64Array::from(&[net.airborne_volume(), net.landing_force(), reaction][..])
    }

    /// Подпор, координаты грани (м), крен (рад), момент реакции
    /// внутренних течений вокруг продольной оси через сухой ЦТ (Н·м).
    #[func]
    fn meeting_sample(&self) -> PackedFloat64Array {
        let Some(w) = self.world.as_ref() else { return PackedFloat64Array::new() };
        let Some(net) = w.flooding.as_ref() else { return PackedFloat64Array::new() };
        let [rise, x, y, z] = net.meeting_peak();
        let torque = net.current_load_at(w.mass.cg()).1.x;
        PackedFloat64Array::from(&[rise, x, y, z, w.attitude().0, torque][..])
    }

    /// Набег на стены, на подступенки и разгрузка при отходе воды, Н.
    #[func]
    fn wall_loads_n(&self) -> PackedFloat64Array {
        let loads = self.world.as_ref().and_then(|w| w.flooding.as_ref())
            .map_or([0.; 3], |net| net.wall_loads_n());
        PackedFloat64Array::from(&loads[..])
    }

    /// Уже включены в объём летящей воды.
    #[func]
    fn spray_volume_m3(&self) -> f64 {
        self.world.as_ref().and_then(|w| w.flooding.as_ref())
            .map_or(0., |net| net.spray_volume())
    }

    /// Снос струи в системе корабля, переведённой в оси Godot.
    #[func]
    fn hatch_displacement_m(&self) -> Vector3 {
        let Some(net) = self.world.as_ref().and_then(|w| w.flooding.as_ref()) else {
            return Vector3::ZERO;
        };
        let p = net.hatch_displacement();
        Vector3::new(p.x as f32, p.z as f32, -p.y as f32)
    }

    #[func]
    fn opening_sample(&self, index: i64) -> PackedFloat64Array {
        self.world.as_ref().and_then(|w| w.flooding.as_ref())
            .and_then(|n| n.opening_sample(index as usize))
            .map_or_else(PackedFloat64Array::new, |v| PackedFloat64Array::from(&v[..]))
    }

    /// Толщина воды над настилом в метрах. −1, если точка вне расчётной области.
    #[func]
    fn floor_depth_at(&self, room: i64, x: f64, y: f64) -> f64 {
        self.world
            .as_ref()
            .and_then(|w| w.flooding.as_ref())
            .and_then(|n| n.floor_depth_at(room as usize, x, y))
            .unwrap_or(-1.)
    }

    /// Изменение вместимости по соседним помещениям, м³. Вода не добавляется.
    #[func]
    fn wall_volume_shifts(&self) -> PackedFloat64Array {
        let Some(n) = self.world.as_ref().and_then(|w| w.flooding.as_ref()) else {
            return PackedFloat64Array::new();
        };
        let shifts: Vec<_> = n
            .compartments
            .iter()
            .map(|c| c.volume() - c.plan_area() * c.height)
            .collect();
        PackedFloat64Array::from(shifts.as_slice())
    }

    /// Разметка переборок и дверей строится один раз при загрузке.
    #[func]
    fn wall_skin_layout(&self) -> GString {
        let Some(n) = self.world.as_ref().and_then(|w| w.flooding.as_ref()) else {
            return "[]".into();
        };
        GString::from(export::to_json(&n.skin_layout()).as_str())
    }

    #[func]
    fn wall_skin_pixels(&self, slot: i64) -> PackedFloat32Array {
        let Some(n) = self.world.as_ref().and_then(|w| w.flooding.as_ref()) else {
            return PackedFloat32Array::new();
        };
        PackedFloat32Array::from(n.skin_pixels(slot as usize).as_slice())
    }

    /// Нагрузка, предел и прогиб прямых опор из действующей сети затопления.
    #[func]
    fn brace_report(&self) -> GString {
        let Some(n) = self.world.as_ref().and_then(|w| w.flooding.as_ref()) else {
            return "[]".into();
        };
        let report: Vec<_> = n
            .bracing
            .members
            .iter()
            .map(|m| {
                serde_json::json!({
                    "id": m.id, "axis": m.axis, "post": m.post, "at": m.at,
                    "force_n": m.force_n, "capacity_n": m.capacity_n(), "bow_m": m.deflection_m(),
                    "local": m.local_nm.is_some(), "failed_at": m.failed_at,
                    "failure_force_n": m.failure_force_n
                })
            })
            .collect();
        GString::from(export::to_json(&report).as_str())
    }

    /// Перечень листов в порядке расчётных индексов. Положение в СК судна.
    #[func]
    fn panel_directory(&self) -> GString {
        let Some(n) = self.world.as_ref().and_then(|w| w.flooding.as_ref()) else {
            return "[]".into();
        };
        let report: Vec<_> = n
            .panels
            .iter()
            .map(|p| {
                let o = &n.openings[p.seam];
                serde_json::json!({
                    "name": o.name, "xy": o.xy, "z": o.z,
                    "torn": p.torn(), "patched": p.patched, "shore": p.shore.is_some(),
                    "risk": p.weld.as_ref().is_some_and(|w| w.depth_m >= 0.5 * p.gauge_m)
                })
            })
            .collect();
        GString::from(export::to_json(&report).as_str())
    }

    /// Распорка, усилие (Н), пластырь, сквозной дефект, две задержки (с,
    /// −1 без приказа), действующая площадь, расход и пределы креплений.
    #[func]
    fn panel_work_sample(&self, index: i64) -> PackedFloat64Array {
        use shipyard_core::flooding::SteelPanel;
        let Some(w) = self.world.as_ref() else {
            return PackedFloat64Array::new();
        };
        let Some(n) = &w.flooding else {
            return PackedFloat64Array::new();
        };
        let Some(p) = n.panels.get(index as usize) else {
            return PackedFloat64Array::new();
        };
        let mut left = [-1., -1.];
        for job in &w.pending_orders {
            if let Order::PanelWork {
                index: i, patch, ..
            } = job.order
            {
                if i == index as usize {
                    left[patch as usize] = (job.time_s - w.clock.time()).max(0.);
                }
            }
        }
        let o = &n.openings[p.seam];
        PackedFloat64Array::from(
            &[
                f64::from(p.shore.is_some()),
                p.shore_force_n(o),
                f64::from(p.patched),
                f64::from(p.torn()),
                left[0],
                left[1],
                o.effective_area(),
                o.moved,
                SteelPanel::SHORE_LIMIT,
                SteelPanel::PATCH_LIMIT,
            ][..],
        )
    }

    /// Аварийная работа с обычной задержкой экипажа, через общую запись приказов.
    #[func]
    fn order_panel_work(&mut self, index: i64, patch: bool, install: bool) -> bool {
        if index < 0 {
            self.last_error = "неверный номер листа".to_string();
            return false;
        }
        self.queue_order_checked(
            Order::PanelWork {
                index: index as usize,
                patch,
                install,
            },
            -1.,
        )
    }

    /// Глубина дефекта, толщина, циклы роста, длина сквозной
    /// трещины, её площадь и напряжение изгиба. СИ.
    #[func]
    fn weld_sample(&self, index: i64) -> PackedFloat64Array {
        let Some(p) = self
            .world
            .as_ref()
            .and_then(|w| w.flooding.as_ref())
            .and_then(|n| n.panels.get(index as usize))
        else {
            return PackedFloat64Array::new();
        };
        let Some(w) = &p.weld else {
            return PackedFloat64Array::new();
        };
        PackedFloat64Array::from(
            &[
                w.depth_m,
                p.gauge_m,
                w.cycles(),
                2. * w.half_m,
                w.area_m2(p.stress_pa),
                p.stress_pa,
            ][..],
        )
    }

    /// Самый повреждённый шов с дефектом от половины толщины.
    #[func]
    fn weld_warning(&self) -> GString {
        let Some(net) = self.world.as_ref().and_then(|w| w.flooding.as_ref()) else {
            return GString::new();
        };
        let worst = net
            .panels
            .iter()
            .filter_map(|p| {
                let w = p.weld.as_ref()?;
                let ratio = w.depth_m / p.gauge_m;
                (ratio >= 0.5).then_some((ratio, p, w))
            })
            .max_by(|a, b| a.0.total_cmp(&b.0));
        let Some((_, p, w)) = worst else {
            return GString::new();
        };
        let message = if w.half_m > 0. {
            format!("сквозная трещина {:.1} мм", 2000. * w.half_m)
        } else {
            format!(
                "глубина дефекта {:.3} из {:.1} мм",
                w.depth_m * 1000.,
                p.gauge_m * 1000.
            )
        };
        GString::from(format!("{} · {message}", net.openings[p.seam].name).as_str())
    }

    /// Передача нагрузки по швам, Н. Знак по направлению давления
    /// от первого помещения ко второму. Пластырь не восстанавливает сталь.
    #[func]
    fn panel_transfers_n(&self) -> PackedFloat64Array {
        let Some(n) = self.world.as_ref().and_then(|w| w.flooding.as_ref()) else {
            return PackedFloat64Array::new();
        };
        n.panels
            .iter()
            .map(|p| {
                let o = &n.openings[p.seam];
                p.transfer_pa * (o.area / o.span) * p.height_m
            })
            .collect()
    }

    /// Добавка от отражения на каждом листе, Па. Знак как у перепада в panel_sample.
    #[func]
    fn panel_strikes_pa(&self) -> PackedFloat64Array {
        let Some(n) = self.world.as_ref().and_then(|w| w.flooding.as_ref()) else {
            return PackedFloat64Array::new();
        };
        n.panels.iter().map(|p| p.strike_pa).collect()
    }

    /// Ряды, колонки, срыв, пик и предел в Н, местный просвет, площадь,
    /// знаковый расход и маска освобождённых участков от начала шва.
    #[func]
    fn panel_rivets(&self, index: i64) -> PackedFloat64Array {
        use shipyard_core::flooding::SeamRivets;
        let Some(n) = self.world.as_ref().and_then(|w| w.flooding.as_ref()) else {
            return PackedFloat64Array::new();
        };
        let Some(p) = n.panels.get(index as usize) else {
            return PackedFloat64Array::new();
        };
        let Some(r) = &p.rivets else {
            return PackedFloat64Array::new();
        };
        let o = &n.openings[p.seam];
        let columns = SeamRivets::columns(o.area / o.span);
        let gap = if o.open { SeamRivets::local_gap(p.bow_m).min(o.span) } else { 0. };
        let mut data = vec![
            f64::from(r.rows), columns as f64, r.lost() as f64, r.peak_n,
            SeamRivets::limit_n(p.gauge_m), gap, o.effective_area(), o.moved,
        ];
        data.extend((0..columns).map(|i| f64::from(u8::from(r.released(i)))));
        PackedFloat64Array::from(data.as_slice())
    }

    /// Перепад давления, набег, напряжение, полный и остаточный прогиб,
    /// щель рамы, раскрытие шва, действительные расходы и запасы воды. СИ.
    #[func]
    fn panel_sample(&self, index: i64) -> PackedFloat64Array {
        use shipyard_core::flooding::Port;
        let Some(n) = self.world.as_ref().and_then(|w| w.flooding.as_ref()) else {
            return PackedFloat64Array::new();
        };
        let Some(p) = n.panels.get(index as usize) else {
            return PackedFloat64Array::new();
        };
        let o = &n.openings[p.seam];
        let (Port::Compartment(a), Port::Compartment(b)) = (o.a, o.b) else {
            return PackedFloat64Array::new();
        };
        let door = p.door.map(|k| &n.openings[k]);
        let gap = door
            .filter(|d| !d.open)
            .and_then(|d| d.door_seal)
            .map_or(0., |s| s.gap_m());
        PackedFloat64Array::from(
            &[
                p.pressure_pa,
                p.contact_pa,
                p.stress_pa,
                p.bow_m,
                p.set_m,
                gap,
                o.span * o.patch_factor,
                door.map_or(0., |d| if d.a == o.a { d.moved } else { -d.moved }),
                o.moved,
                n.compartments[a].water,
                n.compartments[b].water,
                n.surface(a).elevation,
                n.surface(b).elevation,
                door.is_some_and(|d| d.open) as u8 as f64,
            ][..],
        )
    }

    /// Бортовые пробоины для отрисовки, в том числе сухие и заделанные.
    /// На каждую две записи: центр в локальной СК Godot и исходная площадь,
    /// затем высота, доля оставшегося просвета, индекс и резерв.
    #[func]
    fn side_breach_marks(&self) -> PackedVector4Array {
        use shipyard_core::flooding::{OpeningKind, Port};
        let mut marks = PackedVector4Array::new();
        if let Some(net) = self.world.as_ref().and_then(|w| w.flooding.as_ref()) {
            for (index, o) in net.openings.iter().enumerate() {
                if o.slit_length > 0. || o.kind != OpeningKind::Breach || o.xy.is_none() || o.area <= 0.0
                    || !matches!((o.a, o.b), (Port::Sea, Port::Compartment(_)) | (Port::Compartment(_), Port::Sea))
                {
                    continue;
                }
                let p = net.opening_center(o);
                marks.push(Vector4::new(p.x as f32, p.z as f32, -p.y as f32, o.area as f32));
                marks.push(Vector4::new(o.span as f32, o.patch_factor as f32, index as f32, 0.0));
            }
        }
        marks
    }

    /// Точки падения в трюм и расход. Оставляем восемь самых сильных струй.
    #[func]
    fn flood_impacts(&self) -> PackedVector4Array {
        self.flood_impacts_at(PackedVector4Array::new())
    }

    #[func]
    fn flood_impacts_at(&self, points: PackedVector4Array) -> PackedVector4Array {
        let mut hits = [Vector4::ZERO; 8];
        if let Some(w) = &self.world {
            w.visible_streams(|o, jet| {
                let Some(mut j) = jet.filter(|j| !j.outside) else {return};
                if let Some(y) = projected_side(o, points.as_slice()) {
                    j.lip.y = y;
                }
                let p = j.landing();
                let mut hit = Vector4::new(p.x as f32,p.z as f32,-p.y as f32,j.flow.abs() as f32);
                for slot in &mut hits {
                    if hit.w > slot.w {
                        std::mem::swap(slot, &mut hit);
                    }
                }
            });
        }
        PackedVector4Array::from(&hits[..])
    }

    #[func]
    fn make_breach(&mut self, compartment: i64, area_m2: f64, z_m: f64) -> i64 {
        self.last_error.clear();
        let Some(w) = self.world.as_mut() else {
            self.last_error = "мир не загружен".to_string();
            return -1;
        };
        let Some(net) = w.flooding.as_mut() else {
            self.last_error = "нет графа затопления: сначала attach_flooding".to_string();
            return -1;
        };
        if compartment < 0 || compartment as usize >= net.compartments.len() {
            self.last_error = "индекс отсека вне диапазона".to_string();
            return -1;
        }
        if !(area_m2 > 0.0 && area_m2.is_finite() && z_m.is_finite()) {
            self.last_error = "площадь пробоины должна быть конечна и > 0".to_string();
            return -1;
        }
        let idx = net.breach(compartment as usize, area_m2, z_m) as i64;
        self.record_input(ReplayInput::MakeBreach {
            compartment: compartment as usize,
            area_m2,
            z_m,
        });
        idx
    }

    /// Приказ «открыть/закрыть отверстие» (дверь/люк/клапан). `delay_s < 0` →
    /// задержка по умолчанию (5 с, CONTEXT §4.8). Исполнение — в модельном времени.
    #[func]
    fn order_opening(&mut self, index: i64, open: bool, delay_s: f64) -> bool {
        if index < 0 {
            self.last_error = "индекс отверстия должен быть >= 0".to_string();
            return false;
        }
        self.queue_order_checked(
            Order::SetOpening {
                index: index as usize,
                open,
            },
            delay_s,
        )
    }

    /// В испытании можно повредить муфту. Хомут ставится только на перекрытой линии.
    #[func]
    fn order_coupling(&mut self, index: i64, branch: i64, damaged: bool) -> bool {
        if index < 0 || branch < 0 {
            self.last_error = "неверный номер ветви осушения".to_string();
            return false;
        }
        self.queue_order_checked(
            Order::Coupling {
                index: index as usize,
                branch: branch as usize,
                damaged,
            },
            -1.,
        )
    }

    /// Клапан на всасывающей линии. Обычная задержка 5 с.
    #[func]
    fn order_intake(&mut self, index: i64, branch: i64, open: bool, delay_s: f64) -> bool {
        if index < 0 || branch < 0 {
            self.last_error = "неверный номер ветви осушения".to_string();
            return false;
        }
        self.queue_order_checked(
            Order::SetIntake {
                index: index as usize,
                branch: branch as usize,
                open,
            },
            delay_s,
        )
    }

    /// Приказ «включить/выключить насос». `delay_s < 0` → 10 с по умолчанию.
    #[func]
    fn order_pump(&mut self, index: i64, on: bool, delay_s: f64) -> bool {
        if index < 0 {
            self.last_error = "индекс насоса должен быть >= 0".to_string();
            return false;
        }
        self.queue_order_checked(
            Order::SetPump {
                index: index as usize,
                on,
            },
            delay_s,
        )
    }

    /// Приказ «пластырь на пробоину» (ПАКЕТ 008). `factor` ∈ [0, 1] — доля
    /// остающейся площади; `delay_s < 0` → 60 с по умолчанию.
    #[func]
    fn order_patch(&mut self, index: i64, factor: f64, delay_s: f64) -> bool {
        if index < 0 {
            self.last_error = "индекс пробоины должен быть >= 0".to_string();
            return false;
        }
        self.queue_order_checked(
            Order::PatchBreach {
                index: index as usize,
                factor,
            },
            delay_s,
        )
    }

    /// JSON-снимок затопления для Damage Control Console (ПАКЕТ 009):
    /// отсеки/уровни/дебиты, переборки, отверстия, насосы, лента событий и
    /// попаданий, hull_status. "{}" — граф не подключён. Тот же контракт,
    /// что `ShipStateDto.flooding` в `state_report()`.
    #[func]
    fn flooding_report(&self) -> GString {
        let Some(w) = self.world.as_ref() else {
            return "{}".into();
        };
        let Some(net) = w.flooding.as_ref() else {
            return "{}".into();
        };
        let mut snap = export::flooding_snapshot(net, w.last_hydro.volume);
        snap.hull_status = w.hull_status.as_str().to_string();
        GString::from(export::to_json(&snap).as_str())
    }

    // ============ ПАКЕТ 010: прочность, разлом, обломки, «чёрный ящик», replay (Фаза 5) ============
    // Мост не считает физику: передаёт план грузов в ядро и возвращает DTO.

    /// Подключить корпусную балку (ПАКЕТ 004/010): `cargo_json` — JSON-массив
    /// точечных грузов ядра `[{"x": м, "force_n": Н}]` (контракт `PointLoad`).
    /// Балка пересобирается каждый тик в ядре; разрыв сечения открывает пробоину
    /// по линии разрыва. Повторный вызов заменяет план грузов. Ошибка → false +
    /// `last_error()`, мир не теряется.
    #[func]
    fn attach_structure(&mut self, cargo_json: GString) -> bool {
        self.last_error.clear();
        let Some(w) = self.world.as_ref() else {
            self.last_error = "мир не загружен".to_string();
            return false;
        };
        let cargo: Vec<PointLoad> = match serde_json::from_str(&cargo_json.to_string()) {
            Ok(c) => c,
            Err(e) => {
                self.last_error = format!("JSON грузов: {e}");
                return false;
            }
        };
        if cargo.iter().any(|p| !p.x.is_finite() || !p.force_n.is_finite()) {
            self.last_error = "грузы: x и force_n должны быть конечны".to_string();
            return false;
        }
        // with_structure потребляет мир: работаем на клоне, чтобы ошибка не потеряла состояние.
        match w.clone().with_structure(cargo) {
            Ok(w2) => {
                self.world = Some(w2);
                if let Some(r) = self.recipe.as_mut() {
                    r.cargo_json = Some(cargo_json.to_string());
                }
                true
            }
            Err(e) => {
                self.last_error = format!("прочность: {e}");
                false
            }
        }
    }

    /// Разрешить разделение корпуса на обломки при разрыве сечения (ПАКЕТ 005/010).
    /// Без этого разрыв открывает пробоину, но корпус остаётся одним телом.
    #[func]
    fn enable_breakup(&mut self) -> bool {
        self.last_error.clear();
        let Some(w) = self.world.take() else {
            self.last_error = "мир не загружен".to_string();
            return false;
        };
        self.world = Some(w.with_breakup());
        if let Some(r) = self.recipe.as_mut() {
            r.breakup = true;
        }
        true
    }

    #[func]
    fn has_structure(&self) -> bool {
        self.world
            .as_ref()
            .map(|w| w.structure.is_some())
            .unwrap_or(false)
    }

    #[func]
    fn breakup_enabled(&self) -> bool {
        self.world
            .as_ref()
            .map(|w| w.breakup_enabled)
            .unwrap_or(false)
    }

    /// Корпус разломлен: фрагменты — самостоятельные тела (ПАКЕТ 005).
    #[func]
    fn is_broken(&self) -> bool {
        self.world
            .as_ref()
            .map(|w| w.debris.is_some())
            .unwrap_or(false)
    }

    #[func]
    fn debris_count(&self) -> i64 {
        self.world
            .as_ref()
            .and_then(|w| w.debris.as_ref())
            .map(|f| f.fragments.len() as i64)
            .unwrap_or(0)
    }

    /// JSON-эпюры балки (`BeamSnapshot`): x/V/M/σ/utilization/damage/explain.
    /// "{}" — прочность не подключена или ещё не считалась.
    #[func]
    fn structural_report(&self) -> GString {
        let Some(w) = self.world.as_ref() else {
            return "{}".into();
        };
        match w.structure.as_ref().and_then(|st| st.last_report.as_ref()) {
            Some(r) => GString::from(export::to_json(&export::beam_snapshot(r)).as_str()),
            None => GString::from("{}"),
        }
    }

    /// JSON-массив обломков (`DebrisDto`: границы/масса/позиция/кватернион/осадка/
    /// вода/статус). "[]" — корпус цел. Тот же контракт, что `state_report().debris`.
    #[func]
    fn debris_report(&self) -> GString {
        let Some(w) = self.world.as_ref() else {
            return "[]".into();
        };
        GString::from(export::to_json(&export::debris_dtos(w)).as_str())
    }

    /// JSON-отчёт «чёрного ящика» (ПАКЕТ 010): кадры + события + цепочка причин.
    #[func]
    fn blackbox_report(&self) -> GString {
        GString::from(export::to_json(&export::blackbox_report(&self.blackbox)).as_str())
    }

    /// Человекочитаемая цепочка причин «Почему это произошло?» (ПАКЕТ 010).
    #[func]
    fn causal_chain(&self) -> GString {
        GString::from(self.blackbox.causal_chain().as_str())
    }

    /// Шаг записи самописца в тиках (ПАКЕТ 010): 1 — каждый тик (по умолчанию),
    /// 12 — 10 Гц для длинных интерактивных сессий. Минимум 1.
    #[func]
    fn set_blackbox_stride(&mut self, ticks: i64) {
        self.blackbox_stride = ticks.max(1) as u64;
    }

    /// JSON-кривая GZ (ПАКЕТ 010): углы 0..max_deg с шагом step_deg (≥0.5°,
    /// диапазон ≤180°). Текущая масса (включая сдвинутый груз), дифферент 0 —
    /// как в `hydrostatics::gz_curve`. "{}" — мир не загружен / неверные аргументы.
    #[func]
    fn gz_curve_report(&mut self, max_deg: f64, step_deg: f64) -> GString {
        self.last_error.clear();
        let Some(w) = self.world.as_ref() else {
            self.last_error = "мир не загружен".to_string();
            return "{}".into();
        };
        if !(max_deg.is_finite() && max_deg > 0.0 && step_deg.is_finite() && step_deg >= 0.5) {
            self.last_error = "GZ: нужны max_deg > 0 и step_deg >= 0.5".to_string();
            return "{}".into();
        }
        let max_deg = max_deg.min(180.0);
        let n = ((max_deg / step_deg).ceil() as usize + 1).min(361);
        let angles: Vec<f64> = (0..n)
            .map(|i| ((i as f64) * step_deg).min(max_deg).to_radians())
            .collect();
        let dto = export::gz_curve_snapshot(&w.hull, &w.mass, w.rho, &angles, w.rule);
        GString::from(export::to_json(&dto).as_str())
    }

    /// Число записанных тиков текущей сессии replay (ПАКЕТ 010).
    #[func]
    fn replay_ticks(&self) -> i64 {
        self.replay_hashes.len() as i64
    }

    /// JSON-запись сессии `ReplayLog {inputs, hashes}` (ПАКЕТ 010) — можно сохранить.
    #[func]
    fn replay_log(&self) -> GString {
        let log = ReplayLog {
            inputs: self.replay_inputs.clone(),
            hashes: self.replay_hashes.clone(),
        };
        GString::from(export::to_json(&log).as_str())
    }

    /// Replay-сверка (ПАКЕТ 010): мир пересобирается из рецепта и все входы
    /// подаются покадрово, `state_hash` сверяется на каждом тике. Живой мир
    /// не затрагивается. JSON: `{ok, first_mismatch, ticks_compared}` либо
    /// `{ok: false, error}`. `attach_*` должны выполняться до начала симуляции —
    /// иначе пересборка не воспроизведёт ранние тики (сверка честно покажет расхождение).
    #[func]
    fn replay_verify(&self) -> GString {
        let Some(r) = self.recipe.as_ref() else {
            return GString::from("{\"ok\":false,\"error\":\"мир не загружен\"}");
        };
        match Self::build_world(r) {
            Err(e) => GString::from(
                serde_json::json!({"ok": false, "error": e}).to_string().as_str(),
            ),
            Ok(w0) => {
                let log = ReplayLog {
                    inputs: self.replay_inputs.clone(),
                    hashes: self.replay_hashes.clone(),
                };
                let v = replay(move || w0, &log);
                GString::from(
                    serde_json::json!({
                        "ok": v.ok,
                        "first_mismatch": v.first_mismatch,
                        "ticks_compared": v.ticks_compared,
                    })
                    .to_string()
                    .as_str(),
                )
            }
        }
    }

    // ==================== Редактор (Фаза 3, ПАКЕТ 011) ====================
    // Статические помощники проектирования: мир не строят, запись replay не
    // трогают. Физика/геометрия — только ядро; GDScript рисует и редактирует JSON.

    /// Имена пресетов корпусов для меню редактора.
    #[func]
    fn preset_names(&self) -> PackedStringArray {
        let mut a = PackedStringArray::new();
        for n in shipyard_core::geometry::preset_names() {
            a.push(n);
        }
        a
    }

    /// JSON пресета (канонический `Hull::to_json`). Неизвестное имя → "" + last_error.
    #[func]
    fn preset_json(&mut self, name: GString) -> GString {
        self.last_error.clear();
        let Some(h) = shipyard_core::geometry::preset(&name.to_string()) else {
            self.last_error = format!("неизвестный пресет: {name}");
            return GString::new();
        };
        match h.to_json() {
            Ok(j) => GString::from(j.as_str()),
            Err(e) => {
                self.last_error = format!("JSON пресета: {e}");
                GString::new()
            }
        }
    }

    /// Проверка чертежа валидацией ядра. Ошибка — в `last_error()` на русском.
    #[func]
    fn validate_blueprint(&mut self, json: GString) -> bool {
        self.last_error.clear();
        match Self::parse_hull(&json.to_string()) {
            Ok(_) => true,
            Err(e) => {
                self.last_error = e;
                false
            }
        }
    }

    /// Канонический JSON чертежа (`Hull::to_json`): save/load бит-в-бит.
    /// Ошибка → "" + last_error.
    #[func]
    fn normalize_blueprint(&mut self, json: GString) -> GString {
        self.last_error.clear();
        let hull = match Self::parse_hull(&json.to_string()) {
            Ok(h) => h,
            Err(e) => {
                self.last_error = e;
                return GString::new();
            }
        };
        match hull.to_json() {
            Ok(j) => GString::from(j.as_str()),
            Err(e) => {
                self.last_error = format!("JSON чертежа: {e}");
                GString::new()
            }
        }
    }

    /// Проектная проба — конвенция CLI `json`/`presets`: масса 0.35·ρ·V, KG = D/2,
    /// трапеции (`hydrostatics::design_float`). JSON `HydroSnapshot` с
    /// предупреждениями, идентичными CLI. Ошибка → "{}" + last_error.
    #[func]
    fn design_hydro_report(&mut self, json: GString) -> GString {
        self.last_error.clear();
        let hull = match Self::parse_hull(&json.to_string()) {
            Ok(h) => h,
            Err(e) => {
                self.last_error = e;
                return "{}".into();
            }
        };
        match shipyard_core::hydrostatics::design_float(&hull) {
            Ok((st, mp)) => {
                let snap = export::hydro_snapshot(&hull, &mp, &st, 0.0, RHO_SEAWATER);
                GString::from(export::to_json(&snap).as_str())
            }
            Err(e) => {
                self.last_error = format!("проектная проба: {e}");
                "{}".into()
            }
        }
    }

    /// Масса и центровка комплекта до подтверждения монтажа.
    #[func]
    fn plant_report(&self, json: GString, first: i64) -> GString {
        let Ok(hull) = Self::parse_hull(&json.to_string()) else {return "{}".into()};
        let mut mass = 0.;
        let mut coal = 0.;
        let mut moment = [0.;3];
        for b in hull.workbench.iter().flat_map(|w| &w.blocks).filter(|b| i64::from(b.id) >= first) {
            let m = b.mass();
            mass += m;
            coal += b.coal_mass();
            for (p,c) in moment.iter_mut().zip(b.load_center()) { *p += m*c; }
        }
        if mass<=0. {return "{}".into();}
        serde_json::json!({"mass":mass,"coal":coal,"cg":moment.map(|v|v/mass)}).to_string().as_str().into()
    }

    /// Полушироты ватерлинии проектной осадки по станциям (вид «Полуширота»):
    /// клиппинг сечений ядром на проектной ватерлинии. JSON
    /// `[{"station_m": …, "half_breadth_m": …}]`; ошибка → "[]" + last_error.
    #[func]
    fn design_waterline_report(&mut self, json: GString) -> GString {
        self.last_error.clear();
        let hull = match Self::parse_hull(&json.to_string()) {
            Ok(h) => h,
            Err(e) => {
                self.last_error = e;
                return "[]".into();
            }
        };
        let (st, _) = match shipyard_core::hydrostatics::design_float(&hull) {
            Ok(v) => v,
            Err(e) => {
                self.last_error = format!("проектная проба: {e}");
                return "[]".into();
            }
        };
        let plane = WaterPlane::from_heel_trim(st.sinkage, st.heel, st.trim);
        match shipyard_core::hydrostatics::submerged_sections(&hull, &plane, &SeaSurface::Calm) {
            Ok(sections) => {
                let rows: Vec<serde_json::Value> = sections
                    .iter()
                    .map(|s| {
                        let hb = s
                            .chords
                            .iter()
                            .flat_map(|(a, b)| [a.x.abs(), b.x.abs()])
                            .fold(0.0, f64::max);
                        serde_json::json!({"station_m": s.station, "half_breadth_m": hb})
                    })
                    .collect();
                GString::from(serde_json::to_string(&rows).unwrap_or_else(|_| "[]".into()).as_str())
            }
            Err(e) => {
                self.last_error = format!("ватерлиния: {e}");
                "[]".into()
            }
        }
    }

    /// Правка чертежа (Фаза 3): применяет правку к разобранному Hull и возвращает
    /// канонический JSON (`Hull::to_json`). Сериализация f64 остаётся в ядре —
    /// GDScript не пересериализует координаты (точность бит-в-бит).
    /// edit: `{"kind":"point","frame":i,"point":j,"x":f,"y":f,"symmetry":bool}`
    /// | `{"kind":"frame_params","frame":i,"station":f,"plate":f,"weld":f}` (поля опциональны)
    /// | `{"kind":"add_frame","frame":i}` (дубль между i и i+1)
    /// | `{"kind":"remove_frame","frame":i}`. Ошибка → "" + last_error.
    #[func]
    fn edit_blueprint(&mut self, json: GString, edit_json: GString) -> GString {
        self.last_error.clear();
        let mut hull = match Self::parse_hull(&json.to_string()) {
            Ok(h) => h,
            Err(e) => {
                self.last_error = e;
                return GString::new();
            }
        };
        let edit: serde_json::Value = match serde_json::from_str(&edit_json.to_string()) {
            Ok(v) => v,
            Err(e) => {
                self.last_error = format!("JSON правки: {e}");
                return GString::new();
            }
        };
        let kind = edit.get("kind").and_then(|v| v.as_str()).unwrap_or("");
        let global = matches!(kind, "shaft" | "hatch_frame" | "long_run" | "beam_run" | "bindings" | "lines" | "yard_layout" | "workbench" | "shell_seed" | "trace_shell" | "shell_plate" | "shell_stringers" | "shell_even" | "shell_paint" | "shell_refine" | "shell_fair" | "deck_set" | "deck_remove" | "deck_scuppers");
        let fi = if global || matches!(kind, "place" | "erase" | "wall_gauge" | "wall_seam") {
            0
        } else {
            edit.get("frame").and_then(|v| v.as_i64()).unwrap_or(-1)
        };
        if !global && (fi < 0 || fi as usize >= hull.frames.len()) {
            self.last_error = "индекс шпангоута вне диапазона".to_string();
            return GString::new();
        }
        let fi = fi as usize;
        match kind {
            "shaft" | "hatch_frame" => {
                let Ok(run) = serde_json::from_value::<shipyard_core::geometry::HatchFrame>(edit.clone()) else {
                    self.last_error = "Проверьте параметры обрамления".into();
                    return GString::new();
                };
                let result = if kind == "shaft" {
                    let through = edit["through"].as_u64().unwrap_or(u64::MAX) as usize;
                    hull.with_shaft(run, through, edit["casing"].as_bool().unwrap_or(false))
                } else { hull.with_hatch_frame(run) };
                match result {
                    Ok(next) => hull = next,
                    Err(e) => { self.last_error = e.to_string(); return GString::new(); }
                }
            }
            "long_run" => match Self::plan_longitudinal(&hull, &edit) {
                Ok((next, report)) if !report.placed.is_empty() => hull = next,
                Ok(_) => { self.last_error = "Нет свободных мест для продольного набора".into(); return GString::new(); }
                Err(e) => { self.last_error = e; return GString::new(); }
            },
            "beam_run" => {
                match Self::plan_beams(&hull, &edit) {
                    Ok((next, report)) if !report.placed.is_empty() => hull = next,
                    Ok(_) => { self.last_error = "В выбранной серии нет свободных мест".into(); return GString::new(); }
                    Err(e) => { self.last_error = e; return GString::new(); }
                }
            }
            "bindings" => {
                let Ok(links) = serde_json::from_value(edit["bindings"].clone()) else {
                    self.last_error = "Проверьте привязки".into();
                    return GString::new();
                };
                hull.bindings = links;
                hull.prune_rails();
                if hull.bindings.iter().any(|k| matches!(k, shipyard_core::geometry::Binding::Wall { .. })) {
                    hull.fit_walls = true;
                }
            }
            "lines" => {
                let Ok(curve) = serde_json::from_value::<shipyard_core::geometry::LinesEdit>(edit.clone()) else {
                    self.last_error = "Проверьте параметры кривой Безье".into();
                    return GString::new();
                };
                hull = match hull.with_lines(curve) {
                    Ok(next) => next,
                    Err(e) => { self.last_error = e.to_string(); return GString::new(); }
                };
            }
            "yard_layout" => {
                let Ok(runs) = serde_json::from_value(edit["runs"].clone()) else {
                    self.last_error = "Проверьте границы и шаг набора".into();
                    return GString::new();
                };
                hull.rib_runs = runs;
                hull.fit_walls = true;
            }
            "trace_shell" => {
                let Ok(half) = serde_json::from_value::<Vec<Point2D>>(edit["half"].clone()) else {
                    self.last_error = "Не удалось прочитать точки сечения".into();
                    return GString::new();
                };
                if let Err(e) = hull.trace_shell(
                    edit["x0"].as_f64().unwrap_or(f64::NAN),
                    edit["pitch"].as_f64().unwrap_or(f64::NAN),
                    &half,
                ) {
                    self.last_error = e.to_string();
                    return GString::new();
                }
            }
            "shell_seed" => {
                let seed = match serde_json::from_value(edit["seed"].clone()) {
                    Ok(seed) => seed,
                    Err(e) => { self.last_error = format!("Форма каркаса: {e}"); return GString::new(); }
                };
                if !edit["workbench"].is_null() {
                    match serde_json::from_value(edit["workbench"].clone()) {
                        Ok(data) => hull.workbench = Some(data),
                        Err(e) => { self.last_error = format!("Верфь: {e}"); return GString::new(); }
                    }
                }
                if let Err(e) = hull.shape_shell(seed) {
                    self.last_error = e.to_string();
                    return GString::new();
                }
                if let Some(profile) = edit.get("keel_rise") {
                    let Ok(rise) = serde_json::from_value::<Vec<f64>>(profile.clone()) else {
                        self.last_error = "Некорректная линия киля".into();
                        return GString::new();
                    };
                    if let Err(e) = hull.profile_keel(&rise) {
                        self.last_error = e.to_string();
                        return GString::new();
                    }
                }
            }
            "deck_scuppers" => {
                let Some(on) = edit.get("enabled").and_then(serde_json::Value::as_bool) else {
                    self.last_error = "Нужен переключатель шпигатов".into();
                    return GString::new();
                };
                hull.deck_scuppers = on;
            }
            "deck_set" => {
                let Some(i)=edit["index"].as_u64().map(|n| n as usize).filter(|&i| i<=hull.decks.len() && i<8) else {
                    self.last_error = "индекс палубы вне диапазона".into(); return GString::new();
                };
                let deck = match serde_json::from_value(edit["deck"].clone()) {
                    Ok(d) => d,
                    Err(e) => { self.last_error = format!("Палуба: {e}"); return GString::new(); }
                };
                if i==hull.decks.len() {
                    hull.decks.push(deck);
                } else {
                    hull.decks[i]=deck;
                }
            }
            "deck_remove" => {
                let Some(i)=edit["index"].as_u64().map(|n| n as usize).filter(|&i| i<hull.decks.len()) else {
                    self.last_error = "нет такой палубы".into(); return GString::new();
                };
                hull.unbind_deck(i);
                hull.decks.remove(i);
            }
            "shell_fair" => {
                if let Err(e) = hull.fair_lofted_shell() {
                    self.last_error = e.to_string();
                    return GString::new();
                }
            }
            "shell_refine" => {
                if let Err(e) = hull.refine_lofted_sections() {
                    self.last_error = e.to_string();
                    return GString::new();
                }
            }
            "shell_even" => {
                if let Err(e) = hull.even_frame_spacing() {
                    self.last_error = e.to_string();
                    return GString::new();
                }
            }
            "shell_paint" => {
                if hull.lofted_shell != Some(true) {
                    self.last_error = "сначала обшейте каркас сталью".into();
                    return GString::new();
                }
                let paint: [String; 2] = match serde_json::from_value(edit["paint"].clone()) {
                    Ok(paint) => paint,
                    Err(e) => { self.last_error = format!("Покраска: {e}"); return GString::new(); }
                };
                hull.shell_paint = Some(paint);
            }
            "shell_stringers" => {
                if hull.lofted_shell.is_none() {
                    self.last_error = "сначала задайте форму шпангоутов".into();
                    return GString::new();
                }
                hull.lofted_stringers = !hull.lofted_stringers;
            }
            "outline" => {
                let Some(row)=edit["row"].as_u64().filter(|v|*v<11) else{return GString::new();};
                let key=fi*11+row as usize;
                if edit["outline"].is_null(){hull.outlines.remove(&key);}else if let Ok(o)=serde_json::from_value(edit["outline"].clone()){hull.outlines.insert(key,o);}else{self.last_error="Некорректный контур".into();return GString::new();}
                if let Some(copies) = edit["copies"].as_array() {
                    for copy in copies {
                        let Some(frame) = copy["frame"].as_u64() else { return GString::new(); };
                        let Ok(outline) = serde_json::from_value(copy["outline"].clone()) else { return GString::new(); };
                        let dst = frame as usize * 11 + row as usize;
                        if frame as usize >= hull.frames.len() || hull.outlines.contains_key(&dst) {
                            self.last_error = "Ряд пересекает изменённый лист".into();
                            return GString::new();
                        }
                        hull.outlines.insert(dst, outline);
                    }
                }
            }
            "rivets" => {
                let Some(batch) = edit["panels"].as_array().filter(|v| !v.is_empty()) else {
                    self.last_error = "Выберите стальной лист".into();
                    return GString::new();
                };
                for item in batch {
                    let Some(key) = item["key"]
                        .as_u64()
                        .filter(|k| *k < hull.frames.len() as u64 * 11)
                    else {
                        self.last_error = "Нет такого листа".into();
                        return GString::new();
                    };
                    let key = key as usize;
                    if item.get("joint").is_some_and(|j| j.is_null()) {
                        hull.rivets.remove(&key);
                    } else if let Ok(joint) = serde_json::from_value(item["joint"].clone()) {
                        hull.rivets.insert(key, joint);
                    } else {
                        self.last_error = "Проверьте параметры клёпки".into();
                        return GString::new();
                    }
                }
            }
            "steel_wear" => {
                let Some(wear) = edit["percent"].as_u64().filter(|v| *v<=100) else {
                    self.last_error="Износ от 0 до 100".into();
                    return GString::new();
                };
                hull.steel_wear=wear as u8;
            }
            "sheet" => {
                let row=edit["row"].as_u64().unwrap_or(99) as usize;
                let mat=edit["material"].as_u64().unwrap_or(0) as usize;
                let panels = if let Some(list)=edit.get("panels") {
                    let Ok(batch)=serde_json::from_value::<Vec<(usize,usize)>>(list.clone()) else {return GString::new();};
                    batch
                } else {vec![(fi,row)]};
                for (n,j) in panels {
                    if let Err(e)=hull.edit_sheet(n,j,mat,edit["mm"].as_f64().unwrap_or(-1.)) {
                        self.last_error=e.to_string();return GString::new();
                    }
                }
            }
            "shell_plate" => {
                let Some(plate) = hull.lofted_shell else {
                    self.last_error = "сначала задайте форму шпангоутов".into();
                    return GString::new();
                };
                if !plate {
                    if let Err(e) = loft(&hull, 24) {
                        self.last_error = e.to_string();
                        return GString::new();
                    }
                }
                hull.rivets.clear();
                hull.sheets.clear();
                hull.outlines.clear();
                hull.lofted_shell = Some(!plate);
            }
            "workbench" => match serde_json::from_value(edit["data"].clone()){
                Ok(data)=>hull.workbench=Some(data),
                Err(e)=>{self.last_error=format!("Верфь: {e}");return GString::new();}
            },
            "wall_seam" => {
                let part = edit["index"].as_u64().and_then(|i| hull.parts.get_mut(i as usize));
                let rows = edit["rows"].as_u64().filter(|&v| v <= 2);
                let (Some(wall), Some(count)) = (part.filter(|p| p.steel_wall()), rows) else {
                    self.last_error = "Выберите стальную переборку и тип нижнего шва".into();
                    return GString::new();
                };
                wall.seam_rows = count as u8;
            }
            "wall_gauge" => {
                let part = edit["index"]
                    .as_u64()
                    .and_then(|i| hull.parts.get_mut(i as usize));
                let (Some(wall), Some(mm)) = (part.filter(|p| p.steel_wall()), edit["mm"].as_f64())
                else {
                    self.last_error = "Выберите стальную переборку и толщину листа".into();
                    return GString::new();
                };
                wall.gauge_mm = Some(mm);
            }
            "place" => match serde_json::from_value(edit["part"].clone()) {
                Ok(p) => {
                    if hull.lofted_shell.is_some() && edit["fit"].as_bool() == Some(true) {
                        hull.fit_walls = true;
                    }
                    hull.parts.push(p);
                },
                Err(e) => {self.last_error=format!("Деталь: {e}");return GString::new();}
            },
            "erase" => {
                let Some(i)=edit["index"].as_u64().filter(|&i|i<hull.parts.len() as u64) else {
                    self.last_error="Нет такой детали".into();return GString::new();
                };
                hull.unbind_part(i as usize);
                hull.parts.remove(i as usize);
            }
            "section_drag" => {
                // All positions come from the preview. Validate the entire hull once below.
                let Some(points) = edit["points"].as_array() else {
                    self.last_error = "Не заданы точки сечения".into();
                    return GString::new();
                };
                // Перемещение опоры и кромки палубы проверяется вместе с
                // контуром: промежуточный вариант может не пересекать борта.
                if let Some(value) = edit.get("fore_support") {
                    let n = hull.frames.len();
                    let Some(x) = value.as_f64().filter(|x| n >= 4
                        && hull.frames[n-3].station + 0.05 <= *x
                        && *x <= hull.frames[n-1].station - 0.05) else {
                        self.last_error = "Оставьте не менее 5 см между носовыми сечениями".into();
                        return GString::new();
                    };
                    hull.frames[n-2].station=x;
                }
                if let Some(value) = edit.get("foredeck") {
                    let Ok((i,profile)) = serde_json::from_value::<(usize,Vec<[f64;2]>)>(value.clone()) else {
                        self.last_error = "Проверьте профиль палубы".into();
                        return GString::new();
                    };
                    let Some(deck) = hull.decks.get_mut(i) else {
                        self.last_error = "Палуба не найдена".into();
                        return GString::new();
                    };
                    if let Some(end) = profile.last() {
                        deck.edge_z[2] = end[1];
                        deck.profile = profile;
                        deck.straight = true;
                    }
                }
                for point in points {
                    let parsed = serde_json::from_value::<(usize, usize, f64, f64)>(point.clone());
                    let Ok((station, index, x, y)) = parsed else {
                        self.last_error = "Некорректная точка сечения".into();
                        return GString::new();
                    };
                    let Some(slot) = hull.frames.get_mut(station)
                        .and_then(|frame| frame.section.get_mut(index)) else {
                        self.last_error = "Точка вне сечения".into();
                        return GString::new();
                    };
                    *slot = Point2D::new(x, y);
                }
            }
            "point" => {
                let pi = edit.get("point").and_then(|v| v.as_i64()).unwrap_or(-1);
                if pi < 0 || pi as usize >= hull.frames[fi].section.len() {
                    self.last_error = "индекс точки вне диапазона".to_string();
                    return GString::new();
                }
                let pi = pi as usize;
                let x = edit.get("x").and_then(|v| v.as_f64()).unwrap_or(f64::NAN);
                let y = edit.get("y").and_then(|v| v.as_f64()).unwrap_or(f64::NAN);
                if !x.is_finite() || !y.is_finite() {
                    self.last_error = "координаты точки должны быть конечны".to_string();
                    return GString::new();
                }
                let old = hull.frames[fi].section[pi];
                let sym = edit.get("symmetry").and_then(|v| v.as_bool()).unwrap_or(false);
                // Точка на ДП при симметрии движется только вертикально.
                let nx = if sym && old.x.abs() < 1e-9 { 0.0 } else { x };
                hull.frames[fi].section[pi] = Point2D::new(nx, y);
                if sym && old.x.abs() > 1e-9 {
                    if let Some(q) = hull.frames[fi]
                        .section
                        .iter_mut()
                        .enumerate()
                        .find(|(j, p)| {
                            *j != pi && (p.x + old.x).abs() < 1e-6 && (p.y - old.y).abs() < 1e-6
                        })
                        .map(|(_, p)| p)
                    {
                        *q = Point2D::new(-nx, y);
                    }
                }
            }
            "frame_params" => {
                if let Some(st) = edit.get("station").and_then(|v| v.as_f64()) {
                    if !st.is_finite() {
                        self.last_error = "станция должна быть конечна".to_string();
                        return GString::new();
                    }
                    if hull.lofted_shell.is_some()
                        && ((fi > 0 && st < hull.frames[fi - 1].station + 0.05 - 1e-9)
                            || (fi + 1 < hull.frames.len() && st > hull.frames[fi + 1].station - 0.05 + 1e-9))
                    {
                        self.last_error = "не пересекайте соседние шпангоуты; оставьте не меньше 5 см".into();
                        return GString::new();
                    }
                    hull.frames[fi].station = st;
                }
                if let Some(t) = edit.get("plate").and_then(|v| v.as_f64()) {
                    hull.frames[fi].plate_thickness = t;
                }
                if let Some(w) = edit.get("weld").and_then(|v| v.as_f64()) {
                    hull.frames[fi].weld_quality = w;
                }
                hull.frames.sort_by(|a, b| a.station.total_cmp(&b.station));
            }
            "local_station" if hull.lofted_shell.is_some() => {
                let x = edit["station"].as_f64().unwrap_or(f64::NAN);
                if let Err(e) = hull.insert_station(x) {
                    self.last_error = e.to_string();
                    return GString::new();
                }
                if let Some(section) = edit.get("end_section") {
                    let end = if x == hull.frames[0].station {
                        0
                    } else {
                        hull.frames.len() - 1
                    };
                    let Ok(points) = serde_json::from_value::<Vec<Point2D>>(section.clone()) else {
                        self.last_error = "Не удалось прочитать профиль торца".into();
                        return GString::new();
                    };
                    if hull.frames[end].station != x || points.len() != hull.frames[end].section.len() {
                        self.last_error = "Профиль допустим только на новой оконечности".into();
                        return GString::new();
                    }
                    hull.frames[end].section = points;
                }
            }
            "add_frame" if hull.lofted_shell.is_some() => {
                if let Err(e) = hull.add_frame_in_largest_gap() {
                    self.last_error = e.to_string();
                    return GString::new();
                }
            }
            "add_frame" => {
                let mut f = hull.frames[fi].clone();
                f.station = if fi + 1 < hull.frames.len() {
                    (hull.frames[fi].station + hull.frames[fi + 1].station) * 0.5
                } else {
                    f.station + 1.0
                };
                hull.frames.push(f);
                hull.frames.sort_by(|a, b| a.station.total_cmp(&b.station));
            }
            "remove_frame" => {
                if !hull.sheets.is_empty() || !hull.outlines.is_empty() || !hull.rivets.is_empty() {
                    self.last_error = "Перед удалением шпангоута снимите ручную обшивку".into();
                    return GString::new();
                }
                if hull.frames.len() <= 2 {
                    self.last_error = "нужно минимум 2 шпангоута".to_string();
                    return GString::new();
                }
                hull.frames.remove(fi);
            }
            _ => {
                self.last_error = format!("неизвестный вид правки: {kind}");
                return GString::new();
            }
        }
        if kind == "workbench" {
            hull.prune_members();
        }
        if let Err(e) = hull.rebuild_blocks().and_then(|_| {
            if matches!(kind, "lines" | "beam_run" | "long_run" | "shaft" | "hatch_frame") || hull.bindings.is_empty() {
                hull.validate_draft()
            } else {
                hull.refit_bound()
            }
        }) {
            self.last_error = format!("Чертёж: {e}");
            return GString::new();
        }
        if kind == "workbench" {
            if let (Some(first), Some(deck)) = (edit["mount_from"].as_u64(), edit["mount_deck"].as_u64()) {
                if let Err(e) = hull.check_plant(Some((first as u32, deck as usize))) {
                    self.last_error = format!("Монтаж: {e}");
                    return GString::new();
                }
            }
        }
        match hull.to_json() {
            Ok(j) => GString::from(j.as_str()),
            Err(e) => {
                self.last_error = format!("JSON чертежа: {e}");
                GString::new()
            }
        }
    }

    /// Симметрия редактора: правая половина сечения (JSON `[{"x","y"}]`, от ДП
    /// внизу) → замкнутый симметричный контур ядром (`mirror_starboard_half`).
    /// Ошибка → "[]" + last_error.
    #[func]
    fn mirror_section(&mut self, half_json: GString) -> GString {
        self.last_error.clear();
        let half: Vec<Point2D> = match serde_json::from_str(&half_json.to_string()) {
            Ok(v) => v,
            Err(e) => {
                self.last_error = format!("JSON половины сечения: {e}");
                return "[]".into();
            }
        };
        if half.iter().any(|p| !p.is_finite()) {
            self.last_error = "контур шпангоута содержит NaN/inf".to_string();
            return "[]".into();
        }
        let full = shipyard_core::geometry::mirror_starboard_half(&half);
        GString::from(serde_json::to_string(&full).unwrap_or_else(|_| "[]".into()).as_str())
    }

    #[func]
    fn last_error(&self) -> GString {
        GString::from(self.last_error.as_str())
    }
}

impl ShipSim {
    /// Один шаг мира + запись в самописец и replay (ПАКЕТ 010). Единственное
    /// место, где мост вызывает `step()`: и интерактивный кадр, и headless-прогон
    /// идут через него, поэтому запись сессии всегда полная.
    fn step_recorded(&mut self) {
        let Some(w) = self.world.as_mut() else {
            return;
        };
        w.step();
        let hash = w.state_hash();
        let tick = w.clock.tick;
        self.replay_hashes.push(hash);
        if tick % self.blackbox_stride == 0 {
            self.blackbox.record(w);
        }
    }

    /// Записать вход на текущем тике (подаётся ДО шага с этим номером — как в replay).
    fn record_input(&mut self, input: ReplayInput) {
        let tick = self.world.as_ref().map(|w| w.clock.tick).unwrap_or(0);
        self.replay_inputs.push(ScheduledInput { tick, input });
    }

    /// Разбор чертежа для статических отчётов редактора (мир не строится).
    fn parse_hull(json: &str) -> std::result::Result<Hull, String> {
        let hull = Hull::from_json(json).map_err(|e| format!("JSON чертежа: {e}"))?;
        hull.validate_draft().map_err(|e| format!("Чертёж: {e}"))?;
        Ok(hull)
    }

    /// Сборка мира из рецепта: единый путь для живой загрузки и replay-пересборки
    /// (ПАКЕТ 010). Демпфирование — игровая настройка greybox-сцены, не физика ядра.
    fn build_world(r: &WorldRecipe) -> std::result::Result<ShipWorld, String> {
        let hull =
            Hull::from_json(&r.blueprint_json).map_err(|e| format!("JSON чертежа: {e}"))?;
        hull.validate().map_err(|e| format!("Чертёж: {e}"))?;
        let mut mp = MassProperties::new(r.mass_kg, r.kg);
        if !hull.parts.is_empty() || hull.workbench.is_some() {
            let (_, [mx, my, _]) = hull.equipment_load();
            mp.tcg = my / r.mass_kg;
            mp.lcg = mx / r.mass_kg;
        }
        let rule = IntegrationRule::for_stations(&hull.stations());
        let mut world = ShipWorld::at_equilibrium(
            hull,
            mp,
            RHO_SEAWATER,
            1.0 / 120.0,
            rule,
        )
        .map_err(|e| format!("Равновесие: {e}"))?;
        let mass = world.mass.mass;
        let awp = world.hull.length() * world.hull.breadth();
        world.damping.linear.z = Damping::heave_fraction(mass, RHO_SEAWATER, awp, 0.25);
        world.damping.linear.x = mass * 0.15;
        world.damping.linear.y = mass * 0.5;
        world.damping.angular =
            shipyard_core::hydrostatics::Vec3::new(mass * 25.0, mass * 25.0, mass * 10.0);
        if r.hull_resistance {
            if r.dynamic_resistance && r.distributed_resistance {
                world.enable_distributed_resistance()
            } else if r.dynamic_resistance {
                world.enable_dynamic_resistance()
            } else {
                world.enable_hull_resistance()
            }.map_err(|e| format!("Сопротивление корпуса: {e}"))?;
            if r.wave_drag {
                world.enable_wave_drag().map_err(|e| format!("Сопротивление волн: {e}"))?;
            }
        }
        if r.wave_side {
            world.wave_side = Some(shipyard_core::simulation::WaveSideLoad::from_hull(
                &world.hull, &world.plane_now(),
            ).map_err(|e| format!("Боковая нагрузка от волн: {e}"))?);
        }
        if r.maneuvering {
            world.enable_maneuvering();
            if r.propeller {
                world.enable_propeller();
            }
        }
        if r.added_inertia {
            world.enable_added_inertia();
        }
        if r.seakeeping {
            world.enable_seakeeping().map_err(|e| format!("Качка: {e}"))?;
        }
        if r.editable_drives && r.propeller {
            world.enable_installed_drives();
            if r.steam_plant { world.enable_steam(); }
        }
        if r.port_trial {
            world.enable_port_trial();
        }
        if r.bar_trial {
            world.bar_trial = Some(shipyard_core::simulation::BarTrial::new(
                &world.hull, &world.body, world.origin_world(), world.water_level,
            ));
        }
        if r.end_waves {
            use shipyard_core::simulation::{SlamLoads, SlamMonitor};
            world.slam_monitor = Some(SlamMonitor::at_end(&world.hull, false));
            world.stern_monitor = Some(SlamMonitor::at_end(&world.hull, true));
            if r.slam_loads && !world.hull.block_hull && world.hull.lofted_shell != Some(false) {
                world.slam_loads = Some(SlamLoads::at_end(&world.hull, false));
                world.stern_loads = Some(SlamLoads::at_end(&world.hull, true));
            }
        } else if r.storm_trial {
            world.slam_monitor = Some(shipyard_core::simulation::SlamMonitor::new(&world.hull));
            if r.slam_loads && !world.hull.block_hull && world.hull.lofted_shell != Some(false) {
                world.slam_loads = Some(shipyard_core::simulation::SlamLoads::new(&world.hull));
            }
        }
        if let Some(fj) = &r.flooding_json {
            let net: FloodingNetwork =
                serde_json::from_str(fj).map_err(|e| format!("JSON графа затопления: {e}"))?;
            net.validate().map_err(|e| format!("граф затопления: {e}"))?;
            world = world.with_flooding(net, ImpactMaterials::default());
        }
        if let Some(cj) = &r.cargo_json {
            let cargo: Vec<PointLoad> =
                serde_json::from_str(cj).map_err(|e| format!("JSON грузов: {e}"))?;
            world = world
                .with_structure(cargo)
                .map_err(|e| format!("прочность: {e}"))?;
        }
        // Старые ленты записаны со срывом группы целиком.
        world.plastic_skin = r.plastic_skin;
        world.coupled_skin = r.coupled_skin;
        world.skin_storage = r.skin_storage;
        world.water_lock = r.water_lock;
        if !r.progressive_rivets {
            if let Some(st) = &mut world.structure {
                for j in &mut st.joints { j.grips = None; }
            }
        }
        if r.breakup {
            world = world.with_breakup();
        }
        Ok(world)
    }

    /// Общая обёртка `queue_order`: задержка < 0 → по умолчанию; ошибка ядра →
    /// `last_error` + false (не паника). Индекс уже проверен на неотрицательность.
    fn queue_order_checked(&mut self, order: Order, delay_s: f64) -> bool {
        self.last_error.clear();
        let Some(w) = self.world.as_mut() else {
            self.last_error = "мир не загружен".to_string();
            return false;
        };
        let delay = if delay_s < 0.0 {
            order.default_delay_s()
        } else {
            delay_s
        };
        let res = w.queue_order(order, delay);
        match res {
            Ok(_) => {
                self.record_input(ReplayInput::Order { order, delay_s: delay });
                true
            }
            Err(e) => {
                self.last_error = format!("приказ: {e}");
                false
            }
        }
    }
}

impl ShipSim {
    /// Лофт корпуса в ArrayMesh (общий путь для целого корпуса и обломков).
    // MSRV 1.75: `slice::as_chunks` стабилен только с 1.88 — оставляем chunks_exact
    // (документированный allow, как neg_cmp в ПАКЕТЕ 006).
    #[allow(clippy::chunks_exact_to_as_chunks)]
    fn mesh_from_hull(hull: &Hull, samples: i64) -> Option<Gd<ArrayMesh>> {
        Self::array_mesh(shipyard_core::geometry::loft_skin(hull, samples.max(3) as usize).ok()?, Some(hull))
    }

    #[allow(clippy::chunks_exact_to_as_chunks)]
    fn array_mesh(m: shipyard_core::geometry::LoftMesh, hull: Option<&Hull>) -> Option<Gd<ArrayMesh>> {
        // Вершины в Godot-осях: (X, Z, −Y).
        let verts: Vec<Vector3> = m
            .vertices
            .iter()
            .map(|v| Vector3::new(v[0] as f32, v[2] as f32, -v[1] as f32))
            .collect();

        // Наружные нормали: лофт даёт CCW-обход при взгляде снаружи (правая СК),
        // нормаль (b−a)×(c−a) смотрит наружу. Копим площадно-взвешенные нормали.
        let mut norms = vec![Vector3::ZERO; verts.len()];
        for t in m.indices.chunks_exact(3) {
            let (ia, ib, ic) = (t[0] as usize, t[1] as usize, t[2] as usize);
            let n = (verts[ib] - verts[ia]).cross(verts[ic] - verts[ia]);
            norms[ia] += n;
            norms[ib] += n;
            norms[ic] += n;
        }

        let mut vertices = PackedVector3Array::new();
        let mut normals = PackedVector3Array::new();
        let mut indices = PackedInt32Array::new();
        for (i, v) in verts.iter().enumerate() {
            vertices.push(*v);
            let n = norms[i];
            normals.push(if n.length_squared() > 1e-20 { n.normalized() } else { Vector3::UP });
        }
        // Вторая пара координат сохраняет реальные границы пролётов и поясов.
        // Для вершин вырезов восстанавливаем доли исходного треугольника.
        let mut bands = godot::builtin::PackedVector2Array::new();
        if let Some(h) = hull.filter(|h| h.lofted_shell == Some(true)) {
            let stride = 1usize << h.lofted_refinements.unwrap_or(0).min(2);
            let n = h.frames[0].section.len();
            if n == 11 * stride {
                let original = h.frames.len() * n;
                for i in 0..verts.len() {
                    let edge = i % n;
                    bands.push(Vector2::new(
                        (1 + i / n) as f32,
                        edge.min(n - edge) as f32 / stride as f32,
                    ));
                }
                for (tri, src) in m.indices.chunks_exact(3).zip(&m.sources) {
                    if tri.iter().all(|i| (*i as usize) < original) {
                        continue;
                    }
                    let [a, b, c] = src.map(|i| i as usize);
                    let u = verts[b] - verts[a];
                    let v = verts[c] - verts[a];
                    let norm = u.cross(v);
                    let d = norm.length_squared();
                    if d < 1e-20 {
                        continue;
                    }
                    for &idx in tri {
                        let i = idx as usize;
                        if i < original {
                            continue;
                        }
                        let p = verts[i] - verts[a];
                        let x = p.cross(v).dot(norm) / d;
                        let y = u.cross(p).dot(norm) / d;
                        let uv = bands[a] * (1. - x - y) + bands[b] * x + bands[c] * y;
                        bands[i] = uv;
                    }
                }
            }
        }
        // Duplicate only aluminium faces so their alloy marker never bleeds into steel.
        let mut uv = godot::builtin::PackedVector2Array::new();
        let painted = hull.filter(|h| h.sheets.values().any(|v| v.0==2));
        if painted.is_some() {
            for _ in &verts { uv.push(Vector2::ZERO); }
        }
        for (face,t) in m.indices.chunks_exact(3).enumerate() {
            let aluminum = painted.is_some_and(|h| {
                let t=m.sources.get(face).map(|a|a.as_slice()).unwrap_or(t);
                let n = h.frames[0].section.len();
                let a = t[0] as usize;
                let key = a/n*11 + ((a%n) >> h.lofted_refinements.unwrap_or(0));
                a/n != t[2] as usize/n && h.sheets.get(&key).is_some_and(|s| s.0==2)
            });
            for id in [t[0],t[2],t[1]] {
                if aluminum {
                    indices.push(vertices.len() as i32);
                    vertices.push(verts[id as usize]);
                    let normal = normals[id as usize];
                    normals.push(normal);
                    if !bands.is_empty() {
                        let band = bands[id as usize];
                        bands.push(band);
                    }
                    uv.push(Vector2::RIGHT);
                } else {
                    indices.push(id as i32);
                }
            }
        }

        let mut arrays: Array<Variant> = Array::new();
        arrays.resize_default(ARRAY_MAX);
        if painted.is_some() {
            arrays.set(ARRAY_TEX_UV, &uv.to_variant());
        }
        if !bands.is_empty() {
            arrays.set(ARRAY_TEX_UV2, &bands.to_variant());
        }
        let v_verts = vertices.to_variant();
        let v_norms = normals.to_variant();
        let v_idx = indices.to_variant();
        arrays.set(ARRAY_VERTEX, &v_verts);
        arrays.set(ARRAY_NORMAL, &v_norms);
        arrays.set(ARRAY_INDEX, &v_idx);

        let mut mesh = ArrayMesh::new_gd();
        mesh.add_surface_from_arrays(godot::classes::mesh::PrimitiveType::TRIANGLES, &arrays);
        Some(mesh)
    }

    /// Трансформ узла из мира ядра. Узел ставится в НАЧАЛО корабельной СК
    /// (origin_world = киль/мидель), не в ЦТ: меш построен в корабельных осях.
    /// Поворот: R_godot = M·R_ship·Mᵀ, где M: (x,y,z) → (x,z,−y) (= Rx(−90°)).
    fn world_transform(w: &ShipWorld) -> Transform3D {
        let o = w.origin_world();
        let pos = Vector3::new(o.x as f32, o.z as f32, -o.y as f32);
        let r = w.body.orientation.to_rotation_matrix();
        let m = r.matrix();
        // R_godot = M·R·Mᵀ (M = Rx(−90°), det = +1, правая СК сохраняется).
        let g = [
            [m[(0, 0)], m[(0, 2)], -m[(0, 1)]],
            [m[(2, 0)], m[(2, 2)], -m[(2, 1)]],
            [-m[(1, 0)], -m[(1, 2)], m[(1, 1)]],
        ];
        let col = |j: usize| Vector3::new(g[0][j] as f32, g[1][j] as f32, g[2][j] as f32);
        Transform3D::new(Basis::from_cols(col(0), col(1), col(2)), pos)
    }
}
