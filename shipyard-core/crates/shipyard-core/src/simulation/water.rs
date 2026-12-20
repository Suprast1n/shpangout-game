//! Общая вода. Буксировочная проба задаёт только горизонтальный ход и курс.
//! Вертикальная качка, дифферент и крен вычисляются обычным интегратором.
use super::{Damping, ShipWorld, SlamMonitor};
use crate::{
    geometry::Hull,
    hydrostatics::{MassProperties, Vec3},
    wave::{local::LocalWater, WaveComponent, WaveField},
};
use nalgebra::UnitQuaternion;

#[derive(Clone, Debug, PartialEq)]
pub struct WakeRun {
    pub receiver: ShipWorld,
    pub depth: f64,
    pub speed: f64,
    pub arrival: Option<f64>,
    pub max_heel: f64,
    pub max_height: f64,
    pub elevation: f64,
    pub probe: [f64; 2],
}

pub(super) fn offshore(mut field: WaveField) -> WaveField {
    if field.components.len() < 8 {
        return field;
    }
    let energy = field.m0();
    let angle = field.components[0].direction;
    let phase = field.components[1].phase;
    field.components.truncate(26);
    let factor = (0.88 * energy / field.m0().max(1e-20)).sqrt();
    for c in &mut field.components {
        c.amplitude *= factor;
        c.steepness = 0.;
    }
    // 12% дисперсии перераспределяем, сохраняя значительную высоту.
    for (i, (lambda, dir, fraction)) in [
        (183.7, -0.61, 0.065),
        (146.3, -0.38, 0.035),
        (212.9, -0.53, 0.0197),
        (5.71, 0.2, 0.00015),
        (4.33, -0.2, 0.00010),
        (3.23, 0.48, 0.00005),
    ]
    .into_iter()
    .enumerate()
    {
        field.components.push(WaveComponent::from_wavelength(
            lambda,
            angle + dir,
            (2. * energy * fraction).sqrt(),
            0.,
            phase + 2.39996 * i as f64,
        ));
    }
    field
}

impl ShipWorld {
    pub fn switch_water(&mut self, enabled: bool) {
        if enabled == self.local_water.is_some() {
            return;
        }
        if enabled {
            let o = self.origin_world();
            let mut grid = LocalWater::new(o.x, o.y);
            grid.original = self.wave_field.take();
            self.wave_field = grid.original.clone().map(offshore);
            self.local_water = Some(grid);
        } else if let Some(grid) = self.local_water.take() {
            self.wave_field = grid.original;
        }
        if let Some(m) = &mut self.slam_monitor {
            m.reset_contact();
        }
    }

    pub fn start_wake_run(&mut self, depth: f64, speed: f64) -> bool {
        if self.clock.tick != 0
            || self.wake_run.is_some()
            || !(6.0..=500.).contains(&depth)
            || !(0.0..=15.).contains(&speed)
        {
            return false;
        }
        let mass = self.rho * 22. * 6. * 1.4;
        let Ok(mut receiver) = Self::at_equilibrium(
            Hull::barge("Мерная баржа", 22., 6., 3., 11),
            MassProperties::new(mass, 1.9),
            self.rho,
            self.clock.dt,
            self.rule,
        ) else {
            return false;
        };
        let probe = [105., -52.];
        receiver.body.position.x = probe[0];
        receiver.body.position.y = probe[1];
        receiver.damping.linear.z = Damping::heave_fraction(mass, self.rho, 132., 0.22);
        receiver.damping.angular = Vec3::new(280000., 5000000., 0.);
        self.wake_run = Some(Box::new(WakeRun {
            receiver,
            depth,
            speed,
            arrival: None,
            max_heel: 0.,
            max_height: 0.,
            elevation: 0.,
            probe,
        }));
        self.slam_monitor = Some(SlamMonitor::new(&self.hull));
        true
    }

    pub fn local_height(&self, x: f64, y: f64) -> f64 {
        self.local_water
            .as_ref()
            .map_or(0., |grid| grid.sample(x, y))
    }

    pub(super) fn prepare_water(&mut self) {
        if let Some(run) = &mut self.wake_run {
            let t = self.clock.time();
            let ramp = |start: f64, duration: f64| {
                let u = ((t - start) / duration).clamp(0., 1.);
                u * u * (3. - 2. * u)
            };
            let speed = if run.speed == 0. {
                6. + 4. * ramp(9., 6.)
            } else {
                run.speed
            };
            let speed = speed * ramp(0., 4.) * (1. - ramp(28., 10.));
            let yaw = 0.65 * ramp(19., 12.);
            let heading = self.heading();
            self.body.orientation = UnitQuaternion::from_axis_angle(&Vec3::z_axis(), yaw - heading)
                * self.body.orientation;
            self.body.angular_velocity.z = 0.;
            self.body.velocity.x = speed * yaw.cos();
            self.body.velocity.y = speed * yaw.sin();
        }
        if let Some(mut grid) = self.local_water.take() {
            let stride = (1. / (15. * self.clock.dt)).round().max(1.) as u64;
            grid.blend = ((self.clock.tick % stride) + 1) as f64 / stride as f64;
            if self.clock.tick.is_multiple_of(stride) {
                let p = self.origin_world();
                let depth = self.wake_run.as_ref().map_or_else(
                    || {
                        self.coastal_depth
                            .as_ref()
                            .map_or(200., |d| d.chart.depth(p.x, p.y))
                    },
                    |r| r.depth,
                );
                grid.advance(
                    self,
                    self.wake_run.as_ref().map(|r| &r.receiver),
                    depth,
                    self.clock.dt * stride as f64,
                );
            }
            self.local_water = Some(grid);
        }
        if let Some(run) = &mut self.wake_run {
            let [x, y] = run.probe;
            run.elevation = self.local_water.as_ref().map_or(0., |g| g.sample(x, y));
            if run.arrival.is_none() && run.elevation.abs() >= 0.01 {
                run.arrival = Some(self.clock.time());
            }
            run.max_height = run.max_height.max(run.elevation.abs());
            // Оба корпуса читают один срез. Передаём владение без копирования карты.
            let r = &mut run.receiver;
            r.wave_field.clone_from(&self.wave_field);
            r.local_water = self.local_water.take();
            r.step_body();
            self.local_water = r.local_water.take();
            run.max_heel = run.max_heel.max(r.attitude().0.abs());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn offshore_preserves_variance() {
        let w = crate::wave::Spectrum::new(Default::default(), 14., 80000., 42).generate();
        let mixed = offshore(w.clone());
        assert_eq!(mixed.components.len(), 32);
        assert!((mixed.m0() - w.m0()).abs() < 1e-10);
    }
}
