use super::*;

/// Walk `rungs` in order, keeping the first `attempt` that succeeds; `absent`
/// names the units below the request this build has no provider for, which
/// open the fallback reason. Errors with the last rung's error when all fail.
pub(super) fn walk_rungs<T, P>(requested: &'static str, absent: &[&'static str], rungs: Vec<(&'static str, P)>,
                    mut attempt: impl FnMut(&'static str, P) -> Result<T, String>)
    -> Result<(T, LLMLinguaPlacement), String> {
    let mut reasons: Vec<String> = absent.iter().map(|unit| format!("{unit}: no {unit} provider in this build")).collect();
    let mut last = None;
    for (unit, providers) in rungs {
        match attempt(unit, providers) {
            Ok(value) => return Ok((value, LLMLinguaPlacement { requested_unit: requested, unit,
                fallback_reason: (!reasons.is_empty()).then(|| reasons.join("; ")) })),
            Err(error) => {
                reasons.push(format!("{unit}: {}", error.lines().next().unwrap_or("")));
                last = Some(error);
            }
        }
    }
    Err(last.unwrap_or_else(|| "no rung to load on".into()))
}
