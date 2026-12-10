use crate::protocol::WorkerResponse;
use crate::{ModelHost, ModelHostError};
use super::code::code;

/// A model request that failed: `error`'s text, with `waiting` or `modelOff`
/// when the model's load state says so. Swift twin: `MootAIWire.failure`.
pub fn failure(id: u64, model: &str, error: &ModelHostError, host: &ModelHost) -> WorkerResponse {
    WorkerResponse { error_code: code(model, host), ..WorkerResponse::failure(id, error.to_string()) }
}
