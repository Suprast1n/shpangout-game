//! Твёрдое тело 6DOF, полунеявный (симплектический) Эйлер.
//! Состояние — в мировых осях, инерция — диагональ в связанных осях.

use crate::hydrostatics::Vec3;
use nalgebra::{Matrix3, UnitQuaternion};
use serde::{Deserialize, Serialize};

/// Диагональные моменты инерции прямоугольного тела (для эталонной баржи).
pub fn box_inertia(mass: f64, length: f64, breadth: f64, depth: f64) -> Vec3 {
    Vec3::new(
        mass * (breadth * breadth + depth * depth) / 12.0,
        mass * (length * length + depth * depth) / 12.0,
        mass * (length * length + breadth * breadth) / 12.0,
    )
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct RigidBody6 {
    /// Положение ЦТ в мире, м.
    pub position: Vec3,
    pub velocity: Vec3,
    /// Ориентация «корабль → мир».
    pub orientation: UnitQuaternion<f64>,
    /// Угловая скорость в мировых осях, рад/с.
    pub angular_velocity: Vec3,
    pub mass: f64,
    /// Главные моменты инерции в связанных осях, кг·м².
    pub inertia_body: Vec3,
}

impl RigidBody6 {
    pub fn new(mass: f64, inertia_body: Vec3) -> Self {
        Self {
            position: Vec3::zeros(),
            velocity: Vec3::zeros(),
            orientation: UnitQuaternion::identity(),
            angular_velocity: Vec3::zeros(),
            mass,
            inertia_body,
        }
    }

    #[inline]
    pub fn inv_inertia_world(&self) -> Matrix3<f64> {
        let r = *self.orientation.to_rotation_matrix().matrix();
        let d = Matrix3::from_diagonal(&Vec3::new(
            1.0 / self.inertia_body.x.max(1e-9),
            1.0 / self.inertia_body.y.max(1e-9),
            1.0 / self.inertia_body.z.max(1e-9),
        ));
        r * d * r.transpose()
    }

    /// Полунеявный Эйлер: сначала скорости, потом координаты.
    pub fn integrate(&mut self, dt: f64, force_world: Vec3, torque_world: Vec3) {
        self.velocity += force_world * (dt / self.mass);
        self.position += self.velocity * dt;
        self.angular_velocity += self.inv_inertia_world() * torque_world * dt;
        let w = nalgebra::Quaternion::new(
            0.0,
            self.angular_velocity.x,
            self.angular_velocity.y,
            self.angular_velocity.z,
        );
        let q = self.orientation.into_inner();
        let dq = (w * q) * (0.5 * dt);
        self.orientation = UnitQuaternion::new_normalize(nalgebra::Quaternion::from_parts(
            q.scalar() + dq.scalar(),
            q.imag() + dq.imag(),
        ));
    }

    #[inline]
    pub fn body_to_world(&self, p: Vec3) -> Vec3 {
        self.position + self.orientation.transform_vector(&p)
    }

    #[inline]
    pub fn world_to_body(&self, p: Vec3) -> Vec3 {
        self.orientation
            .inverse_transform_vector(&(p - self.position))
    }

    /// Мировой «верх», выраженный в связанных осях.
    #[inline]
    pub fn up_in_body(&self) -> Vec3 {
        self.orientation
            .inverse_transform_vector(&Vec3::new(0.0, 0.0, 1.0))
    }

    pub fn kinetic_energy(&self) -> f64 {
        let lin = 0.5 * self.mass * self.velocity.norm_squared();
        let w = self
            .orientation
            .inverse_transform_vector(&self.angular_velocity);
        let rot = 0.5
            * (self.inertia_body.x * w.x * w.x
                + self.inertia_body.y * w.y * w.y
                + self.inertia_body.z * w.z * w.z);
        lin + rot
    }

    /// Хеш состояния (FNV-1a) — для проверки детерминизма и replay.
    pub fn state_hash(&self) -> u64 {
        let mut h: u64 = 0xcbf29ce484222325;
        let mut push = |v: f64| {
            for b in v.to_le_bytes() {
                h ^= b as u64;
                h = h.wrapping_mul(0x100000001b3);
            }
        };
        for v in [
            self.position.x,
            self.position.y,
            self.position.z,
            self.velocity.x,
            self.velocity.y,
            self.velocity.z,
            self.orientation.i,
            self.orientation.j,
            self.orientation.k,
            self.orientation.w,
            self.angular_velocity.x,
            self.angular_velocity.y,
            self.angular_velocity.z,
        ] {
            push(v);
        }
        h
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::GRAVITY;

    /// Эталон: свободное падение. Полунеявный Эйлер даёт ровно
    /// z_n = z₀ − g·dt²·n(n+1)/2 (дискретная формула, не приближение).
    #[test]
    fn free_fall_matches_discrete_analytics() {
        let dt = 1.0 / 120.0;
        let mut b = RigidBody6::new(1000.0, Vec3::new(1.0, 1.0, 1.0));
        let n = 240;
        for _ in 0..n {
            b.integrate(dt, Vec3::new(0.0, 0.0, -1000.0 * GRAVITY), Vec3::zeros());
        }
        let nf = n as f64;
        let z_exact = -GRAVITY * dt * dt * nf * (nf + 1.0) / 2.0;
        assert!((b.position.z - z_exact).abs() < 1e-9);
        assert!((b.velocity.z + GRAVITY * dt * nf).abs() < 1e-9);
        // Сходимость к непрерывному решению −½gt² при уменьшении шага.
        let t = dt * nf;
        let err1 = (b.position.z + 0.5 * GRAVITY * t * t).abs();
        let mut c = RigidBody6::new(1000.0, Vec3::new(1.0, 1.0, 1.0));
        for _ in 0..(n * 10) {
            c.integrate(
                dt / 10.0,
                Vec3::new(0.0, 0.0, -1000.0 * GRAVITY),
                Vec3::zeros(),
            );
        }
        let err2 = (c.position.z + 0.5 * GRAVITY * t * t).abs();
        assert!(
            err2 < err1 / 5.0,
            "первый порядок сходимости: {err1} → {err2}"
        );
    }

    /// Эталон: свободное вращение вокруг главной оси — ω постоянна,
    /// угол = ω·t (с точностью интегрирования).
    #[test]
    fn torque_free_spin_about_principal_axis() {
        let dt = 1e-4_f64;
        let mut b = RigidBody6::new(10.0, Vec3::new(2.0, 3.0, 4.0));
        b.angular_velocity = Vec3::new(0.0, 0.0, 1.0);
        let t = 1.0_f64;
        let steps = (t / dt).round() as usize;
        for _ in 0..steps {
            b.integrate(dt, Vec3::zeros(), Vec3::zeros());
        }
        assert!((b.angular_velocity.z - 1.0).abs() < 1e-12);
        let angle = 2.0 * b.orientation.w.abs().acos();
        assert!((angle - t).abs() < 1e-3, "angle={angle}");
        // Кинетическая энергия сохраняется.
        assert!((b.kinetic_energy() - 0.5 * 4.0).abs() < 1e-9);
    }

    #[test]
    fn quaternion_stays_normalized() {
        let mut b = RigidBody6::new(5.0, Vec3::new(1.0, 2.0, 3.0));
        b.angular_velocity = Vec3::new(3.0, -2.0, 5.0);
        for _ in 0..5000 {
            b.integrate(1e-3, Vec3::zeros(), Vec3::zeros());
            let n = b.orientation.as_ref().norm();
            assert!((n - 1.0).abs() < 1e-12);
        }
    }

    #[test]
    fn body_world_transforms_are_inverse() {
        let mut b = RigidBody6::new(1.0, Vec3::new(1.0, 1.0, 1.0));
        b.position = Vec3::new(3.0, -2.0, 1.0);
        b.orientation = UnitQuaternion::from_axis_angle(&Vec3::z_axis(), 0.7);
        let p = Vec3::new(1.0, 2.0, 3.0);
        let back = b.world_to_body(b.body_to_world(p));
        assert!((back - p).norm() < 1e-12);
    }

    #[test]
    fn state_hash_is_sensitive_and_reproducible() {
        let a = RigidBody6::new(1.0, Vec3::new(1.0, 1.0, 1.0));
        let mut b = a;
        assert_eq!(a.state_hash(), b.state_hash());
        b.position.z += 1e-9;
        assert_ne!(a.state_hash(), b.state_hash());
    }

    /// Эталон: моменты инерции прямоугольного тела.
    #[test]
    fn box_inertia_matches_analytics() {
        let i = box_inertia(12.0, 2.0, 3.0, 4.0);
        assert!((i.x - (3.0_f64.powi(2) + 4.0_f64.powi(2))).abs() < 1e-12);
        assert!((i.y - (2.0_f64.powi(2) + 4.0_f64.powi(2))).abs() < 1e-12);
        assert!((i.z - (2.0_f64.powi(2) + 3.0_f64.powi(2))).abs() < 1e-12);
    }
}
