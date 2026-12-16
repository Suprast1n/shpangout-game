# Контракт волновых юниформов `WaveField` → шейдер

> PACKAGE-002. Единый источник истины для физики и визуала: один и тот же набор
> компонент Герстнера кормит и гидростатику (`profile_along_hull`), и шейдер океана.
> Расхождение «вода на экране ≠ вода в физике» исключено по построению.
> **В этом пакете шейдер не меняется** — документ фиксирует контракт на будущее.

## Источник истины

`shipyard_core::wave::WaveField` — упорядоченный `Vec<WaveComponent>`. Порядок
суммирования фиксирован по индексу (детерминизм). Компоненты генерируются спектром
`Spectrum { model, wind_speed, fetch, seed, mean_direction, components, steepness }`
(Pierson–Moskowitz / JONSWAP-lite) детерминированным ГПСЧ SplitMix64: **один `seed` →
побайтово одинаковый набор на любой платформе**. `seed` входит в реплей.

## Компонента Герстнера

Поля `WaveComponent` (СИ):

| поле | смысл | единицы |
|---|---|---|
| `direction` θ | направление распространения, `D = (cos θ, sin θ)` | рад |
| `amplitude` A | амплитуда | м |
| `steepness` Q | крутизна Герстнера (0 = синусоида) | — |
| `wavenumber` k | `k = 2π/λ` | рад/м |
| `omega` ω | `ω = √(g·k)` (глубокая вода) | рад/с |
| `phase` φ | начальная фаза | рад |

Фаза в точке `(x, y)` мира в момент `t`:

```
ψ = k·(x·cos θ + y·sin θ) − ω·t + φ
```

Поверхность (мир — правая СК, `Z` вверх, ADR-0001):

```
η(x,y,t)   = Σ A·cos ψ                         # уровень воды (это берёт физика)
dx(x,y,t)  = Σ Q·A·cos θ·sin ψ                 # горизонтальное смещение Герстнера
dy(x,y,t)  = Σ Q·A·sin θ·sin ψ
P(x,y,t)   = (x + dx, y + dy, η)               # смещённая позиция вершины
```

Аналитическая нормаль (вверх, нормализованная), `w = k·A`:

```
N = normalize( Σ w·cos θ·sin ψ,  Σ w·sin θ·sin ψ,  1 + Σ Q·w·cos ψ )
```

При `Q = 0` совпадает с нормалью синусоидальной поверхности `z = η(x,y)`.
Орбитальная скорость воды на поверхности (линейная теория, для Фруд–Крылова, уровень 2):

```
v = ( Σ A·ω·cos θ·cos ψ,  Σ A·ω·sin θ·cos ψ,  Σ A·ω·sin ψ )
```

Вертикальная составляющая `v_z = ∂η/t`.

## Юниформы шейдера (контракт v6 §9.7)

Мост `ShipSim` отдаёт плоские массивы `f32` (по **4 floats на компоненту**, vec4-выравнивание):

| юниформ | тип | раскладка на компоненту |
|---|---|---|
| `wave_count` | `int` | число компонент |
| `waves_a` | `PackedFloat32Array` | `(dir.x, dir.y, A, Q)` |
| `waves_b` | `PackedFloat32Array` | `(k, ω, φ, 0)` |

Методы моста (`shipyard-gdext/src/ship_body.rs`):

- `set_wave_spectrum(model: String, wind_speed: float, fetch: float, seed: int) -> bool`
  — `model = "pm" | "jonswap"`; генерирует поле и включает его в физику.
- `clear_wave_field()` — вернуться к упрощённой `sea` (Calm/Sine).
- `wave_count() -> int`
- `wave_uniforms_a() -> PackedFloat32Array`
- `wave_uniforms_b() -> PackedFloat32Array`
- `wave_uniforms_json() -> String` — JSON `{wave_count, waves_a, waves_b}` (отладка/реплей).

В ядре: `WaveField::to_uniforms() -> WaveUniforms`, `WaveField::to_json() -> String`.

### Пример подключения в шейдере (будущее, НЕ входит в этот пакет)

```glsl
uniform int wave_count;
uniform float waves_a[4 * MAX_WAVES]; // (dir.x, dir.y, A, Q)
uniform float waves_b[4 * MAX_WAVES]; // (k, omega, phi, 0)
uniform float time;
uniform vec2 world_origin;

// в vertex(): суммировать в ТОМ ЖЕ порядке по индексу, что и ядро
vec3 gerstner(vec2 p) {
    vec3 disp = vec3(0.0);
    for (int i = 0; i < wave_count; ++i) {
        vec2 D = vec2(waves_a[4*i], waves_a[4*i+1]);
        float A = waves_a[4*i+2], Q = waves_a[4*i+3];
        float k = waves_b[4*i], w = waves_b[4*i+1], phi = waves_b[4*i+2];
        float psi = k * dot(D, p) - w * time + phi;
        disp += vec3(Q * A * D * sin(psi), A * cos(psi));
    }
    return disp;
}
```

> Важно: шейдер обязан суммировать компоненты **в том же порядке по индексу** и в той же
> СК, что и ядро (мир, `Z` вверх). Конвертация осей Godot (`x, z, −y`) выполняется только
> в мосте при передаче позиций, не в формулах волны.

## Детерминизм и приёмка

- `WaveField::components_hash()` — FNV-1a по байтам `f64` компонент; один seed → один хеш.
- Тесты ядра (`src/wave/tests.rs`): сетка η `t = 0…10` шаг `1/60` побайтово совпадает;
  монохроматическая η до `1e-12`; нормали сверены с конечными разностями смещения;
  `H_s = 4√m0` в пределах 5 % по 1000 семплам; гребень на миделе → перегиб (`M<0`),
  подошва → провис (`M>0`) (ADR-0002, знаки не менялись).
- Золотые значения Герстнера — в `shipyard-harness`, группа «волнение».
