//! Единая ошибка ядра. Никаких паник в физике: невалидный чертёж = ошибка,
//! которую UI обязан показать человеку словами (UX-принцип «каждое число объяснимо»).

use std::fmt;

pub type Result<T> = std::result::Result<T, CoreError>;

#[derive(Debug, Clone, PartialEq)]
pub enum CoreError {
    /// Слишком мало точек/станций для операции.
    TooFewPoints { need: usize, got: usize },
    /// Станции не отсортированы или дублируются.
    StationsNotSorted,
    /// Правило Симпсона требует равномерной сетки.
    NonUniformStations { max_deviation: f64 },
    /// Правило Симпсона требует чётного числа интервалов.
    OddIntervals { intervals: usize },
    /// Не удалось взять корень в скобку (нет равновесия / судно тонет / опрокидывается).
    NotBracketed {
        what: &'static str,
        lo: f64,
        hi: f64,
    },
    /// Итерации не сошлись.
    NotConverged {
        what: &'static str,
        iterations: usize,
    },
    /// Невалидные входные данные с человекочитаемой причиной.
    Invalid(&'static str),
}

impl fmt::Display for CoreError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            CoreError::TooFewPoints { need, got } => {
                write!(f, "нужно минимум {need} точек/станций, получено {got}")
            }
            CoreError::StationsNotSorted => {
                write!(f, "станции должны быть строго отсортированы по X без дубликатов")
            }
            CoreError::NonUniformStations { max_deviation } => write!(
                f,
                "правило Симпсона требует равномерных станций (макс. отклонение {max_deviation:.3e} м)"
            ),
            CoreError::OddIntervals { intervals } => write!(
                f,
                "правило Симпсона требует чётного числа интервалов, получено {intervals}"
            ),
            CoreError::NotBracketed { what, lo, hi } => write!(
                f,
                "{what}: корень не взят в скобку [{lo:.4}, {hi:.4}] — равновесия нет"
            ),
            CoreError::NotConverged { what, iterations } => {
                write!(f, "{what}: не сошлось за {iterations} итераций")
            }
            CoreError::Invalid(msg) => write!(f, "{msg}"),
        }
    }
}

impl std::error::Error for CoreError {}
