# godot_integration.md — план моста gdext и сцена с серой баржей

Цель Фазы 2: серая баржа из лофта плавает на воде, вся физика — в Rust-ядре, Godot только
рисует и принимает ввод. Принцип v9: **L1 авторитетно, L3 косметика не пишет обратно в ядро**.

## 1. Версии и сборка

| Компонент | Значение |
|---|---|
| Godot | 4.5 stable (Forward+) |
| gdext (crate `godot`) | `0.5`, фича `api-4-5` |
| Крейт моста | `shipyard-core/crates/shipyard-gdext`, `crate-type = ["cdylib"]` |
| Точность | по умолчанию f32 в движке; ядро f64. Пересечение — через `double-precision` только если собираем Godot с `precision=double` (не нужно для MVP) |

Команды:

```bash
# из shipyard-core/
cargo build -p shipyard-gdext --release
# → target/release/libshipyard_gdext.so  (Windows: shipyard_gdext.dll, macOS: .dylib)
cp target/release/libshipyard_gdext.* ../shipyard-godot/bin/
godot --path ../shipyard-godot -e
```

`shipyard-gdext` **исключён из workspace по умолчанию** (`exclude` в корневом `Cargo.toml`),
чтобы `cargo test` ядра не тянул кодоген Godot и собирался на машинах с 1 ГБ RAM.
Собирается отдельно: `cargo build --manifest-path crates/shipyard-gdext/Cargo.toml --release`.

## 2. Архитектура моста (тонкий слой, ноль физики в GDScript)

```
Godot (GDScript)                     Rust (gdext)                     shipyard-core
─────────────────                    ─────────────                    ─────────────
ShipBridge.gd      ── tick(dt) ──▶   ShipSim::physics_step()   ──▶    ShipWorld::step()
  ├─ MeshInstance3D  ◀── vertices/indices ── loft()             ──▶   geometry::loft
  ├─ HUD (Control)   ◀── JSON hydro_snapshot ───────────────────  ──▶   export::hydro_snapshot
  ├─ вода (шейдер)   ◀── η, нормали на станциях ────────────────  ──▶   SeaSurface / WaveField
  └─ ввод (тяга/руль) ── set_controls() ─▶ Controls
```

Правила:
1. Godot **не считает физику**. Никакой плавучести, никаких сил в GDScript.
2. Обмен — через `export`-DTO (JSON или массивы f64), единицы в DTO «человеческие».
3. Один вызов `physics_step()` = один фиксированный тик ядра. Godot `_physics_process`
   накапливает время и вызывает ядро нужное число раз (`FixedClock` живёт в ядре).
4. Меш строится один раз при загрузке чертежа (`loft`), дальше только трансформ тела.

## 3. Rust-сторона: `shipyard-gdext/src/ship_body.rs`

```rust
use godot::prelude::*;
use godot::classes::{Node3D, ArrayMesh, SurfaceTool};
use shipyard_core::prelude::*;
use shipyard_core::export;

#[derive(GodotClass)]
#[class(base = Node3D)]
pub struct ShipSim {
    base: Base<Node3D>,
    world: Option<ShipWorld>,
}

#[godot_api]
impl INode3D for ShipSim {
    fn init(base: Base<Node3D>) -> Self { Self { base, world: None } }

    fn physics_process(&mut self, delta: f64) {
        // ВАЖНО: кадры нарезаются ОТДЕЛЬНЫМ FixedClock (frame_clock в ShipSim).
        // FixedClock::advance() инкрементирует свой tick, и ShipWorld::step() тоже
        // инкрементирует world.clock.tick — вызов advance() на world.clock удвоил
        // бы тики. Тики мира считает только step().
        let n = self.frame_clock.advance(delta);
        if n == 0 { return; }
        let Some(w) = self.world.as_mut() else { return };
        for _ in 0..n { w.step(); }
        let tr = Self::world_transform(w);   // узел в origin_world (киль/мидель), не в ЦТ
        self.base_mut().set_transform(tr);
    }
}

#[godot_api]
impl ShipSim {
    /// Загрузка чертежа из JSON (строка из Godot или путь до файла).
    #[func]
    fn load_blueprint(&mut self, json: GString, mass_kg: f64, kg: f64) -> bool {
        let Ok(hull) = Hull::from_json(&json.to_string()) else { return false };
        if hull.validate().is_err() { return false; }
        let mp = MassProperties::new(mass_kg, kg);
        let Ok(world) = ShipWorld::at_equilibrium(hull, mp, RHO_SEAWATER, 1.0/120.0, IntegrationRule::Simpson)
        else { return false };
        self.world = Some(world);
        true
    }

    /// Серый меш корпуса из лофта ядра.
    #[func]
    fn build_mesh(&self, samples: i64) -> Option<Gd<ArrayMesh>> {
        let w = self.world.as_ref()?;
        let m = shipyard_core::geometry::loft(&w.hull, samples as usize).ok()?;
        let mut st = SurfaceTool::new_gd();
        st.begin(Mesh::PRIMITIVE_TRIANGLES);
        for v in &m.vertices { st.add_vertex(Vector3::new(v[0] as f32, v[2] as f32, -v[1] as f32)); }
        for i in &m.indices { st.add_index(i); }
        st.generate_normals();
        Some(st.commit())
    }

    /// JSON для HUD: осадка/крен/GM/предупреждения.
    #[func]
    fn hydro_report(&self) -> GString {
        let Some(w) = self.world.as_ref() else { return "{}".into() };
        let st = solve_float(&w.hull, &w.mass, w.rho, w.rule).unwrap_or(/* fallback */);
        GString::from(export::to_json(&export::hydro_snapshot(&w.hull, &w.mass, &st, 0.0, w.rho)))
    }

    #[func]
    fn set_controls(&mut self, thrust_n: f64, rudder_rad: f64) {
        if let Some(w) = self.world.as_mut() {
            w.controls.thrust_n = thrust_n;
            w.controls.rudder_rad = rudder_rad;
        }
    }
}
```

> Конверсия осей: корабельная `(X вперёд, Y вправо, Z вверх)` → Godot `(x = X, y = Z, z = −Y)`
> (Godot: −Z вперёд, +Y вверх). Это единственное место, где axes конвертируются.

## 4. Godot-сторона: сцена `scenes/greybox_barge.tscn`

```
Node3D (Main)
├─ DirectionalLight3D            — солнце, тени включены
├─ WorldEnvironment              — procedural sky, SSAO, volumetric fog (v6)
├─ Camera3D                      — орбитальная вокруг судна
├─ Ocean (MeshInstance3D)        — clipmap-плоскость + Gerstner-шейдер (v5/v6)
├─ Ship (ShipSim, GDExtension)   — скрипт-мост
│   └─ Hull (MeshInstance3D)     — меш из build_mesh(), серый StandardMaterial3D
└─ HUD (CanvasLayer)
    ├─ Panel: draft / heel / trim / GM + предупреждения (цвета v7: #2E7D32/#F9A825/#EF6C00/#C62828)
    └─ Label: state_hash и tick (для проверки детерминизма)
```

`scripts/ship_bridge.gd`:

```gdscript
extends Node3D
@onready var ship: Node3D = $Ship
@onready var hull: MeshInstance3D = $Ship/Hull
@onready var hud: RichTextLabel = $HUD/Report

func _ready() -> void:
    var json: String = FileAccess.get_file_as_string("res://blueprints/barge.json")
    assert(ship.load_blueprint(json, 123000.0, 1.5))
    hull.mesh = ship.build_mesh(24)

func _process(_d: float) -> void:
    hud.text = ship.hydro_report()      # JSON → парсим в панели (debounce 100 мс)
```

## 5. Вода MVP

- Сетка: плоскость 512×512 м с клиппингом по LOD (полноценная clipmap 6 колец — v6/v9.7).
- Вершины смещаются суммой 1–4 Герстнеров; **тот же массив компонентов** приходит из ядра
  (`WaveField`, пакет `tasks/PACKAGE-002`), поэтому визуал и физика не расходятся по построению.
- Физика ядра MVP берёт только уровень: `SeaSurface::Sine { amplitude, length, phase }`
  как локальное смещение ватерлинии по станциям → честный hogging/sagging.
- Приёмочные тесты (v6, 9.7): золотые значения Gerstner-eval в Rust и GDScript совпадают;
  буй-зонд сидит на рисуемом гребне; ватерлиния баржи совпадает с осадкой из консоли.

## 6. Порядок работ (неделя Фазы 2)

| День | Результат |
|---|---|
| 1 | `shipyard-gdext` собирается, Godot грузит расширение, `ShipSim` печатает tick в лог |
| 2 | `build_mesh()` → серая баржа видна в сцене, камера орбитальная |
| 3 | `physics_step()` → баржа держит аналитическую осадку, HUD показывает draft/GM |
| 4 | Плоскость воды + Gerstner-шейдер из компонентов ядра; ватерлиния совпадает с осадкой |
| 5 | Тяга/руль, крен от смещения груза, детерминизм (`state_hash` одинаков между запусками) |

## 7. Риски и как их снимаем

| Риск | Митигация |
|---|---|
| Кодоген gdext не влезает в 1 ГБ RAM CI | подтверждено: фронтенд godot-core ~750 МБ + любой кодоген (LLVM/Cranelift) → OOM. В CI — только `cargo check` моста (фронтенд, rmeta) и `shipyard-core`; полная сборка `.so` — на dev-машине 8 ГБ+ (`tools/build_gdext.sh`) |
| f32 в Godot vs f64 в ядре | ядро авторитетно; в движок передаём позицию/кватернион, округление только для рендера |
| Разъезд визуала и физики воды | единый источник: массив компонентов Герстнера из ядра (v5) |
| Соблазн считать физику в GDScript | запрещено `AGENTS.md`; мост не имеет права менять состояние, только читать DTO и передавать `Controls` |

## 8. Статус реализации (Фаза 2 закрыта, `v0.2-phase2`)

Мост `shipyard-gdext` и Godot-проект `shipyard-godot` написаны, собраны и **приняты**:
- `cargo check` моста — зелёный (точный API gdext 0.5.6);
- математика конверсии осей проверена независимо (крен + → правый борт вниз,
  дифферент + → нос вниз, `R_godot = M·R·Mᵀ`, det = +1);
- **приёмка PASS** на Windows/Godot 4.5: осадка 1.000 м, GM 2.0, tick 7200,
  хеш `b17deaa8baf4ec81`, меш 264 вершины, доля наружных нормалей 1.000.

**Каноническая приёмка** — scene-mode (ADR-0006): `bash tools/build_gdext.sh`, затем
`godot --headless --path shipyard-godot --import` (или создать `.godot/extension_list.cfg`)
и `godot --headless --path shipyard-godot res://tests/acceptance_phase2.tscn`.
Ранние headless-сбои были из-за отсутствующего `extension_list.cfg`, а не `--script`-режима.
CI (`.github/workflows/ci.yml`) гоняет сцену дважды и сверяет `tools/diff_acceptance.py`.

### Реализованный API ShipSim (gdext)

| Метод | Назначение |
|---|---|
| `load_blueprint(json, mass_kg, kg) -> bool` | чертёж + равновесие; ошибка в `last_error()` |
| `build_mesh(samples) -> ArrayMesh` | лофт ядра, конверсия осей, наружные нормали |
| `hydro_report() -> String` | JSON `hydro_snapshot` (динамическое состояние) |
| `state_report() -> String` | JSON `ship_state` (tick/time/hash) |
| `set_controls(thrust_n, rudder_rad)` | тяга/руль → `Controls` |
| `set_wave(a, λ, φ)` / `set_calm()` | упрощённая `SeaSurface::Sine`/`Calm` |
| `wave_params() -> [a, λ, φ]` | параметры упрощённой волны для шейдера |
| `set_wave_spectrum(model, U, F, seed) -> bool` | `WaveField` из спектра PM/JONSWAP-lite (ПАКЕТ 002) |
| `clear_wave_field()` | вернуться к упрощённой `sea` |
| `wave_count() -> int` | число компонент Герстнера |
| `wave_uniforms_a() / wave_uniforms_b() -> PackedFloat32Array` | юниформы `(dir,A,Q)` / `(k,ω,φ)` (v6 §9.7) |
| `wave_uniforms_json() -> String` | JSON-контракт юниформов (отладка/реплей) |
| `shift_cargo(w, dy)` | сдвиг груза → крен (физика в ядре) |
| `advance_ticks(n)` / `advance_seconds(s)` | детерминированный прогон для headless-приёмки |
| `draft()` / `tick()` / `state_hash()` / `last_error()` | доступ к состоянию |

### Ключевые решения, найденные при реализации

1. **Двойной тик**: `FixedClock::advance()` и `ShipWorld::step()` оба инкрементируют
   tick. Мост нарезает кадры отдельным `frame_clock`, тики мира считает только `step()`.
2. **Узел в origin_world, не в ЦТ**: меш построен в корабельных осях (киль/мидель),
   поэтому трансформ узла = `origin_world = body.position − R·cg`, а не `body.position`.
3. **Winding**: лофт даёт CCW-обход при взгляде снаружи; Godot front-face — clockwise,
   поэтому индексы переворачиваются `(a, c, b)`. Нормали считаются из исходного обхода
   (наружу) и нормализуются; материал greybox — `cull_disabled` для надёжности.
4. **SurfaceTool недоступен** в минимальном codegen gdext (`default-features=false`):
   меш строится через `ArrayMesh::add_surface_from_arrays` с вручную посчитанными
   нормалями. Это также экономит память при сборке.
5. **Сборка в 1 ГБ**: полная сборка godot-core невозможна (OOM на кодогенерации);
   `cargo check` проходит. `.so` собирается на dev-машине (`tools/build_gdext.sh`).

## 9. Фаза 4: Damage Control Console (ПАКЕТ 009, ADR-0012)

Основная сцена — `scenes/damage_control.tscn` (greybox + консоль справа).
Граф затопления — данные: `blueprints/barge_flooding.json` (3 отсека по L/3,
переборки 1.5 м, дверь средний→корма открыта, клапан контрзатопления закрыт,
2 насоса 0.08 м³/с). Подключение: `ship.attach_flooding(json)` после
`load_blueprint` (уровень моря = текущая осадка).

Консоль (`scripts/damage_control.gd`) не считает физику: читает
`flooding_report()`/`state_report()` (debounce 100 мс) и рисует DTO — сводка
(hull_status/вода/приток/ΔGM/энергия), отсеки (бар заполнения, уровень, дебит,
прогноз `time_to_full_s`, напор ПБ), отверстия (кнопки приказов), насосы,
очередь приказов с отсчётом (`pending_orders`), журнал (события + `order_log`).

Приказы и задержки (CONTEXT §4.8): дверь/люк — 5 с (`delay_s = -1` → default),
насос — 10 с, пластырь ×0.3 — 60 с, контрзатопление (клапан) — явные 90 с.
**Тиковая семантика**: приказ, отданный на тике K с задержкой d, исполняется
в шаге, НАЧИНАЮЩЕМСЯ на тике `K + ceil(d/dt)` (`tick_orders` до инкремента тика),
и тот же шаг сразу пропускает воду через открывшееся отверстие (`tick_damage`).
Приёмка это учитывает: «исполнен» проверяется на тике `K + ceil(d/dt) + 1`.

Горячие клавиши: F4 — консоль, F5 — удар (эталон 003: снаряд 20 кг·300 м/с
в борт среднего, оси Godot `pos=(0,0.5,−3)`, `normal=(0,0,−1)`), F6 — учебная
пробоина 0.06 м² в днище среднего. W/S/A/D/F1/F2/F3 — как в greybox.

Приёмка Фазы 4 (scene-mode, ADR-0006): `tests/acceptance_phase4.tscn` —
часть A (удар → радиус 0.235415 → 3 отсека → пластырь на все пробоины →
приток ×0.3) + часть B (пробоина → дверь 5 с замораживает корму → насос 10 с
снижает дебит → клапан 90 с контрзатапливает) + негативные проверки +
детерминизм (два прогона, 7 чекпоинтов, tick 21600). Таймлайн защищён также
тестом ядра `phase4_dc_console_scenario_timeline`. Запуск (машина >1 ГБ):

```bash
bash tools/build_gdext.sh
godot --headless --path shipyard-godot --import
godot --headless --path shipyard-godot res://tests/acceptance_phase4.tscn
```

## 10. Фаза 3: редактор корпусов (ПАКЕТ 011)

Отдельная сцена `res://scenes/editor.tscn` (запуск: `godot --path shipyard-godot
res://scenes/editor.tscn`, из greybox — F11). GDScript не считает физику:
редактирует JSON чертежа, рисует его и читает DTO ядра через `ShipSim`.

- **Виды** (`scripts/blueprint_view.gd`): «Сечение» (корпусной план), «Бок»
  (профиль), «Полуширота» — на миллиметровке в скине blueprint-lite: фон `#F5F5F0`,
  сетка `#E0E0E0`/`#B0B0B0`, шпангоуты `#C41E3A` 1.5px, ватерлиния синим пунктиром.
- **Правки**: перетаскивание точек сечения со снапом 0.1/0.25/0.5/1.0 м; симметрия —
  зеркальная пара точки (семантика `mirror_starboard_half`); станция/обшивка/шов
  выбранного шпангоута; добавление/удаление шпангоута; undo/redo — снимки
  канонического JSON (cap 100). Правки применяет `edit_blueprint` в Rust (GDScript
  не пересериализует f64 — `JSON.stringify` обрезает точность до ~14 цифр).
- **Панель жизнеспособности**: водоизмещение/осадка/KG/KB/BM/GM с барами и список
  предупреждений из `design_hydro_report` (`HydroSnapshot`, конвенция CLI: масса
  0.35·ρ·V, KG = D/2, трапеции — `hydrostatics::design_float`); debounce 100 мс.
- **Save/load**: `normalize_blueprint` (канонический `Hull::to_json`) — файлы
  сохраняются и загружаются бит-в-бит; `validate_blueprint` — ошибки ядра на русском.
- **«Проба 60 с»**: `load_blueprint` + `advance_ticks(7200)` на проектную массу/KG —
  осадка/GM/хеш живого мира (Simpson + демпфирование greybox).
- **«В симуляцию»**: канонический JSON + проектная масса/KG пишутся в
  `user://editor_handoff.json` (одноразово), сцена переключается на
  `scenes/damage_control.tscn`, которая подхватывает чертёж при старте.
- Приёмка: `res://tests/acceptance_phase3.tscn` (headless, ×2 + diff в CI).
