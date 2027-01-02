use super::*;
use crate::{
    flooding::{Opening, OpeningKind, Port, Pump, SteelPanel},
    GRAVITY,
};

const DT: f64 = 1. / 120.;
fn tanks() -> FloodingNetwork {
    let mut n = FloodingNetwork::new(0.);
    n.spatial = true;
    for x in [-2., 0.] {
        n.add_compartment(Compartment::new("Трюм", 2., 2., 0., 2.).at_x(x));
    }
    n
}

#[test]
fn wet_and_dry_parts_split_at_the_bulkhead_and_update_pressure_immediately() {
    let mut n = tanks();
    n.compartments[0].water = 4.;
    let mut seam = Opening::new(
        "Шов",
        Port::Compartment(0),
        Port::Compartment(1),
        0.008,
        0.004,
        OpeningKind::BulkheadRupture,
    )
    .closed();
    seam.xy = Some([0., 0.]);
    seam.span = 0.008;
    seam.patch_factor = 0.;
    let k = n.add_opening(seam);
    n.panels.push(SteelPanel::new(k, None, 0, 2., 0.6, 0.01));
    n.step(DT);
    let load = n.panels[0].pressure_pa;
    assert!((load - n.rho * GRAVITY * 0.25).abs() < 1e-8);
    // Влажный участок в двух помещениях, верхний целиком в сухом воздухе.
    let strips = [
        (Vec3::new(-0.2, 0., 0.25), Vec3::x() * 0.4, 0.08),
        (Vec3::new(-1., 1., 1.5), -Vec3::y() * 0.08, 0.06),
    ];
    for _ in 0..2 {
        n.displace_shell(strips.into_iter());
        n.step(DT);
        assert!((n.compartments[0].volume() - 7.90).abs() < 1e-12);
        assert!((n.compartments[1].volume() - 7.96).abs() < 1e-12);
        assert!((n.shell_storage().1 - 0.01).abs() < 1e-12);
        assert!((n.surface(0).elevation - 1.01).abs() < 1e-12);
        assert!((n.panels[0].pressure_pa - load * 1.01_f64.powi(2)).abs() < 1e-8);
        assert_eq!(n.total_water(), 4.);
        assert_eq!(n.compartments[1].water, 0.);
        assert!(n.balance.residual().abs() < 1e-12);
    }
    // Сохраняем один и тот же объём при крене и дифференте.
    n.up = Vec3::new(0.1, 0.3, 1.).normalize();
    n.refresh_surfaces();
    let c = &n.compartments[0];
    assert!((c.below(n.up, n.surface(0).elevation) - 4.).abs() < 1e-9);
}

#[test]
fn sealed_full_room_releases_stroke_only_after_pumping() {
    let mut n = tanks();
    n.compartments[0].water = 8.;
    n.displace_shell([(Vec3::new(-1., 0., 0.), Vec3::z() * 0.15, 0.03)].into_iter());
    n.step(DT);
    assert_eq!(n.shell_storage().0, 0.);
    assert_eq!(n.total_water(), 8.);
    let mut pump = Pump::new("Осушение", 0, Port::Sea, 0.12, 100.);
    pump.on = true;
    n.power_budget_w = 200.;
    n.add_pump(pump);
    for _ in 0..60 {
        n.step(DT);
        assert!(n.compartments[0].water <= n.compartments[0].volume());
        assert!(n.balance.residual().abs() < 1e-10);
    }
    assert!((n.total_water() - 7.94).abs() < 1e-9);
    assert!((n.shell_storage().0 - 0.03).abs() < 1e-10);
}

#[test]
fn dry_above_water_dent_compresses_air_without_inventing_head() {
    let mut n = tanks();
    n.compartments[0] = n.compartments[0].clone().sealed().with_water(2.);
    n.displace_shell([(Vec3::new(-1., 1., 1.6), -Vec3::y() * 0.08, 0.04)].into_iter());
    n.step(DT);
    let c = &n.compartments[0];
    assert!((c.level() - 0.5).abs() < 1e-12);
    assert!((c.air_volume() - 5.96).abs() < 1e-12);
    assert!(c.air_head(false, n.rho) > 0.);
    assert_eq!(n.total_water(), 2.);
}

#[test]
fn shell_raise_drives_flow_only_through_open_sill() {
    let mut n = tanks();
    n.compartments[0].water = 4.;
    let mut gate = Opening::new(
        "Порог",
        Port::Compartment(0),
        Port::Compartment(1),
        0.002,
        1.005,
        OpeningKind::Door,
    )
    .closed();
    gate.xy = Some([0., 0.]);
    n.add_opening(gate);
    n.displace_shell([(Vec3::new(-1., 0., 0.), Vec3::z() * 0.1, 0.04)].into_iter());
    n.step(DT);
    assert_eq!(n.compartments[1].water, 0.);
    n.openings[0].open = true;
    n.step(DT);
    assert!(n.compartments[1].water > 0.);
    assert!((n.total_water() - 4.).abs() < 1e-11);
}

#[test]
fn lower_deck_cuts_the_sweep_and_only_wet_metal_raises_a_thin_layer() {
    let mut n = FloodingNetwork::new(0.);
    n.spatial = true;
    // Наклонный борт занимает часть ширины на плане. Между дном и
    // верхним помещением 0,1 м непроницаемого настила.
    for z in [0., 1.1] {
        let mut c = Compartment::new("Ярус", 2., 1., z, 1.).at_x(-1.);
        c.plan_breadth = Some(2.);
        n.add_compartment(c);
    }
    n.compartments[0].water = 0.036;
    // Пятно площадью 0,2 м² поднимается на 4 см. Из них 2 см мокрые.
    n.displace_shell(
        [
            (Vec3::new(0., 0.6, 0.), Vec3::z() * 0.04, 0.008),
            (Vec3::new(0., 0.6, 0.9), Vec3::z() * 0.3, 0.03),
        ]
        .into_iter(),
    );
    n.step(DT);
    assert!((n.compartments[0].level() - 0.02).abs() < 1e-10);
    assert!((n.compartments[0].volume() - 1.982).abs() < 1e-10);
    assert!((n.compartments[1].volume() - 1.99).abs() < 1e-10);
    assert_eq!(n.compartments[1].water, 0.);
    assert_eq!(n.total_water(), 0.036);
    assert!((n.shell_storage().1 - 0.002).abs() < 1e-10);
}

#[test]
fn replacing_the_sweep_clears_the_previous_footprint() {
    let mut n = tanks();
    n.compartments[0].water = 4.;
    n.compartments[1].water = 4.;
    for x in [-1., 1.] {
        n.displace_shell([(Vec3::new(x, 0., 0.), Vec3::z() * 0.1, 0.04)].into_iter());
        n.step(DT);
        assert!((n.shell_storage().0 - 0.04).abs() < 1e-12);
    }
    assert_eq!(n.compartments[0].level(), 1.);
    assert!((n.compartments[1].level() - 1.01).abs() < 1e-12);
    n.displace_shell(std::iter::empty());
    n.step(DT);
    assert_eq!(n.compartments[1].level(), 1.);
    assert_eq!(n.shell_storage(), (0., 0.));
    assert_eq!(n.total_water(), 8.);
}

#[test]
fn compression_uses_only_the_excess_and_transmits_it_to_the_partition() {
    let mut n = tanks();
    n.compartments[0].water = 7.999;
    let mut seam = Opening::new(
        "Шов",
        Port::Compartment(0),
        Port::Compartment(1),
        0.016,
        0.004,
        OpeningKind::BulkheadRupture,
    )
    .closed();
    seam.span = 0.008;
    seam.xy = Some([0., 0.]);
    seam.patch_factor = 0.;
    let k = n.add_opening(seam);
    n.panels.push(SteelPanel::new(k, None, 0, 2., 0.5, 0.04));
    let strip = (Vec3::new(-1., 0., 0.), Vec3::z() * 0.02, 0.0011);
    let volume = 0.0001;
    let expected =
        volume / (7.999 / 2.2e9 + 4. * 0.5_f64.powi(4) / (60. * 210e9 * 0.04_f64.powi(3)));
    let work = n.lock_work([strip].into_iter(), std::iter::empty(), DT);
    assert_eq!(work(0.9), 0.);
    assert!((work(1.) - 0.5 * volume * expected).abs() < 1e-8);
    n.displace_shell([strip].into_iter());
    n.prepare_lock(DT);
    n.step(DT);
    assert!((n.panels[0].pressure_pa - n.rho * GRAVITY - expected).abs() < 1e-4);
    assert_eq!(n.total_water(), 7.999);
    assert_eq!(n.compartments[1].water, 0.);
}

#[test]
fn open_top_and_wet_deck_cannot_hold_an_excess_pressure() {
    let mut n = tanks();
    n.compartments[0].water = 8.;
    n.compartments[1].water = 8.;
    n.compartments[1].weather_deck = true;
    n.add_opening(Opening::new(
        "Борт",
        Port::Compartment(0),
        Port::Sea,
        1.,
        2.,
        OpeningKind::Gunwale,
    ));
    let strips = [
        (Vec3::new(-1., 0., 0.), Vec3::z() * 0.1, 0.01),
        (Vec3::new(1., 0., 0.), Vec3::z() * 0.1, 0.01),
    ];
    assert_eq!(
        n.lock_work(strips.into_iter(), std::iter::empty(), DT)(1.),
        0.
    );
    n.displace_shell(strips.into_iter());
    n.prepare_lock(DT);
    assert_eq!(n.lock_report(), (0., 0.));
}
