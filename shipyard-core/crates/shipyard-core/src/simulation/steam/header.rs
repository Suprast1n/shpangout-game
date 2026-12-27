//! Общий паросборник на входе одной машины. Давление квазистационарное.
//! Ветви снабжены обратными клапанами со стороны коллектора.
use super::{work_kj, Line, ShipWorld, SteamPlant, CP, LATENT};

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Inlet {
    /// Избыточное давление у котла.
    pub bar: f64,
    /// Пропускная способность при потере 10% давления, в пересчёте на кВт.
    pub pipe_kw: f64,
    /// Оставшаяся мощность котла после утечек и прочих потребителей.
    pub available_kw: f64,
}

impl Inlet {
    fn supply(&self, bar: f64) -> f64 {
        if self.bar <= bar {
            return 0.;
        }
        let fraction = ((self.bar - bar) / (0.1 * self.bar)).min(1.).sqrt();
        (self.pipe_kw * fraction).min(self.available_kw)
    }
}

/// Ищем наибольшее давление, при котором ещё покрывается запрос машины.
/// На плато расхода оставляем доступную мощность, не обнуляя манометр.
pub fn header_balance(inlets: &[Inlet], request_kw: f64) -> (f64, f64) {
    let supply = |p| inlets.iter().map(|v| v.supply(p)).sum::<f64>();
    let mut high = inlets.iter().map(|v| v.bar).fold(0., f64::max);
    let mut low = 0.;
    let target = request_kw.min(supply(0.));
    if target <= 0. {
        return (high, 0.);
    }
    for _ in 0..48 {
        let mid = (low + high) * 0.5;
        if supply(mid) >= target {
            low = mid;
        } else {
            high = mid;
        }
    }
    (low, target)
}

#[derive(Clone, Debug, PartialEq)]
pub(super) struct Header {
    pub engine: u32,
    pub open: bool,
    pub bar: f64,
    branches: Vec<usize>,
    inlets: Vec<Inlet>,
}

impl Header {
    pub(super) fn build(lines: &[Line]) -> Vec<Self> {
        let mut groups = std::collections::BTreeMap::<u32, Vec<usize>>::new();
        for (i, l) in lines.iter().enumerate().filter(|(_, l)| l.header) {
            groups.entry(l.engine).or_default().push(i);
        }
        groups
            .into_iter()
            .map(|(engine, branches)| Self {
                engine,
                open: true,
                bar: 0.,
                inlets: vec![Inlet::default(); branches.len()],
                branches,
            })
            .collect()
    }
}

impl ShipWorld {
    /// Главный стопорный клапан за коллектором. Не перекрывает течь на подводе.
    pub fn header_order(&mut self, engine: u32, open: bool) -> bool {
        if self.debris.is_some() {
            return false;
        }
        let Some(h) = self.steam.as_mut().and_then(|p| {
            p.headers
                .iter_mut()
                .find(|h| h.engine == engine && h.open != open)
        }) else {
            return false;
        };
        h.open = open;
        true
    }
}

impl SteamPlant {
    pub(super) fn allocate_headers(&mut self, dt: f64) {
        for h in &mut self.headers {
            let request = h
                .branches
                .iter()
                .map(|&i| self.lines[i].request)
                .sum::<f64>();
            for (&i, port) in h.branches.iter().zip(&mut h.inlets) {
                let l = &self.lines[i];
                *port = Inlet::default();
                // Без замкнутого возврата конденсата ветвь не участвует в подаче.
                if !l.open || l.broken || (request > 0. && l.request == 0.) {
                    continue;
                }
                let b = &self.boilers[l.source];
                let thermal = CP * b.water + 0.46 * b.volume * 35.;
                let flash = thermal * (b.temp - 100.).max(0.) / LATENT;
                let usable = (b.water - 0.20 * b.volume * 70.).max(0.);
                // Вода и тепло на осушение уже списаны. Уменьшаем только лимит подачи.
                let rate = (b.volume * 0.014 * (l.upstream / 9.).clamp(0., 1.) - b.aux_rate)
                    .max(0.)
                    .min(usable.min(flash) / dt);
                let work = work_kj(b.temp);
                port.bar = l.upstream;
                port.pipe_kw = l.limit * work;
                port.available_kw = ((rate - b.leak_rate) * work - b.demand).max(0.);
            }
            let (bar, delivered) = header_balance(&h.inlets, if h.open { request } else { 0. });
            h.bar = bar;
            if delivered <= 0. {
                continue;
            }
            // Нормировка устраняет ошибку поиска давления на очень малом ходу.
            let sum = h.inlets.iter().map(|v| v.supply(bar)).sum::<f64>();
            for (&i, port) in h.branches.iter().zip(&h.inlets) {
                let l = &mut self.lines[i];
                if l.request > 0. {
                    let kw = port.supply(bar) * (delivered / sum);
                    // Доля может превышать единицу при подхвате нагрузки соседа.
                    l.fraction = kw / l.request;
                    self.boilers[l.source].demand += kw;
                }
            }
        }
    }

    pub(super) fn header_report(&self) -> Vec<serde_json::Value> {
        self.headers
            .iter()
            .map(|h| {
                let flow = h.branches.iter().map(|&i| self.lines[i].flow).sum::<f64>();
                serde_json::json!({"engine":h.engine,"open":h.open,"bar":h.bar,"flow":flow})
            })
            .collect()
    }
}
