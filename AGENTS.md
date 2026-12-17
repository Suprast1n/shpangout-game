# AGENTS.md — карта проекта для ИИ-агентов

> Файл читается агентом ПЕРЕД любой правкой. Цель: не сканировать репозиторий.
> Полный контекст продукта: `docs/CONTEXT.md` (база v1) + `docs/CONTEXT_SUPPLEMENTS.md` (v2–v11).

## Текущий статус (одной строкой)

**Фаза 0 закрыта**: Rust-ядро `shipyard-core` стоит (geometry / hydrostatics / structure / flooding / simulation / wave), **230 юнит-тестов** зелёные, differential harness **101/101** сходится с аналитикой. **Фаза 2 закрыта** (`v0.2-phase2`, коммит `f06b649`): gdext-мост `shipyard-gdext` + проект `shipyard-godot`, приёмка PASS на Windows/Godot 4.5 (осадка 1.000 м, GM 2.0, tick 7200, хеш `b17deaa8baf4ec81`, меш 264 вершины). **ПАКЕТ 002 — `WaveField` готов** (ядро): спектр PM/JONSWAP-lite → компоненты Герстнера, единый источник η для физики и шейдера, seed в реплее. **ПАКЕТ 003 — `ImpactField` готов** (ядро): энергия→радиус пробоя, детерминированный конус осколков, «время смерти» через очередь пробоев в `ShipWorld::tick_damage`; затопление топит судно (добавленный вес), лента попаданий в DTO; ADR-0007; регрессия хеша Фазы 2 защищена тестом. **ПАКЕТ 004 — связка балки с симуляцией, разлом, replay, «чёрный ящик» готов** (ядро): разлом при `σ > ultimate` → пробоина → затопление, replay покадрово, `BlackBox`; ADR-0008. **ПАКЕТ 005 — обломки (L1-динамика фрагментов) готов** (ядро): после разлома фрагменты живут как самостоятельные тела (своя плавучесть, затопление, осадка), сохранение массы/воды/импульса, replay через разлом; ADR-0009; контакты обломков (L2/Rapier) — v9. **ПАКЕТ 007 — приказы с задержкой готов** (ядро): `Order`/`queue_order`/`tick_orders`, двери/насосы исполняются через задержку (5/10 с), детерминизм и replay, события в «чёрном ящике»; ADR-0010. **ПАКЕТ 008 — пластырь готов** (ядро): `Order::PatchBreach`, `Opening.patch_factor`/`effective_area()`, приток × фактор (Торричелли), задержка 60 с, валидация kind/factor; ADR-0011. **ПАКЕТ 009 — Damage Control Console готов** (Фаза 4, код + контракт): мост `attach_flooding`/`queue_impact`/`make_breach`/`order_opening|pump|patch`/`flooding_report`, DTO `openings`/`pumps` в `FloodingSnapshot`, `FloodingNetwork::validate()`, консоль `scenes/damage_control.tscn` (основная сцена), граф `blueprints/barge_flooding.json`, приёмка `tests/acceptance_phase4.tscn` (scene-mode; запуск на машине >1 ГБ / CI), таймлайн защищён тестом ядра `phase4_dc_console_scenario_timeline`; ADR-0012; регрессии Фазы 2/003–008 защищены. **ПАКЕТ 010 — Фаза 5 в Godot готова** (код + контракт): мост `attach_structure`/`enable_breakup`/`structural_report`/`debris_report`/`debris_mesh`/`debris_transform`/`blackbox_report`/`causal_chain`/`gz_curve_report`/`replay_ticks|log|verify`, запись входов сессии (удары/тяга/приказы/груз/пробоина/море) и покадровые хеши, поправка свободных поверхностей в `hydro_report` (`gm_fluid_m`), панель прочности + окно «Почему это произошло?» с эпюрами M/V/GZ и рядами самописца, рендер обломков, демо разлома F10; приёмка `tests/acceptance_phase5.tscn` (×2 + diff, машина >1 ГБ / CI), сценарий защищён тестом ядра `phase5_breakup_scenario_simpson`; регрессии Фазы 2/003–009 защищены. **ПАКЕТ 011 — редактор v1 готов** (Фаза 3, код + контракт): `geometry::presets` — 5 корпусов (баржа/понтон/траулер/катер/шлюпка, симметрия `mirror_starboard_half`), `hydrostatics::design_float` — проектная проба (масса 0.35·ρ·V, KG = D/2, трапеции; единый источник CLI `json`/`presets` и панели жизнеспособности), мост `preset_names`/`preset_json`/`validate_blueprint`/`normalize_blueprint`/`design_hydro_report`/`design_waterline_report`/`mirror_section`/`edit_blueprint`, редактор `scenes/editor.tscn` (виды сечение/бок/полуширота на миллиметровке blueprint-lite, снапы, симметрия, undo/redo, панель жизнеспособности с debounce 100 мс, save/load бит-в-бит, «Проба 60 с», передача чертежа в симуляцию, F11); приёмка `tests/acceptance_phase3.tscn` (×2 + diff, машина >1 ГБ / CI); регрессии Фазы 2/003–010 защищены. **ПАКЕТ 001b — CI**: acceptance ×2 на ubuntu-latest (`.github/workflows/ci.yml` в корне git-репо, working-directory `repo/`). Доска пакетов — `tasks/BOARD.md`.

## Структура репозитория

```
AGENTS.md                     ← ты здесь
README.md
docs/
  CONTEXT.md                  база проекта (паспорт, столпы, физика, стек, MVP, roadmap)
  CONTEXT_SUPPLEMENTS.md      дополнения v2–v11 (реестр с приоритетами)
  physics_notes.md            формулы, конвенции, границы применимости, упрощения
  roadmap.md                  фазы 0–6 + v1.5/v2/v2.5/v3, критерии готовности
  godot_integration.md        план gdext-моста и сцены с серой баржей
  wave_uniforms.md            контракт юниформов WaveField → шейдер (v6 §9.7)
  decisions/ADR-*.md          принятые решения (менять только новым ADR)
tasks/                        task-пакеты для агента (готовые задания с приёмкой)
  BOARD.md                    доска статусов пакетов (001/001b/002/003/004/005)
tools/
  bootstrap_rust.sh           установка тулчейна (песочница/CI)
  check.sh                    fmt + clippy + test + harness одним запуском
  build_gdext.sh              сборка gdext-моста → shipyard-godot/bin/ (нужно >1 ГБ RAM)
  diff_acceptance.py          сравнение двух прогонов acceptance (детерминизм, CI)
.github/workflows/ci.yml      CI: ядро (тесты+harness) и acceptance Phase 2 ×2
shipyard-core/                Rust-workspace
  crates/shipyard-core/       физическое ядро (единственная «правда» о физике)
    src/geometry/             Point2D, полигоны, клиппинг полуплоскостью, Frame, Hull
    src/hydrostatics/         integrate.rs, mod.rs (WaterPlane/Hydrostatics), stability.rs
    src/structure/            section.rs (тонкая стенка), beam.rs (балка, трещины, разрыв)
    src/flooding/             mod.rs (граф), solver.rs (шаг, Торричелли, переборки, насосы), impact.rs (пробой, осколки, ПАКЕТ 003)
    src/simulation/           clock.rs, body.rs (6DOF), world.rs (судно+вода, wave_field), debris.rs (обломки), replay.rs, blackbox.rs
    src/wave/                 WaveField: спектр PM/JONSWAP-lite, Герстнер, юниформы (ПАКЕТ 002)
    src/materials.rs          дерево/сталь/алюминий
  crates/shipyard-cli/        консольный прототип (Фаза 0): barge|beam|flood|sim|json
  crates/shipyard-harness/    differential harness: ядро против аналитических эталонов (64)
  crates/shipyard-gdext/      gdext-мост ShipSim (вне workspace; сборка >1 ГБ RAM)
shipyard-godot/               проект Godot 4 (геймплей, редактор, UI, вода)
  scenes/damage_control.tscn  основная сцена: greybox + Damage Control Console (ПАКЕТ 009)
  scripts/damage_control.gd   консоль: DTO → строки отсеков/отверстий/насосов, приказы
  blueprints/barge_flooding.json  граф затопления баржи (3 отсека, дверь, клапан, 2 насоса)
  tests/acceptance_phase2.tscn  каноническая приёмка Фазы 2 (scene-mode, ADR-0006)
  tests/acceptance_phase4.tscn  приёмка Фазы 4: удар/пластырь/дверь/насос/клапан + детерминизм
  .godot/extension_list.cfg   закоммичен (git add -f) — загрузка GDExtension в headless
.github/workflows/ci.yml      CI (корень git-репо): ядро + приёмка Фаз 2/4 ×2 + diff
```

## Команды

```bash
# 0. Тулчейн (песочница сбрасывает /tmp — выполнять каждый раз после перезапуска)
bash tools/bootstrap_rust.sh && eval "$(bash tools/bootstrap_rust.sh --env)"

# 1. Тесты ядра (230 тестов, ~1 с)
cargo test -p shipyard-core                       # из shipyard-core/
cargo test -p shipyard-core --features parallel   # проверка детерминизма rayon

# 2. Differential harness (101 проверка против аналитики; код возврата 1 при провале)
cargo run -p shipyard-harness

# 3. Консольный прототип
cargo run -p shipyard-cli -- all                  # barge | beam | flood | sim | json <file>

# 4. Всё сразу (ПАКЕТ 006: полный гейт зелёный — fmt + clippy -D warnings + тесты + harness + CLI)
bash tools/check.sh            # полный гейт; --quick = только тесты + harness

# 5. Приёмка Фазы 2 в Godot (канон — scene-mode; нужен собранный .so в bin/)
bash tools/build_gdext.sh                          # сборка моста (>1 ГБ RAM)
godot --headless --path shipyard-godot --import    # скан расширений (ADR-0006)
godot --headless --path shipyard-godot res://tests/acceptance_phase2.tscn

# 6. Детерминизм acceptance: два прогона + сравнение (как в CI)
python3 tools/diff_acceptance.py run1.log run2.log
```

> **GDExtension в headless (ADR-0006)**: Godot грузит расширения только через
> `res://.godot/extension_list.cfg`, который создаёт редактор при скане проекта.
> Файл закоммичен (`git add -f`, одна строка `res://shipyard_gdext.gdextension`).
> В CI/новой копии: создать файл вручную **или** выполнить `godot --headless --path
> shipyard-godot --import`. Без него `ClassDB.instantiate("ShipSim")` вернёт null.
> Каноническая приёмка — scene-mode `res://tests/acceptance_phase2.tscn` (не `--script`).

Сборка: `-j1`, `debug = 0` в `[profile.dev]` — обязательно на машинах с 1 ГБ RAM
(nalgebra → simba → wide не компилируется в двух потоках под таким лимитом).

## Конвенции кода

1. **Единицы**: СИ. м, м², м³, кг, Н, Н·м, Па, рад. Водоизмещение — сила (Н), масса — кг.
2. **Оси** (ADR-0001): корабельная СК `X` в нос, `Y` на правый борт, `Z` вверх от основной
   плоскости. В сечении `Point2D.x = Y`, `Point2D.y = Z`. Крен `+` = правый борт вниз,
   дифферент `+` = нос вниз. Ориентация тела: `R = Rx(−heel)·Ry(trim)`.
3. **Балка** (ADR-0002): `u = плавучесть − вес` (вверх +), `V = ∫u`, `M = ∫V`,
   `M > 0` = провис/sagging, `M < 0` = перегиб/hogging. `σ_палуба = −M/Z_палуба`,
   `σ_киль = +M/Z_киль`, растяжение положительно.
4. **Детерминизм**: фиксированный шаг, никаких системных часов и `rand` без seed,
   фиксированный порядок обхода коллекций, параллельный `map` + упорядоченный `reduce`.
5. **Ошибки, не паники**: невалидный чертёж/отсутствие равновесия → `CoreError`
   с человекочитаемой причиной (её покажет UI). `panic!`/`unwrap` — только в тестах.
6. **Каждая формула — с тестом против эталона.** Новая физика без теста в harness не
   принимается. Эталон пишется независимо (аналитика/ручной расчёт), а не «как вышло».
7. Комментарии и сообщения об ошибках — по-русски. Имена типов/полей — по-английски.
8. `unsafe` запрещён (`#![deny(unsafe_code)]` в ядре).

## Что трогать НЕЛЬЗЯ без явного запроса человека

- Дизайн-столпы (раздел 2 `docs/CONTEXT.md`) и скоуп MVP (раздел 7).
- Решения, зафиксированные в `docs/decisions/ADR-*` — только через новый ADR.
- Знаковые конвенции (п. 2–3 выше) — на них завязаны тесты и эпюры.
- Приоритет работ: ничего из v2+ не реализуется до готовности вертикального среза MVP.
- Не добавлять зависимости в `shipyard-core` без ADR (сейчас: nalgebra, serde, rayon*).
- Не заводить `Bullet`, `Havok`, `PhysX` (v9: L2 = Rapier, L3 = godot-jolt).
- Не заменять аналитическое волновое поле «данными из меша» (v5: физика ≠ визуал).

## Как оформлять результат

- Маленькие модули + тесты в том же файле (`#[cfg(test)] mod tests`).
- Изменения физики → обновить `docs/physics_notes.md` и, при смене решения, добавить ADR.
- Коммит после зелёных `cargo test` + `cargo run -p shipyard-harness`.
- В ответе агенту-«Мозгу»: diff, а не целые файлы; список изменённых формул и допусков.
