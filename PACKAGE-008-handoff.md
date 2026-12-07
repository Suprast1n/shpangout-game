# ПАКЕТ 008 — Пластырь: заделка пробоин с задержкой (L1) — HANDOFF

**Статус: ✅ ЗАКРЫТ.** Коммит `e79ad35` (ветка `main`, база `32a62cb` = ПАКЕТ 007).
Дерево коммита: `690a26d5fee8b09935c3c622ee61b7b26ff43b6e`.
Diffstat: **13 файлов, +709 / −19**.

---

## Что сделано

Третий тип приказа борьбы за живучесть — **пластырь** (collision mat): заделка пробоины,
уменьшающая её эффективную площадь, с задержкой ~60 с (CONTEXT §4.8). Приток воды через
пробоину становится управляемым, а не только наблюдаемым.

### Новый API

- **`Order::PatchBreach { index: usize, factor: f64 }`** (`simulation/orders.rs`):
  - `factor` ∈ [0, 1] — доля остающейся площади (0 = полностью заделано, 1 = без пластыря);
  - `default_delay_s()` → **60 с**;
  - `apply()` ставит `Opening.patch_factor` (идемпотентно: присваивание, не накопление),
    сообщение «Пластырь: «имя» (площадь ×0.30)» / «Пластырь снят» при factor=1.0;
  - `hash_code()` = `0x03 ^ index<<8 ^ factor.to_bits()`.
  - `Order` потерял `Eq` (f64), сохранил `Copy`/`PartialEq`/serde.
- **`Opening.patch_factor: f64`** (`flooding/mod.rs`), по умолчанию **1.0**,
  `#[serde(default = "default_patch_factor")]` (совместимость со старым JSON).
  `Opening::new` сигнатуру не меняет; билдер `with_patch_factor`;
  `effective_area() = area * patch_factor`.

### Физика

- `opening_flow` (`flooding/solver.rs`) использует `effective_area()` в Торричелли
  `Q = Cd·A_eff·√(2gΔh)` ⇒ **`Q_patched / Q_open = factor`** при том же напоре.
- `breach_inflow` и DTO `breach_inflow_m3s` наследуют снижение автоматически.
- `factor = 0` полностью прекращает приток; `factor = 1` снимает пластырь.

### Валидация и детерминизм

- `queue_order`: индекс в диапазоне, **`kind == Breach`** (пластырь только на пробоину),
  `factor ∈ [0,1]` через `(0.0..=1.0).contains` (NaN отвергается) → `CoreError::Invalid`.
- `state_hash`: `patch_factor` мешается в гейт-блок приказов **только когда ≠ 1.0**
  (с индексом) ⇒ сценарии без пластырей (Фаза 2, 003–007) байт-идентичны.
- Replay/blackbox/DTO работают через механизм приказов 007 (новых типов DTO нет).

---

## Приёмка — все критерии выполнены

| Критерий | Результат |
|---|---|
| Исполнение через `ceil(delay/dt)`; задержка по умолчанию 60 с | ✅ |
| Приток снижается пропорционально `Q_patched/Q_open == factor` | ✅ harness 1.550→0.465 м³/с (×0.3) |
| `factor=0` прекращает приток; `factor=1` снимает пластырь | ✅ |
| Невалидный индекс / не-пробоина / factor вне [0,1] (NaN) → `CoreError` | ✅ не паника |
| Детерминизм: два прогона → идентичный `state_hash` покадрово | ✅ 1200 тиков, 0 расхождений |
| Replay — 0 расхождений; изменённый фактор ловится | ✅ 1200/0 + негативный тест |
| Идемпотентность: повторный фактор не компаундится | ✅ set, не multiply |
| Регрессии Фазы 2 (`b17deaa8baf4ec81`), 003–007 не изменились | ✅ patch_factor=1.0 по умолчанию |
| `cargo test` single + parallel + harness + полный `check.sh` | ✅ всё зелёное |

---

## Гейт — полный `bash tools/check.sh` зелёный целиком

- `cargo fmt --check` — OK
- `cargo clippy --workspace --all-targets -D warnings` — **0 warnings**
- `cargo build` — OK
- `cargo test -j1` — **175 passed** (163 + 12 пластыря)
- `cargo test --features parallel` — **175 passed**
- differential harness — **83/83** (73 + 10 «пластырь»)
- CLI smoke — OK
- `cargo check` gdext — OK

Золотой хеш Фазы 2 `b17deaa8baf4ec81` не изменился (тест-регрессия защищена).

---

## Документация

- **ADR-0011** `docs/decisions/ADR-0011-collision-mat-patch.md` (новый).
- `docs/physics_notes.md` **§14** «Пластырь: заделка пробоин»; карта тестов → §15, счётчик 83.
- `tasks/BOARD.md` — строка 008 + раздел «что проверено».
- `AGENTS.md` / `README.md` / `docs/roadmap.md` — счётчики 175/83, статус Фазы 4.
- Спека `tasks/PACKAGE-008-collision-mat-patch.md` — все 9 чекбоксов `[x]`.
- **ADR-0010**: уточнение `OpeningKind::Counterflood` → `Valve` (фактический kind графа;
  контрзатопление покрывается `SetOpening` на клапане `Valve`).

---

## Артефакты (в корне workspace)

- **`PACKAGE-003-004-005-006-007-008-combined.patch`** — **главный для GitHub**,
  9842 строки, 6 коммитов от `135136c`. Проверен: `git am` → дерево
  `690a26d5…` **идентично** коммиту `e79ad35`.
- `PACKAGE-008-collision-mat.patch` — отдельный патч 008 (998 строк, от `32a62cb`).
- Прежние: `PACKAGE-003-…-007-combined.patch` (до 007), `PACKAGE-007-*`, `PACKAGE-006-*`.

### Применение к GitHub (база `135136c`)

```bash
git clone https://github.com/Suprast1n/shpangout-game.git && cd shpangout-game
git checkout 135136c
git config user.name "..." && git config user.email "..."   # нужно для git am
git am /path/to/PACKAGE-003-004-005-006-007-008-combined.patch
# дерево == 690a26d5fee8b09935c3c622ee61b7b26ff43b6e
```

---

## Решения и заметки

- **Множитель, а не уменьшение площади.** `patch_factor` — отдельное поле (set, не
  `area *= factor`), поэтому идемпотентно и обратимо (factor=1 снимает пластырь).
  Исходная площадь пробоины сохраняется.
- **Хеш-гейт только ≠1.0.** Чтобы не менять хеши 003–007, `patch_factor` мешается лишь
  когда отличается от 1.0. Без пластырей блок не добавляет ничего.
- **`Order` без `Eq`.** f64-фактор несовместим с `Eq`; `Eq` нигде не требовался
  (assert_eq использует `PartialEq`). `Copy` сохранён.
- **kind==Breach обязателен.** Пластырь на дверь/клапан не ставится (CoreError).
  Переборки (`BulkheadRupture`) не пластырятся в L1.
- **clippy:** проверка фактора `(0.0..=1.0).contains(&factor)` — эквивалент
  `factor>=0 && factor<=1` включая отвержение NaN (contains использует те же сравнения).

## Следующий пакет (Фаза 4, по BOARD/roadmap)

- **Интеграция в Damage Control Console** (Godot-сторона, UI): схема отсеков, уровни,
  дебиты, насосы, пластырь, прогноз времени до критического состояния.
- Контрзатопление как отдельный сценарий (покрывается `SetOpening` на клапане `Valve`).
- Энергетика (генератор ~90 с) — будущее. Заделка переборок — будущее.

## Окружение (песочница сбрасывает /tmp)

```bash
export CARGO_HOME=/tmp/.cargo RUSTUP_HOME=/tmp/.rustup PATH=/tmp/.cargo/bin:$PATH CARGO_BUILD_JOBS=1
bash tools/bootstrap_rust.sh && eval "$(bash tools/bootstrap_rust.sh --env)"
cd repo && bash tools/check.sh        # полный гейт
```
Тулчейн 1.100.1 + rustfmt/clippy. При сбросе: свежий клон + `git am` combined +
bootstrap; git identity задать до `git am`.
