use std::time::Duration;
use super::MootAIChildLimits;

impl MootAIChildLimits {
    /// The default for `idle`, in seconds.
    pub const DEFAULT_IDLE_SECONDS: u64 = 120;
    /// The default for `maximum_requests`.
    pub const DEFAULT_MAXIMUM_REQUESTS: u64 = 256;
    /// The default for `load_timeout`, in seconds.
    pub const DEFAULT_LOAD_TIMEOUT_SECONDS: u64 = 600;

    /// Limits with the given values; a zero takes its default.
    pub fn new(idle_seconds: u64, maximum_requests: u64, load_timeout_seconds: u64) -> Self {
        let or = |value: u64, default: u64| if value > 0 { value } else { default };
        Self {
            idle: Duration::from_secs(or(idle_seconds, Self::DEFAULT_IDLE_SECONDS)),
            maximum_requests: or(maximum_requests, Self::DEFAULT_MAXIMUM_REQUESTS),
            load_timeout: Duration::from_secs(or(load_timeout_seconds, Self::DEFAULT_LOAD_TIMEOUT_SECONDS)),
        }
    }

    /// Time with no request in flight before the child exits.
    pub fn idle(&self) -> Duration {
        self.idle
    }

    /// Answers after which the child is recycled.
    pub fn maximum_requests(&self) -> u64 {
        self.maximum_requests
    }

    /// The watchdog for a load and for an unload.
    pub fn load_timeout(&self) -> Duration {
        self.load_timeout
    }
}
