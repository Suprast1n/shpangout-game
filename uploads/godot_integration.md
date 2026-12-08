# godot_integration.md — план моста gdext и сцена с серой баржей

Цель Фазы 2: серая баржа из лофта плавает на воде, вся физика — в Rust-ядре, Godot только
рисует и принимает ввод. Принцип v9: **L1 авторитетно, L3 косметика не пишет обратно в ядро**.

## 1. Версии и сборка

| Компонент | Значение |
|---|---|
| Godot | 4.5 stable (Forward+) |
| gdext (crate `godot`) | `0.5`, фича `api-4-5` |
| Крейт моста | `shipyard-core/crates/shipyard-gdext`, `crate-type = ["cdylib"]` |
| Точность | по умолчанию f32 в движке; ядро f64. Пересечение — через `double-precision` только если собираем Godot с `precision=double` (не нужно для MVP) |

Команды:

```bash
# из shipyard-core/
cargo build -p shipyard-gdext --release
# → target/release/libshipyard_gdext.so  (Windows: shipyard_gdext.dll, macOS: .dylib)
cp target/release/libshipyard_gdext.* ../shipyard-godot/bin/
godot --path ../shipyard-godot -e
```

`shipyard-gdext` **исключён из workspace по умолчанию** (`exclude` в корневом `Cargo.toml`),
чтобы `cargo test` ядра не тянул кодоген Godot и собирался на машинах с 1 ГБ RAM.
Собирается отдельно: `cargo build --manifest-path crates/shipyard-gdext/Cargo.toml --release`.

## 2. Архитектура моста (тонкий слой, ноль физики в GDScript)

```
Godot (GDScript)                     Rust (gdext)                     shipyard-core
─────────────────                    ─────────────                    ─────────────
ShipBridge.gd      ── tick(dt) ──▶   ShipSim::physics_step()   ──▶    ShipWorld::step()
  ├─ MeshInstance3D  ◀── vertices/indices ── loft()             ──▶   geometry::loft
  ├─ HUD (Control)   ◀── JSON hydro_snapshot ───────────────────  ──▶   export::hydro_snapshot
  ├─ вода (шейдер)   ◀── η, нормали на станциях ────────────────  ──▶   SeaSurface / WaveField
  └─ ввод (тяга/руль) ── set_controls() ─▶ Controls
```

Правила:
1. Godot **не считает физику**. Никакой плавучести, никаких сил в GDScript.
2. Обмен — через `export`-DTO (JSON или массивы f64), единицы в DTO «человеческие».
3. Один вызов `physics_step()` = один фиксированный тик ядра. Godot `_physics_process`
   накапливает время и вызывает ядро нужное число раз (`FixedClock` живёт в ядре).
4. Меш строится один раз при загрузке чертежа (`loft`), дальше только трансформ тела.

## 3. Rust-сторона: `shipyard-gdext/src/ship_body.rs`

```rust
use godot::prelude::*;
use godot::classes::{Node3D, ArrayMesh, SurfaceTool};
use shipyard_core::prelude::*;
use shipyard_core::export;

#[derive(GodotClass)]
#[class(base = Node3D)]
pub struct ShipSim {
    base: Base<Node3D>,
    world: Option<ShipWorld>,
}

#[godot_api]
impl INode3D for ShipSim {
    fn init(base: Base<Node3D>) -> Self { Self { base, world: None } }

    fn physics_process(&mut self, delta: f64) {
        let Some(w) = self.world.as_mut() else { return };
        // Ядро само решает, сколько тиков сделать (FixedClock внутри ShipWorld).
        let n = w.clock.advance(delta as f64);
        for _ in 0..n { w.step(); }
        if n > 0 { Self::apply_transform(self.base_mut(), w); }
    }
}

#[godot_api]
impl ShipSim {
    /// Загрузка чертежа из JSON (строка из Godot или путь до файла).
    #[func]
    fn load_blueprint(&mut self, json: GString, mass_kg: f64, kg: f64) -> bool {
        let Ok(hull) = Hull::from_json(&json.to_string()) else { return false };
        if hull.validate().is_err() { return false; }
        let mp = MassProperties::new(mass_kg, kg);
        let Ok(world) = ShipWorld::at_equilibrium(hull, mp, RHO_SEAWATER, 1.0/120.0, IntegrationRule::Simpson)
        else { return false };
        self.world = Some(world);
        true
    }

    /// Серый меш корпуса из лофта ядра.
    #[func]
    fn build_mesh(&self, samples: i64) -> Option<Gd<ArrayMesh>> {
        let w = self.world.as_ref()?;
        let m = shipyard_core::geometry::loft(&w.hull, samples as usize).ok()?;
        let mut st = SurfaceTool::new_gd();
        st.begin(Mesh::PRIMITIVE_TRIANGLES);
        for v in &m.vertices { st.add_vertex(Vector3::new(v[0] as f32, v[2] as f32, -v[1] as f32)); }
        for i in &m.indices { st.add_index(i); }
        st.generate_normals();
        Some(st.commit())
    }

    /// JSON для HUD: осадка/крен/GM/предупреждения.
    #[func]
    fn hydro_report(&self) -> GString {
        let Some(w) = self.world.as_ref() else { return "{}".into() };
        let st = solve_float(&w.hull, &w.mass, w.rho, w.rule).unwrap_or(/* fallback */);
        GString::from(export::to_json(&export::hydro_snapshot(&w.hull, &w.mass, &st, 0.0, w.rho)))
    }

    #[func]
    fn set_controls(&mut self, thrust_n: f64, rudder_rad: f64) {
        if let Some(w) = self.world.as_mut() {
            w.controls.thrust_n = thrust_n;
            w.controls.rudder_rad = rudder_rad;
        }
    }
}
```

> Конверсия осей: корабельная `(X вперёд, Y вправо, Z вверх)` → Godot `(x = X, y = Z, z = −Y)`
> (Godot: −Z вперёд, +Y вверх). Это единственное место, где axes конвертируются.

## 4. Godot-сторона: сцена `scenes/greybox_barge.tscn`

```
Node3D (Main)
├─ DirectionalLight3D            — солнце, тени включены
├─ WorldEnvironment              — procedural sky, SSAO, volumetric fog (v6)
├─ Camera3D                      — орбитальная вокруг судна
├─ Ocean (MeshInstance3D)        — clipmap-плоскость + Gerstner-шейдер (v5/v6)
├─ Ship (ShipSim, GDExtension)   — скрипт-мост
│   └─ Hull (MeshInstance3D)     — меш из build_mesh(), серый StandardMaterial3D
└─ HUD (CanvasLayer)
    ├─ Panel: draft / heel / trim / GM + предупреждения (цвета v7: #2E7D32/#F9A825/#EF6C00/#C62828)
    └─ Label: state_hash и tick (для проверки детерминизма)
```

`scripts/ship_bridge.gd`:

```gdscript
extends Node3D
@onready var ship: Node3D = $Ship
@onready var hull: MeshInstance3D = $Ship/Hull
@onready var hud: RichTextLabel = $HUD/Report

func _ready() -> void:
    var json: String = FileAccess.get_file_as_string("res://blueprints/barge.json")
    assert(ship.load_blueprint(json, 123000.0, 1.5))
    hull.mesh = ship.build_mesh(24)

func _process(_d: float) -> void:
    hud.text = ship.hydro_report()      # JSON → парсим в панели (debounce 100 мс)
```

## 5. Вода MVP

- Сетка: плоскость 512×512 м с клиппингом по LOD (полноценная clipmap 6 колец — v6/v9.7).
- Вершины смещаются суммой 1–4 Герстнеров; **тот же массив компонентов** приходит из ядра
  (`WaveField`, пакет `tasks/PACKAGE-002`), поэтому визуал и физика не расходятся по построению.
- Физика ядра MVP берёт только уровень: `SeaSurface::Sine { amplitude, length, phase }`
  как локальное смещение ватерлинии по станциям → честный hogging/sagging.
- Приёмочные тесты (v6, 9.7): золотые значения Gerstner-eval в Rust и GDScript совпадают;
  буй-зонд сидит на рисуемом гребне; ватерлиния баржи совпадает с осадкой из консоли.

## 6. Порядок работ (неделя Фазы 2)

| День | Результат |
|---|---|
| 1 | `shipyard-gdext` собирается, Godot грузит расширение, `ShipSim` печатает tick в лог |
| 2 | `build_mesh()` → серая баржа видна в сцене, камера орбитальная |
| 3 | `physics_step()` → баржа держит аналитическую осадку, HUD показывает draft/GM |
| 4 | Плоскость воды + Gerstner-шейдер из компонентов ядра; ватерлиния совпадает с осадкой |
| 5 | Тяга/руль, крен от смещения груза, детерминизм (`state_hash` одинаков между запусками) |

## 7. Риски и как их снимаем

| Риск | Митигация |
|---|---|
| Кодоген gdext не влезает в 1 ГБ RAM CI | мост вне workspace, сборка только на dev-машине; в CI — только `shipyard-core` |
| f32 в Godot vs f64 в ядре | ядро авторитетно; в движок передаём позицию/кватернион, округление только для рендера |
| Разъезд визуала и физики воды | единый источник: массив компонентов Герстнера из ядра (v5) |
| Соблазн считать физику в GDScript | запрещено `AGENTS.md`; мост не имеет права менять состояние, только читать DTO и передавать `Controls` |
