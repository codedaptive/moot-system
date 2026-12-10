use std::fmt;
use super::{rung_reason, ModelComputeUnit, ModelPlacement, ModelPlacements};

/// Load through `attempt` on `preferred`, then on each later unit of
/// `preferred.fallback_order()` until one succeeds; a unit not in `available`
/// (no backend for it here) is a capability gap, never attempted, recorded in
/// the fallback reason as `no <unit> backend in this port`, worded apart from
/// a rung that was tried and refused (`<unit>: <its error>`). Every attempt is a fresh
/// load on its unit. The placement is recorded in `placements` and returned.
/// Swift twin: `ModelComputeLadder.load`.
///
/// Errors with the last attempted unit's error when every unit fails; with
/// `none_available()` when no unit of the ladder is available.
pub fn load_on_ladder<T, E: fmt::Display>(
    model: &str,
    preferred: ModelComputeUnit,
    available: &[ModelComputeUnit],
    placements: &ModelPlacements,
    none_available: impl FnOnce() -> E,
    mut attempt: impl FnMut(ModelComputeUnit) -> Result<T, E>,
) -> Result<(T, ModelPlacement), E> {
    let mut refusals: Vec<String> = Vec::new();
    let mut last: Option<E> = None;
    for unit in preferred.fallback_order() {
        if !available.contains(&unit) {
            refusals.push(format!("{}: no {} backend in this port", unit.as_str(), unit.as_str()));
            continue;
        }
        match attempt(unit) {
            Ok(value) => {
                let placement = ModelPlacement {
                    model: model.to_string(), requested_unit: preferred, unit,
                    fallback_reason: (!refusals.is_empty()).then(|| refusals.join("; ")),
                };
                placements.record(placement.clone());
                return Ok((value, placement));
            }
            Err(error) => {
                refusals.push(format!("{}: {}", unit.as_str(), rung_reason(&error)));
                last = Some(error);
            }
        }
    }
    Err(last.unwrap_or_else(none_available))
}
