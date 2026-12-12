# ПАКЕТ 011 — Фаза 3: редактор корпусов v1 + панель жизнеспособности — HANDOFF

**Статус: 🔨 КОД ГОТОВ, верифицирован в песочнице; Godot-приёмка — на dev-машине/CI.**
Локальный коммит `768c65f` (ветка `dev`, база `f52df0c` = ПАКЕТ 010).
Дерево коммита: `47cf9a265ec3862524316ceb342316a44f68cdc4`.
Diffstat: **25 файлов, +1817 / −20**.

---

## Что сделано

Следующий шаг по roadmap после ПАКЕТА 010: **Фаза 3 — редактор v1** (2D-виды на
миллиметровке, снапы/симметрия, undo/redo, 3–5 пресетов, панель жизнеспособности,
save/load JSON). Критерии Фазы 3: чертёж сохраняется/загружается бит-в-бит;
предупреждения совпадают с CLI; правка шпангоута пересчитывает панель < 50 мс
на 12 шпангоутах. Все три закрыты кодом и headless-приёмкой.

### Ядро (аддитивно, новой физики нет)

- **`hydrostatics::design_float(hull) -> Result<(FloatState, MassProperties)>`** —
  проектная проба: масса = 0.35·ρ·V_enclosed, KG = D/2, **трапеции** — ровно конвенция
  CLI `json`. Единый источник для CLI и панели жизнеспособности, поэтому предупреждения
  совпадают с CLI бит-в-бит. Эталон: баржа 20×6×3 → T = 1.05 м,
  GM = 0.525 + 360/126 − 1.5 = 1.882143 м (трапеции точны на коробке).
- **`geometry::presets`** — 5 пресетов: «Баржа» (20×6×3, 11 станций), «Понтон»
  (12×8×1.2, 7), «Рыболовный траулер» (24×7×3.5, 13, округлые обводы), «Катер»
  (10×3.2×1.6, 11, V-днище 15°, алюминий), «Шлюпка» (6×2.2×1, 9, двухоконечная, дерево).
  Все сечения симметричны и собираются **`mirror_starboard_half`** из правой половины.
  `preset_names()` / `preset(name) -> Option<Hull>` (неизвестное имя → None, не паника).
- **CLI**: `json` переведён на `design_float` (вывод не изменился); новая команда
  **`presets`** — проектная проба + предупреждения каждого пресета; smoke `check.sh`
  теперь включает `presets`.
- Тесты: design_float (аналитика баржи 1e-9, узкий корпус → красное `gm_negative`,
  невалидный чертёж → ошибка) + пресеты (валидность/симметрия/площадь > 0, объём
  коробки = L·B·D, проба каждого 0 < T < D и GM > 0, JSON round-trip, неизвестное имя).
  **200 юнит-тестов** (192 + 8), harness **83/83** без изменений.

### Мост `shipyard-gdext` (тонкий, статические помощники — мир не строят, replay не трогают)

| Метод | Назначение |
|---|---|
| `preset_names() -> PackedStringArray` | имена пресетов для меню |
| `preset_json(name) -> String` | канонический JSON пресета; неизвестное имя → "" + `last_error()` |
| `validate_blueprint(json) -> bool` | валидация ядра, ошибка на русском в `last_error()` |
| `normalize_blueprint(json) -> String` | `from_json → validate → to_json`: каноническая форма для save/load бит-в-бит |
| `design_hydro_report(json) -> String` | JSON `HydroSnapshot` проектной пробы (предупреждения как в CLI); ошибка → "{}" |
| `design_waterline_report(json) -> String` | `[{"station_m","half_breadth_m"}]` — клиппинг сечений проектной ВЛ ядром (`submerged_sections`); ошибка → "[]" |
| `mirror_section(half_json) -> String` | правая половина → замкнутый симметричный контур (`mirror_starboard_half`); ошибка → "[]" |
| `edit_blueprint(json, edit_json) -> String` | **правки применяет ядро**: `point` (со снапом от UI + зеркальная пара при `symmetry`), `frame_params` (станция/обшивка/шов + пересортировка), `add_frame` (дубль между i и i+1), `remove_frame` (≥2); возвращает канонический JSON; ошибка → "" + `last_error()` |

**Почему правки в Rust**: Godot `JSON.stringify` обрезает f64 до ~14 значащих цифр
(проверено: `1.9250000000000003 → 1.925`). Чтобы канонический JSON был бит-в-бит
точным, GDScript никогда не пересериализует координаты: отправляет команду правки
(снапнутые короткие десятичные точны в JSON) и получает канон от `Hull::to_json`
(с `float_roundtrip` из ПАКЕТА 010). Рабочая копия для рисования — разбор канона
(`JSON.parse` точен).

### Godot

- **`scenes/editor.tscn` + `scripts/editor.gd` + `scripts/blueprint_view.gd`**:
  виды «Сечение»/«Бок»/«Полуширота» на миллиметровке в скине blueprint-lite
  (фон `#F5F5F0`, сетка `#E0E0E0`/`#B0B0B0`, шпангоуты `#C41E3A` 1.5px, ВЛ синим
  пунктиром `#1E5AA8`); перетаскивание точек со снапом 0.1/0.25/0.5/1.0 м; симметрия
  (зеркальная пара; точка на ДП движется только вертикально); станция/обшивка/шов
  выбранного шпангоута; ±шпангоут; undo/redo — снимки канонического JSON (cap 100);
  панель жизнеспособности (водоизмещение/осадка/KG/KB/BM/GM с барами + цветные
  предупреждения, **debounce 100 мс**); save/load (FileDialog, каноническая форма);
  **«Проба 60 с»** — живой мир (`load_blueprint` + `advance_ticks(7200)`, Simpson +
  демпфирование greybox): осадка/GM/tick/хеш; **«В симуляцию»** — одноразовый
  `user://editor_handoff.json` (канон + проектная масса/KG) → greybox-сцена.
- **`scripts/damage_control.gd`**: **F11** открывает редактор; `_ready` подхватывает
  чертёж из редактора (без файла поведение прежнее — регрессии целы). Help дополнен.
- Запуск редактора: `godot --path shipyard-godot res://scenes/editor.tscn`.

### Приёмка / CI

- **`tests/acceptance_phase3.tscn` + `acceptance_phase3_scene.gd`** (scene-mode,
  ADR-0006), два полных прогона: пресеты (5, валидны, плавают) → аналитика баржи
  (T = 1.05, GM = 1.882143, 129.15 т, `gm_ok` green) → узкий корпус → `gm_negative`
  red → `normalize(preset) == preset` → правка со снапом 0.25 + симметрия → undo/redo
  бит-в-бит → 12 шпангоутов, панель < 50 мс → save/load бит-в-бит → проба 60 с
  (tick 7200, осадка 1.05 ± 1 см) → негативные проверки → детерминизм (5 чекпоинтов).
- **CI**: приёмка Фазы 3 ×2 + diff (как Фазы 2/4/5); `tools/diff_acceptance.py`
  KEEP += `P3:` (строка тайминга выведена как `timing:` — вне diff, джиттер не ломает
  сравнение). Проверено на синтетических логах: identical→0, различие→1.

---

## Приёмка — что проверено

| Критерий | Результат |
|---|---|
| Проектная проба = конвенция CLI (аналитика баржи 1e-9; узкий корпус → red) | ✅ 3 теста |
| Пресеты: 5, валидность/симметрия/площадь, V коробки = L·B·D, проба (0<T<D, GM>0), round-trip, None на неизвестное имя | ✅ 5 тестов |
| Регрессии Фазы 2 (`b17deaa8baf4ec81`) и 003–010 | ✅ хеши не изменились |
| Полный `bash tools/check.sh` | ✅ fmt + clippy `-D warnings` + build + **200 тестов** (single и parallel) + harness **83/83** + CLI (включая `presets`) |
| `cargo check` + clippy gdext `-D warnings` | ✅ 0 warnings |
| GDScript редактора/вида/приёмки/DCC парсится Godot 4.5 headless, `--import` проходит, `.uid` закоммичены | ✅ |
| diff_acceptance: P3-строки сравниваются, timing-джиттер игнорируется | ✅ синтетические логи |
| Godot-приёмка Фазы 3 ×2 + diff, интерактивный редактор | ⬜ **на машине >1 ГБ / CI** (`.so` в 1 ГБ контейнере OOM — как Фазы 2/4/5) |

### Ожидаемый вывод приёмки Фазы 3

```
P3: presets = 5, barge draft = 1.0500 m, GM = 1.882143 m, disp = 129.15 t
P3: narrow hull GM = -0.955 m -> gm_negative red
P3: edit snap+symmetry ok, undo/redo bit-exact
P3: panel 12 frames recomputed (< 50 ms)
timing: panel = … ms            (не сравнивается diff-ом)
P3: save/load bit-exact (… bytes)
P3: probe draft = 1.0500 m, GM = 1.8821 m, tick = 7200, hash = …
P3: negatives passed
determinism: 5 checkpoints identical
ACCEPTANCE PHASE 3: PASS
```

---

## Решения и заметки

- **Канонический конвейер**: `canonical` (строка от ядра) — единственный источник
  истины; `hull` (Dictionary) — её разбор для рисования, всегда синхронен. Undo/redo
  хранят канонические строки — возврат бит-в-бит для любых пресетов.
- **Проектная проба ≠ живой мир**: панель считает трапециями при массе 0.35·ρ·V и
  KG = D/2 (конвенция CLI); «Проба» и greybox живут на Simpson с игровым демпфированием.
  На коробке оба точны; на кривых обводах расхождение — свойство квадратур (как
  чувствительность Simpson в ПАКЕТЕ 010), не ошибка.
- **Симметрия правки**: зеркальная пара ищется по старым координатам (допуск 1e-6),
  точка на ДП (|x| < 1e-9) движется только вертикально — та же семантика, что у
  `mirror_starboard_half` (пресеты и `mirror_section` используют функцию ядра).
- **Передача в симуляцию**: одноразовый файл `user://editor_handoff.json`; greybox
  без файла ведёт себя ровно как прежде (приёмки Фаз 2/4/5 не затронуты). Граф
  затопления/груз остаются баржевыми (`barge_flooding.json`, ±8 м) — для сильно
  отличающегося корпуса `attach_*` может предупредить/отказать (не фатально).
- **Память undo**: cap 100 снимков канона (~2–10 КБ каждый) — приемлемо для MVP.

## Артефакты (в корне workspace)

- **`PACKAGE-003-004-005-006-007-008-009-010-011-combined.patch`** — **главный для
  GitHub**, 17620 строк, 9 коммитов от `135136c`. Проверен: свежий клон + `git am` →
  дерево `47cf9a265ec3862524316ceb342316a44f68cdc4` **идентично** коммиту `768c65f`.
- `PACKAGE-011-editor-v1.patch` — отдельный патч 011 (2229 строк, поверх `f52df0c`
  = дерево 010 `b65190d0…`). Проверен: клон + checkout 010 + am 011 → то же дерево.
- Прежние артефакты 003–010 остаются в корне workspace (заменены новым combined).

### Применение к GitHub (база `135136c`)

```bash
git clone https://github.com/Suprast1n/shpangout-game.git && cd shpangout-game
git checkout 135136c
git config user.name "..." && git config user.email "..."   # нужно для git am
git am /path/to/PACKAGE-003-004-005-006-007-008-009-010-011-combined.patch
# дерево == 47cf9a265ec3862524316ceb342316a44f68cdc4
```

### Приёмка на dev-машине (>1 ГБ RAM, Godot 4.5)

```bash
bash tools/bootstrap_rust.sh && eval "$(bash tools/bootstrap_rust.sh --env)"
bash tools/check.sh                                  # полный гейт ядра (200 тестов)
bash tools/build_gdext.sh                            # .so → shipyard-godot/bin/
godot --headless --path shipyard-godot --import
godot --headless --path shipyard-godot res://tests/acceptance_phase2.tscn   # регрессия
godot --headless --path shipyard-godot res://tests/acceptance_phase4.tscn   # регрессия
godot --headless --path shipyard-godot res://tests/acceptance_phase5.tscn   # регрессия
godot --headless --path shipyard-godot res://tests/acceptance_phase3.tscn   # новая
# детерминизм: два прогона каждой + python3 tools/diff_acceptance.py
godot --path shipyard-godot res://scenes/editor.tscn # редактор; F11 из greybox
```

---

## Следующий пакет (по roadmap)

- **Фаза 6 — вертикальный срез MVP (главный приоритет)**: сценарий «проход на баре
  при волнении 5 баллов → слемминг → трещина → пробоина → каскад через срыв переборки →
  борьба за живучесть → отчёт». Каскад переборки в ядре готов — вывести в игру через
  мост/консоль; слемминг — новая физика (формула + аналитический тест + ADR/physics_notes);
  полировка, демо, 60 FPS на N100/8 ГБ. Правило roadmap: ничего из v1.5+ до этого среза.
- Мелочи: `replay_load(json)` для воспроизведения сохранённых логов; энергетика
  (генератор ~90 с) — будущее; контакты обломков L2/Rapier — v9.

## Окружение (песочница сбрасывает /tmp)

```bash
export CARGO_HOME=/tmp/.cargo RUSTUP_HOME=/tmp/.rustup PATH=/tmp/.cargo/bin:$PATH CARGO_BUILD_JOBS=1
bash tools/bootstrap_rust.sh && eval "$(bash tools/bootstrap_rust.sh --env)"
rustup component add rustfmt clippy
cd repo && bash tools/check.sh
```

Тулчейн 1.100.1. Godot 4.5 headless — `/tmp/godot/Godot_v4.5-stable_linux.x86_64`
(при сбросе — заново с GitHub releases). При сбросе: свежий клон + `git am`
combined 003–011 + bootstrap; git identity задать до `git am`.
