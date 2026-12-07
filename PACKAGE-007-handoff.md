# ПАКЕТ 007 — Борьба за живучесть: приказы с задержкой (L1) — HANDOFF

**Статус: ✅ ЗАКРЫТ.** Коммит `32a62cb` (ветка `main`, база `d0ab97a` = ПАКЕТ 006).
Дерево коммита: `c29a3e89cbd91938fe862de6947f08b73b072f91`.
Diffstat: **15 файлов, +895 / −14**.

---

## Что сделано

Core-механизм отложенных приказов борьбы за живучесть (Фаза 4, ядро). Игрок/ИИ
отдаёт приказ, который исполняется **в модельном времени через задержку**, а не
мгновенно. Детерминирован, воспроизводится через replay, виден в DTO и «чёрном ящике».

### Новый API (`simulation/orders.rs`, реэкспорт в prelude)

- `Order` (enum, `Eq` + `Serialize`/`Deserialize`):
  - `SetOpening { index: usize, open: bool }` — двери/клапаны/люки/контрзатопление;
  - `SetPump { index: usize, on: bool }` — насосы.
  - `default_delay_s()` → **5 с** для двери, **10 с** для насоса (CONTEXT §4.8).
  - `apply(&self, &mut FloodingNetwork) -> Option<String>` — меняет `open`/`on`,
    возвращает человекочитаемое сообщение («Закрыто: «Дверь в нос»» и т.п.).
  - `hash_code() -> u64` — компактное детерминированное представление для хеша.
- `ScheduledOrder { time_s: f64, order: Order }` (`Copy`).
- `OrderRecord { time_s: f64, order: Order, message: String }`.

### `ShipWorld`

- Поля `pending_orders: Vec<ScheduledOrder>`, `order_log: Vec<OrderRecord>`.
- `queue_order(order, delay_s) -> Result<f64>` — валидация и постановка:
  - корпус разломлен (`debris.is_some()`) → `CoreError::Invalid`;
  - нет графа затопления → `CoreError::Invalid`;
  - `delay_s < 0` или NaN (`!(delay_s >= 0.0)`) → `CoreError::Invalid`;
  - индекс вне диапазона графа → `CoreError::Invalid`;
  - иначе `Ok(clock.time() + delay_s)`, push + сортировка по `time_s` (`total_cmp`).
- `tick_orders()` — исполняет приказы со сроком `≤ t` (допуск `1e-12`), меняет
  `open`/`on`, пишет `OrderRecord`. Вызывается в `step()` **до** `tick_damage`,
  поэтому закрытая дверь/включённый насос влияют на затопление того же тика.
- Задержка `ceil(delay/dt)` тиков: 5 с при dt=1/120 → ровно тик 600.

### Интеграция

- **`state_hash`** — отдельный блок приказов, включаемый **только** при непустых
  `pending_orders`/`order_log`: мешает len + `time_s.to_bits()` + `hash_code()`
  обоих списков, а также `open` всех отверстий и `on` всех насосов. Flooding-блок
  **не изменён** ⇒ сценарии без приказов (Фаза 2, 003–006) дают байт-идентичные хеши.
- **`replay`** — `ReplayInput::Order { order, delay_s }` → `queue_order` на заданном
  тике; покадровая хеш-сверка. Изменённый приказ ловится (негативный тест).
- **`export`** — `ShipStateDto.pending_orders`/`order_log` с
  `#[serde(default, skip_serializing_if = "Vec::is_empty")]`. Типы
  `ScheduledOrder`/`OrderRecord` переиспользуются как DTO (прецедент —
  `breakup_segments: Vec<HullSegment>`); отдельный `OrderDto` не потребовался.
- **`blackbox`** — `seen_orders` (`#[serde(skip)]`) + события `kind="order"`
  («Приказ исполнен: …») в ленте причин рядом с ударами/разломами.

---

## Приёмка — все критерии выполнены

| Критерий | Результат |
|---|---|
| Исполнение ровно через задержку `ceil(delay/dt)` | ✅ тик 600 для 5 с @ dt=1/120 |
| Закрытая дверь останавливает поток; насос откачивает | ✅ harness: переток 2.805→2.805 м³ после закрытия |
| Задержки по умолчанию: дверь 5 с, насос 10 с | ✅ |
| Невалидный индекс / нет графа / delay<0 / после разлома → `CoreError` | ✅ не паника |
| Детерминизм: два прогона → идентичный `state_hash` покадрово | ✅ 1800 тиков, 0 расхождений |
| Replay с приказами — 0 расхождений; изменённый приказ ловится | ✅ 1800/0 + негативный тест |
| DTO несёт pending_orders/order_log; без приказов не сериализуются | ✅ skip_when_empty |
| «Чёрный ящик»: события приказов в ленте | ✅ `kind="order"` |
| Регрессии Фазы 2 (`b17deaa8baf4ec81`), 003–006 не изменились | ✅ гейт-блок хеша пуст без приказов |
| `cargo test` single + parallel + harness + полный `check.sh` | ✅ всё зелёное |

---

## Гейт — полный `bash tools/check.sh` зелёный целиком

- `cargo fmt --check` — OK
- `cargo clippy --workspace --all-targets -D warnings` — **0 warnings**
- `cargo build` — OK
- `cargo test -j1` — **163 passed** (153 + 10 приказов)
- `cargo test --features parallel` — **163 passed** (детерминизм rayon)
- differential harness — **73/73** (64 + 9 «приказы»)
- CLI smoke (barge | beam | flood | sim) — OK
- `cargo check` gdext (`--manifest-path crates/shipyard-gdext/Cargo.toml`) — OK

Золотой хеш Фазы 2 `b17deaa8baf4ec81` защищён тестом
`phase2_golden_hash_unchanged_without_flooding` (world.rs) и не изменился.

---

## Документация

- **ADR-0010** `docs/decisions/ADR-0010-damage-control-orders.md` (новый).
- `docs/physics_notes.md` **§13** «Приказы с задержкой: модель времени»; карта
  тестов → §14, счётчик harness 73.
- `tasks/BOARD.md` — строка 007 + раздел «что проверено».
- `AGENTS.md` / `README.md` / `docs/roadmap.md` — счётчики 163/73, статус Фазы 4.
- Спека `tasks/PACKAGE-007-damage-control-orders.md` — все 10 чекбоксов `[x]`.

---

## Артефакты (в корне workspace)

- **`PACKAGE-003-004-005-006-007-combined.patch`** — **главный для GitHub**,
  8843 строки, 5 коммитов от `135136c`. Проверен: `git am` → дерево
  `c29a3e89…` **идентично** коммиту `32a62cb`.
- `PACKAGE-007-orders.patch` — отдельный патч 007 (1236 строк, от `d0ab97a`).
- Прежние: `PACKAGE-003-004-005-006-combined.patch` (до 006), `PACKAGE-006-*`.

### Применение к GitHub (база `135136c`)

```bash
git clone https://github.com/Suprast1n/shpangout-game.git && cd shpangout-game
git checkout 135136c
git config user.name "..." && git config user.email "..."   # нужно для git am
git am /path/to/PACKAGE-003-004-005-006-007-combined.patch
# дерево == c29a3e89cbd91938fe862de6947f08b73b072f91
```

---

## Решения и заметки

- **DTO без нового типа.** Спека упоминала `OrderDto`; реализовано переиспользованием
  сериализуемых `ScheduledOrder`/`OrderRecord` (как `HullSegment` для обломков).
  Формулировка спеки поправлена.
- **Хеш-гейт.** Чтобы не менять золотые хеши прежних сценариев, `open`/`on` графа
  мешаются в хеш только в блоке приказов (они меняются исключительно приказами;
  пробоины ловятся flooding-блоком через len+area). Без приказов блок пуст.
- **Контрзатопление** покрывается `SetOpening` на заранее размещённом клапане
  (`OpeningKind::Counterflood`) — отдельный тип приказа не нужен.
- **Порча текста исправлена:** «损害» → «damage» в doc-комментариях (orders/world/
  replay/export), опечатка спеки «заранееplaced» → «заранее размещённом».

## Следующий пакет (Фаза 4, по BOARD/roadmap)

- **Пластырь** (уменьшение площади пробоины, задержка ~60 с) — следующий тип приказа.
- Интеграция приказов в **Damage Control Console** (Godot-сторона, UI).
- Энергетика как отдельная система (генератор ~90 с) — будущее.

## Окружение (песочница сбрасывает /tmp)

```bash
export CARGO_HOME=/tmp/.cargo RUSTUP_HOME=/tmp/.rustup PATH=/tmp/.cargo/bin:$PATH CARGO_BUILD_JOBS=1
bash tools/bootstrap_rust.sh && eval "$(bash tools/bootstrap_rust.sh --env)"
cd repo && bash tools/check.sh        # полный гейт
```
Тулчейн 1.100.1 + rustfmt/clippy. При сбросе: свежий клон + `git am` combined +
bootstrap; git identity задать до `git am`.
