//! Пресеты корпусов (Фаза 3, редактор v1): 3–5 готовых корпусов для старта
//! проектирования (v8: «пресеты» — единственный режим мульти-парадигмы MVP).
//!
//! Все пресеты симметричны относительно ДП: сечение собирается из правой
//! половины [`mirror_starboard_half`] — той же функцией ядра пользуется редактор.
//! Физики здесь нет: только конструкторы геометрии, проверяемые аналитикой.

use super::{mirror_starboard_half, Frame, Hull, Point2D};
use crate::materials::Material;

/// Имена пресетов в порядке показа в редакторе.
pub fn preset_names() -> Vec<&'static str> {
    vec![
        "Баржа",
        "Понтон",
        "Рыболовный траулер",
        "Катер",
        "Шлюпка",
        "Лайнер · 270 м",
    ]
}

/// Пресет по имени; неизвестное имя → `None` (UI покажет ошибку, не паника).
pub fn preset(name: &str) -> Option<Hull> {
    match name {
        "Баржа" => Some(box_hull(
            "Баржа",
            20.0,
            6.0,
            3.0,
            11,
            0.010,
            Material::STEEL,
        )),
        "Понтон" => Some(box_hull(
            "Понтон",
            12.0,
            8.0,
            1.2,
            7,
            0.006,
            Material::STEEL,
        )),
        "Рыболовный траулер" => Some(trawler()),
        "Катер" => Some(motorboat()),
        "Шлюпка" => Some(rowboat()),
        "Лайнер · 270 м" => Some(liner()),
        _ => None,
    }
}

/// Прямоугольный корпус (баржа/понтон) — эталон аналитики: V = L·B·D.
fn box_hull(name: &str, l: f64, b: f64, d: f64, n: usize, plate: f64, mat: Material) -> Hull {
    let mut h = Hull::barge(name, l, b, d, n);
    for f in &mut h.frames {
        f.plate_thickness = plate;
        f.material = mat.clone();
    }
    h
}

/// Размеры и материал пресета (параметры конструктора `tapered`).
struct Spec {
    name: &'static str,
    l: f64,
    b: f64,
    d: f64,
    n: usize,
    plate: f64,
    mat: Material,
}

/// Общий конструктор: stations равномерно от −L/2 до +L/2, полуширина b/2·f(t),
/// сечение — зеркальная половина `half_shape(полуширина, высота борта)`.
fn tapered(
    spec: Spec,
    f: impl Fn(f64) -> f64,
    half_shape: impl Fn(f64, f64) -> Vec<Point2D>,
) -> Hull {
    let frames = (0..spec.n)
        .map(|i| {
            let t = i as f64 / (spec.n - 1) as f64;
            let x = -spec.l / 2.0 + spec.l * t;
            let half = half_shape(spec.b / 2.0 * f(t), spec.d);
            Frame::new(x, mirror_starboard_half(&half))
                .with_thickness(spec.plate)
                .with_material(spec.mat.clone())
        })
        .collect();
    Hull::new(spec.name, frames)
}

/// Траулер 24×7×3.5: округлые обводы, широкий кормовой подзор, острые носовые
/// обводы (полнота носовой оконечности 0.06).
fn trawler() -> Hull {
    tapered(
        Spec {
            name: "Рыболовный траулер",
            l: 24.0,
            b: 7.0,
            d: 3.5,
            n: 13,
            plate: 0.008,
            mat: Material::STEEL,
        },
        |t| {
            if t <= 0.6 {
                0.7 + 0.3 * (std::f64::consts::PI * t / 1.2).sin()
            } else {
                1.0 - 0.94 * ((t - 0.6) / 0.4).powf(1.5)
            }
        },
        |bh, d| {
            vec![
                Point2D::new(0.0, 0.0),
                Point2D::new(0.55 * bh, 0.02 * d),
                Point2D::new(0.85 * bh, 0.18 * d),
                Point2D::new(bh, 0.55 * d),
                Point2D::new(bh, d),
            ]
        },
    )
}

/// Катер 10×3.2×1.6: V-образное днище (килеватость 15°), широкий транец,
/// острые носовые обводы. Алюминий.
fn motorboat() -> Hull {
    let tan15 = 15.0_f64.to_radians().tan();
    tapered(
        Spec {
            name: "Катер",
            l: 10.0,
            b: 3.2,
            d: 1.6,
            n: 11,
            plate: 0.006,
            mat: Material::ALUMINUM,
        },
        |t| 1.0 - 0.9 * (((t - 0.35) / 0.65).max(0.0)).powf(1.2),
        move |bh, d| {
            vec![
                Point2D::new(0.0, 0.0),
                Point2D::new(bh, bh * tan15),
                Point2D::new(bh, d),
            ]
        },
    )
}

/// Шлюпка 6×2.2×1.0: двухоконечная (оба конца острые), округлые обводы, дерево.
fn rowboat() -> Hull {
    tapered(
        Spec {
            name: "Шлюпка",
            l: 6.0,
            b: 2.2,
            d: 1.0,
            n: 9,
            plate: 0.020,
            mat: Material::WOOD,
        },
        |t| 0.15 + 0.85 * (std::f64::consts::PI * t).sin(),
        |bh, d| {
            vec![
                Point2D::new(0.0, 0.0),
                Point2D::new(0.6 * bh, 0.1 * d),
                Point2D::new(0.9 * bh, 0.35 * d),
                Point2D::new(bh, 0.7 * d),
                Point2D::new(bh, d),
            ]
        },
    )
}

/// Учебные обводы лайнера: длина и сечения одного корпуса, не реконструкция
/// конкретного судна. Непрерывная средняя часть, округлая корма, узкий форштевень.
fn liner() -> Hull {
    tapered(
        Spec {
            name: "Лайнер · 270 м",
            l: 270.0,
            b: 28.0,
            d: 18.0,
            n: 55,
            plate: 0.022,
            mat: Material::STEEL,
        },
        |t| {
            if t < 0.27 {
                let x = t / 0.27;
                0.05 + 0.95 * (1.0 - (1.0 - x).powi(2))
            } else if t > 0.71 {
                let x = (t - 0.71) / 0.29;
                1.0 - 0.985 * x.powf(1.8)
            } else {
                1.0
            }
        },
        |bh, d| {
            vec![
                Point2D::new(0.0, 0.0),
                Point2D::new(0.58 * bh, 0.02 * d),
                Point2D::new(0.82 * bh, 0.09 * d),
                Point2D::new(0.96 * bh, 0.22 * d),
                Point2D::new(bh, 0.44 * d),
                Point2D::new(bh, 0.78 * d),
                Point2D::new(0.96 * bh, d),
            ]
        },
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hydrostatics::{design_float, stability_warnings};

    /// Все пресеты существуют, валидны, симметричны и имеют положительную площадь.
    #[test]
    fn presets_all_valid_symmetric_positive_area() {
        let names = preset_names();
        assert_eq!(names.len(), 6);
        for name in &names {
            let h = preset(name).unwrap_or_else(|| panic!("пресет {name}"));
            h.validate().unwrap_or_else(|e| panic!("{name}: {e}"));
            assert!(h.frames.len() >= 2);
            for f in &h.frames {
                let a = super::super::area(&f.section);
                assert!(a > 0.0, "{name}: площадь сечения {} <= 0", f.station);
                for p in &f.section {
                    assert!(
                        f.section
                            .iter()
                            .any(|q| (q.x + p.x).abs() < 1e-9 && (q.y - p.y).abs() < 1e-9),
                        "{name}: сечение не симметрично в ({}, {})",
                        p.x,
                        p.y
                    );
                }
            }
        }
    }

    /// Эталон: объём прямоугольных пресетов = L·B·D (трапеции точны на коробке).
    #[test]
    fn presets_box_volumes_match_analytics() {
        let b = preset("Баржа").unwrap();
        assert!((b.enclosed_volume() - 20.0 * 6.0 * 3.0).abs() < 1e-9);
        let p = preset("Понтон").unwrap();
        assert!((p.enclosed_volume() - 12.0 * 8.0 * 1.2).abs() < 1e-9);
    }

    /// Каждый пресет плавает в проектной пробе: 0 < T < D, GM > 0, предупреждения
    /// человекочитаемы (панель жизнеспособности покажет их без доработки).
    #[test]
    fn presets_float_in_design_probe() {
        for name in preset_names() {
            let h = preset(name).unwrap();
            let (st, mp) = design_float(&h).unwrap_or_else(|e| panic!("{name}: {e}"));
            let t = st.draft_midship();
            assert!(t > 0.0 && t < h.depth(), "{name}: осадка {t} вне (0, D)");
            assert!(st.gm > 0.0, "{name}: GM = {} <= 0", st.gm);
            let w = stability_warnings(&h, &st.hydro, &mp, 0.0);
            assert!(w.iter().any(|x| x.code == "gm_ok"), "{name}: нет gm_ok");
        }
    }

    /// JSON пресетов проходит round-trip без потерь (save/load редактора).
    #[test]
    fn presets_json_roundtrip_is_lossless() {
        for name in preset_names() {
            let h = preset(name).unwrap();
            let back = Hull::from_json(&h.to_json().unwrap()).unwrap();
            assert_eq!(h, back, "{name}: round-trip");
        }
    }

    /// Неизвестное имя → None, а не паника.
    #[test]
    fn preset_unknown_returns_none() {
        assert!(preset("Титаник").is_none());
        assert!(preset("").is_none());
    }
}
