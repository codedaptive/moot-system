//! The parent's side of its `mootai serve` child (MODELRUNTIMEKIT_SPEC § The
//! mootai child): one child per process, over a private pipe, hosting every
//! model the process runs. The child speaks worker protocol 6 (`protocol`);
//! its side is `mootai_wire`. Swift twin: `MootAIChild`.
//!
//! **Requests.** Many run at once, matched to their answers by request id.
//! Each is sent only into a free slot of the chip its model runs on: every
//! answer reports the free slots per chip (`slots`), and a send takes one until
//! the next answer reports again. A chip the child still answers `noSlot` for
//! is waited on and resent. A request for a model with no known chip yet is
//! sent; the child places it.
//!
//! **Packages.** A package is loaded in the child before its first request,
//! and again in every new child. The models named in the start options
//! (`MootAIHosting`, the worker options after `mootai serve`'s `--` included)
//! are hosted by every child.
//!
//! **Failures.** A child that dies, or that a watchdog kills, fails nothing by
//! itself: its requests in flight are resent once to a fresh child; a second
//! death of the same request fails it. A request past its watchdog fails with
//! `TimedOut` and kills the child. A child that answers out of protocol (a
//! frame that does not decode, an answer to no request in flight, another
//! protocol version, or its refusal of this one) is killed and its requests
//! fail at once with `MalformedResponse`, never resent.
//! `MAXIMUM_DEATHS_IN_A_ROW` children that end with no work answered between
//! them open a breaker until `COOLDOWN_SECONDS` after the last death. A child
//! that crashes by itself (`CRASH_SIGNALS`) reports each package whose request
//! it held to the death report, once.
//!
//! **Refusals.** An answer that leaves its model `waiting` restarts the child,
//! once its requests in flight have answered, with that model started
//! GPU-first (`--gpu-first`), and resends the request.
//!
//! **Cancellation.** A cancelled request stops its caller waiting; the shared
//! child is never killed for a cancellation.
//!
//! **Lifecycle.** The child starts on the first request, is restarted between
//! requests when the hosting changes (`host`), exits after
//! `MootAIChildLimits::idle` with nothing in flight, and is recycled after
//! `maximum_requests` answers. Every end of a child but the teardown leaves the
//! state at once and is finished in the background (`begin_stop`): a graceful
//! period for a stop on purpose, then a kill phase whose SIGKILL follows only a
//! poll that read the child running, and a reap deadline after which every
//! start is refused with `PreviousChildNotExited` until the exit is confirmed.
//! No start launches a child while another is unreaped.
//!
//! The executable, its leading arguments, the limits and the hosting are
//! plain values from the caller; this module reads no product settings.
//! Threads, not tasks: a reader and a writer per child, and an idle watch.

mod exchange_grace;
mod exchange_timeout;
mod resident_bytes_of;
mod mootai_child_limits;
mod mootai_child_limits_impl;
mod default_for_mootai_child_limits;
mod mootai_hosting;
mod mootai_hosting_impl;
mod mootai_health;
mod mootai_failure;
mod mootai_failure_impl;
mod display_for_mootai_failure;
mod error_for_mootai_failure;
mod mootai_uptime;
mod mootai_death_report;
mod shared;
mod drop_for_shared;
mod state;
mod running;
mod in_flight;
mod outcome;
mod mootai_child_impl;
#[cfg(test)]
mod mootai_child_test_seams;
mod mootai_child_hosting;
mod mootai_child_memory_sample;
mod mootai_child_backends;
mod mootai_child_packages;
mod mootai_child_exchange;
mod mootai_child_requests;
mod mootai_child_received;
mod mootai_child_ready;
mod mootai_child_launch;
mod mootai_child_ended;
mod mootai_child_begin_stop;
mod mootai_child_state_access;
mod model_runtime_backend_factory_for_mootai_child;
mod overdue_stop;
mod polled;
mod polled_impl;
mod is_no_such_child;
mod reap_policy;
mod reap_policy_impl;
mod fallback_stop;
mod fallback_stop_impl;
mod stop_ended;
mod stop_ended_impl;
mod drop_for_stop_ended;
mod run_stop;
mod forget;
mod unit_of;
mod checked;
mod monotonic_seconds;
mod is_executable_file;
mod no_sigpipe;
mod spawn_named;
mod spawn_stop;
mod kill_now;
mod reap_in_background;
mod poll_failure_notice;
mod exited_before;
mod kill_and_reap;
mod record_overdue;
mod crash_signal_if_ended;
mod crash_signal;
mod write_frames;
mod read_frames;
mod watch_idle;
mod mootai_backend;
mod mootai_backend_impl;
mod model_runtime_backend_for_mootai_backend;
#[cfg(all(test, unix))]
mod tests;

pub use self::{exchange_grace::*, exchange_timeout::*, mootai_backend::*, mootai_child_limits::*, mootai_death_report::*,
    mootai_failure::*, mootai_health::*, mootai_hosting::*, mootai_uptime::*};
use self::{checked::*, crash_signal::*, crash_signal_if_ended::*, exited_before::*, fallback_stop::*, forget::*,
    in_flight::*, is_executable_file::*, is_no_such_child::*, kill_and_reap::*, kill_now::*, monotonic_seconds::*,
    no_sigpipe::*, outcome::*, overdue_stop::*, poll_failure_notice::*, polled::*, read_frames::*, reap_in_background::*,
    reap_policy::*, record_overdue::*, resident_bytes_of::*, run_stop::*, running::*, shared::*, spawn_named::*,
    spawn_stop::*, state::*, stop_ended::*, unit_of::*, watch_idle::*, write_frames::*};

/// The process's mootai child (see the module note). Cloning shares the one
/// child; the child is killed when the last clone, and every backend over it,
/// has gone. Swift twin: `MootAIChild`.
#[derive(Clone)]
pub struct MootAIChild {
    shared: std::sync::Arc<Shared>,
}
