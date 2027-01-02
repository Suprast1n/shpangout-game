//! Уровни, сообщающиеся через вырезы настила, и реальные ступени с верфи.
use super::{layout, FloodingNetwork};
use crate::geometry::{Block, Component, Hull, Part, Tool, GRID};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FlowLevel {
    pub z: f64,
    pub posts: Vec<[f64; 4]>,
}

pub(in crate::flooding) struct Tread {
    top: Part,
    bottom: f64,
}
impl Tread {
    pub(in crate::flooding) fn contains(&self, xy: [f64; 2], z: f64) -> bool {
        self.bottom <= z
            && z < self.top.a[2]
            && self.top.covers(0, xy[0])
            && self.top.covers(1, xy[1])
    }
}

// Те же целые сантиметры, направление и округление, что в chunks.gd::_stairs.
fn flight(b: &Block) -> Vec<Tread> {
    let mut direction = b.axes[0];
    if direction.unsigned_abs() == 3 {
        direction = if b.size[0] >= b.size[1] { 1 } else { 2 };
    }
    let axis = usize::from(direction.unsigned_abs() == 2);
    let (run, rise) = (b.size[axis], b.size[2]);
    let n = ((rise + 17) / 18).clamp(1, run.min(48));
    let offset = |d: i32, i: i32| (d * i + n / 2) / n;
    (0..n)
        .map(|i| {
            let (mut a, mut end) = (b.at, b.end());
            let (lo, hi) = (offset(run, i), offset(run, i + 1));
            a[axis] += if direction > 0 { lo } else { run - hi };
            end[axis] = b.at[axis] + if direction > 0 { hi } else { run - lo };
            a[2] += offset(rise, i + 1);
            end[2] = a[2];
            let metres = |x: i32| f64::from(x) * GRID;
            Tread {
                top: Part {
                    seam_rows: 0,
                    gauge_mm: None,
                    kind: Tool::Floor,
                    a: a.map(metres),
                    b: end.map(metres),
                    material: b.material,
                },
                bottom: metres(b.at[2]),
            }
        })
        .collect()
}

pub(in crate::flooding) fn compile(
    net: &mut FloodingNetwork,
    hull: &Hull,
    parts: &mut Vec<Part>,
) -> Vec<Tread> {
    if hull.block_hull {
        return vec![];
    }
    let mut steps = Vec::new();
    let mut heights = Vec::new();
    let mut add = |z: f64| {
        if z >= hull.min_y() && z < hull.depth() {
            heights.push(z)
        }
    };
    // Вырез плана без марша остаётся вертикальной шахтой.
    for p in &hull.parts {
        if !matches!(p.kind, Tool::Stairs | Tool::Cut | Tool::Hatch) {
            continue;
        }
        let xy = [0, 1].map(|i| (p.a[i] + p.b[i]) * 0.5);
        let mut lower = hull.min_y();
        let mut upper = false;
        for floor in &hull.parts {
            if floor.kind != Tool::Floor || !floor.covers(0, xy[0]) || !floor.covers(1, xy[1]) {
                continue;
            }
            if floor.a[2] == p.a[2] {
                upper = true;
            } else if floor.a[2] < p.a[2] {
                lower = lower.max(floor.a[2]);
            }
        }
        if upper && p.a[2] < hull.depth() {
            add(lower);
            add(p.a[2]);
        }
    }
    if let Some(w) = &hull.workbench {
        for b in w.blocks.iter().filter(|b| b.kind == Component::Stairs) {
            let at = b.at.map(|x| f64::from(x) * GRID);
            let end = b.end().map(|x| f64::from(x) * GRID);
            if end[2] >= hull.depth() || at[2] < hull.min_y() {
                continue;
            }
            // Марш не может сам прорезать сплошную палубу. На плане нужен
            // вырез, на верфи — свободная шахта между блоками настила.
            let cut = hull.parts.iter().any(|p| {
                matches!(p.kind, Tool::Stairs | Tool::Cut)
                    && (p.a[2] - end[2]).abs() < 1e-7
                    && (0..2).all(|i| p.a[i] <= at[i] + 1e-7 && end[i] <= p.b[i] + 1e-7)
            });
            let landing = w.blocks.iter().any(|s| {
                s.kind.is_solid()
                    && s.end()[2] == b.end()[2]
                    && (0..2).any(|a| {
                        (s.at[a] == b.end()[a] || s.end()[a] == b.at[a])
                            && s.at[1 - a] < b.end()[1 - a]
                            && b.at[1 - a] < s.end()[1 - a]
                    })
            });
            let blocked = hull.parts.iter().any(|p| {
                p.kind == Tool::Floor
                    && p.a[2] > at[2] + 1e-7
                    && (p.a[2] < end[2] - 1e-7 || (!cut && p.a[2] <= end[2] + 1e-7))
                    && (0..2).all(|a| p.a[a] < end[a] && at[a] < p.b[a])
            });
            // Марш внутри грузового люка не создаёт сквозных разрезов
            // по всему судну. Его профиль поднимает только местный пол.
            if !blocked && net.flow_floor.is_some_and(|z| (z - at[2]).abs() < 1e-6) {
                let profile = hull.decks.iter().find(|d| {
                    d.openings().any(|h| {
                        h.contains(at[0], at[1])
                            && end[0] <= h.x[1] + 1e-7
                            && end[1] <= h.y[1] + 1e-7
                    })
                });
                if let Some(deck) = profile {
                    let march = flight(b);
                    if march.iter().all(|t| {
                        let p = &t.top;
                        let x = (p.a[0] + p.b[0]) * 0.5;
                        let y = (p.a[1] + p.b[1]) * 0.5;
                        p.a[2] <= deck.height_on(hull, x, y) - deck.thickness + 1e-7
                            && !hull.decks.iter().any(|d| {
                                let z = d.height_on(hull, x, y);
                                d.span(Some(hull), x)
                                    .is_some_and(|(lo, hi)| lo <= y && y <= hi)
                                    && z > at[2] + 1e-7
                                    && z < p.a[2]
                            })
                    }) {
                        net.profile_steps.extend(march.into_iter().map(|t| t.top));
                        continue;
                    }
                }
            }
            if (!cut && !landing) || blocked {
                continue;
            }
            if hull.decks.iter().any(|d| {
                let x = b.center()[0];
                let z = d.height_on(hull, x, b.center()[1]);
                d.x[0] <= x && x <= d.x[1] && z > at[2] + 1e-7 && z <= end[2] + 1e-7
            }) {
                continue;
            }
            // Для сплошного марша основание не прорезает нижнюю палубу.
            // Заменяем только метку верфи, оставляя вырезы плана на месте.
            for p in &mut parts[hull.parts.len()..] {
                if p.kind == Tool::Stairs && p.a == at && p.b == [end[0], end[1], at[2]] {
                    p.kind = Tool::Floor;
                }
            }
            let march = flight(b);
            add(at[2]);
            for step in &march {
                add(step.top.a[2]);
            }
            steps.extend(march);
        }
    }
    if heights.is_empty() {
        return steps;
    }
    heights.sort_by(f64::total_cmp);
    heights.dedup_by(|a, b| (*a - *b).abs() < 1e-7);
    let primary = *net.flow_floor.get_or_insert(heights[0]);
    for z in heights {
        if (primary - z).abs() > 1e-7 {
            net.flow_levels.push(FlowLevel {
                z,
                posts: layout::posts(hull, z),
            });
        }
    }
    parts.extend(steps.iter().map(|s| s.top));
    steps
}

impl FloodingNetwork {
    pub(in crate::flooding) fn posts_at(&self, z: f64) -> Option<&[[f64; 4]]> {
        if self.flow_floor.is_some_and(|p| (p - z).abs() < 1e-7) {
            return Some(self.floor_posts.as_deref().unwrap_or_default());
        }
        self.flow_levels
            .iter()
            .find(|l| (l.z - z).abs() < 1e-7)
            .map(|l| l.posts.as_slice())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn stairs() -> Block {
        serde_json::from_value(serde_json::json!({
            "kind":"stairs", "at":[0,-80,120], "size":[101,160,52], "axes":[1,2,3],
            "id":1, "material":"steel", "colors":["657582","657582","657582","657582","657582","657582"], "name":"Трап",
            "limit":90, "active":false, "glow":[false,false,false,false,false,false]
        }))
        .unwrap()
    }

    #[test]
    fn solid_stairs_keep_the_floor_below_and_need_a_cut_above() {
        let block = stairs();
        let mut h = Hull::barge("Три уровня", 10., 4., 3., 5);
        let floor = |z| Part {
            seam_rows: 0,
            gauge_mm: None,
            kind: Tool::Floor,
            a: [-5., -2., z],
            b: [5., 2., z],
            material: block.material,
        };
        h.parts = vec![floor(1.2), floor(1.72)];
        h.workbench = Some(crate::geometry::Workbench {
            blocks: vec![block.clone()],
            bounds: [1200, 600, 400],
            step_cm: 1,
            links: vec![],
            spans: vec![],
        });
        let closed = FloodingNetwork::from_design(&h, 0.).unwrap();
        assert!(closed.flow_levels.is_empty());
        h.parts.push(Part {
            seam_rows: 0,
            gauge_mm: None,
            kind: Tool::Stairs,
            a: [0., -0.8, 1.72],
            b: [1.01, 0.8, 1.72],
            material: block.material,
        });
        let n = FloodingNetwork::from_design(&h, 0.).unwrap();
        assert!(n.posts_at(1.37).is_some());
        let under: f64 = n
            .compartments
            .iter()
            .filter(|c| c.base_z == 0.)
            .map(|c| c.length * c.breadth * c.height)
            .sum();
        assert!((under - 48.).abs() < 1e-9);
    }

    #[test]
    fn step_direction_and_rounding_follow_the_workbench() {
        let mut block = stairs();
        let x = flight(&block);
        assert_eq!(x.len(), 3);
        assert!(x[0].contains([0.33, 0.], 1.36));
        assert!(!x[0].contains([0.35, 0.], 1.36));
        assert!(x[2].contains([1., 0.], 1.71));
        block.axes = [-2, 1, 3];
        let y = flight(&block);
        assert!(y[0].contains([0.5, 0.28], 1.36));
        assert!(y[1].contains([0.5, 0.26], 1.54));
        assert!(y[2].contains([0.5, -0.79], 1.71));
        assert!(!y[2].contains([0.5, -0.79], 1.19));
    }
}
