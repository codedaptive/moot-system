use crate::protocol::WorkerResponse;

/// How a request on the pipe ended.
pub(super) enum Outcome {
    Answered(WorkerResponse),
    Died(String),
    ProtocolFault(String),
}
