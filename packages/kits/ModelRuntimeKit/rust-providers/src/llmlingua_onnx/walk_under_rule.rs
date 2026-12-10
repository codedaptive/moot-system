use super::*;

/// `walk_rungs` under the process's rules: a GPU-first package skips the
/// engine rung (its placement says so); under Wait, an engine refusal is noted
/// process-wide and ends the load, and so does any GPU rung once the engine
/// has refused a model in this process. Every other failed rung walks on.
pub(super) fn walk_under_rule<T, P>(requested: &'static str, absent: &[&'static str], rungs: Vec<(&'static str, P)>, rule: WalkRule,
                         mut attempt: impl FnMut(&'static str, P) -> Result<T, RungFailure>)
    -> Result<(T, LLMLinguaPlacement), RuntimeFailure> {
    use model_runtime_kit::process_policy::{engine_refused_in_process, note_engine_refusal};
    let skipped = rule.gpu_first && rungs.first().is_some_and(|(unit, _)| *unit == "neural-engine");
    let rungs = rungs.into_iter().filter(|(unit, _)| !(skipped && *unit == "neural-engine")).collect();
    let refused = std::cell::Cell::new(false);
    let walked = walk_rungs(requested, absent, rungs, |unit, providers| {
        // Once the load is refused, no later rung loads (the CPU's neither).
        if refused.get() { return Err("refused".into()); }
        if rule.waits && unit == "gpu" && engine_refused_in_process() {
            refused.set(true);
            return Err(model_runtime_kit::process_policy::GPU_LOAD_BARRED.into());
        }
        attempt(unit, providers).map_err(|failure| match failure {
            RungFailure::Refused(evidence) => {
                if rule.waits { note_engine_refusal(); refused.set(true); }
                evidence
            }
            RungFailure::Failed(reason) => reason,
        })
    });
    match walked {
        _ if refused.get() => Err(RuntimeFailure::ResourceDenied),
        Ok((value, mut placement)) => {
            if skipped && placement.fallback_reason.is_none() {
                placement.fallback_reason = Some("started GPU-first (--gpu-first)".into());
            }
            Ok((value, placement))
        }
        Err(_) => Err(RuntimeFailure::InferenceFailed),
    }
}
