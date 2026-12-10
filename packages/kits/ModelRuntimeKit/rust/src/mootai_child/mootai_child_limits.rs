use std::time::Duration;

/// The limits a `MootAIChild` runs under, as its host passes them. Zero takes
/// the default for each limit. The product's host builds them from its
/// `mootai.idle_seconds`, `mootai.maximum_requests` and
/// `mootai.load_timeout_seconds` settings. Swift twin: `MootAIChildLimits`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MootAIChildLimits {
    /// Time with no request in flight before the child exits: its memory
    /// returns, and a model started GPU-first is tried on the Neural Engine
    /// again at the next start.
    pub(super) idle: Duration,
    /// Answers after which the child is recycled: once its requests in flight
    /// have answered it exits and the next request starts a fresh one. An
    /// engine need not return an unloaded model's memory to the process (Core
    /// AI's six load-run-unload cycles grew 129 MiB to 4,457 MiB), so a
    /// long-running child is replaced rather than trusted to shrink.
    pub(super) maximum_requests: u64,
    /// The watchdog for a load and for an unload: a first load may compile its
    /// model (seconds to minutes), so the bound is generous; a child still
    /// loading after it is wedged. Classification and generation take their
    /// watchdog from the request's deadline, which every such request carries.
    pub(super) load_timeout: Duration,
}
