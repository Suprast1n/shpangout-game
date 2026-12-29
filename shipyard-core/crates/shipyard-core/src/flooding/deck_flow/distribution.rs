//! Распределение воды на детальном настиле. Летящие порции учитывает мир отдельно.
use super::{FloodingNetwork, Floor, Vec3};
use crate::simulation::box_inertia;

impl Floor {
    /// Доля каждого столба по левую сторону Y = 0. На самой оси
    /// используем ту же постоянную внутри участка глубину, что и при расчёте ЦТ.
    pub(in crate::flooding) fn port_volume(&self, i: usize) -> Option<f64> {
        let p = self.patch(i)?;
        let mut v = 0.;
        for k in p.range() {
            let t = &self.tiles[k];
            v += self.water[k].v * (0.5 - t.center.y / t.size[1]).clamp(0., 1.);
        }
        Some(v)
    }
}

impl FloodingNetwork {
    /// Диагональ тензора воды на настиле помещения i относительно заданной
    /// точки в судовой СК, кг·м². Для обычного графа расчёт остаётся в мире.
    pub fn floor_inertia_at(&self, i: usize, origin: Vec3) -> Option<Vec3> {
        let f = &self.deck_flow;
        let mut inertia = Vec3::zeros();
        for k in f.patch(i)?.range() {
            let v = f.water[k].v;
            if v <= 0. {
                continue;
            }
            let t = &f.tiles[k];
            let h = v / t.area;
            let m = self.rho * v;
            let r = t.center + Vec3::z() * (0.5 * h) - origin;
            inertia += box_inertia(m, t.size[0], t.size[1], h)
                + Vec3::new(
                    r.y * r.y + r.z * r.z,
                    r.x * r.x + r.z * r.z,
                    r.x * r.x + r.y * r.y,
                ) * m;
        }
        Some(inertia)
    }
}
