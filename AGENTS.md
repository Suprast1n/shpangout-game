# AGENTS.md — карта проекта для ИИ-агентов

> Файл читается агентом ПЕРЕД любой правкой. Цель: не сканировать репозиторий.
> Полный контекст продукта: `docs/CONTEXT.md` (база v1) + `docs/CONTEXT_SUPPLEMENTS.md` (v2–v11).

## Текущий статус

Ядро Rust, мост Godot, редактор и разбор аварий работают. Фаза 6 в работе: стапель, прогулка, портовые и штормовые пробы, сравнение версий корпуса.
Актуальные статусы: [доска пакетов](tasks/BOARD.md) и [дорожная карта](docs/roadmap.md). Точные счётчики проверок берите из вывода команд ниже.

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
  BOARD.md                    доска статусов пакетов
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
  crates/shipyard-harness/    differential harness: ядро против аналитических эталонов
  crates/shipyard-gdext/      gdext-мост ShipSim (вне workspace; сборка >1 ГБ RAM)
shipyard-godot/               проект Godot 4 (геймплей, редактор, UI, вода)
  scenes/damage_control.tscn  основная сцена: greybox + Damage Control Console (ПАКЕТ 009)
  scripts/damage_control.gd   консоль: DTO → строки отсеков/отверстий/насосов, приказы
  blueprints/barge_flooding.json  граф затопления баржи (3 отсека, дверь, клапан, 2 насоса)
  tests/acceptance_phase2.tscn  каноническая приёмка Фазы 2 (scene-mode, ADR-0006)
  tests/acceptance_phase4.tscn  приёмка Фазы 4: удар/пластырь/дверь/насос/клапан + детерминизм
.github/workflows/ci.yml      CI (корень git-репо): ядро + приёмка Фаз 2/4 ×2 + diff
```

## Команды

```bash
# 0. Тулчейн (песочница сбрасывает /tmp — выполнять каждый раз после перезапуска)
bash tools/bootstrap_rust.sh && eval "$(bash tools/bootstrap_rust.sh --env)"

# 1. Тесты ядра
cargo test --manifest-path shipyard-core/Cargo.toml -p shipyard-core
cargo test --manifest-path shipyard-core/Cargo.toml -p shipyard-core --features parallel

# 2. Differential harness (118 проверок против аналитики; код возврата 1 при провале)
cargo run --manifest-path shipyard-core/Cargo.toml -p shipyard-harness

# 3. Консольный прототип
cargo run --manifest-path shipyard-core/Cargo.toml -p shipyard-cli -- all

# 4. Всё сразу (fmt + clippy -D warnings + тесты + harness + CLI)
bash tools/check.sh            # --quick пропускает clippy и CLI

# 5. Приёмка Фазы 2 в Godot (канон — scene-mode; нужен собранный .so в bin/)
bash tools/build_gdext.sh                          # сборка моста (>1 ГБ RAM)
mkdir -p shipyard-godot/.godot
printf '%s\n' 'res://shipyard_gdext.gdextension' > shipyard-godot/.godot/extension_list.cfg
godot --headless --path shipyard-godot --import
godot --headless --path shipyard-godot res://tests/acceptance_phase2.tscn

# 6. Детерминизм acceptance: два прогона + сравнение (как в CI)
python3 tools/diff_acceptance.py run1.log run2.log
```

> **GDExtension в headless (ADR-0006)**: Godot грузит расширения только через
> `res://.godot/extension_list.cfg`, который создаёт редактор при скане проекта.
> Файл генерируется локально и в CI; в Git его не добавляем.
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
