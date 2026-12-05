//! `ShipSim` — узел Godot, оборачивающий `ShipWorld` из ядра.
//!
//! Принцип (AGENTS.md, v9): **L1 авторитетно, мост не считает физику**. Узел только
//! читает DTO ядра, строит меш из `geometry::loft` и передаёт `Controls` обратно.
//!
//! Конверсия осей (ADR-0001 → Godot): корабельная `(X в нос, Y на правый борт,
//! Z вверх)` → Godot `(x = X, y = Z, z = −Y)`. Это единственное место конверсии.

use godot::builtin::{
    Array, PackedFloat32Array, PackedFloat64Array, PackedInt32Array, PackedVector3Array, Variant,
};
use godot::classes::{ArrayMesh, Node3D};
use godot::prelude::*;
use shipyard_core::export;
use shipyard_core::hydrostatics::{FloatState, SeaSurface};
use shipyard_core::prelude::*;
use shipyard_core::simulation::Damping;
// Spectrum/SpectrumModel/WaveField приходят из shipyard_core::prelude::*.

// Индексы массивов Mesh (стабильные константы Godot; ArrayType в gdext — newtype
// с приватным ord, поэтому берём числовые значения напрямую).
const ARRAY_VERTEX: usize = 0;
const ARRAY_NORMAL: usize = 1;
const ARRAY_INDEX: usize = 12;
const ARRAY_MAX: usize = 13;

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
    last_error: String,
}

#[godot_api]
impl INode3D for ShipSim {
    fn init(base: Base<Node3D>) -> Self {
        Self {
            base,
            world: None,
            frame_clock: FixedClock::new(1.0 / 120.0),
            last_error: String::new(),
        }
    }

    fn physics_process(&mut self, delta: f64) {
        let n = self.frame_clock.advance(delta);
        if n == 0 {
            return;
        }
        let Some(w) = self.world.as_mut() else {
            return;
        };
        for _ in 0..n {
            w.step();
        }
        let tr = Self::world_transform(w);
        self.base_mut().set_transform(tr);
    }
}

#[godot_api]
impl ShipSim {
    /// Загрузка чертежа (JSON-строка) и постановка в равновесие.
    /// Возвращает false при ошибке; текст ошибки — в `last_error()`.
    #[func]
    fn load_blueprint(&mut self, json: GString, mass_kg: f64, kg: f64) -> bool {
        self.last_error.clear();
        let hull = match Hull::from_json(&json.to_string()) {
            Ok(h) => h,
            Err(e) => {
                self.last_error = format!("JSON чертежа: {e}");
                return false;
            }
        };
        if let Err(e) = hull.validate() {
            self.last_error = format!("Чертёж: {e}");
            return false;
        }
        let mp = MassProperties::new(mass_kg, kg);
        let mut world = match ShipWorld::at_equilibrium(
            hull,
            mp,
            RHO_SEAWATER,
            1.0 / 120.0,
            IntegrationRule::Simpson,
        ) {
            Ok(w) => w,
            Err(e) => {
                self.last_error = format!("Равновесие: {e}");
                return false;
            }
        };
        // Демпфирование greybox-сцены (игровая настройка, не физика ядра):
        // качка не должна колебаться вечно после возмущения.
        let mass = world.mass.mass;
        let awp = world.hull.length() * world.hull.breadth();
        world.damping.linear.z = Damping::heave_fraction(mass, RHO_SEAWATER, awp, 0.25);
        world.damping.linear.x = mass * 0.15;
        world.damping.linear.y = mass * 0.5;
        world.damping.angular = shipyard_core::hydrostatics::Vec3::new(
            mass * 25.0,
            mass * 25.0,
            mass * 10.0,
        );
        self.frame_clock = FixedClock::new(world.clock.dt);
        let tr = Self::world_transform(&world);
        self.world = Some(world);
        self.base_mut().set_transform(tr);
        true
    }

    /// Серый меш корпуса из лофта ядра. Конверсия осей + наружные нормали.
    #[func]
    fn build_mesh(&self, samples: i64) -> Option<Gd<ArrayMesh>> {
        let w = self.world.as_ref()?;
        let m = loft(&w.hull, samples.max(3) as usize).ok()?;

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
        // Godot: передняя грань — clockwise. Лофт CCW → меняем порядок (a, c, b).
        for t in m.indices.chunks_exact(3) {
            indices.push(t[0] as i32);
            indices.push(t[2] as i32);
            indices.push(t[1] as i32);
        }

        let mut arrays: Array<Variant> = Array::new();
        arrays.resize_default(ARRAY_MAX);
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
        let snap = export::hydro_snapshot(&w.hull, &w.mass, &st, 0.0, w.rho);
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

    /// Тяга (Н, вдоль ДП в нос) и руль (рад, + вправо).
    #[func]
    fn set_controls(&mut self, thrust_n: f64, rudder_rad: f64) {
        if let Some(w) = self.world.as_mut() {
            w.controls.thrust_n = thrust_n;
            w.controls.rudder_rad = rudder_rad;
        }
    }

    /// Простая волна MVP: η(x) = a·cos(2πx/λ + phase) — тот же источник, что физика.
    #[func]
    fn set_wave(&mut self, amplitude: f64, length: f64, phase: f64) {
        if let Some(w) = self.world.as_mut() {
            w.sea = SeaSurface::Sine { amplitude, length, phase };
        }
    }

    #[func]
    fn set_calm(&mut self) {
        if let Some(w) = self.world.as_mut() {
            w.sea = SeaSurface::Calm;
        }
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
        let Some(w) = self.world.as_mut() else {
            self.last_error = "мир не загружен".to_string();
            return false;
        };
        let m = match model.to_string().to_lowercase().as_str() {
            "jonswap" | "jonswap_lite" => SpectrumModel::JonswapLite,
            _ => SpectrumModel::PiersonMoskowitz,
        };
        let spec = Spectrum::new(m, wind_speed, fetch, seed as u64);
        w.set_wave_field(spec.generate());
        true
    }

    /// Вернуться к упрощённой поверхности sea (Calm/Sine), отключив волновое поле.
    #[func]
    fn clear_wave_field(&mut self) {
        if let Some(w) = self.world.as_mut() {
            w.clear_wave_field();
        }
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
        if let Some(w) = self.world.as_mut() {
            w.mass = w.mass.shift_cargo_transverse(weight_kg, dy_m);
        }
    }

    /// Прогнать ровно N тиков (детерминированно, для headless-приёмки).
    #[func]
    fn advance_ticks(&mut self, ticks: i64) -> i64 {
        let Some(w) = self.world.as_mut() else {
            return 0;
        };
        let n = ticks.max(0);
        for _ in 0..n {
            w.step();
        }
        n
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

    #[func]
    fn last_error(&self) -> GString {
        GString::from(self.last_error.as_str())
    }
}

impl ShipSim {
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
