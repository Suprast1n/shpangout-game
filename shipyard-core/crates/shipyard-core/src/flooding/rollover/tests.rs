use super::*;
use crate::flooding::{Opening, OpeningKind, Port};

fn room(up: Vec3, volume: f64) -> FloodingNetwork {
    let mut net = FloodingNetwork::new(0.);
    net.spatial = true;
    net.current_feedback = true;
    net.inertial = true;
    net.flow_floor = Some(0.);
    net.distributed_inertia = true;
    net.large_angles = true;
    net.up = up;
    net.add_compartment(
        Compartment::new("Трюм", 4., 2., 0., 3.)
            .at_x(-2.)
            .with_water(volume),
    );
    net.step(1. / 120.);
    net
}

#[test]
fn tangent_matches_volume_preserving_centroid_derivative() {
    for up in [Vec3::y(), -Vec3::z(), Vec3::new(0.5, -1., -0.8).normalize()] {
        for v in [0.2, 6., 16., 23.7] {
            let n = room(up, v);
            let c = &n.compartments[0];
            let b = c.mobility(up, c.water_surface(up).elevation);
            for axis in [Vec3::x(), Vec3::y(), Vec3::z()] {
                let d = up.cross(&axis);
                let delta = 1e-5;
                let x = c.water_surface((up + delta * d).normalize()).centroid;
                let y = c.water_surface((up - delta * d).normalize()).centroid;
                assert!(
                    ((x - y) / (2. * delta) + b * d).norm() < 1e-5,
                    "{up} {v} {axis}"
                );
            }
        }
    }
}

#[test]
fn closed_sweep_has_correct_volume_depth_and_inertia() {
    for v in [0.1, 6., 12., 23.9] {
        let mut n = room(Vec3::y(), v);
        for k in 0..=48 {
            let phi = k as f64 * std::f64::consts::TAU / 48.;
            let normal = Vec3::new(0.1 * (2. * phi).sin(), phi.cos(), -phi.sin()).normalize();
            n.turning.0[0].as_mut().unwrap().n = normal;
            n.refresh_surfaces();
            let geom = n.water_triangles();
            let mut volume = 0.;
            let mut centroid = Vec3::zeros();
            let mut lid = 0.;
            for tri in geom.chunks_exact(3) {
                let [a, b, c] = [tri[0].position, tri[1].position, tri[2].position];
                let dv = a.dot(&b.cross(&c)) / 6.;
                volume += dv;
                centroid += dv * (a + b + c) / 4.;
                if tri[0].uv[1] != 1.5 {
                    continue;
                }
                let area = 0.5 * (b - a).cross(&(c - a)).norm();
                for vertex in tri {
                    let distance = vertex.uv[0] as f64;
                    lid += area * distance / 3.;
                    let bottom = vertex.position - normal * distance;
                    let edge = [
                        2. - bottom.x.abs(),
                        1. - bottom.y.abs(),
                        1.5 - (bottom.z - 1.5).abs(),
                    ];
                    assert!(edge.into_iter().fold(f64::INFINITY, f64::min).abs() < 2e-6);
                }
            }
            // Из трюма лучи, продолженные вверх, иногда попадают в борт
            // ниже зеркала. Интеграл по одному зеркалу тогда меньше объёма.
            assert!(lid > 0. && lid <= v + 1e-5);
            assert!((volume - v).abs() < 1e-7, "{v} {phi} {volume}");
            assert!((centroid / v - n.surface(0).centroid).norm() < 1e-7);
            let j = n.floor_inertia_at(0, Vec3::zeros()).unwrap();
            assert!(j.iter().all(|x| x.is_finite() && *x > 0.));
        }
    }
}

#[test]
fn moving_water_does_not_stop_on_the_side_or_the_ceiling() {
    let mut final_y = [0.; 2];
    for (i, s) in [-1., 1.].into_iter().enumerate() {
        let mut n = room(s * Vec3::y(), 6.);
        for k in 1..=240 {
            let a = std::f64::consts::FRAC_PI_2 * (k as f64 / 240.);
            n.up = Vec3::new(0., s * a.cos(), -a.sin());
            n.step(1. / 120.);
            assert_eq!(n.total_water(), 6.);
        }
        let (p, l) = n.turning_momentum(0).unwrap();
        assert!(p.norm() > 0.1 && l.norm() > 0.1);
        final_y[i] = n.surface(0).centroid.y;
        n.up = -Vec3::z();
        n.run(32., 1. / 120.);
        assert!((n.surface(0).centroid.z - 2.625).abs() < 1e-6);
    }
    assert!(final_y[0].abs() > 1e-6 && (final_y[0] + final_y[1]).abs() < 1e-7);
}

#[test]
fn a_window_near_the_ceiling_drains_only_when_submerged() {
    for up in [-Vec3::z(), Vec3::y()] {
        let mut n = room(up, 6.);
        n.sea_level = -10.;
        let mut o = Opening::new(
            "Окно",
            Port::Compartment(0),
            Port::Sea,
            0.04,
            2.4,
            OpeningKind::Window,
        );
        o.span = 0.2;
        o.xy = Some([0., -1.]);
        n.add_opening(o);
        n.step(1. / 120.);
        let q = n.openings[0].moved;
        assert!(q > 0. && (6. - q / 120. - n.total_water()).abs() < 1e-10);
        let jet = n.jet(&n.openings[0]).unwrap();
        assert!(jet.velocity.y < 0. && jet.seconds.is_finite());
        n.openings[0].xy = Some([0., 1.]);
        n.openings[0].z = 0.3;
        n.step(1. / 120.);
        assert_eq!(n.openings[0].moved, 0.);
    }
}

#[test]
fn closing_the_last_gap_keeps_the_reaction_finite_and_the_impulse_balanced() {
    // Поступление задано с нулевым относительным импульсом.
    let mut net = room(Vec3::y(), 22.);
    net.wall_contact = true;
    let h = 1. / 120.;
    let mut sum = Vec3::zeros();
    let mut angular = Vec3::zeros();
    let pivot = Vec3::new(0.1, -0.5, 2.);
    let mut hit = false;
    for i in 0..=240 {
        net.compartments[0].water = 22. + i as f64 / 120.;
        let phi = i as f64 / 180.;
        net.up = Vec3::new(0., phi.cos(), -phi.sin());
        net.step(h);
        let (p, l) = net.turning_momentum(0).unwrap();
        let (f, m) = net.current_load_at(pivot);
        sum += f * h;
        angular += m * h;
        assert!((sum + p).norm() < 1e-8);
        assert!((angular + l - pivot.cross(&p)).norm() < 1e-8);
        for x in net.turning_contacts() {
            assert!(x.area > 0. && x.pressure.is_finite() && x.pressure >= 0.);
            assert!((x.pressure * x.area * h - x.impulse).abs() < 1e-9);
            hit |= x.face == 5 && x.impulse > 0.;
        }
    }
    assert!(hit && net.turning_contacts().is_empty());
    assert_eq!(
        net.turning_momentum(0),
        Some((Vec3::zeros(), Vec3::zeros()))
    );
}

#[test]
fn contact_at_rest_has_no_dynamic_pressure_or_extra_weight() {
    for v in [0.01, 6., 12., 23.999, 24.] {
        let mut net = room(-Vec3::z(), v);
        net.wall_contact = true;
        net.step(1. / 120.);
        assert!(net.turning_contacts().is_empty());
        assert_eq!(
            net.current_load_at(Vec3::zeros()),
            (Vec3::zeros(), Vec3::zeros())
        );
    }
}
