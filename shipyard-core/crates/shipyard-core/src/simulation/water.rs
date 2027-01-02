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

/// Отметка в мировой точке. Одно поле для гидростатики, проёмов, слемминга и вида.
pub(super) fn surface(
    sea: &crate::hydrostatics::SeaSurface, waves: Option<&WaveField>,
    grid: Option<&LocalWater>, x: f64, y: f64, t: f64,
) -> f64 {
    let base = waves.map_or_else(|| sea.elevation(x), |f| f.elevation(x, y, t));
    base + grid.map_or(0., |g| g.sample(x, y))
}

pub(super) fn offshore(mut field: WaveField) -> WaveField {
    for c in &mut field.components {
        c.steepness = 0.;
    }
    if field.components.len() < 8 {
        return field;
    }
    let energy = field.m0();
    let mean = field.components.iter().fold([0., 0.], |[x, y], c| {
        let e = c.amplitude.powi(2);
        [x + e * c.direction.cos(), y + e * c.direction.sin()]
    });
    let angle = mean[1].atan2(mean[0]);
    let phase = field.components[1].phase;
    // Убираем общий период равноотстоящих частот. Фазы заданы seed спектра.
    let spacing = field.components[1].omega - field.components[0].omega;
    field.components.truncate(26);
    let factor = (0.88 * energy / field.m0().max(1e-20)).sqrt();
    for c in &mut field.components {
        c.amplitude *= factor;
        c.omega += spacing.min(0.5 * c.omega).max(0.) * 0.32 * c.phase.sin();
        c.wavenumber = c.omega * c.omega / crate::GRAVITY;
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
            grid.added_monitor = self.slam_monitor.is_none();
            if grid.added_monitor {
                self.slam_monitor = Some(SlamMonitor::new(&self.hull));
            }
            self.wave_field = grid.original.clone().map(offshore);
            self.local_water = Some(grid);
        } else if let Some(grid) = self.local_water.take() {
            self.wave_field = grid.original;
            self.water_traffic = None;
            if grid.added_monitor && self.wake_run.is_none() {
                self.slam_monitor = None;
            }
        }
        if let Some(m) = &mut self.slam_monitor {
            m.reset_contact();
        }
    }

    pub fn switch_detailed_water(&mut self, active: bool) {
        if active {
            self.switch_water(true);
        }
        if let Some(mut grid) = self.local_water.take() {
            grid.set_detail(active, self);
            self.local_water = Some(grid);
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

    pub fn surface_at(&self, x: f64, y: f64, t: f64) -> f64 {
        surface(&self.sea, self.wave_field.as_ref(), self.local_water.as_ref(), x, y, t)
    }

    /// Длина струи за бортом до встречи с видимой волной в момент отрисовки.
    pub fn flood_mesh_vertices(&self) -> Option<Vec<crate::flooding::WaterVertex>> {
        self.projected_flood_mesh(|_| None)
    }

    pub fn projected_flood_mesh(
        &self,
        side_y: impl Fn(&crate::flooding::Opening) -> Option<f64>,
    ) -> Option<Vec<crate::flooding::WaterVertex>> {
        let net = self.flooding.as_ref()?;
        let origin = self.origin_world();
        let hold = super::HoldZones::for_hull(&self.hull).map(|zones| {
            let up = self.body.orientation.inverse_transform_vector(&Vec3::z());
            (zones.floor_z, up)
        });
        Some(net.projected_triangles(
            Some(|p: Vec3| {
                let world = origin + self.body.orientation.transform_vector(&p);
                world.z - self.water_level - self.surface_at(world.x, world.y, self.clock.time())
            }),
            side_y,
            hold,
            Some(&self.hull),
            Some(&|p| self.shell_damage.displacement(p)),
        ))
    }

    /// Для ряби в месте падения используем тот же перенос кромки, что для меша.
    pub fn visible_streams(
        &self,
        mut visit: impl FnMut(&crate::flooding::Opening, Option<crate::flooding::WaterJet>),
    ) {
        if let Some(net) = &self.flooding {
            net.indexed_streams(
                Some(&|p| self.shell_damage.displacement(p)),
                Some(&self.hull),
                |_, o, j| visit(o, j),
            );
        }
    }

    pub fn local_height(&self, x: f64, y: f64) -> f64 {
        self.local_water
            .as_ref()
            .map_or(0., |grid| grid.sample(x, y))
    }

    pub(super) fn finish_water_tick(&mut self) {
        if let Some(g) = &mut self.local_water {
            let stride = (1. / (15. * self.clock.dt)).round().max(1.) as u64;
            g.blend_to(((self.clock.tick % stride) + 1) as f64 / stride as f64);
        }
    }

    // Портовый пароход идёт по расписанию. Его меш уже имеет масштаб 1:5.
    // Крен, дифферент и вертикальная качка свободны, как у мерной баржи.
    fn traffic_body(&self) -> Option<Box<Self>> {
        let mut hull = crate::geometry::preset("Лайнер · 270 м")?;
        for frame in &mut hull.frames {
            frame.station *= 0.2;
            for p in &mut frame.section {
                p.x *= 0.2;
                p.y *= 0.2;
            }
        }
        let mass = self.rho * hull.enclosed_volume() * 0.72;
        let mut w = Self::at_equilibrium(
            hull,
            MassProperties::new(mass, 1.52),
            self.rho,
            self.clock.dt,
            self.rule,
        )
        .ok()?;
        w.damping.linear.z = Damping::heave_fraction(mass, self.rho, 245., 0.26);
        w.damping.angular = Vec3::new(mass * 3., mass * 145., 0.);
        w.body.position.z += self.water_level;
        w.water_level = self.water_level;
        Some(Box::new(w))
    }

    fn prepare_traffic(&mut self) {
        let Some(route) = self.traffic_wake else {
            return;
        };
        let now = self.clock.time();
        let origin = self.origin_world();
        let Some([x, y]) = route
            .vessel_position(now)
            .filter(|[x, y]| (x - origin.x).abs().max((y - origin.y).abs()) < 320.)
        else {
            self.water_traffic = None;
            return;
        };
        if self.water_traffic.is_none() {
            self.water_traffic = self.traffic_body();
        }
        if let Some(w) = &mut self.water_traffic {
            w.clock.tick = self.clock.tick;
            w.coastal_current = self.coastal_current;
            let [u, v] = route.direction;
            let yaw = v.atan2(u);
            w.body.orientation =
                UnitQuaternion::from_axis_angle(&Vec3::z_axis(), yaw - w.heading())
                    * w.body.orientation;
            let o = w.origin_world();
            w.body.position.x += x - o.x;
            w.body.position.y += y - o.y;
            w.body.velocity.x = route.speed * u;
            w.body.velocity.y = route.speed * v;
            w.body.angular_velocity.z = 0.;
        }
    }

    pub(super) fn prepare_water(&mut self) {
        if self.local_water.is_some() && self.wake_run.is_none() {
            self.prepare_traffic();
        }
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
            grid.blend_to((self.clock.tick % stride) as f64 / stride as f64);
            if self.clock.tick % stride == 0 {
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
                    self.wake_run
                        .as_ref()
                        .map(|r| &r.receiver)
                        .or(self.water_traffic.as_deref()),
                    depth,
                    self.clock.dt * stride as f64,
                );
            }
            self.local_water = Some(grid);
        }
        let other = self
            .wake_run
            .as_mut()
            .map(|r| &mut r.receiver)
            .or(self.water_traffic.as_deref_mut());
        if let Some(r) = other {
            // Оба корпуса читают один срез. Передаём владение без копирования карты.
            r.wave_field.clone_from(&self.wave_field);
            r.sea = self.sea;
            r.local_water = self.local_water.take();
            let blend = r.local_water.as_ref().map_or(0., |g| g.blend);
            r.step_body();
            self.local_water = r.local_water.take();
            if let Some(run) = &mut self.wake_run {
                let [x, y] = run.probe;
                run.elevation = self.local_water.as_ref().map_or(0., |g| g.sample(x, y));
                if run.arrival.is_none() && run.elevation.abs() >= 0.01 {
                    run.arrival = Some(self.clock.time() + self.clock.dt);
                }
                run.max_height = run.max_height.max(run.elevation.abs());
                run.max_heel = run.max_heel.max(run.receiver.attitude().0.abs());
            }
            if let Some(g) = &mut self.local_water {
                g.blend_to(blend);
            }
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
