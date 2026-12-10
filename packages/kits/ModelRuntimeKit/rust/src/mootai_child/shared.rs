use std::ffi::OsString;
use std::path::PathBuf;
use std::sync::{Condvar, Mutex};
use super::{MootAIChildLimits, MootAIDeathReport, MootAIUptime, State};

pub(super) struct Shared {
    pub(super) executable: PathBuf,
    pub(super) arguments_prefix: Vec<OsString>,
    pub(super) limits: MootAIChildLimits,
    pub(super) uptime: MootAIUptime,
    pub(super) on_child_death: Option<MootAIDeathReport>,
    pub(super) state: Mutex<State>,
    /// Signalled on every change a waiter may be waiting for: an answer, a
    /// death, a stop, a load finished.
    pub(super) changed: Condvar,
}
