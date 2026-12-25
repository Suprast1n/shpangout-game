//! Пульсации на входе в свободную струю. Все порции одного выпуска
//! имеют равный объём и лежат на одной высоте.
use super::{Flight, Vec3};

fn fluctuation(p: Vec3, t: f64) -> Vec3 {
    // Малые волны наложены на более крупные складки. Фаза непрерывна
    // в координатах корпуса и во времени, в том числе на стыках проёма.
    let warp = (2.31 * p.x + 1.77 * p.y - 2.1 * t).sin();
    let x = 7.24 * p.x + 1.18 * p.y + 3.2 * t + 1.4 * warp;
    let y = 6.43 * p.y - 1.37 * p.x - 3.7 * t + 1.1 * warp;
    let small = 13.97 * p.x - 5.31 * p.y - 5.7 * t;
    Vec3::new(
        x.sin() + 0.48 * small.cos() + 0.32 * y.cos(),
        y.sin() + 0.51 * (x + y).sin() - 0.36 * small.sin(),
        0.,
    )
}

pub(super) fn disperse(batch: &mut [Flight], time: f64, speed: f64) {
    if batch.len() < 2 || speed <= 0. {
        return;
    }
    let count = batch.len() as f64;
    let mut center = Vec3::zeros();
    let mut mean = Vec3::zeros();
    for f in batch.iter_mut() {
        let Some(drop) = &mut f.drop else { return };
        center += f.lip;
        drop.velocity = fluctuation(f.lip, time);
        mean += drop.velocity;
    }
    center /= count;
    mean /= count;
    // Убираем движение выпуска как целого и вращение вокруг вертикали.
    // Это не даёт пульсациям создавать тягу или разворачивать корпус.
    let mut spin = 0.;
    let mut inertia = 0.;
    for f in batch.iter_mut() {
        let Some(drop) = &mut f.drop else { return };
        drop.velocity -= mean;
        let arm = f.lip - center;
        spin += arm.cross(&drop.velocity).z;
        inertia += arm.norm_squared();
    }
    let omega = Vec3::z() * (spin / inertia.max(1e-18));
    let mut energy = 0.;
    let mut peak: f64 = 0.;
    for f in batch.iter_mut() {
        let Some(drop) = &mut f.drop else { return };
        drop.velocity -= omega.cross(&(f.lip - center));
        let vv = drop.velocity.norm_squared();
        energy += vv;
        peak = peak.max(vv);
    }
    // Ограничиваем и среднюю энергию, и скорость отдельной порции.
    // Для крошечного проёма не усиливаем почти однородное поле.
    let scale = speed.min(1.4)
        * (0.5 / (energy / count).sqrt().max(0.65)).min(0.95 / peak.sqrt().max(1e-12));
    for f in batch {
        if let Some(drop) = &mut f.drop {
            drop.velocity *= scale;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flooding::{deck_flow::Floor, Compartment, FloodingNetwork, Port};

    fn emitted(time: f64, speed: f64) -> Floor {
        let mut n = FloodingNetwork::new(0.);
        n.spatial = true;
        n.flow_floor = Some(0.);
        n.ballistic_hatch = true;
        n.add_compartment(Compartment::new("Трюм", 4., 2., 0., 3.).at_x(0.));
        let mut floor = Floor::build(&n, 0.);
        let volume = floor.hatch_drop(
            Port::Compartment(0),
            Vec3::new(2., 0., 2.5),
            [3., 0.4],
            0.006,
            1. / 120.,
            crate::GRAVITY,
            Some((time, speed)),
        );
        assert_eq!(volume, 0.006);
        floor
    }

    #[test]
    fn no_net_thrust_or_torque_and_bounded_kinetic_energy() {
        for speed in [0., 0.08, 0.8, 3.] {
            for t in [0., 0.15, 2.4, 17.9] {
                let f = emitted(t, speed);
                let (p, l) = f.momentum();
                assert!(p.norm() < 1e-14 && l.norm() < 1e-14);
                let mut energy = 0.;
                for drop in &f.air {
                    let u = drop.drop.unwrap().velocity;
                    assert!(u.norm() <= 0.95 * speed.min(1.4) + 1e-12);
                    assert_eq!(u.z, 0.);
                    energy += drop.v * u.norm_squared();
                }
                let rms = (energy / f.air_volume()).sqrt();
                assert!(rms <= 0.5 * speed.min(1.4) + 1e-12);
                assert!(rms >= 0.1 * speed.min(1.4));
            }
        }
    }

    #[test]
    fn neighbours_move_coherently_and_pattern_evolves_with_release_time() {
        let f = emitted(1., 0.4);
        assert_eq!(f, emitted(1., 0.4));
        let later = emitted(1.3, 0.4);
        let next = emitted(1. + 1. / 120., 0.4);
        let change = |b: &Floor| {
            f.air
                .iter()
                .zip(&b.air)
                .map(|(x, y)| (x.drop.unwrap().velocity - y.drop.unwrap().velocity).norm())
                .sum::<f64>()
                / f.air.len() as f64
        };
        assert!(change(&next) < 0.02);
        assert!(change(&later) > 0.1);
        let p = Vec3::new(0.5, 1., 1.);
        assert!((fluctuation(p, 1.) - fluctuation(p + Vec3::x() * 0.001, 1.)).norm() < 0.025);
    }
}
