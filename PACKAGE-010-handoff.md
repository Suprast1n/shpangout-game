# ПАКЕТ 010 — Фаза 5 в Godot: прочность, разлом, обломки, «чёрный ящик», replay — HANDOFF

**Статус: 🔨 КОД ГОТОВ, верифицирован в песочнице; Godot-приёмка — на dev-машине/CI.**
Локальный коммит `f52df0c` (ветка `dev`, база `633035f` = ПАКЕТ 009 из combined-патча 003–009).
Дерево коммита: `b65190d01754613c3fd2f98e2fb3747106941a63`.
Diffstat: **21 файл, +2237 / −167**.

---

## Что сделано

Следующий шаг из HANDOFF-009: прочность/разлом/обломки/replay/«чёрный ящик» выведены
из ядра в Godot + поправка свободных поверхностей в `hydro_report`.

### Ядро (аддитивно, без новой физики)

- **`ReplayInput` расширен** (`simulation/replay.rs`) ровно теми входами, которые меняют
  мир из моста: `ShiftCargo {weight_kg, dy_m}`, `MakeBreach {compartment, area_m2, z_m}`,
  `Sea(SeaSurface)`, `WaveSpectrum(Spectrum)`, `ClearWaveField`. Старые JSON-логи читаются
  как прежде (тест backward compat). `MakeBreach` проверяет индекс отсека — не паникует.
- **DTO-контракты** (`export.rs`): `GzCurveDto` + `gz_curve_snapshot` (кривая GZ по углам,
  значения — тот же `hydrostatics::gz`, что в harness; углы без равновесия обрывают кривую;
  максимум и закат по точкам), `BlackBoxReportDto` + `blackbox_report` (кадры + события +
  `causal_chain` одним JSON), `debris_dtos` (общий путь с `ship_state.debris`).
- **serde_json `float_roundtrip`** (workspace Cargo.toml): побитовый round-trip f64 в JSON.
  Без него быстрый парсер serde_json теряет 1 ulp на длинных десятичных — это ломало
  round-trip DTO и делало бы сохранённые replay-логи невоспроизводимыми. Feature уже
  существующей зависимости, не новая зависимость (ADR не требуется).
- **Сценарный тест `phase5_breakup_scenario_simpson`** (`simulation/world.rs`): сценарий
  приёмки в конвенциях моста (Simpson, граф как `barge_flooding.json`) — разлом на первом
  шаге только в слабой зоне (станции 9..=11), 4 обломка, вода через срезы за 5 с,
  детерминизм хеша. **Важно**: на Simpson момент от концевых грузов меньше, чем на
  трапециях (вес концов h/3 против h/2) — груз 0.5·m даёт лишь трещины (max_u 1.33 < 1.6),
  поэтому сценарий моста использует **0.7·m** (max_u ≈ 1.84 > 1.6 = ultimate/yield).

### Мост `shipyard-gdext` (тонкий, физики нет)

| Метод | Назначение |
|---|---|
| `attach_structure(cargo_json) -> bool` | план точечных грузов `[{"x": м, "force_n": Н}]` (контракт `PointLoad`) → `with_structure`; клон мира — ошибка не теряет состояние; битый JSON/неконечные силы → false + `last_error()` |
| `enable_breakup() -> bool` | `with_breakup`: разрыв сечения делит корпус на обломки (иначе — пробоина по линии разрыва) |
| `has_structure()` / `breakup_enabled()` / `is_broken()` / `debris_count()` | построение UI без парсинга |
| `structural_report() -> String` | JSON `BeamSnapshot` (x/V/M/σ/utilization/damage/explain); "{}" — нет прочности |
| `debris_report() -> String` | JSON `DebrisDto[]` (границы/масса/позиция/кватернион/осадка/вода/статус); "[]" — корпус цел |
| `debris_mesh(i, samples)` / `debris_transform(i)` | лофт под-корпуса фрагмента + трансформ в осях Godot; неверный индекс → null/identity |
| `blackbox_report()` / `causal_chain()` | JSON самописца / текст цепочки причин |
| `set_blackbox_stride(ticks)` | шаг записи самописца (1 — каждый тик, по умолчанию; 12 — 10 Гц в интерактивной сцене) |
| `gz_curve_report(max_deg, step_deg) -> String` | кривая GZ текущей массы (≤180°, шаг ≥0.5°); неверные аргументы → "{}" + `last_error()` |
| `replay_ticks()` / `replay_log()` / `replay_verify()` | запись сессии с `load_blueprint`: входы на текущем тике + `state_hash` после каждого шага; verify пересобирает мир из рецепта и покадрово сверяет хеши (`replay::replay`), живой мир не трогает |
| `hydro_report()` (правка) | свободные поверхности графа → `gm_fluid_m`/`free_surface_loss_gm_m`; сырой `gm_m` не меняется (регрессия Фазы 2 цела) |

Единый путь сборки мира `build_world(recipe)`: чертёж → равновесие (Simpson) → игровое
демпфирование → граф → балка → разлом. Используется и `load_blueprint`, и `replay_verify`.
Все шаги мира (интерактивные и headless) идут через `step_recorded` — запись всегда полная.
Тяга/руль записываются только при смене значений (greybox шлёт их каждый тик).

### Godot

- **`blueprints/barge_weak.json`** — баржа 20×6×3, 21 станция, середина (x −1..1) обшивка
  1 мм, шов 0.3 (как `weak_hull` в тестах ядра). **`barge_cargo.json`** — умеренный груз
  2×15 т на ±8 м (интерактивная сцена). **`barge_cargo_end.json`** — концевой 2×86.1 т
  (0.7·123000 кг, force_n = 844352.565 Н) — демо разлома.
- **`scripts/damage_control.gd`** — панель прочности (F7): использование %, критическая
  станция, трещины/разрывы, explain, статус разлома; кнопки «Эпюры M/V/GZ», «Почему это
  произошло?» (F8), «Replay» (F9). Окно отчёта: цепочка причин + ряды самописца
  (осадка/GM со своб. поверхностями/вода/прочность) + эпюры M(x), V(x), GZ(θ).
  **F10** — демо разлома: слабый корпус + концевой груз + `enable_breakup` → обломки
  рендерятся мешами фрагментов (`debris_mesh`/`debris_transform`), целый меш прячется.
  Самописец в сцене — stride 12 (10 Гц). GDScript не считает физику — только рисует DTO.
- **`scripts/plot.gd`** — график ломаной по DTO (сетка/оси/нулевая линия/подписи), общий
  для эпюр и рядов самописца.
- **`tests/acceptance_phase5.tscn` + `acceptance_phase5_scene.gd`** — headless-приёмка
  (scene-mode, ADR-0006), два полных прогона: часть A (разлом только в слабой зоне →
  2..4 обломка → границы без дыр → вода через срезы → самописец 601 кадр/события
  rupture/breakup → GZ 13 точек) + часть B (пробоина/дверь 5 с/насос 10 с/груз/волна →
  `gm_fluid = gm − ΔGM` в hydro_report → replay 7800 тиков, 6 входов, verify не трогает
  живой мир) + негативные проверки (битый JSON грузов, 1e309, debris_mesh 99/−1,
  GZ max_deg=0, structural/debris пусты без прочности/разлома) + детерминизм (3 чекпоинта).
- `.uid` новых скриптов сгенерированы Godot 4.5 `--import` и закоммичены;
  `.godot/extension_list.cfg` на месте (ADR-0006).

### CI / инструменты

- **`.github/workflows/ci.yml`**: приёмка Фазы 5 ×2 + diff (как Фазы 2/4).
- **`tools/diff_acceptance.py`**: значимые строки `C:` добавлены в KEEP; проверено на
  синтетических логах (same→0, diff→1).

---

## Приёмка — что проверено

| Критерий | Результат |
|---|---|
| Replay покрывает все входы моста (груз/пробоина/море/спектр/приказы/тяга); изменённый вход ловится покадрово; старые логи совместимы | ✅ 3 теста |
| GZ-DTO совпадает с `hydrostatics::gz` покадрово; максимум/закат; round-trip; пустой диапазон безопасен | ✅ тест |
| Самописец-отчёт: кадры/события/цепочка, JSON round-trip | ✅ тест |
| Обломки DTO = `ship_state.debris`; границы без дыр; round-trip | ✅ тест |
| Свободные поверхности в hydro_snapshot: `gm_fluid = gm − Σi/V`, сырой GM не меняется | ✅ тест |
| Сценарий разлома на Simpson (конвенции моста): слабая зона, 4 обломка, вода, детерминизм | ✅ `phase5_breakup_scenario_simpson` |
| Регрессии Фазы 2 (`b17deaa8baf4ec81`) и 003–009 | ✅ хеши не изменились |
| Полный `bash tools/check.sh` | ✅ fmt + clippy `-D warnings` + build + **192 теста** (single и parallel) + harness **83/83** + CLI |
| `cargo check` + clippy gdext | ✅ 0 warnings |
| GDScript консоли/графиков/приёмки парсится Godot 4.5 headless (`--check-only`), `--import` проходит, `.uid` созданы | ✅ (парсер проверен на заведомо битом скрипте — ловит) |
| Godot-приёмка Фазы 5 ×2 + diff, интерактивная сцена | ⬜ **на машине >1 ГБ / CI** (`.so` в 1 ГБ контейнере OOM — как Фазы 2/4; swap запрещён) |

### Семантика записи replay (важно для приёмки)

Вход, вызванный на тике K (после K шагов), записывается с tick=K и при воспроизведении
подаётся **ДО** шага K — та же семантика, что `replay::record`/приказы. Тяга/руль —
только смена значений. `attach_flooding/attach_structure/enable_breakup` входят в рецепт
и должны выполняться **до начала симуляции**: пересборка применяет их на тике 0; если
подключить их позже, сверка честно покажет расхождение на раннем тике.

---

## Артефакты (в корне workspace)

- **`PACKAGE-003-004-005-006-007-008-009-010-combined.patch`** — **главный для GitHub**,
  15390 строк, 8 коммитов от `135136c`. Проверен: свежий клон + `git am` → дерево
  `b65190d01754613c3fd2f98e2fb3747106941a63` **идентично** коммиту `f52df0c`.
- `PACKAGE-010-phase5-structure-ui.patch` — отдельный патч 010 (2966 строк, от `633035f`
  = дерево 009 `370612c5…`). Проверен: клон + am 003–009 + am 010 → то же дерево.

### Применение к GitHub (база `135136c`)

```bash
git clone https://github.com/Suprast1n/shpangout-game.git && cd shpangout-game
git checkout 135136c
git config user.name "..." && git config user.email "..."   # нужно для git am
git am /path/to/PACKAGE-003-004-005-006-007-008-009-010-combined.patch
# дерево == b65190d01754613c3fd2f98e2fb3747106941a63
```

Текущий HEAD GitHub — мешанина upload-снимков; каноническое дерево — `repo/` базы
`135136c` + combined-патч. После `git am` привести `main` к этому состоянию (force-push
или merge с приоритетом дерева `b65190d0`), корневые дубли/патчи убрать отдельным коммитом.

### Приёмка на dev-машине (>1 ГБ RAM, Godot 4.5)

```bash
bash tools/bootstrap_rust.sh && eval "$(bash tools/bootstrap_rust.sh --env)"
bash tools/check.sh                                  # полный гейт ядра
bash tools/build_gdext.sh                            # .so → shipyard-godot/bin/
godot --headless --path shipyard-godot --import
godot --headless --path shipyard-godot res://tests/acceptance_phase2.tscn   # регрессия
godot --headless --path shipyard-godot res://tests/acceptance_phase4.tscn   # регрессия
godot --headless --path shipyard-godot res://tests/acceptance_phase5.tscn   # новая
# детерминизм (как в CI): два прогона каждой + python3 tools/diff_acceptance.py
godot --path shipyard-godot                          # интерактивно: F10 разлом, F8 отчёт, F9 replay
```

Ожидаемый вывод приёмки Фазы 5: `A: fragments = 4, critical x = … м (|x| ≤ 1), ruptures = 3`,
`A: debris water5s > 0`, `A: blackbox frames = 601`, `B: gm_fluid = … (gm … - fs …)`,
`B: replay ok = true, ticks = 7800, inputs = 6`, `C: negatives passed`,
`determinism: 3 checkpoints identical`, `ACCEPTANCE PHASE 5: PASS`.

---

## Решения и заметки

- **Рецепт + входы, а не снапшот мира**: replay пересобирает мир тем же конструктором
  (`build_world`) и подаёт записанные входы — детерминизм ядра гарантирует совпадение.
  Снапшоты состояний не нужны; `replay_log()` (JSON `ReplayLog`) можно сохранить,
  загрузка лога из файла (`replay_load`) — будущий метод, контракт уже стабилен.
- **Самописец всегда включён** с момента загрузки; stride 1 по умолчанию (приёмка),
  12 в интерактивной сцене (10 Гц). Память: ~8 Б/тик хеши + ~120 Б/кадр — для MVP
  приемлемо (час сессии ≈ 8 МБ); сброс — новая загрузка чертежа.
- **0.7·m вместо 0.5·m в сценарии моста**: численное свойство квадратур (Simpson против
  трапеций на концевых грузах), не физика; защищено сценарным тестом и комментарием
  в physics_notes §16.
- **float_roundtrip**: 1 ulp парсера serde_json ломал round-trip DTO (поймано тестами);
  для replay-логов побитовая точность обязательна.
- **Обломки в UI**: узлы создаются один раз при `is_broken()` (повторного разлома нет),
  трансформы обновляются каждый физический кадр; материал — double-sided (срезы видны).

## Следующий пакет (по roadmap)

- **Фаза 3, редактор v1**: 2D-виды на миллиметровке (blueprint-lite), снапы/симметрия,
  undo/redo, 3–5 пресетов, панель жизнеспособности, save/load JSON (`Hull::to_json` готов).
- **Фаза 6, вертикальный срез**: «проход на баре при волнении 5 баллов → слемминг →
  трещина → пробоина → каскад через срыв переборки → борьба за живучесть → отчёт»;
  каскад переборки в игре (ядро готово), полировка, демо.
- Мелочи: `replay_load(json)` для воспроизведения сохранённых логов; энергетика
  (генератор ~90 с) — будущее; контакты обломков L2/Rapier — v9.

## Окружение (песочница сбрасывает /tmp)

```bash
export CARGO_HOME=/tmp/.cargo RUSTUP_HOME=/tmp/.rustup PATH=/tmp/.cargo/bin:$PATH CARGO_BUILD_JOBS=1
bash tools/bootstrap_rust.sh && eval "$(bash tools/bootstrap_rust.sh --env)"
rustup component add rustfmt clippy
cd repo && bash tools/check.sh        # полный гейт
```

Тулчейн 1.100.1 + rustfmt/clippy. Godot 4.5 headless скачан в `/tmp/godot/`
(при сбросе — заново с GitHub releases). При сбросе: свежий клон + `git am`
combined 003–010 + bootstrap; git identity задать до `git am`.
