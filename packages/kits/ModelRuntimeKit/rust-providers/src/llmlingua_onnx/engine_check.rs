use super::*;

/// The check of a Neural Engine rung, run once that rung's session is created.
/// It is called with the instant the rung's creation started, the Core ML cache
/// directory and the graph's path. It returns `Some(evidence)` when the engine
/// refused the plan (the rung then fails as refused) and `None` when it did not.
/// Consumers pass it through `with_engine_check`, built on CorpusKit's
/// `engine_refusal` module, which this kit cannot call because it sits below
/// CorpusKit. The check may remove the refused plan's cache entry; this kit does
/// not perform that removal and does not guarantee it.
pub type EngineCheck = Arc<dyn Fn(Instant, &Path, &Path) -> Option<String> + Send + Sync>;
