# ПАКЕТ 009 — Damage Control Console: gdext-контракт + UI (Фаза 4) — HANDOFF

**Статус: 🔨 КОД ГОТОВ, верифицирован в песочнице; Godot-приёмка — на dev-машине/CI.**
Локальный коммит `a7a6dab` (ветка `dev`, база `3f057b4` = ПАКЕТ 008 из combined-патча).
Дерево коммита: `370612c551c67e9f206c6151bcc1e8abb0ecd669`.
Diffstat: **32 файла, +2017 / −94**.

---

## Что сделано

Следующий шаг из HANDOFF-008: борьба за живучесть выведена из ядра в Godot.
Мост `ShipSim` получил API затопления/ударов/приказов, в проекте появилась
**Damage Control Console** — основная сцена `scenes/damage_control.tscn`.

### Ядро (аддитивно, без новой физики)

- **`FloodingNetwork::validate() -> Result<()>`** (`flooding/mod.rs`): индексы
  отсеков в отверстиях/переборках/насосах, положительные конечные размеры/площади/
  Cd/производительность, `patch_factor ∈ [0,1]`, порты не сами с собой →
  `CoreError::Invalid` с человекочитаемым текстом (не паника).
- **`OpeningKind::as_str()`**: breach/door/hatch/valve/vent/bulkhead_rupture.
- **DTO-контракт консоли** (`export.rs`): `FloodingSnapshot.openings: Vec<OpeningDto>`
  и `.pumps: Vec<PumpDto>` (`#[serde(default)]` — старый JSON совместим).
  `OpeningDto`: index/name/kind/open/area_m2/patch_factor/effective_area_m2/z_m/
  порты a,b плоским кодом (**−1 = море**, иначе индекс отсека). `PumpDto`:
  index/name/from/to/capacity_m3s/power_w/on. Индексы стабильны — по ним адресуются приказы.
- **Сценарный тест `phase4_dc_console_scenario_timeline`** (`simulation/world.rs`):
  таймлайн приёмки защищён на уровне ядра (пробоина 0.06 м² → переток через дверь →
  дверь 5 с замораживает корму → насос 10 с снижает дебит на ~0.08 м³/с → клапан
  контрзатопления 90 с снова наполняет корму).

### Мост `shipyard-gdext` (тонкий, физики нет)

| Метод | Назначение |
|---|---|
| `attach_flooding(net_json) -> bool` | JSON-граф → `validate()` → `with_flooding` (материалы по умолчанию, уровень моря = осадка); битый JSON не теряет мир |
| `has_flooding()` / `compartment_count()` / `opening_count()` / `pump_count()` | построение строк UI без парсинга |
| `queue_impact(mass, speed, pos, normal, shape) -> bool` | **оси Godot** → корабельные в мосту (ADR-0001); скорость = −normal·speed; shape rock/ice/shell/fragment; момент = текущее время |
| `last_impact_report() -> String` | JSON `ImpactOutcome` (пробои, «время смерти», потеря GM) |
| `make_breach(comp, area, z) -> int` | обёртка `FloodingNetwork::breach` (сценарии/отладка), индекс или −1 |
| `order_opening/order_pump/order_patch(index, value, delay_s)` | **`delay_s < 0` → задержка по умолчанию (5/10/60 с)**; ошибки ядра → false + `last_error()` |
| `flooding_report() -> String` | JSON `FloodingSnapshot` (тот же контракт, что `flooding` в `state_report()`) |

Зависимость: `serde_json = "1"`. Clippy: документированный
`#[allow(clippy::chunks_exact_to_as_chunks)]` на `build_mesh` (новый линт clippy 1.100;
`as_chunks` требует Rust 1.88, MSRV проекта 1.75 — прецедент allow как в ПАКЕТЕ 006).

### Godot

- **`blueprints/barge_flooding.json`** — граф баржи 20×6×3: 3 отсека по L/3 (как эталон
  003), переборки ПБ-1/ПБ-2 (1.5 м), дверь средний→корма (открыта, 0.4 м², z 0.1),
  клапан контрзатопления море→корма (закрыт, 0.05 м², z 0.2), насосы носовой/средний
  (0.08 м³/с, 6 кВт), энергобюджет 50 кВт.
- **`scenes/damage_control.tscn` + `scripts/damage_control.gd`** — основная сцена
  (`project.godot`): greybox + консоль справа: сводка (hull_status/вода/приток/ΔGM/
  насосы/энергия), отсеки (бар заполнения, уровень, м³, дебит, прогноз `time_to_full_s`,
  напор ПБ), отверстия (дверь/люк 5 с; клапан 90 с; пробоина — пластырь ×0.3/снять 60 с),
  насосы (10 с), очередь приказов с отсчётом, журнал (события + приказы). Debounce 100 мс.
  **F4** — консоль, **F5** — удар (эталон 003: снаряд 20 кг·300 м/с в борт среднего),
  **F6** — учебная пробоина. W/S/A/D/F1/F2/F3 — как в greybox. GDScript не считает физику.
- **`tests/acceptance_phase4.tscn` + `acceptance_phase4_scene.gd`** — headless-приёмка
  (scene-mode, ADR-0006), два полных прогона: часть A (удар → r=0.235415 → 3 отсека →
  пластырь ×0.3 на все пробоины → приток ×0.3, осадка >1 на t=180) + часть B
  (пробоина → дверь 5 с замораживает корму → насос 10 с → клапан 90 с) + негативные
  проверки (пластырь на дверь, индекс 999/−1, factor 1.5, вырожденная нормаль, битый
  JSON — состояние не меняется) + детерминизм (7 чекпоинтов хешей, tick 21600).
- `.godot/extension_list.cfg` **восстановлен** (утерян в upload-коммитах; ADR-0006,
  `git add -f`), `.uid`-файлы закоммичены (Godot 4.4+).

### CI / инструменты

- **`.github/workflows/ci.yml`** (корень git-репо, working-directory `repo/`) —
  восстановлен (в дереве базы его не было): ядро (fmt+clippy+тесты+parallel+harness),
  сборка gdext на ubuntu-latest, `--import`, приёмка Фазы 2 ×2 + diff, **приёмка
  Фазы 4 ×2 + diff**, артефакты логов.
- **`tools/diff_acceptance.py`** обобщён: сравнение всех значимых строк обеих приёмок
  по порядку (draft/hash/tick/GM/mesh/A:/B:/determinism/вердикт), шум Godot фильтруется,
  оба лога обязаны содержать PASS. Протестирован на синтетических логах (same→0, diff→1).
- Корневой `.gitignore`: добавлены префиксы `repo/` для Godot-кэша/bin/import.

---

## Приёмка — что проверено

| Критерий | Результат |
|---|---|
| `validate()` отвергает битые графы (индексы/размеры/фактор/порты) — CoreError, не паника | ✅ 6 тестов |
| DTO openings/pumps: индексы/kind/open/пластырь/effective_area/порты; старый JSON совместим; round-trip | ✅ 2 теста |
| Таймлайн дверь 5 с / насос 10 с / клапан 90 с защищён тестом ядра | ✅ `phase4_dc_console_scenario_timeline` |
| Регрессии Фазы 2 (`b17deaa8baf4ec81`) и 003–008 | ✅ хеши не изменились (DTO/validate вне state_hash) |
| Полный `bash tools/check.sh` | ✅ fmt + clippy `-D warnings` + build + **184 теста** (single и parallel) + harness **83/83** + CLI |
| `cargo check` + clippy gdext | ✅ 0 warnings |
| GDScript консоли/приёмки парсится Godot 4.5 headless (`--check-only`), проект импортируется | ✅ (парсер проверен на заведомо битом скрипте — ловит) |
| Godot-приёмка Фазы 4 ×2 + diff, интерактивная сцена | ⬜ **на машине >1 ГБ / CI** (`.so` в 1 ГБ контейнере OOM — как Фазе 2; swap запрещён) |

### Тиковая семантика приказов (важно для приёмки)

Приказ, отданный на тике K с задержкой d, исполняется в шаге, **НАЧИНАЮЩЕМСЯ** на тике
`K + ceil(d/dt)` (`tick_orders` вызывается до инкремента тика), и **тот же шаг** сразу
пропускает воду через открывшееся отверстие (`tick_damage`). Поэтому «исполнен»
проверяется на тике `K + ceil(d/dt) + 1`; приёмка и тест ядра это учитывают
(дверь: приказ t=30 → закрыта на тике 4201; клапан: приказ t=80 → открыт на 20401).

---

## Артефакты (в корне workspace)

- **`PACKAGE-003-004-005-006-007-008-009-combined.patch`** — **главный для GitHub**,
  12423 строки, 7 коммитов от `135136c`. Проверен: свежий клон + `git am` → дерево
  `370612c551c67e9f206c6151bcc1e8abb0ecd669` **идентично** коммиту `a7a6dab`.
- `PACKAGE-009-damage-control-console.patch` — отдельный патч 009 (2580 строк, от `3f057b4`).

### Применение к GitHub (база `135136c`)

```bash
git clone https://github.com/Suprast1n/shpangout-game.git && cd shpangout-game
git checkout 135136c
git config user.name "..." && git config user.email "..."   # нужно для git am
git am /path/to/PACKAGE-003-004-005-006-007-008-009-combined.patch
# дерево == 370612c551c67e9f206c6151bcc1e8abb0ecd669
```

Замечание: текущий HEAD GitHub (`8f9336f` «Add files via upload») — мешанина из
upload-снимков и патчей; каноническое дерево — `repo/` базы `135136c` + combined-патч.
Рекомендуется после `git am` привести `main` к этому состоянию (force-push или merge
с приоритетом дерева `370612c5`), а корневые дубли/патчи убрать отдельным коммитом.

### Приёмка на dev-машине (>1 ГБ RAM, Godot 4.5)

```bash
bash tools/bootstrap_rust.sh && eval "$(bash tools/bootstrap_rust.sh --env)"
bash tools/check.sh                                  # полный гейт ядра
bash tools/build_gdext.sh                            # .so → shipyard-godot/bin/
godot --headless --path shipyard-godot --import
godot --headless --path shipyard-godot res://tests/acceptance_phase2.tscn   # регрессия
godot --headless --path shipyard-godot res://tests/acceptance_phase4.tscn   # новая
# детерминизм (как в CI): два прогона каждой + python3 tools/diff_acceptance.py
godot --path shipyard-godot                          # интерактивно: F5 удар, F4 консоль
```

Ожидаемый вывод приёмки Фазы 4: `A: primary radius = 0.235415 m, breached = 3`,
`A: patch inflow … (ratio ≈0.3)`, `B: door closed at t=35, aft water frozen …`,
`B: pump net flow …`, `B: counterflood aft …`, `determinism: 7 checkpoints identical`,
`ACCEPTANCE PHASE 4: PASS`.

---

## Решения и заметки

- **DTO, а не новые методы на каждый чих**: консоль читает один JSON-контракт
  (`flooding_report`/`state_report`); приказы — три тонких метода с `delay_s < 0` →
  default. Контрзатопление — `order_opening` на клапане с явными 90 с (ADR-0010/0012).
- **Плоские порты (−1 = море)**: GDScript не парсит вложенные serde-enum объекты
  (`{"Compartment": 1}`) без лишнего кода — контракт упрощён для UI.
- **Оси**: `queue_impact` принимает оси Godot и конвертирует в корабельные в мосту —
  единственное место конверсии (ADR-0001). В приёмке: `pos=(0,0.5,−3)`, `normal=(0,0,−1)`
  → корабельные `(0,3,0.5)`, нормаль правого борта.
- **`make_breach`** добавлен для контролируемых сценариев (часть B приёмки, F6):
  конус осколков всегда пробивает соседей, поэтому «чистый» тест двери требует
  одиночной пробоины, а не удара.
- **Основная сцена** переключена на `damage_control.tscn`; greybox остаётся для
  приёмки Фазы 2 (она запускается явным путём сцены).
- **CI восстановлен**: `.github/workflows/ci.yml` и обобщённый `diff_acceptance.py`;
  `extension_list.cfg` снова закоммичен (без него headless не грузит GDExtension).

## Следующий пакет (по BOARD/roadmap)

- **Фаза 5, UI**: прочность/разлом/обломки/replay/«чёрный ящик» через мост
  (`with_structure`/`with_breakup`/`structural`/`debris` DTO уже есть; нужны
  `attach_structure`, `enable_breakup`, `blackbox_report`, `replay_*` + панель
  «Почему это произошло?» и графики эпюр M/V/GZ).
- Поправка свободных поверхностей в GM внутри `hydro_report` (сейчас ΔGM показан
  отдельно в консоли).
- Каскад через срыв переборки в игре (сценарий Фазы 6: «проход на баре»).
- Энергетика (генератор ~90 с) — будущее.

## Окружение (песочница сбрасывает /tmp)

```bash
export CARGO_HOME=/tmp/.cargo RUSTUP_HOME=/tmp/.rustup PATH=/tmp/.cargo/bin:$PATH CARGO_BUILD_JOBS=1
bash tools/bootstrap_rust.sh && eval "$(bash tools/bootstrap_rust.sh --env)"
rustup component add rustfmt clippy
cd repo && bash tools/check.sh        # полный гейт
```

Тулчейн 1.100.1 + rustfmt/clippy. Godot 4.5 headless скачан в `/tmp/godot/`
(при сбросе — заново с GitHub releases). При сбросе: свежий клон + `git am`
combined + bootstrap; git identity задать до `git am`.
