//! Напор у общей вертикальной переборки двух участков настила.
//! На каждом участке считаем поверхность локально горизонтальной.
//! Её отметка в мире сохраняется при переносе от центра к кромке.
use super::{FloodingNetwork, OpeningKind, Port};
use crate::flooding::Opening;

#[derive(Clone, Copy)]
pub(in crate::flooding) struct Column {
    pub depth: f64,  // напор над порогом в мировой вертикали, м
    pub area: f64,   // площадь одного участка, м²
    pub offset: f64, // поправка к отметке центра относительно точки проёма, м
}

impl FloodingNetwork {
    pub(in crate::flooding) fn wall_columns(&self, o: &Opening) -> Option<[Column; 2]> {
        if !self.local_heads
            || o.span <= 0.
            || o.xy.is_none()
            || !matches!(
                o.kind,
                OpeningKind::Door
                    | OpeningKind::Valve
                    | OpeningKind::Passage
                    | OpeningKind::BulkheadRupture
            )
        {
            return None;
        }
        let (Port::Compartment(a), Port::Compartment(b)) = (o.a, o.b) else {
            return None;
        };
        let f = &self.deck_flow;
        let at = self.opening_center(o);
        let ia = f.patch(a)?.index(at);
        let ib = f.patch(b)?.index(at);
        let (p, q) = (&f.tiles[ia], &f.tiles[ib]);
        // Участки должны касаться противоположными гранями именно в точке проёма.
        let touches = |axis: usize| {
            let other = 1 - axis;
            let sign = (q.center[axis] - p.center[axis]).signum();
            [(p, sign), (q, -sign)].iter().all(|(t, s)| {
                (t.center[axis] + s * 0.5 * t.size[axis] - at[axis]).abs() < 1e-7
                    && (t.center[other] - at[other]).abs() <= 0.5 * t.size[other] + 1e-7
            })
        };
        if p.solid || q.solid || (!touches(0) && !touches(1)) {
            return None;
        }
        let sill = self.sill(o);
        Some([ia, ib].map(|i| {
            let t = &f.tiles[i];
            let volume = f.water[i].v;
            let offset = self.up.x * (t.center.x - at.x) + self.up.y * (t.center.y - at.y);
            let level = self.up.dot(&t.center)
                + if f.storage.is_empty() {
                    self.up.z * volume / t.area
                } else {
                    self.up.z * f.depth(i)
                };
            Column {
                depth: if volume > 0. {
                    (level - sill).max(0.)
                } else {
                    0.
                },
                area: f.free_area(i),
                offset,
            }
        }))
    }
}
