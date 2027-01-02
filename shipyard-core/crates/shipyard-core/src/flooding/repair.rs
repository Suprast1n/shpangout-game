//! Аварийное подкрепление листа и прижимной пластырь на его шве.
//! Распорка разгружает набор, а пластырь влияет только на расход.
use super::{FloodingNetwork, Opening, SteelPanel};
use crate::{CoreError, Result, GRAVITY};

impl SteelPanel {
    // Распорка с распределительным брусом и упругими подкладками.
    pub const SHORE_STIFFNESS: f64 = 1.4e6; // Н/м
    pub const SHORE_LIMIT: f64 = 12_000.; // Н
    pub const PATCH_LIMIT: f64 = 30_000.; // Па на нижней кромке

    pub fn torn(&self) -> bool {
        if let Some(r) = &self.rivets {
            return r.lost() > 0;
        }
        self.seam_gap() > 0. || self.weld.as_ref().is_some_and(|w| w.half_m > 0.)
    }

    /// Усилие в распорке, Н. При отходе листа от бруса равно нулю.
    pub fn shore_force_n(&self, seam: &Opening) -> f64 {
        self.reaction_pa.abs() * (seam.area / seam.span) * self.height_m
    }

    pub(super) fn share_load(&mut self, o: &Opening, time: f64, history: &mut Vec<(f64, String)>) {
        self.reaction_pa = 0.;
        let Some(positive) = self.shore else { return };
        let q = self.distributed_pa();
        if (q > 0.) != positive || q == 0. {
            return;
        }
        // Клин подводят до опорной плоскости листа с учётом остаточного изгиба.
        // Совместность перемещений: F/K = (q − F/A) / k.
        let area = o.area / o.span * self.height_m;
        self.reaction_pa =
            q * Self::SHORE_STIFFNESS / (Self::SHORE_STIFFNESS + self.stiffness() * area);
        if self.shore_force_n(o) >= Self::SHORE_LIMIT {
            self.shore = None;
            self.reaction_pa = 0.;
            history.push((time, format!("Срыв распорки от перегрузки · {}", o.name)));
        }
    }

    pub(super) fn residual_pa(&self) -> f64 {
        self.distributed_pa() - self.reaction_pa
    }
}

impl FloodingNetwork {
    pub(crate) fn check_work(&self, i: usize, patch: bool, install: bool) -> Result<()> {
        let p = self
            .panels
            .get(i)
            .ok_or(CoreError::Invalid("нет такого листа переборки"))?;
        if (if patch { p.patched } else { p.shore.is_some() }) == install {
            return Err(CoreError::Invalid(
                "состояние подкрепления уже соответствует приказу",
            ));
        }
        if patch && install && !p.torn() {
            return Err(CoreError::Invalid("у шва нет сквозного повреждения"));
        }
        Ok(())
    }

    pub(crate) fn panel_work(&mut self, i: usize, patch: bool, install: bool) -> Option<String> {
        let name = &self.openings.get(self.panels.get(i)?.seam)?.name;
        if let Err(e) = self.check_work(i, patch, install) {
            return Some(format!("{name} · {e}"));
        }
        let p = &mut self.panels[i];
        let message = if patch {
            p.patched = install;
            if install {
                "пластырь прижат"
            } else {
                "пластырь снят"
            }
        } else {
            // Сторона выбирается один раз, при закреплении. После разворота
            // напора распорка сама на другую сторону не переходит.
            p.shore = install.then_some(p.distributed_pa() >= 0.);
            p.reaction_pa = 0.;
            if install {
                "распорка установлена"
            } else {
                "распорка снята"
            }
        };
        Some(format!("{name} · {message}"))
    }

    pub(super) fn check_patch(&mut self, i: usize) {
        let p = &self.panels[i];
        if !p.patched {
            return;
        }
        let o = &self.openings[p.seam];
        let [(a, pa), (b, pb)] = self.opening_heads(o);
        let dp = self.rho * GRAVITY * (a - b + pa - pb);
        if dp.abs() >= SteelPanel::PATCH_LIMIT {
            self.panels[i].patched = false;
            self.history
                .push((self.time, format!("Напором сорвало пластырь · {}", o.name)));
        }
    }
}
