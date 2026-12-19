//! Первое приближение для сборки с пустого стапеля — прямостенный корпус.
//! Расчётные шпангоуты создаются заново, визуально выводятся только детали.
use super::{Frame, Hull, Point2D, Workbench, GRID};
use crate::{CoreError, Result};

impl Hull {
    pub fn from_blocks(w: Workbench) -> Result<Self> {
        let mut h = Hull::new("Свободная постройка", vec![]);
        h.block_hull = true;
        h.workbench = Some(w);
        h.rebuild_blocks()?;
        Ok(h)
    }

    pub fn rebuild_blocks(&mut self) -> Result<()> {
        if !self.block_hull {
            return Ok(());
        }
        self.frames.clear();
        let Some(w) = &self.workbench else {
            return Err(CoreError::Invalid("нет данных верфи"));
        };
        w.validate()?;
        let mut solids = w.blocks.iter().filter(|b| b.kind.is_solid());
        let Some(first) = solids.next() else {
            return Ok(());
        };
        let (mut lo, mut hi) = (first.at, first.end());
        for b in solids {
            for k in 0..3 {
                lo[k] = lo[k].min(b.at[k]);
                hi[k] = hi[k].max(b.end()[k]);
            }
        }
        let [x0, y0, z0] = lo.map(|v| v as f64 * GRID);
        let [x1, y1, z1] = hi.map(|v| v as f64 * GRID);
        let section = vec![
            Point2D::new(y0, z0),
            Point2D::new(y1, z0),
            Point2D::new(y1, z1),
            Point2D::new(y0, z1),
        ];
        let intervals = 2 * ((x1 - x0).ceil() as usize).clamp(5, 50);
        for i in 0..=intervals {
            self.frames.push(
                Frame::new(
                    x0 + (x1 - x0) * i as f64 / intervals as f64,
                    section.clone(),
                )
                .with_material(first.material.properties()),
            );
        }
        Ok(())
    }

    /// Разрешаем хранить незавершённые сборки, в том числе пустой стапель.
    pub fn validate_draft(&self) -> Result<()> {
        if self.block_hull && self.frames.is_empty() {
            if let Some(w) = &self.workbench {
                return w.validate();
            }
        }
        self.validate()
    }

    /// Не соединяем раздельные конструкции невидимым силовым корпусом.
    pub fn check_shell(&self) -> Result<()> {
        if self.lofted_shell == Some(false) {
            return Err(CoreError::Invalid(
                "сначала установите стальную обшивку на каркас",
            ));
        }
        if !self.block_hull {
            return Ok(());
        }
        let Some(w) = &self.workbench else {
            return Err(CoreError::Invalid("нет данных верфи"));
        };
        let solids: Vec<_> = w.blocks.iter().filter(|b| b.kind.is_solid()).collect();
        if solids.is_empty() {
            return Err(CoreError::Invalid("поставьте первый блок днища"));
        }
        let mut seen = vec![false; solids.len()];
        let mut stack = vec![0];
        seen[0] = true;
        while let Some(i) = stack.pop() {
            let a = solids[i];
            for (j, b) in solids.iter().enumerate() {
                if seen[j] {
                    continue;
                }
                let overlap: [i32; 3] =
                    std::array::from_fn(|k| a.end()[k].min(b.end()[k]) - a.at[k].max(b.at[k]));
                if overlap.iter().all(|v| *v >= 0)
                    && overlap.iter().filter(|v| **v == 0).count() == 1
                {
                    seen[j] = true;
                    stack.push(j);
                }
            }
        }
        if seen.contains(&false) {
            return Err(CoreError::Invalid("соедините блоки корпуса общими гранями"));
        }
        Ok(())
    }
}
