//! Среднее добавочное сопротивление от отражения коротких встречных волн.
use crate::error::Result;
use crate::geometry::Hull;
use crate::hydrostatics::{submerged_sections, SeaSurface, Vec3, WaterPlane};
use crate::wave::WaveField;
use crate::GRAVITY;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct WaveDrag {
    pub length: f64,
    pub beam: f64,
    pub bow_length: f64,
}

impl WaveDrag {
    pub fn from_hull(hull: &Hull, plane: &WaterPlane) -> Result<Self> {
        let sections = submerged_sections(hull, plane, &SeaSurface::Calm)?;
        let widths: Vec<_> = sections.iter().map(|s| {
            let beam: f64 = s.chords.iter().map(|(a, b)| (*b - *a).length()).sum();
            (s.station, beam)
        }).collect();
        let beam = widths.iter().fold(0.0_f64, |b, p| b.max(p.1));
        let bow = widths.iter().rfind(|p| p.1 > 1e-6).map_or(0.0, |p| p.0);
        let stern = widths.iter().find(|p| p.1 > 1e-6).map_or(0.0, |p| p.0);
        let length = bow - stern;
        let mut edge = bow;
        for pair in widths.windows(2).rev() {
            let (a, b) = (pair[0], pair[1]);
            if a.0 >= bow || b.0 > bow { continue; }
            if b.1 >= 0.95 * beam {
                edge = b.0;
                break;
            }
            if a.1 >= 0.95 * beam {
                edge = a.0 + (b.0 - a.0) * (a.1 - 0.95 * beam) / (a.1 - b.1);
                break;
            }
        }
        Ok(Self { length, beam, bow_length: (bow - edge).max(0.03 * length).max(0.25) })
    }

    /// Обобщение STAwave-1 для коротковолновой части направленного спектра.
    /// На малом ходу плавно отключается; статический дрейф здесь не моделируется.
    pub fn force(&self, field: &WaveField, forward: Vec3, speed: f64, rho: f64) -> f64 {
        if speed <= 0.0 || self.length <= 0.0 || self.beam <= 0.0 {
            return 0.0;
        }
        let variance = field.components.iter().fold(0.0, |acc, c| {
            let head = -(forward.x * c.direction.cos() + forward.y * c.direction.sin());
            let relative = std::f64::consts::TAU / (c.wavenumber * self.length);
            let short = (1.5 - relative).clamp(0.0, 1.0);
            acc + 0.5 * c.amplitude.powi(2) * head.max(0.0).powi(2) * short
        });
        // H_s² = 16 m₀; коэффициент 1/16 переходит в дисперсию.
        rho * GRAVITY * variance * self.beam * (self.beam / self.bow_length).sqrt()
            * (speed / 1.0).clamp(0.0, 1.0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wave::WaveComponent;
    use std::f64::consts::PI;

    #[test]
    fn short_head_sea_slows_but_following_waves_do_not() {
        let model = WaveDrag { length: 100., beam: 10., bow_length: 10. };
        let wave = |dir| WaveField::new(vec![WaveComponent::from_wavelength(20., dir, 0.5, 0., 0.)]);
        let head = model.force(&wave(PI), Vec3::x(), 3., 1025.);
        assert!((head - 10_250. * GRAVITY / 8.).abs() < 1e-9);
        assert!(model.force(&wave(0.), Vec3::x(), 3., 1025.) == 0.);
        assert!(model.force(&wave(PI / 2.), Vec3::x(), 3., 1025.) < 1e-10);
        assert!(model.force(&wave(PI), Vec3::x(), 0., 1025.) == 0.);
        let long = WaveField::new(vec![WaveComponent::from_wavelength(200., PI, 0.5, 0., 0.)]);
        assert_eq!(model.force(&long, Vec3::x(), 3., 1025.), 0.);
    }
}
