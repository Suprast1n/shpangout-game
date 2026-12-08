# ПАКЕТ 003: `ImpactField` — пробой, осколки, «время смерти» (после пакета 001)

**Прочитать**: `AGENTS.md`, `docs/CONTEXT.md` (раздел 4.5),
`docs/CONTEXT_SUPPLEMENTS.md` (v7 §3.3, v8),
`shipyard-core/crates/shipyard-core/src/flooding/compartment.rs`
(`Compartment::puncture_radius`, `Compartment::pump_power_watts`, `CompartmentNetwork`),
`shipyard-core/crates/shipyard-core/src/simulation/world.rs`. **Больше ничего не читать.**

## Задача

Новый модуль `shipyard-core/crates/shipyard-core/src/flooding/impact.rs`:

1. `ImpactEvent { position: Point3D, normal, velocity_ms, mass_kg, shape, timestamp_s }`.
2. `ImpactField` — детерминированное поле осколков из одной точки попадания:
   `fragment(angle_rad, elevation_rad) -> Fragment { radius_m, area_m2, speed_ms, time_of_flight_s }`.
   Радиус пробоя по энергии `E = m·v²/2`, скорость осколка падает с расстоянием,
   время подлёта задаёт **последовательность** пробоев (стиль «время смерти» без скриптов).
3. `apply_impacts(net, event, field, materials) -> ImpactOutcome`:
   - какие отсеки пробиты и когда (`Vec<(usize, f64)>` в порядке времени);
   - суммарный поток воды через пробоины, `reserve_buoyancy`, потеря GM;
   - `hull_status` → `Compromised` при пробое ≥ 2 отсеков, `Critical` при потере запаса
     плавучести ниже порога.
4. Интеграция в `ShipWorld::tick_damage` и `step`: события попадают в очередь,
   обрабатываются в своём модельном времени, результат виден в `ShipStateDto.flooding`.
5. Экспорт: `export::flooding_snapshot` получает поле `impact_log: Vec<ImpactDto>`
   (время, отсек, радиус пробоины) — чтобы HUD мог показать ленту попаданий.

## Приёмка

- [ ] Один и тот же `ImpactEvent` → идентичная последовательность пробоев и одинаковый
      `state_hash` при двух прогонах (детерминизм).
- [ ] Аналитика: радиус пробоя согласован с `Compartment::puncture_radius` (тест: при той же
      энергии радиусы совпадают до 1e-12).
- [ ] Физика: поток через пробоину по Торричелли с напором `z_моря − уровень`; при уровне
      выше моря поток меняет знак (отток) — тест на знаке.
- [ ] Эталон сценария: баржа 20×6×3 м, три отсека, попадание 20 кг · 300 м/с в борт среднего
      отсека — в `shipyard-harness` зафиксировать точные числа (время затопления до 70% и до
      предела, количество пробитых отсеков, потеря GM) как золотые значения.
- [ ] Обратная связь: после пробоя `hull_status` меняется, `warnings` содержит читаемые строки.
- [ ] `bash tools/check.sh` зелёный.

## Ограничения

- Без FEM, без CFD, без поштучной симуляции сотен шпангоутов (AGENTS.md / стиль работы).
- `FloodingState` остаётся источником правды для физики; `ImpactField` — только источник
  **событий** (когда и где появляется пробоина какого радиуса).
- Не менять существующие публичные конструкторы `Compartment` — только добавлять.
- В ответе — diff. Коммит после зелёных тестов. **СТОП после коммита.**
