//! Разлёт после первого удара потока из люка. Вторичные порции имеют
//! собственную массу, но больше не дробятся при следующем касании.
use super::super::{Tile, MAX_TILES, WALL};
use super::{Drop, Flight, Vec3, WaterVertex};

pub(super) struct Batch {
    pub drops: Vec<Flight>,
    capacity: usize,
}

impl Batch {
    pub fn new(air: usize) -> Self {
        // При перегрузке остаток сразу остаётся в слое. Резервируем
        // половину общего лимита под основной поток и переливы трапа.
        Self {
            drops: vec![],
            capacity: (MAX_TILES / 2).saturating_sub(air),
        }
    }

    /// Возвращаем выброшенный объём и его вертикальный импульс / ρ.
    pub fn eject(
        &mut self,
        target: usize,
        at: Vec3,
        tangent: Vec3,
        speed: f64,
        volume: f64,
        depth: f64,
    ) -> (f64, f64) {
        let fraction = 0.12 * ((speed - 1.5) / 3.).clamp(0., 1.) / (1. + depth / 0.05);
        let v = volume * fraction;
        if v < 1e-8 || self.drops.len() + 2 > self.capacity {
            return (0., 0.);
        }

        // Разные углы вылета у соседних мест удара. Геометрия разлёта
        // воспроизводится без генератора случайных чисел и часов рендера.
        let phase = (at.x * 17.391 + at.y * 11.481 + speed * 7.373).rem_euclid(1.);
        let spread = (at.y * 23.817 - at.x * 13.371 + speed * 3.19).rem_euclid(1.);
        let (sin, cos) = (std::f64::consts::PI * phase).sin_cos();
        // Лишь часть энергии удара возвращается в свободное движение.
        // Встречные компоненты разлёта не создают боковой импульс.
        let launch = 0.45 * speed.min(12.);
        let up = launch * (0.28 + 0.5 * spread);
        let radial = Vec3::new(cos, sin, 0.) * (launch * launch - up * up).sqrt();
        for sign in [-1., 1.] {
            self.drops.push(Flight {
                target,
                axis: 0,
                lip: at,
                v: 0.5 * v,
                speed: 0.,
                g: crate::GRAVITY,
                age: 0.,
                duration: 0.,
                skin: 0.,
                hatch: false,
                drop: Some(Drop {
                    point: at,
                    velocity: tangent + radial * sign + Vec3::z() * up,
                }),
            });
        }
        (v, v * up)
    }
}

impl Flight {
    // Четыре угла в плоскости камеры раскрывает шейдер. Центр,
    // направление движения, радиус и скорость берём из расчёта.
    pub(super) fn draw_spray(&self, out: &mut Vec<WaterVertex>, tile: &Tile) {
        let Some(drop) = self.drop else { return };
        let mut clearance = drop.point.z - tile.center.z;
        for k in 0..2 {
            let offset = drop.point[k] - tile.center[k];
            if tile.near[k + if offset < 0. { 2 } else { 0 }] == WALL {
                clearance = clearance.min(tile.size[k] * 0.5 - offset.abs());
            }
        }
        let radius = (self.v * 0.75 / std::f64::consts::PI)
            .cbrt()
            .min(0.018)
            .min(clearance / 3.);
        if radius < 0.0015 {
            return;
        }
        let axis = drop.velocity.try_normalize(1e-8).unwrap_or_else(Vec3::z);
        let speed = drop.velocity.norm().min(12.) as f32;
        let corner = |x: f32, y: f32| WaterVertex {
            position: drop.point,
            normal: axis,
            uv: [x * radius as f32, 25. + y * (1. + 0.25 * speed)],
        };
        let a = corner(-1., -1.);
        let c = corner(1., 1.);
        out.extend_from_slice(&[a, corner(1., -1.), c, c, corner(-1., 1.), a]);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rebound_preserves_tangential_momentum_and_dissipates_normal_energy() {
        let v = 0.0001;
        let u = Vec3::new(1.3, -0.75, 0.);
        for speed in [1., 1.5, 3., 6., 15.] {
            for depth in [0., 0.05, 0.2] {
                let mut batch = Batch::new(1);
                let (ejected, lift) = batch.eject(0, Vec3::zeros(), u, speed, v, depth);
                if speed <= 1.5 {
                    assert!(batch.drops.is_empty());
                    continue;
                }
                let mut momentum = u * (v - ejected);
                let mut energy = u.norm_squared() * (v - ejected);
                let mut volume = v - ejected;
                for f in &batch.drops {
                    volume += f.v;
                    momentum += f.momentum().0;
                    energy += f.v * f.drop.unwrap().velocity.norm_squared();
                }
                assert!((volume - v).abs() < 1e-14);
                assert!((momentum - u * v - Vec3::z() * lift).norm() < 1e-14);
                let returned = energy - v * u.norm_squared();
                assert!((returned - ejected * (0.45 * speed.min(12.)).powi(2)).abs() < 1e-13);
                assert!(returned < 0.025 * v * speed * speed);
            }
        }
    }

    #[test]
    fn wet_bed_reduces_spray_and_full_budget_deposits_everything() {
        for (depth, expected) in [(0., 0.12), (0.05, 0.06), (0.15, 0.03)] {
            let mut batch = Batch::new(MAX_TILES / 2 - 2);
            let mut hit = || batch.eject(0, Vec3::zeros(), Vec3::zeros(), 8., 0.001, depth);
            assert!((hit().0 - expected * 0.001).abs() < 1e-14);
            assert_eq!(hit(), (0., 0.));
            assert_eq!(batch.drops.len(), 2);
        }
    }
}
