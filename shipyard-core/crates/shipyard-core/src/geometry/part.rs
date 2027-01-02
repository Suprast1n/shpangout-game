//! Детали на плане. a и b — противоположные углы в корабельных координатах.
use crate::{materials::Material, CoreError, Result};
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, PartialEq, Debug, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Tool {
    Wall,
    Floor,
    Door,
    Window,
    Stairs,
    Hatch,
    Vent,
    Cut,
    Pump,
}

#[derive(Clone, Copy, PartialEq, Debug, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Stock {
    Wood,
    Steel,
    Aluminum,
}

#[derive(Clone, Copy, PartialEq, Debug, Serialize, Deserialize)]
pub struct Part {
    /// Ноль сохраняет сварной шов старых чертежей.
    #[serde(default, skip_serializing_if = "Part::welded")]
    pub seam_rows: u8,
    /// Толщина собственно стального листа. Старые проекты её не задавали.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub gauge_mm: Option<f64>,
    pub kind: Tool,
    pub a: [f64; 3],
    pub b: [f64; 3],
    pub material: Stock,
}
impl Part {
    fn welded(rows: &u8) -> bool {
        *rows == 0
    }
    pub fn steel_wall(&self) -> bool {
        self.kind == Tool::Wall && self.material == Stock::Steel
    }
    pub fn gauge_m(&self) -> f64 {
        self.gauge_mm.unwrap_or(4.) * 0.001
    }
    fn areal_mass(&self) -> f64 {
        if self.steel_wall() {
            Material::STEEL.density * self.gauge_m()
        } else {
            self.material.surface_density()
        }
    }
    pub fn vertical(&self) -> bool {
        matches!(self.kind, Tool::Wall | Tool::Door | Tool::Window)
    }
    pub fn covers(&self, axis: usize, value: f64) -> bool {
        self.a[axis] <= value && value <= self.b[axis]
    }
    pub fn validate(&self) -> Result<()> {
        if self.seam_rows > 2 || (self.seam_rows > 0 && !self.steel_wall()) {
            return Err(CoreError::Invalid(
                "Для стальной переборки доступно один или два ряда клёпки",
            ));
        }
        if self
            .gauge_mm
            .is_some_and(|t| !self.steel_wall() || !(2. ..=40.).contains(&t))
        {
            return Err(CoreError::Invalid(
                "Толщина стальной переборки должна быть от 2 до 40 мм",
            ));
        }
        let [dx, dy, dz] = std::array::from_fn(|i| self.b[i] - self.a[i]);
        let valid = if self.vertical() {
            ((dx == 0. && dy > 0.) || (dy == 0. && dx > 0.)) && dz > 0.
        } else if self.kind == Tool::Pump {
            self.a == self.b
        } else {
            dx > 0. && dy > 0. && dz == 0.
        };
        if !valid || !self.a.iter().chain(&self.b).all(|v| v.is_finite()) {
            return Err(CoreError::Invalid("проверьте размеры и направление детали"));
        }
        Ok(())
    }
}
impl Stock {
    pub(super) fn surface_density(&self) -> f64 {
        match self {
            Stock::Steel => Material::STEEL.density * 0.004,
            Stock::Wood => Material::WOOD.density * 0.025,
            Stock::Aluminum => Material::ALUMINUM.density * 0.005,
        }
    }
}

/// Масса листов и первые моменты. Последняя деталь перекрывает предыдущую
/// в своей плоскости, поэтому проёмы вырезают материал один раз.
pub fn panel_load(parts: &[Part]) -> (f64, [f64; 3]) {
    panels(parts, None, |_| {})
}

pub(super) fn panels(parts:&[Part], hull:Option<&super::Hull>, mut emit:impl FnMut([[f64;3];3])) -> (f64,[f64;3]) {
    let mut mass = 0.;
    let mut moments = [0.; 3];
    for (i, p) in parts.iter().enumerate() {
        if !matches!(p.kind, Tool::Wall | Tool::Floor) {
            continue;
        }
        let (axis, u, v) = if !p.vertical() {
            (2, 0, 1)
        } else if p.a[0] == p.b[0] {
            (0, 1, 2)
        } else {
            (1, 0, 2)
        };
        let masks: Vec<_> = parts[i + 1..]
            .iter()
            .filter(|q| {
                q.kind != Tool::Pump
                    && q.a[axis] == p.a[axis]
                    && q.b[axis] == p.a[axis]
                    && q.a[u] < p.b[u]
                    && q.a[v] < p.b[v]
                    && q.b[u] > p.a[u]
                    && q.b[v] > p.a[v]
            })
            .collect();
        let cuts = |k: usize| {
            let mut list = vec![p.a[k], p.b[k]];
            for q in &masks {
                list.extend([q.a[k].max(p.a[k]), q.b[k].min(p.b[k])]);
            }
            list.sort_by(f64::total_cmp);
            list.dedup();
            list
        };
        let vs = cuts(v);
        for x in cuts(u).windows(2) {
            for y in vs.windows(2) {
                let mut center = p.a;
                center[u] = (x[0] + x[1]) / 2.;
                center[v] = (y[0] + y[1]) / 2.;
                if masks
                    .iter()
                    .any(|q| q.covers(u, center[u]) && q.covers(v, center[v]))
                {
                    continue;
                }
                if let Some(h) = hull.filter(|_| p.kind == Tool::Wall) {
                    h.wall_faces(p, [x[0], x[1]], [y[0], y[1]], |triangle| {
                        let [a, b, c] = triangle;
                        let area = ((b[u] - a[u]) * (c[v] - a[v]) - (b[v] - a[v]) * (c[u] - a[u]))
                            .abs()
                            * 0.5;
                        if area > 0. {
                            let dm = area * p.areal_mass();
                            mass += dm;
                            for k in 0..3 {
                                moments[k] += dm * (a[k] + b[k] + c[k]) / 3.;
                            }
                            emit(triangle);
                        }
                    });
                    continue;
                }
                let dm = (x[1] - x[0]) * (y[1] - y[0]) * p.areal_mass();
                mass += dm;
                for k in 0..3 {
                    moments[k] += dm * center[k];
                }
            }
        }
    }
    (mass, moments)
}
