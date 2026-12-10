/// How one rung failed: the Neural Engine refused its plan, or anything else.
pub(super) enum RungFailure { Refused(String), Failed(String) }
