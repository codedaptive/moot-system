use std::sync::Mutex;
use super::{ModelPlacement, ModelPlacements};
use super::model_placements_capture::capture;

/// Unsent placements kept at most. Only a worker child drains them; in a
/// parent nothing does, so the queue is bounded rather than growing with every
/// reload of an idle-unloaded model over the daemon's life.
const UNSENT_LIMIT: usize = 64;

static SHARED: ModelPlacements = ModelPlacements { state: Mutex::new((Vec::new(), Vec::new())) };

impl ModelPlacements {
    /// The process's record.
    pub fn shared() -> &'static ModelPlacements {
        &SHARED
    }

    /// Record `placement` as its model's latest, and hand it to the current
    /// thread's capture scope, if any (`capturing`).
    pub fn record(&self, placement: ModelPlacement) {
        {
            let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
            let (latest, unsent) = &mut *state;
            latest.retain(|held| held.model != placement.model);
            latest.push(placement.clone());
            unsent.push(placement.clone());
            if unsent.len() > UNSENT_LIMIT { let excess = unsent.len() - UNSENT_LIMIT; unsent.drain(..excess); }
        }
        capture(&placement);
    }

    /// Every model's latest placement, by model name.
    pub fn all(&self) -> Vec<ModelPlacement> {
        let state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        let mut latest = state.0.clone();
        latest.sort_by(|a, b| a.model.cmp(&b.model));
        latest
    }

    /// The placements recorded since the last call, oldest first, and none
    /// after: what a worker child sends with its next response.
    pub fn take_unsent(&self) -> Vec<ModelPlacement> {
        std::mem::take(&mut self.state.lock().unwrap_or_else(|p| p.into_inner()).1)
    }
}
