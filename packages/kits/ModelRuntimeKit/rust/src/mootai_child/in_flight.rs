use crate::ModelComputeUnit;

pub(super) struct InFlight {
    pub(super) package_id: Option<String>,
    pub(super) unit: Option<ModelComputeUnit>,
    /// An answer to it with no error resets the breaker's count (a load's
    /// answer does not: a refusal can strike on the first prediction).
    pub(super) answers_work: bool,
    pub(super) serial: u64,
    /// Its caller was cancelled: the answer is dropped.
    pub(super) abandoned: bool,
}
