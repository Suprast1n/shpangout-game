//! Задача Римана у вертикальной непроницаемой грани. Нормаль из воды к стенке.
use super::FloodingNetwork;

/// Глубина у стенки (м) для слоя глубины h, скорости по нормали un (м/с)
/// и ускорения по нормали к настилу g (м/с²). Касательная скорость сохраняется.
pub fn wall_depth(h: f64, un: f64, g: f64) -> f64 {
    if h <= 0. || g <= 0. {
        return 0.;
    }
    let fr = un / (g * h).sqrt();
    if fr <= 0. {
        // Волна разрежения. При уходе быстрее 2c у стенки остаётся сухое дно.
        return h * (1. + 0.5 * fr).max(0.).powi(2);
    }
    // Скачок останавливает поток. Для x = h*/h − 1 решаем
    // x = Fr sqrt(2 (1+x)/(2+x)). Положительный корень между Fr и √2 Fr.
    let mut x = fr;
    for _ in 0..4 {
        let r = 1. + x;
        let y = fr * (2. * r / (r + 1.)).sqrt();
        x -= (x - y) / (1. - y / (2. * r * (r + 1.)));
    }
    h * (1. + x)
}

impl FloodingNetwork {
    // Собственный гидростатический столб уже вычтен на остальных гранях.
    // Возвращаем только приращение импульса / плотность и глубину у стены.
    pub(super) fn reflect(
        &mut self,
        h: f64,
        un: f64,
        g: f64,
        scale: f64,
        dt: f64,
        riser: bool,
    ) -> (f64, f64) {
        if un == 0. || h <= 0. {
            return (0., h);
        }
        let star = wall_depth(h, un, g);
        let impulse = scale * (0.5 * g) * (star - h) * (star + h);
        let slot = if impulse < 0. { 2 } else { usize::from(riser) };
        self.wall_loads[slot] += self.rho * impulse.abs() / dt;
        (impulse, star)
    }

    /// Суммы модулей добавок к нагрузке за тик, Н. Набег на стены и опоры,
    /// набег на подступенки, разгрузка при отходе воды со всех граней.
    /// Диагностика, реакция корпуса уже учтена по изменению импульса.
    pub fn wall_loads_n(&self) -> [f64; 3] {
        self.wall_loads
    }
}
