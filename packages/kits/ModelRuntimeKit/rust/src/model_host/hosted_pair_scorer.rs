use super::{HostedPlacement, ModelHostError};

/// A pair scorer a `ModelHost` runs (CorpusKit's `hosting`); its refusals as
/// for `HostedSpanEncoder`.
pub trait HostedPairScorer: Send + Sync {
    /// One logit per passage paired with `query`, in order.
    fn score(&self, query: &str, passages: &[String]) -> Result<Vec<f32>, ModelHostError>;
    /// Where the scorer loaded; `None` for a runtime with no unit choice.
    fn hosted_placement(&self) -> Option<HostedPlacement>;
}
