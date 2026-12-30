//! Линии опор и реакции от прямоугольников давления. Ширину нагрузки
//! определяет геометрия шва, а расчётный пролёт — ближайшие живые опоры.
use super::{Brace, Wall, EPS};
use crate::flooding::{Opening, SteelPanel};

#[derive(Clone, Debug, PartialEq)]
pub(super) struct Link {
    pub member: usize,
    pub panel: usize,
    pub area: f64,
    pub sway: f64,
}

struct Line {
    at: f64,
    shares: Vec<(usize, f64)>,
}

fn lines(w: &Wall, members: &[Brace], posts: bool) -> Vec<Line> {
    let fixed: &[f64] = if posts { &w.fixed } else { &w.height };
    let mut points: Vec<_> = fixed.iter().map(|&v| (v, None)).collect();
    for &j in &w.members {
        let m = &members[j];
        if m.post == posts && m.failed_at.is_none() {
            points.push((m.at, Some(j)));
        }
    }
    points.sort_by(|a, b| a.0.total_cmp(&b.0));
    let mut result = Vec::new();
    let mut i = 0;
    while i < points.len() {
        let at = points[i].0;
        let mut shares = Vec::new();
        let mut rigid = false;
        let mut stiffness = 0.;
        while i < points.len() && points[i].0 - at <= EPS {
            if let Some(j) = points[i].1 {
                let k = 1. / members[j].compliance();
                shares.push((j, k));
                stiffness += k;
            } else {
                rigid = true;
            }
            i += 1;
        }
        if rigid {
            shares.clear();
        }
        for (_, v) in &mut shares {
            *v /= stiffness;
        }
        result.push(Line { at, shares });
    }
    result
}

// Равнодействующая равномерной полосы приложена в её центре.
// Две реакции сохраняют и силу, и момент относительно левой кромки.
fn reactions(out: &mut Vec<Link>, panel: usize, pair: &[Line], center: f64, area: f64, sway: f64) {
    let t = ((center - pair[0].at) / (pair[1].at - pair[0].at)).clamp(0., 1.);
    for (line, arm) in pair.iter().zip([1. - t, t]) {
        for &(member, fraction) in &line.shares {
            out.push(Link {
                member,
                panel,
                area: area * arm * fraction,
                sway: sway * arm * fraction,
            });
        }
    }
}

pub(super) fn build(
    walls: &[Wall],
    members: &[Brace],
    panels: &mut [SteelPanel],
    openings: &[Opening],
) -> Vec<Link> {
    let mut out = Vec::new();
    for w in walls {
        let x = lines(w, members, true);
        let z = lines(w, members, false);
        let max_gap = if z.len() > 2 {
            z.windows(2).map(|p| p[1].at - p[0].at).fold(0., f64::max)
        } else {
            f64::INFINITY
        };
        for &idx in &w.panels {
            let p = &mut panels[idx];
            let o = &openings[p.seam];
            let Some(xy) = o.xy else { continue };
            let u = xy[1 - w.axis];
            let i = x.partition_point(|line| line.at < u);
            if i == 0 || i >= x.len() {
                continue;
            }
            let dx = x[i].at - x[i - 1].at;
            p.pitch_m = dx.min(max_gap).clamp(0.1, 3.);
            let width = o.area / o.span;
            let area = width * p.height_m;
            // При двух направлениях нагрузка делится по жёсткости полос.
            // Если один ряд выбыл полностью, работает оставшееся направление.
            let beams = if z.len() == 2 {
                0.
            } else if x.len() == 2 {
                1.
            } else {
                1. / (1. + (max_gap / dx).powi(4))
            };
            if beams < 1. {
                reactions(
                    &mut out,
                    idx,
                    &x[i - 1..=i],
                    u,
                    area * (1. - beams),
                    1. - beams,
                );
            }
            if beams > 0. {
                let bottom = o.z - 0.5 * o.span;
                for pair in z.windows(2) {
                    let lo = bottom.max(pair[0].at);
                    let hi = (bottom + p.height_m).min(pair[1].at);
                    if hi <= lo {
                        continue;
                    }
                    let scale = beams * (hi - lo) / p.height_m;
                    reactions(&mut out, idx, pair, (lo + hi) * 0.5, area * scale, scale);
                }
            }
        }
    }
    out
}
