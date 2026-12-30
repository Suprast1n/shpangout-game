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
            let y = super::storage::centroid(&self.storage, k, t, self.water[k].v).y;
            v += self.water[k].v * (0.5 - y / t.size[1]).clamp(0., 1.);
        }
        Some(v)
    }
}

impl FloodingNetwork {
    /// Диагональ тензора воды на настиле помещения i относительно заданной
    /// точки в судовой СК, кг·м². Для обычного графа расчёт остаётся в мире.
    pub fn floor_inertia_at(&self, i: usize, origin: Vec3) -> Option<Vec3> {
        if let Some(n) = self.turning.normal(i) {
            return Some(
                self.compartments[i].clipped_inertia(n, self.surface(i).elevation, origin)
                    * self.rho,
            );
        }
        let f = &self.deck_flow;
        let mut inertia = Vec3::zeros();
        for k in f.patch(i)?.range() {
            let v = f.water[k].v;
            if v <= 0. {
                continue;
            }
            let t = &f.tiles[k];
            let h = f.depth(k);
            let m = self.rho * v;
            let r = super::storage::centroid(&f.storage, k, t, v) - origin;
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

impl Floor {
    /// Импульс и момент относительно начала координат, без плотности.
    /// Летящие порции учитывает stop_floor при их посадке.
    pub(in crate::flooding) fn departing(&self, i: usize) -> Option<(Vec3, Vec3, Vec3)> {
        let patch = self.patch(i)?;
        let mut angular = Vec3::zeros();
        for k in patch.range() {
            let w = self.water[k];
            let t = &self.tiles[k];
            let r = super::storage::centroid(&self.storage, k, t, w.v);
            angular += r.cross(&Vec3::new(w.p[0], w.p[1], 0.));
        }
        Some((
            patch.centroid,
            Vec3::new(patch.p[0], patch.p[1], 0.),
            angular,
        ))
    }
}
