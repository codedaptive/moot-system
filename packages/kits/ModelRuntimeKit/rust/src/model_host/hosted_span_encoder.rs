use super::{HostedPlacement, HostedTextKind, ModelHostError};

/// A span encoder a `ModelHost` runs (CorpusKit's `hosting`). A refusal by the
/// Neural Engine, at load or on a run, is `ModelHostError::EngineRefused`.
pub trait HostedSpanEncoder: Send + Sync {
    /// One unit vector per text, in order.
    fn encode(&self, texts: &[String], kind: HostedTextKind) -> Result<Vec<Vec<f32>>, ModelHostError>;
    /// Where the encoder loaded; `None` for a runtime with no unit choice.
    fn hosted_placement(&self) -> Option<HostedPlacement>;
}
