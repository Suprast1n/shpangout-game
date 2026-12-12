# ПАКЕТ 001: gdext-мост и серая баржа на воде (Фаза 2)

**Прочитать**: `AGENTS.md`, `docs/CONTEXT.md` (разделы 4.2–4.3, 6, 7), `docs/godot_integration.md`,
`docs/physics_notes.md` (разделы 1, 8), `shipyard-core/crates/shipyard-core/src/export.rs`,
`shipyard-core/crates/shipyard-core/src/simulation/world.rs`,
`shipyard-core/crates/shipyard-core/src/geometry/loft.rs`.
**Больше ничего не читать.**

## Задача

Поднять крейт `shipyard-core/crates/shipyard-gdext` (каркас уже в репо) до рабочего состояния
и собрать в Godot сцену `shipyard-godot/scenes/greybox_barge.tscn`: серая баржа из лофта ядра
плавает на спокойной воде, HUD показывает осадку/крен/GM из `export::hydro_snapshot`.

Конкретно:
1. `ShipSim::load_blueprint(json, mass_kg, kg) -> bool` — загрузка чертежа и постановка
   в равновесие через `ShipWorld::at_equilibrium`.
2. `ShipSim::build_mesh(samples) -> ArrayMesh` — меш из `geometry::loft`, конверсия осей
   `(X, Z, −Y)`, нормали генерируются.
3. `ShipSim::physics_process` — `FixedClock` из ядра решает, сколько тиков сделать;
   трансформ тела обновляется из `ShipStateDto`.
4. `ShipSim::hydro_report() -> GString` — JSON-снимок для HUD.
5. `ShipSim::set_controls(thrust_n, rudder_rad)`.
6. В Godot: сцена, орбитальная камера, плоскость воды с Gerstner-шейдером
   (`shipyard-godot/shaders/ocean.gdshader`), HUD-панель.

## Приёмка

- [ ] `cargo build --manifest-path shipyard-core/crates/shipyard-gdext/Cargo.toml --release`
      проходит; артефакт лежит в `shipyard-godot/bin/`, `.gdextension` его подхватывает.
- [ ] Сцена открывается и запускается без ошибок в логе Godot.
- [ ] Баржа держит осадку `1.000 м` (масса 123 т, ρ = 1025, L·B = 120 м²) с ошибкой < 1 см
      в течение 60 с модельного времени.
- [ ] `state_hash` из HUD одинаков при двух запусках одной сцены (детерминизм).
- [ ] Ватерлиния шейдера на борту баржи совпадает с осадкой из HUD (визуально, ±2 см).
- [ ] `cargo test -p shipyard-core` и `cargo run -p shipyard-harness` остались зелёными
      (ядро не менялось!).
- [ ] Если ядро всё же пришлось менять — в ответе перечислить формулы и добавить тест в harness.

## Ограничения

- Физику в GDScript **не писать** (AGENTS.md: «Что трогать нельзя»).
- Другие модули ядра не трогать; менять `export.rs` можно только добавлением полей.
- В ответе — diff, а не целые файлы.
- Коммит после зелёных тестов. **СТОП после коммита.**

## Подсказки

- Крейт намеренно вне workspace (`exclude` в `shipyard-core/Cargo.toml`): кодоген Godot
  не влезает в 1 ГБ RAM CI. Не добавлять его в `members`.
- Фича `api-4-5` в `godot = "0.5"` должна совпадать с версией установленного Godot.
- Кватернион в DTO — в порядке `(x, y, z, w)`, как в `Godot.Quaternion`.
