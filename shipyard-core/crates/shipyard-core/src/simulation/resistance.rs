//! Сопротивление целого водоизмещающего корпуса в плоскости горизонта.
use crate::error::Result;
use crate::geometry::{loft, Hull};
use crate::hydrostatics::{Vec3, WaterPlane};

const NU: f64 = 1.19e-6; // м²/с, ориентир для морской воды.
const FORM_CD: f64 = 0.24; // игровое приближение, не коэффициент ITTC.
const CROSS_CD: f64 = 1.0;

/// В старых повторах остались площади при спуске. В новых храним только
/// геометрию теоретической обшивки, общую для всех положений судна.
#[derive(Debug, Clone, PartialEq)]
pub(super) enum Resistance {
    Fixed(HullResistance),
    Live(std::sync::Arc<DragSkin>),
    Distributed(std::sync::Arc<DragSkin>),
}

#[derive(Debug, PartialEq)]
pub(super) struct DragSkin {
    vertices: Vec<Vec3>,
    ring_size: usize,
    panels: Vec<Panel>,
}

#[derive(Debug, PartialEq)]
struct Panel {
    indices: [usize; 3],
    normal: Vec3,
    area: f64,
}

impl DragSkin {
    pub(super) fn new(hull: &Hull) -> Result<Self> {
        let mesh = loft(hull, 48)?;
        let vertices: Vec<Vec3> = mesh.vertices.into_iter().map(Vec3::from).collect();
        let ring_size = vertices.len() / hull.frames.len();
        let mut panels = Vec::with_capacity(mesh.indices.len() / 3);
        for tri in mesh.indices.chunks_exact(3) {
            let indices = [tri[0] as usize, tri[1] as usize, tri[2] as usize];
            let [a, b, c] = indices.map(|i| vertices[i]);
            let cross = (b - a).cross(&(c - a));
            let norm = cross.norm();
            if norm > 2e-12 {
                panels.push(Panel { indices, normal: cross / norm, area: norm * 0.5 });
            }
        }
        Ok(Self { vertices, ring_size, panels })
    }

    /// Отметки воды на шпангоутах берём из расчёта плавучести. Уровень
    /// линейно меняется поперёк сечения и вдоль рёбер между шпангоутами.
    pub(super) fn sample(
        &self, plane: WaterPlane, heights: &[f64], slopes: Option<&[f64]>,
    ) -> HullResistance {
        self.visit_wet(plane, heights, slopes, |_, _, _, _| {})
    }

    fn visit_wet(
        &self, plane: WaterPlane, heights: &[f64], slopes: Option<&[f64]>,
        mut visit: impl FnMut([Vec3; 3], f64, f64, f64),
    ) -> HullResistance {
        let mut model = HullResistance::default();
        let mut distances = Vec::with_capacity(self.vertices.len());
        for (i, ring) in self.vertices.chunks_exact(self.ring_size).enumerate() {
            let offset = plane.offset + heights[i];
            let slope = slopes.map_or(0., |s| s[i]);
            for p in ring {
                distances.push(plane.normal.dot(p) - offset - slope * p.y);
            }
        }
        // Горизонтальные оси курса в СК судна. При крене и дифференте
        // меняются и смоченные площади, и проекции их нормалей.
        let side = plane.normal.cross(&Vec3::x()).try_normalize(1e-9).unwrap_or_else(Vec3::y);
        let forward = side.cross(&plane.normal);
        let mut range = [f64::INFINITY, f64::NEG_INFINITY];
        for panel in &self.panels {
            let d = panel.indices.map(|i| distances[i]);
            if d.iter().all(|&h| h >= 0.) {
                continue;
            }
            let face = panel.indices.map(|i| self.vertices[i]);
            let x = panel.normal.dot(&forward);
            let y = panel.normal.dot(&side);
            let area = if d.iter().all(|&h| h <= 0.) {
                extend_range(&mut range, &face, forward);
                visit(face, panel.area, x, y);
                panel.area
            } else {
                let (poly, count) = clip_at_distances(face, d);
                extend_range(&mut range, &poly[..count], forward);
                let mut area = 0.;
                for i in 1..count - 1 {
                    let part = (poly[i] - poly[0]).cross(&(poly[i + 1] - poly[0])).norm() * 0.5;
                    if part > 0. {
                        visit([poly[0], poly[i], poly[i + 1]], part, x, y);
                    }
                    area += part;
                }
                area
            };
            model.wetted_area += area;
            model.ahead_area += area * x.max(0.).powi(3);
            model.astern_area += area * (-x).max(0.).powi(3);
            model.starboard_area += area * y.max(0.).powi(3);
            model.port_area += area * (-y).max(0.).powi(3);
        }
        model.waterline_length = (range[1] - range[0]).max(0.);
        model
    }
}

/// Горизонтальные силы от напора и трения интегрируем раздельно.
/// Общий коэффициент трения зависит от длины всей смоченной части,
/// которая известна только в конце обхода.
#[derive(Default)]
struct Sum {
    force: Vec3,
    torque: Vec3,
    loss: f64,
}

impl Sum {
    fn add(&mut self, r: Vec3, velocity: Vec3, force: Vec3) {
        self.force += force;
        self.torque += r.cross(&force);
        self.loss -= velocity.dot(&force);
    }
}

impl DragSkin {
    /// Нагрузка относительно опорного ЦТ. При затоплении перенос
    /// к общему ЦТ выполняет только интегратор нагруженного корпуса.
    pub(super) fn distributed(
        &self, world: &super::ShipWorld, levels: &[f64], slopes: Option<&[f64]>,
    ) -> (HullResistance, Vec3, Vec3) {
        let body = &world.body;
        let plane = world.plane_now();
        let bow = body.orientation.transform_vector(&Vec3::x());
        let Some(course) = Vec3::new(bow.x, bow.y, 0.).try_normalize(1e-6) else {
            return (self.sample(plane, levels, slopes), Vec3::zeros(), Vec3::zeros());
        };
        let side = Vec3::z().cross(&course);
        let cg = world.mass.cg();
        let rotation = body.orientation.to_rotation_matrix();
        // Боковая производная при малом угле дрейфа. Масштаб задаёт
        // относительное заглубление, направление обтекания — местный ход.
        let length = world.hull.length().max(1e-6);
        let aft = self.vertices[0].x;
        let keel = world.hull.min_y();
        let draft = (world.draft().min(world.hull.depth()) - keel).max(0.);
        let slope = (std::f64::consts::TAU * draft / length).min(1.);
        let mut pressure = Sum::default();
        let mut friction = Sum::default();
        let model = self.visit_wet(plane, levels, slopes, |face, area, nx, ny| {
            // Трёхточечная квадратура степени 2. Вершины относятся
            // к мокрому треугольнику, включая новые точки на ватерлинии.
            let base = (face[0] + face[1] + face[2]) / 6. - cg;
            let coefficient = -0.5 * world.rho * (area / 3.);
            let cx = FORM_CD * nx.abs().powi(3);
            let cy = CROSS_CD * ny.abs().powi(3);
            for p in face {
                let arm = base + p * 0.5;
                let r = rotation * arm;
                let travel = body.velocity - world.current_at(body.position + r);
                let velocity = travel + body.angular_velocity.cross(&r);
                let u = velocity.dot(&course);
                let v = velocity.dot(&side);
                let axial = course * (coefficient * u.abs() * u);
                friction.add(r, velocity, axial);
                let mut load = Vec3::zeros();
                if u * nx > 0. {
                    load += axial * cx;
                }
                if v * ny > 0. {
                    // При чистом вращении продольного набегающего потока
                    // нет. На заднем ходу разворачивается и вес по длине.
                    let advance = travel.dot(&course);
                    let x = ((arm.x + cg.x - aft) / length).clamp(0., 1.);
                    let downstream = if advance > 0. { 1. - x } else { x };
                    let drift = slope * ny.abs() * 3. * downstream.powi(2) * advance.abs();
                    load += side * (coefficient * (cy * v.abs() + drift) * v);
                }
                pressure.add(r, velocity, load);
            }
        });
        let cf = model.friction_coefficient(world.velocity_through_water().dot(&course));
        let force = pressure.force + friction.force * cf;
        let torque = pressure.torque + friction.torque * cf;
        // Ограничиваем общий импульс по работе сопротивления. Раздельное
        // обрезание компонент нарушило бы равновесие пары сил при вращении.
        let loss = pressure.loss + cf * friction.loss;
        let rate = force.norm_squared() / body.mass
            + torque.dot(&(body.inv_inertia_world() * torque));
        let scale = if rate > 0. {
            (0.5 * loss / (world.clock.dt * rate)).clamp(0., 1.)
        } else {
            1.
        };
        (model, force * scale, torque * scale)
    }
}

fn extend_range(range: &mut [f64; 2], points: &[Vec3], axis: Vec3) {
    for p in points {
        let x = p.dot(&axis);
        range[0] = range[0].min(x);
        range[1] = range[1].max(x);
    }
}

/// Смоченная поверхность и эффективные площади напора в осях курса.
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct HullResistance {
    pub waterline_length: f64,
    pub wetted_area: f64,
    pub ahead_area: f64,
    pub astern_area: f64,
    pub starboard_area: f64,
    pub port_area: f64,
}

impl HullResistance {
    pub fn from_hull(hull: &Hull, plane: WaterPlane) -> Result<Self> {
        // У блочного корпуса ядро хранит эквивалентные теоретические сечения.
        let mesh = loft(hull, 48)?;
        let mut model = Self {
            waterline_length: 0.0,
            wetted_area: 0.0,
            ahead_area: 0.0,
            astern_area: 0.0,
            starboard_area: 0.0,
            port_area: 0.0,
        };
        let mut range = [f64::INFINITY, f64::NEG_INFINITY];
        for tri in mesh.indices.chunks_exact(3) {
            let face = [
                Vec3::from(mesh.vertices[tri[0] as usize]),
                Vec3::from(mesh.vertices[tri[1] as usize]),
                Vec3::from(mesh.vertices[tri[2] as usize]),
            ];
            let (poly, count) = clip_triangle(face, plane);
            if count < 3 {
                continue;
            }
            // Ориентированный вектор площади: наружная нормаль × площадь.
            let mut a = Vec3::zeros();
            for i in 1..count - 1 {
                a += (poly[i] - poly[0]).cross(&(poly[i + 1] - poly[0])) * 0.5;
            }
            let area = a.norm();
            if area <= 1e-12 {
                continue;
            }
            for p in &poly[..count] {
                range[0] = range[0].min(p.x);
                range[1] = range[1].max(p.x);
            }
            let n = a / area;
            model.wetted_area += area;
            // Напор зависит от квадрата нормальной скорости; ещё одна
            // проекция даёт силу вдоль движения: вклад A·(n·dir)³.
            model.ahead_area += area * n.x.max(0.0).powi(3);
            model.astern_area += area * (-n.x).max(0.0).powi(3);
            model.starboard_area += area * n.y.max(0.0).powi(3);
            model.port_area += area * (-n.y).max(0.0).powi(3);
        }
        model.waterline_length = (range[1] - range[0]).max(0.0);
        Ok(model)
    }

    fn friction_coefficient(&self, u: f64) -> f64 {
        let re = (u.abs() * self.waterline_length / NU).max(1.0e5);
        0.075 / (re.log10() - 2.0).powi(2)
    }

    /// Сила в осях курса (X вперёд, Y на правый борт), Н.
    /// Воздействие по осям разделено приближённо; Z оставлен модели качки.
    pub fn force(&self, u: f64, v: f64, rho: f64) -> [f64; 2] {
        let cf = self.friction_coefficient(u);
        let form = if u >= 0.0 { self.ahead_area } else { self.astern_area };
        let cross = if v >= 0.0 { self.starboard_area } else { self.port_area };
        [
            -0.5 * rho * (cf * self.wetted_area + FORM_CD * form) * u.abs() * u,
            -0.5 * rho * CROSS_CD * cross * v.abs() * v,
        ]
    }
}

/// Отсечение треугольника ватерлинией без аллокаций. Новая грань на
/// свободной поверхности не добавляется: она не является обшивкой.
fn clip_triangle(face: [Vec3; 3], plane: WaterPlane) -> ([Vec3; 4], usize) {
    clip_at_distances(face, face.map(|p| plane.normal.dot(&p) - plane.offset))
}

fn clip_at_distances(face: [Vec3; 3], distances: [f64; 3]) -> ([Vec3; 4], usize) {
    let mut out = [Vec3::zeros(); 4];
    let mut count = 0;
    let mut a = face[2];
    let mut da = distances[2];
    for (b, db) in face.into_iter().zip(distances) {
        if (da <= 0.0) != (db <= 0.0) {
            out[count] = a + (b - a) * (da / (da - db));
            count += 1;
        }
        if db <= 0.0 {
            out[count] = b;
            count += 1;
        }
        a = b;
        da = db;
    }
    (out, count)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::{Frame, Point2D};
    use crate::RHO_SEAWATER;

    fn distributed_barge() -> crate::simulation::ShipWorld {
        use crate::hydrostatics::{IntegrationRule, MassProperties};
        let mut world = crate::simulation::ShipWorld::at_equilibrium(
            Hull::barge("Баржа", 20., 6., 3., 11),
            MassProperties::new(123_000., 1.5),
            RHO_SEAWATER,
            1. / 120.,
            IntegrationRule::Trapezoid,
        ).unwrap();
        world.enable_distributed_resistance().unwrap();
        world
    }

    #[test]
    fn side_load_rolls_about_cg_and_yaw_damping_is_counted_once() {
        let mut w = distributed_barge();
        w.body.velocity.y = 2.;
        let (_, f, m) = w.resistance_load(120.).unwrap();
        assert!((f.y + 41000.).abs() < 1e-6);
        assert!((m.x + 41000.).abs() < 1e-6 && m.z.abs() < 1e-6);
        w.body.velocity.y = 0.;
        w.body.angular_velocity.z = 0.1;
        w.damping.angular.z = 1e8;
        let (_, f, m) = w.resistance_load(120.).unwrap();
        println!("Разворот баржи: сила {f:?} Н, момент {m:?} Н·м");
        assert!(f.norm() < 1. && m.z < -25000.);
        let expected = 0.1 + m.z * w.clock.dt / w.body.inertia_body.z;
        w.step();
        assert!((w.body.angular_velocity.z - expected).abs() < 1e-11);
    }

    #[test]
    fn small_drift_reverses_yaw_but_not_sway_on_astern_run() {
        let mut w = distributed_barge();
        for v in [-0.2, 0.2] {
            w.body.velocity = Vec3::new(3., v, 0.);
            let (_, ahead, turn) = w.resistance_load(120.).unwrap();
            w.body.velocity.x = -3.;
            let (_, astern, reverse) = w.resistance_load(120.).unwrap();
            assert!(ahead.y * v < 0. && astern.y * v < 0.);
            assert!((ahead.y - astern.y).abs() < 1e-6);
            assert!(turn.z * v > 0. && reverse.z * v < 0.);
            // Симметрия с учётом погрешности интегрирования момента.
            assert!((turn.z + reverse.z).abs() < 0.002 * turn.z.abs());
        }
    }

    #[test]
    fn distributed_drag_opposes_motion_in_quiet_water_even_under_rotation() {
        use nalgebra::UnitQuaternion;
        let mut w = distributed_barge();
        w.body.orientation = UnitQuaternion::from_euler_angles(0.13, -0.07, 0.8);
        for sign in [-1., 1.] {
            w.body.velocity = Vec3::new(2., -0.5, 0.) * sign;
            w.body.angular_velocity = Vec3::new(0.25, 0.4, -0.9) * sign;
            let (_, f, m) = w.resistance_load(120.).unwrap();
            let power = f.dot(&w.body.velocity) + m.dot(&w.body.angular_velocity);
            assert!(power < 0. && f.z.abs() < 1e-12);
            let (_, dry, moment) = w.resistance_load(0.).unwrap();
            assert_eq!((dry, moment), (Vec3::zeros(), Vec3::zeros()));
        }
        w.body.angular_velocity = Vec3::z() * 1e5;
        let (_, f, m) = w.resistance_load(120.).unwrap();
        let change = w.clock.dt * (f.norm_squared() / w.body.mass
            + m.dot(&(w.body.inv_inertia_world() * m)));
        let power = f.dot(&w.body.velocity) + m.dot(&w.body.angular_velocity);
        assert!(power < 0. && (change / -power - 0.5).abs() < 1e-10);
    }

    #[test]
    fn shore_current_on_one_end_turns_stationary_barge_without_extra_yaw() {
        use crate::simulation::CurrentChart;
        let mut w = distributed_barge();
        // В ЦТ течение нулевое, в носу оно уже действует.
        assert!(w.set_coastal_current(CurrentChart {
            center: [20., 0.], reach: [20., 100.], peak: [0., 1.],
        }));
        assert_eq!(w.velocity_through_water(), Vec3::zeros());
        let (_, f, m) = w.resistance_load(120.).unwrap();
        assert!(f.y > 0. && m.z > 0. && m.z / f.y < 10.);
        let expected = w.clock.dt * m.z / w.body.inertia_body.z;
        w.step();
        assert!((w.body.angular_velocity.z - expected).abs() < 1e-11);
    }

    #[test]
    fn partial_panels_and_moments_rotate_with_heading() {
        use nalgebra::UnitQuaternion;
        let mut w = distributed_barge();
        w.body.orientation = UnitQuaternion::from_euler_angles(-0.15, 0.09, 0.);
        w.body.velocity = Vec3::new(3., -0.7, 0.);
        w.body.angular_velocity = Vec3::new(0.1, -0.1, 0.08);
        let (_, f, m) = w.resistance_load(120.).unwrap();
        let yaw = UnitQuaternion::from_axis_angle(&Vec3::z_axis(), 1.1);
        w.body.orientation = yaw * w.body.orientation;
        w.body.velocity = yaw * w.body.velocity;
        w.body.angular_velocity = yaw * w.body.angular_velocity;
        let (_, rotated_f, rotated_m) = w.resistance_load(120.).unwrap();
        assert!((rotated_f - yaw * f).norm() < 1e-7);
        assert!((rotated_m - yaw * m).norm() < 1e-6);
    }

    #[test]
    fn wet_panels_follow_heel_trim_and_cross_wave() {
        let hull = Hull::barge("Коробка", 20., 6., 3., 11);
        let skin = DragSkin::new(&hull).unwrap();
        let levels = [0.; 11];
        // z = 1 + y/6. Осадки по бортам 0,5 и 1,5 м.
        let heel = (1.0_f64 / 6.).atan();
        let r = skin.sample(WaterPlane::from_heel_trim(heel.cos(), heel, 0.), &levels, None);
        assert!((r.wetted_area - 172.).abs() < 1e-9);
        assert!((r.ahead_area - 6.).abs() < 1e-9);
        assert!((r.starboard_area - 30. * heel.cos().powi(3)).abs() < 1e-9);
        assert!((r.port_area - 10. * heel.cos().powi(3) - 120. * heel.sin().powi(3)).abs() < 1e-9);
        let trim = 0.05_f64.atan();
        let r = skin.sample(WaterPlane::from_heel_trim(trim.cos(), 0., trim), &levels, None);
        // Плоский торец носа 6×1,5 м, корма 6×0,5 м. Нормаль
        // днища имеет проекцию на ось хода при ненулевом дифференте.
        assert!((r.ahead_area - 9. * trim.cos().powi(3)).abs() < 1e-9);
        assert!((r.astern_area - 3. * trim.cos().powi(3) - 120. * trim.sin().powi(3)).abs() < 1e-9);
        let r = skin.sample(WaterPlane::upright(1.), &levels, Some(&[1./6.;11]));
        assert!((r.starboard_area - 30.).abs() < 1e-9);
        assert!((r.port_area - 10.).abs() < 1e-9);
        let dry = skin.sample(WaterPlane::upright(0.), &levels, None);
        assert_eq!(dry, HullResistance::default());
    }

    #[test]
    fn live_drag_reaches_integrator_and_matches_wave_phase() {
        use crate::hydrostatics::{IntegrationRule, MassProperties, SeaSurface};
        use crate::simulation::ShipWorld;
        let mut w = ShipWorld::at_equilibrium(
            Hull::barge("Коробка", 20., 6., 3., 11), MassProperties::new(123_000., 1.5),
            RHO_SEAWATER, 1./120., IntegrationRule::Trapezoid,
        ).unwrap();
        w.enable_dynamic_resistance().unwrap();
        let mut old = w.clone();
        old.enable_hull_resistance().unwrap();
        w.sea = SeaSurface::Sine { amplitude: 0.4, length: 20., phase: 0. };
        // Ровно одна волна вдоль баржи, оба торца в ложбинах.
        assert!((w.resistance_now().unwrap().wetted_area - 167.2).abs() < 1e-7);
        w.sea = SeaSurface::Calm;
        for ship in [&mut w, &mut old] {
            ship.body.position.z -= 0.5;
            ship.body.velocity.y = 2.;
            ship.step();
        }
        let expected = 2. - 0.5 * 1025. * 30. * 4. / 123_000. / 120.;
        assert!((w.body.velocity.y - expected).abs() < 1e-10);
        assert!(w.body.velocity.y < old.body.velocity.y);
        assert!((old.resistance_now().unwrap().wetted_area - 172.).abs() < 1e-7);
    }

    #[test]
    fn box_metrics_and_opposing_load_are_analytic() {
        let hull = Hull::barge("Коробка", 20., 6., 3., 11);
        let r = HullResistance::from_hull(&hull, WaterPlane::upright(1.)).unwrap();
        assert!((r.wetted_area - 172.).abs() < 1e-9, "{r:?}");
        assert!((r.ahead_area - 6.).abs() < 1e-9);
        assert!((r.astern_area - 6.).abs() < 1e-9);
        assert!((r.starboard_area - 20.).abs() < 1e-9);
        assert!((r.port_area - 20.).abs() < 1e-9);
        assert_eq!(r.waterline_length, 20.);
        assert_eq!(r.force(0., 0., RHO_SEAWATER), [0., 0.]);
        let [fx, fy] = r.force(2., -2., RHO_SEAWATER);
        assert!(fx < 0. && fy > 0.);
        assert_eq!(r.force(-2., 2., RHO_SEAWATER), [-fx, -fy]);
    }

    #[test]
    fn tapered_ends_reduce_pressure_and_keep_bow_stern_distinct() {
        let hull = Hull::barge("Коробка", 20., 6., 3., 11);
        let boxy = HullResistance::from_hull(&hull, WaterPlane::upright(1.)).unwrap();
        let mut fine = hull.clone();
        let bow = fine.frames.last_mut().unwrap();
        *bow = Frame::new(10., [
            Point2D::new(-0.2, 0.), Point2D::new(0.2, 0.),
            Point2D::new(0.2, 3.), Point2D::new(-0.2, 3.),
        ].into());
        let r = HullResistance::from_hull(&fine, WaterPlane::upright(1.)).unwrap();
        assert!(r.ahead_area < boxy.ahead_area * 0.85, "{r:?}");
        assert!(r.ahead_area < r.astern_area);
        assert!(r.force(3., 0., RHO_SEAWATER)[0] > boxy.force(3., 0., RHO_SEAWATER)[0]);
    }

    #[test]
    fn horizontal_resistance_rotates_with_the_heading() {
        use crate::hydrostatics::{IntegrationRule, MassProperties};
        use crate::simulation::ShipWorld;
        use nalgebra::UnitQuaternion;
        let mut world = ShipWorld::at_equilibrium(
            Hull::barge("Коробка", 20., 6., 3., 11),
            MassProperties::new(123_000., 1.5),
            RHO_SEAWATER,
            1. / 120.,
            IntegrationRule::Trapezoid,
        ).unwrap();
        world.enable_hull_resistance().unwrap();
        let displacement = world.last_hydro.volume;
        world.body.velocity = Vec3::new(2., -1., 0.);
        let first = world.hull_resistance_force(displacement);
        assert!(first.dot(&world.body.velocity) < 0.);
        assert_eq!(world.hull_resistance_force(0.), Vec3::zeros());
        let yaw = UnitQuaternion::from_axis_angle(&Vec3::z_axis(), 0.9);
        world.body.orientation = yaw * world.body.orientation;
        world.body.velocity = yaw * world.body.velocity;
        let rotated = world.hull_resistance_force(displacement);
        assert!((rotated - yaw * first).norm() < 1e-9);
    }

    #[test]
    fn dry_hull_has_no_resistance() {
        let hull = Hull::barge("Коробка", 20., 6., 3., 11);
        let dry = HullResistance::from_hull(&hull, WaterPlane::upright(-1.)).unwrap();
        assert_eq!(dry.wetted_area, 0.);
        assert_eq!(dry.force(5., -4., RHO_SEAWATER), [0., 0.]);
    }
}
