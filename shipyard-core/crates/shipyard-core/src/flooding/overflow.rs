//! Подпор от моря в затопленных до подволока ячейках.
//! При полном нижнем ярусе приток вытесняет воду в свободный выход,
//! вместо остановки у искусственной границы расчётного объёма.
use super::{FloodingNetwork, Opening, Port};
use crate::GRAVITY;
use std::collections::VecDeque;

fn resistance(o: &Opening) -> f64 {
    (o.cd * o.effective_area()).powi(-2)
}

type Parent = Option<(usize, usize, f64)>;

pub(super) struct OverflowPaths {
    edges: Vec<Vec<usize>>,
    parent: Vec<Parent>,
    queue: VecDeque<(usize, f64)>,
}

impl OverflowPaths {
    fn new(net: &FloodingNetwork) -> Self {
        let n = net.compartments.len();
        let mut edges = vec![Vec::new(); n];
        for (k, o) in net.openings.iter().enumerate() {
            if let (Port::Compartment(a), Port::Compartment(b)) = (o.a, o.b) {
                edges[a].push(k);
                if a != b {
                    edges[b].push(k);
                }
            }
        }
        Self {
            edges,
            parent: vec![None; n],
            queue: VecDeque::new(),
        }
    }
}

impl FloodingNetwork {
    /// Один ближайший доступный путь на вход за подшаг. Ветвление
    /// и распределение давления в параллельных трубах не разрешаются.
    pub(super) fn overflow(
        &mut self,
        inlet: usize,
        q: f64,
        h: f64,
        dt: f64,
        paths: &mut Option<OverflowPaths>,
    ) -> f64 {
        let entry = &self.openings[inlet];
        let (Port::Sea, Port::Compartment(first)) = (if q > 0. {
            (entry.a, entry.b)
        } else {
            (entry.b, entry.a)
        }) else {
            return 0.;
        };
        let head = self.sea_level + entry.wave;
        if self.compartments[first].free_volume() > 1e-10
            || head <= self.surface(first).elevation
            || !self.compartments.iter().any(|c| c.free_volume() > 1e-10)
        {
            return 0.;
        }
        // Полный обход всех отверстий для каждого промежуточного отсека
        // раздувал стоимость при погружении нескольких кромок сразу.
        // Списки смежности сохраняют прежний порядок обхода.
        let OverflowPaths {
            edges,
            parent,
            queue,
        } = paths.get_or_insert_with(|| OverflowPaths::new(self));
        parent.fill(None);
        parent[first] = Some((first, inlet, 1.));
        queue.clear();
        queue.push_back((first, resistance(entry)));
        while let Some((id, r)) = queue.pop_front() {
            for &k in &edges[id] {
                let o = &self.openings[k];
                if (!o.open && !o.cracked) || o.effective_area() <= 0. {
                    continue;
                }
                let (port, sign) = if o.a == Port::Compartment(id) {
                    (o.b, 1.)
                } else if o.b == Port::Compartment(id) {
                    (o.a, -1.)
                } else {
                    continue;
                };
                let Port::Compartment(next) = port else {
                    continue;
                };
                if parent[next].is_some() {
                    continue;
                }
                let c = &self.compartments[next];
                let sill = self.sill(o);
                let downstream = self.level_at(next, self.opening_center(o)).max(sill)
                    + c.air_head(self.is_vented(next), self.rho);
                if downstream >= head {
                    continue;
                }
                let total = r + resistance(o);
                parent[next] = Some((id, k, sign));
                if c.free_volume() <= 1e-10 {
                    queue.push_back((next, total));
                    continue;
                }
                let rate = (2. * GRAVITY * (head - downstream) / total)
                    .sqrt()
                    .min(q.abs());
                let volume = (rate * h).min(c.free_volume());
                self.compartments[next].water += volume;
                if self.inertial {
                    self.refresh_surface(next);
                }
                let mut cursor = next;
                while cursor != first {
                    let Some((prev, edge, direction)) = parent[cursor] else {
                        break;
                    };
                    self.openings[edge].moved += direction * volume / dt;
                    cursor = prev;
                }
                if !self.openings[k].first_flow && volume > 1e-12 {
                    self.openings[k].first_flow = true;
                    self.history.push((
                        self.time,
                        format!(
                            "Подпор через «{}» → {}",
                            self.openings[k].name, self.compartments[next].name
                        ),
                    ));
                }
                return volume.copysign(q);
            }
        }
        0.
    }
}
