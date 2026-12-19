//! Oscillatory side load from water-particle motion; extra drag only.
use super::RigidBody6;
use crate::{
    geometry::Hull,
    hydrostatics::{submerged_sections, SeaSurface, Vec3, WaterPlane},
    wave::WaveField,
    Result, GRAVITY,
};

const STRIPS: usize = 9;

#[derive(Debug, Clone, Copy, PartialEq, Default)]
struct Strip {
    point: Vec3,
    area: f64,
    draft: f64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct WaveSideLoad {
    strips: [Strip; STRIPS],
    pub last_side_n: f64,
}

impl WaveSideLoad {
    pub fn from_hull(hull: &Hull, plane: &WaterPlane) -> Result<Self> {
        let sections = submerged_sections(hull, plane, &SeaSurface::Calm)?;
        let x0 = sections[0].station;
        let dx = hull.length() / STRIPS as f64;
        let strips = std::array::from_fn(|i| {
            let x = x0 + (i as f64 + 0.5) * dx;
            let j = sections.partition_point(|s| s.station < x);
            let (a, b) = (&sections[j - 1], &sections[j]);
            let t = (x - a.station) / (b.station - a.station);
            let mean = |u: f64, v: f64| u + (v - u) * t;
            let wet_area = mean(a.area(), b.area()).max(0.0);
            let breadth = mean(a.waterline_width(), b.waterline_width()).max(0.0);
            if wet_area <= 1e-8 || breadth < hull.breadth() * 0.035 {
                return Strip::default();
            }
            let z = mean(a.props.centroid.y, b.props.centroid.y);
            let draft = (wet_area / breadth).min(hull.depth() - hull.min_y());
            Strip {
                point: Vec3::new(x, mean(a.props.centroid.x, b.props.centroid.x), z),
                area: dx * draft,
                draft,
            }
        });
        Ok(Self {
            strips,
            last_side_n: 0.0,
        })
    }

    pub(super) fn loads(
        &mut self,
        waves: &WaveField,
        body: &RigidBody6,
        origin: Vec3,
        sea_z: f64,
        time: f64,
        rho: f64,
    ) -> (Vec3, Vec3) {
        let side = body.orientation.transform_vector(&Vec3::y());
        let Some(right) = Vec3::new(side.x, side.y, 0.0).try_normalize(0.1) else {
            self.last_side_n = 0.0;
            return (Vec3::zeros(), Vec3::zeros());
        };
        let mut force = 0.0;
        let mut magnitude = 0.0;
        let mut moment = Vec3::zeros();
        for strip in self.strips.iter().filter(|s| s.area > 0.0) {
            let p = origin + body.orientation.transform_vector(&strip.point);
            let (height, orbit) = waves.horizontal_orbit_at(p.x, p.y, time, (sea_z - p.z).max(0.0));
            let immersion = (sea_z + height - p.z).max(0.0);
            let wet = (immersion / (0.46 * strip.draft).max(0.02)).clamp(0.0, 1.0);
            if wet <= 0.0 {
                continue;
            }
            let arm = p - body.position;
            let vessel = (body.velocity + body.angular_velocity.cross(&arm)).dot(&right);
            let water = right.x * orbit[0] + right.y * orbit[1];
            let relative = water - vessel;
            // Difference from drag in still water, already modeled by the hull.
            let extra = relative * relative.abs() + vessel * vessel.abs();
            let n = 0.19 * rho * strip.area * wet * extra;
            force += n;
            magnitude += n.abs();
            moment += arm.cross(&(right * n));
        }
        let limit = 0.038 * body.mass * GRAVITY;
        let scale = (limit / magnitude.max(1.0)).min(1.0);
        self.last_side_n = force * scale;
        (right * self.last_side_n, moment * scale)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        hydrostatics::{IntegrationRule, MassProperties},
        simulation::ShipWorld,
    };
    use std::f64::consts::{FRAC_PI_2, PI};

    #[test]
    fn side_orbits_push_a_stationary_hull_and_reverse_with_phase() {
        let rho = crate::RHO_SEAWATER;
        let hull = Hull::barge("test", 20.0, 6.0, 3.0, 11);
        let mut reference = ShipWorld::at_equilibrium(
            hull,
            MassProperties::new(rho * 120.0, 1.5),
            rho,
            1.0 / 120.0,
            IntegrationRule::Trapezoid,
        )
        .unwrap();
        let wave = |phase| WaveField::monochromatic(28.0, FRAC_PI_2, 0.32, 0.25, phase);
        reference.set_wave_field(wave(0.0));
        let geometry = WaveSideLoad::from_hull(&reference.hull, &reference.plane_now()).unwrap();
        let mut carried = reference.clone();
        let mut reversed = reference.clone();
        carried.wave_side = Some(geometry.clone());
        reversed.wave_side = Some(geometry);
        reversed.set_wave_field(wave(PI));
        reference.step();
        carried.step();
        reversed.step();
        assert!(carried.body.velocity.y > reference.body.velocity.y + 1e-5);
        assert!(carried.wave_side.as_ref().unwrap().last_side_n > 40.0);
        assert!(reversed.wave_side.as_ref().unwrap().last_side_n < -40.0);
        carried.clear_wave_field();
        carried.step();
        assert_eq!(carried.wave_side.unwrap().last_side_n, 0.0);
    }
}
