//! Overrides per bay and original strake. Row 5 is the open deck.
use super::{Hull, LoftMesh};
use crate::{materials::Material, CoreError, Result};

impl Hull {
    pub fn edit_sheet(&mut self, bay: usize, row: usize, material: usize, mm: f64) -> Result<()> {
        if self.lofted_shell.is_none()
            || bay >= self.frames.len().saturating_sub(1)
            || row >= 11
            || row == 5
            || !(1..=2).contains(&material)
            || !(0.0..=100.).contains(&mm)
        {
            return Err(CoreError::Invalid("проверьте пролёт, пояс и толщину"));
        }
        if self.lofted_shell == Some(false) {
            for i in 0..self.frames.len() - 1 {
                for j in 0..11 {
                    if j != 5 {
                        self.sheets.insert(i * 11 + j, (1, 0.));
                    }
                }
            }
            self.lofted_shell = Some(true);
        }
        if mm == 0. || material != 1 {
            self.rivets.remove(&(bay * 11 + row));
        }
        if mm == 0. {
            self.outlines.remove(&(bay * 11 + row));
        }
        self.sheets.insert(bay * 11 + row, (material, mm));
        Ok(())
    }

    pub(super) fn sheet_density(&self, t: &[u32]) -> Option<f64> {
        if self.sheets.is_empty() {
            return None;
        }
        let n = self.frames[0].section.len();
        let a = t[0] as usize;

        let c = t[2] as usize;
        if a / n == c / n {
            return None;
        }
        let row = a % n;
        let key = a / n * 11 + (row >> self.lofted_refinements.unwrap_or(0));
        self.sheets
            .get(&key)
            .map(|&(mat, mm)| Material::MVP[mat].density * mm * 0.001)
    }

    pub(crate) fn sheet_holes(&self) -> Result<Vec<([f64; 3], f64)>> {
        let mut holes = Vec::new();
        if self.sheets.is_empty() && self.outlines.is_empty() {
            return Ok(holes);
        }
        let LoftMesh {
            vertices, indices, ..
        } = self.trimmed(super::loft::full_skin(self, 24)?, true);
        for t in indices.chunks_exact(3) {
            let [a, b, c] =
                [t[0], t[1], t[2]].map(|i| crate::hydrostatics::Vec3::from(vertices[i as usize]));
            let area = (b - a).cross(&(c - a)).norm() * 0.5;
            if area > 1e-10 {
                holes.push((((a + b + c) / 3.).into(), area));
            }
        }
        Ok(holes)
    }
}
