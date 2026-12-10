use std::collections::BTreeSet;
use crate::ModelPackageDescriptor;
use super::{MootAIChild, Outcome, Running, State};

impl MootAIChild {
    /// End child `serial`, which the parent did not choose to end (a death, a
    /// watchdog, a protocol fault), log why, count it toward the breaker, and
    /// answer its requests in flight: died (resent once) or, for a protocol
    /// fault, failed. A child that crashed by itself (`crash_signal`) while it
    /// held packages' requests reports those packages. The caller sampled the
    /// crash signal before taking the state lock, since the kill below would
    /// make every child look signalled.
    ///
    /// The child is killed at once (no graceful period) and reaped through
    /// `begin_stop`, normally on a stop thread, or by a fallback stop's
    /// nonblocking polls when that thread cannot start; neither route waits
    /// here: this runs under the state lock, and a child that stays unreaped
    /// after SIGKILL would otherwise hold that lock for as long as it stays
    /// stuck. Until its exit is confirmed the child counts in
    /// `State.stops_pending`, so the resend of its requests waits for it (and is
    /// refused with `PreviousChildNotExited` once the reap deadline, counted from
    /// the kill, has expired, S-196).
    pub(super) fn child_ended(&self, st: &mut State, serial: u64, reason: &str, crash_signal: Option<i32>, protocol_fault: bool) {
        if st.child.as_ref().map(|running| running.serial) != Some(serial) { return; }
        let running = st.child.take().expect("checked the serial above");
        // Dropping the request channel closes the writer thread's queue, as a graceful stop does.
        let Running { process, process_id, requests, .. } = running;
        drop(requests);
        self.begin_stop(st, process, process_id, false);
        eprintln!("mootai child {serial} ended{}: {reason}",
            crash_signal.map(|signal| format!(" (signal {signal})")).unwrap_or_default());
        st.child_packages.clear();
        st.deaths_in_a_row += 1;
        st.last_death = Some((self.shared.uptime)());
        let ended = std::mem::take(&mut st.in_flight);
        if crash_signal.is_some() {
            let held: BTreeSet<&String> = ended.values().filter_map(|entry| entry.package_id.as_ref()).collect();
            let reports: Vec<ModelPackageDescriptor> = held.into_iter()
                .filter_map(|package_id| st.packages.get(package_id).map(|load| load.descriptor.clone())).collect();
            st.reports.extend(reports);
        }
        for (id, entry) in ended {
            if entry.abandoned { continue; }
            let outcome = if protocol_fault { Outcome::ProtocolFault(reason.into()) } else { Outcome::Died(reason.into()) };
            st.outcomes.insert(id, outcome);
        }
        self.shared.changed.notify_all();
    }

    /// End the child on purpose (a restart, a recycle, an idle exit, nothing
    /// left to host): its stdin closes and it exits on the end of file, killed
    /// once `GRACEFUL_EXIT`, counted from this call, has passed with it still
    /// running. The kill phase then has its own deadline, a further
    /// `GRACEFUL_EXIT` counted from the end of its first look (the SIGKILL when
    /// one was sent; with no signal when the poll failed, or a fallback stop's
    /// first attempt on a busy handle), which bounds the wait before starts are
    /// refused, not the reap itself: background polling continues until exit is
    /// confirmed (`begin_stop`), without blocking the caller.
    /// The stop counts in `State.stops_pending` until the child is
    /// reaped, and `ready_child` starts no child while the count is above zero,
    /// so the stopping child is gone before any replacement starts.
    pub(super) fn stop_child(&self, st: &mut State) {
        let Some(running) = st.child.take() else { return };
        st.child_packages.clear();
        let Running { process, process_id, requests, .. } = running;
        drop(requests);
        self.begin_stop(st, process, process_id, true);
    }
}
