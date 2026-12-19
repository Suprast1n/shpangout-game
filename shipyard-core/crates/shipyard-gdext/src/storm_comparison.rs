//! Телеметрия сравнительного прогона, не часть физического состояния или replay.
use shipyard_core::simulation::ShipWorld;

#[derive(Default)]
pub(crate) struct StormMetrics {
    pub heel: f64,
    pub trim: f64,
    pub water_peak: f64,
    pub water_now: f64,
    pub stop: &'static str,
    submerged_ticks: u64,
    enclosed: f64,
}

impl StormMetrics {
    pub fn new(world: &ShipWorld) -> Self {
        let mut m = Self { enclosed: world.hull.enclosed_volume(), ..Self::default() };
        m.sample(world);
        m.submerged_ticks = 0;
        m
    }

    pub fn sample(&mut self, w: &ShipWorld) {
        let (heel, trim) = w.attitude();
        let water = w.flooding.as_ref().map_or(0.0, |net| net.total_water());
        if !heel.is_finite() || !trim.is_finite() || !water.is_finite()
            || !w.body.position.iter().all(|v| v.is_finite())
        {
            self.stop = "invalid";
            return;
        }
        self.heel = self.heel.max(heel.to_degrees().abs());
        self.trim = self.trim.max(trim.to_degrees().abs());
        self.water_now = water;
        self.water_peak = self.water_peak.max(water);
        if w.debris.is_some() {
            self.stop = "broken";
            return;
        }
        // Критерий окончания опыта, не новая модель затопления. Краткое
        // накрытие гребнем не считается: весь исходный корпус должен
        // непрерывно быть под средней водой не менее пяти секунд.
        let fully_submerged = self.enclosed > 0.0 && w.last_hydro.volume > 0.98 * self.enclosed && {
            let origin = w.origin_world();
            let up = w.body.up_in_body();
            w.hull.frames.iter().all(|f| f.section.iter().all(|p|
                origin.z + up.x*f.station + up.y*p.x + up.z*p.y < w.water_level))
        };
        self.submerged_ticks = if fully_submerged { self.submerged_ticks + 1 } else { 0 };
        if self.submerged_ticks as f64 * w.clock.dt >= 5.0 {
            self.stop = "submerged";
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use shipyard_core::{geometry::Hull, hydrostatics::{IntegrationRule, MassProperties}};
    
    #[test]
    fn shorter_run_keeps_peak_and_stops_after_sustained_immersion() {
        let mut w = ShipWorld::at_equilibrium(
            Hull::barge("Проба",20.,6.,3.,5),MassProperties::new(123000.,1.5),
            1025.,1./120.,IntegrationRule::Trapezoid,
        ).unwrap();
        let orig = w.body.orientation;
        let mut m = StormMetrics::new(&w);
        w.body.angular_velocity.x = 1.0;
        w.body.integrate(0.25, shipyard_core::hydrostatics::Vec3::zeros(), shipyard_core::hydrostatics::Vec3::zeros());
        m.sample(&w);
        w.body.orientation = orig;
        m.sample(&w);
        assert!(m.heel > 10.);
        let z = w.body.position.z;
        w.body.position.z -= 20.;
        w.last_hydro.volume = w.hull.enclosed_volume();
        for _ in 0..300 { m.sample(&w); }
        assert_eq!(m.stop,"");
        w.body.position.z = z;
        m.sample(&w);
        w.body.position.z -= 20.;
        for _ in 0..599 { m.sample(&w); }
        assert_eq!(m.stop,"");
        m.sample(&w);
        assert_eq!(m.stop,"submerged");
    }
}
