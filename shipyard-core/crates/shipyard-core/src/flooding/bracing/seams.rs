//! Обход сквозного дефекта по непрерывной нижней кромке листов.
//! Передаются силы в Н. Добавка давления для изгиба получается
//! делением на площадь получателя, а не на площадь повреждённого листа.
use super::{Opening, SteelPanel, Wall, EPS};

#[derive(Clone, Debug, Default, PartialEq)]
pub(super) struct Strip {
    panel: usize,
    width: f64,
    area: f64,
    at: f64,
    // Доли входящей силы, уходящие к соседям.
    left: f64,
    right: f64,
    // Рабочие коэффициенты прогонки.
    b: f64,
    force: f64,
}

fn connected(
    wall: &Wall,
    a: &Strip,
    b: &Strip,
    panels: &[SteelPanel],
    openings: &[Opening],
) -> bool {
    let (p, q) = (&panels[a.panel], &panels[b.panel]);
    let (u, v) = (&openings[p.seam], &openings[q.seam]);
    let edge = a.at + 0.5 * a.width;
    // Через дверь, угол, границу помещений или жёсткую раму путь не продолжаем.
    p.door.is_none()
        && q.door.is_none()
        && u.a == v.a
        && u.b == v.b
        && (p.height_m - q.height_m).abs() < EPS
        && (u.z - v.z).abs() < EPS
        && u.xy
            .zip(v.xy)
            .is_some_and(|(x, y)| (x[wall.axis] - y[wall.axis]).abs() < EPS)
        && (edge - (b.at - 0.5 * b.width)).abs() < EPS
        && !wall.fixed.iter().any(|x| (x - edge).abs() < EPS)
}

// Геометрия швов сохраняется при выбытии стоек. Сортируем один раз
// при первом повреждении, независимо от порядка сборки графа затопления.
pub(super) fn compile(
    walls: &[Wall],
    panels: &[SteelPanel],
    openings: &[Opening],
) -> Vec<Vec<Strip>> {
    let mut runs = Vec::new();
    for w in walls {
        let mut line = Vec::new();
        for &idx in &w.panels {
            let p = &panels[idx];
            let o = &openings[p.seam];
            let Some(xy) = o.xy else { continue };
            let width = o.area / o.span;
            if width <= EPS {
                continue;
            }
            line.push(Strip {
                panel: idx,
                width,
                area: width * p.height_m,
                at: xy[1 - w.axis],
                ..Strip::default()
            });
        }
        let z = |s: &Strip| openings[panels[s.panel].seam].z;
        line.sort_by(|a, b| z(a).total_cmp(&z(b)).then(a.at.total_cmp(&b.at)));
        let mut first = 0;
        for end in 1..=line.len() {
            if end == line.len() || !connected(w, &line[end - 1], &line[end], panels, openings) {
                if end - first >= 3 {
                    runs.push(line[first..end].to_vec());
                }
                first = end;
            }
        }
    }
    runs
}

pub(super) fn solve(row: &mut [Strip], panels: &mut [SteelPanel]) {
    let n = row.len();
    // Торцевые участки передают реакцию в концевые опоры. Долю нижней
    // кромки берём равной половине нагрузки, длина разрыва равна 2c.
    for i in 1..n - 1 {
        let half = panels[row[i].panel].weld.as_ref().map_or(0., |w| w.half_m);
        let lost = (half / row[i].width).min(0.5);
        let t = (row[i].at - row[i - 1].at) / (row[i + 1].at - row[i - 1].at);
        row[i].right = lost * t;
        row[i].left = lost - row[i].right;
    }
    // G_i = F_i + r_(i−1) G_(i−1) + l_(i+1) G_(i+1).
    // Доли столбца в сумме ≤ 1/2. Учитываем и взаимную передачу
    // между двумя треснувшими участками, без повторного шага усталости.
    for i in 0..n {
        let (r, rhs, b) = if i == 0 {
            (0., 0., 0.)
        } else {
            let prev = &row[i - 1];
            (prev.right, prev.force, prev.b)
        };
        let left = row.get(i + 1).map_or(0., |s| s.left);
        let s = &mut row[i];
        let pivot = 1. - r * b;
        s.b = left / pivot;
        s.force = (panels[s.panel].load_pa() * s.area + r * rhs) / pivot;
    }
    for i in (0..n - 1).rev() {
        row[i].force += row[i].b * row[i + 1].force;
    }
    // Та же пара сил с обратным знаком у донора. В неповреждённых
    // областях обходимся без округления исходного давления.
    for i in 0..n {
        let s = &row[i];
        let from_left = if i == 0 {
            0.
        } else {
            row[i - 1].right * row[i - 1].force
        };
        let from_right = row.get(i + 1).map_or(0., |next| next.left * next.force);
        let delta = from_left + from_right - (s.left + s.right) * s.force;
        panels[s.panel].transfer_pa = delta / s.area;
    }
}
