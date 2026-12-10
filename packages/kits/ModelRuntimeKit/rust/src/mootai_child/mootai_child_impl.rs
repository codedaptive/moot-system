use std::ffi::OsString;
use std::path::PathBuf;
use std::sync::{Arc, Condvar, Mutex};
use std::time::Duration;
use super::{is_executable_file, monotonic_seconds, MootAIChild, MootAIChildLimits, MootAIDeathReport, MootAIFailure, MootAIUptime, Shared, State};

impl MootAIChild {
    /// Deaths in a row, with no work answered between them, that open the breaker.
    pub const MAXIMUM_DEATHS_IN_A_ROW: u32 = 3;
    /// Seconds the breaker stays open after the last death.
    pub const COOLDOWN_SECONDS: f64 = 300.0;
    /// The tries a request gets across child deaths: the first and one resend.
    pub(super) const ATTEMPTS: u32 = 2;
    /// The signals a crash ends a child with: SIGABRT (an engine's abort on a
    /// refused program) and the faults. Exits and the signals someone sends
    /// (SIGINT, SIGTERM, SIGHUP, SIGKILL) are not crashes.
    #[cfg(unix)]
    pub const CRASH_SIGNALS: [i32; 5] = [libc::SIGABRT, libc::SIGSEGV, libc::SIGBUS, libc::SIGILL, libc::SIGTRAP];
    /// How long a child whose pipe just ended is given to be reaped before its
    /// ending is read: a child that crashed has exited, or is about to.
    pub(super) const ENDED_WITHIN: Duration = Duration::from_secs(1);
    /// How long a graceful stop gives the child to exit after its stdin
    /// closes, counted from the stop request, before it kills it, so a child
    /// wedged in its unload cannot linger. It is also the length of the reap
    /// deadline (S-196), which is counted from the kill instead: from the end of
    /// the kill phase's first look (the SIGKILL when that look read the child
    /// running; with no signal when its poll failed, or a fallback stop's first
    /// kill-phase attempt when the handle was busy). This long after that point
    /// a child still unreaped is an overdue stop, still counted in
    /// `State.stops_pending`, and a start is refused.
    pub(super) const GRACEFUL_EXIT: Duration = Duration::from_secs(5);
    /// The longest a waiter sleeps before it looks at its cancellation flag and
    /// its watchdog again; every change wakes it sooner.
    pub(super) const POLL: Duration = Duration::from_millis(20);
    /// The mootai answers that refuse this protocol start with this.
    pub(super) const VERSION_REFUSAL: &'static str = "unsupported mootai protocol ";

    /// A child of `executable` started with `arguments_prefix` (`["serve"]`
    /// for mootai) and the hosting's options, under `limits`, reporting each
    /// package whose request a crashed child held to `on_child_death`.
    ///
    /// Errors: `Unavailable` when the executable is not a regular file with an
    /// exec bit set (symlinks followed) or the prefix is empty.
    pub fn new(executable: impl Into<PathBuf>, arguments_prefix: Vec<OsString>, limits: MootAIChildLimits,
               on_child_death: Option<MootAIDeathReport>) -> Result<Self, MootAIFailure> {
        Self::with_clock(executable, arguments_prefix, limits, Arc::new(monotonic_seconds), on_child_death)
    }

    /// `new` with the breaker's clock supplied (`uptime`, seconds that never
    /// run backwards; a seam for tests).
    pub fn with_clock(executable: impl Into<PathBuf>, arguments_prefix: Vec<OsString>, limits: MootAIChildLimits,
                      uptime: MootAIUptime, on_child_death: Option<MootAIDeathReport>) -> Result<Self, MootAIFailure> {
        let executable = executable.into();
        if !is_executable_file(&executable) || arguments_prefix.is_empty() {
            return Err(MootAIFailure::Unavailable("mootai executable is unavailable".into()));
        }
        let state = State { next_request_id: 1, ..State::default() };
        Ok(Self { shared: Arc::new(Shared { executable, arguments_prefix, limits, uptime, on_child_death,
            state: Mutex::new(state), changed: Condvar::new() }) })
    }

    /// The number of children started so far: each one loads its models
    /// afresh, so a runtime re-verifies its package after a new one.
    pub fn child_launches(&self) -> u64 { self.read(|st| st.launches) }

    /// The requests written to the child and not yet answered (diagnostics).
    pub fn requests_in_flight(&self) -> usize { self.read(|st| st.in_flight.len()) }

    /// Whether a child runs now (diagnostics); nothing is started to answer.
    pub fn is_running(&self) -> bool { self.read(|st| st.child.is_some()) }
}
