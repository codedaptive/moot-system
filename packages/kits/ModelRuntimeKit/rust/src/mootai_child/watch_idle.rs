use std::sync::Weak;
use std::time::Duration;
use super::{MootAIChild, Shared};

/// Child `serial`'s idle exit: with nothing in flight for `idle`, the child
/// is stopped and the GPU-first set cleared, so a better unit is tried again
/// at the next start, between batches. Looks every quarter of `idle`, clamped
/// to 10 ms..1 s (so once a second at the default idle of 120 s), and holds no
/// reference to the child between looks. Once its child has left, it ends,
/// unless a fallback stop (`State.fallback_stop`) is pending: then it keeps
/// looking, and each look's `lock` polls that stop, until no fallback remains.
pub(super) fn watch_idle(shared: Weak<Shared>, serial: u64, idle: Duration) {
    // The watcher's cadence is also the cadence at which it polls a fallback
    // stop that no other call is advancing: a quarter of `idle`, clamped to
    // 10 ms..1 s. At the default idle of 120 s it is the 1 s ceiling, so such a
    // stop's SIGKILL (and its overdue record) can come up to about one second
    // after its graceful period ends. That is the idle watcher's existing
    // cadence and is not changed for the reap deadline; a start waiting in
    // `ready_child` polls the stop every `POLL` (20 ms) instead.
    let look = (idle / 4).clamp(Duration::from_millis(10), Duration::from_secs(1));
    loop {
        std::thread::sleep(look);
        let Some(shared) = shared.upgrade() else { return };
        let child = MootAIChild { shared };
        let mut st = child.lock();
        if st.child.as_ref().map(|running| running.serial) != Some(serial) {
            // The stop-thread fallback needs no new thread: this watcher stays
            // alive to reap it, even when there is no caller waiting to start.
            let fallback_pending = st.fallback_stop.is_some();
            child.release(st);
            if fallback_pending { continue; }
            return;
        }
        let idle_for = st.idle_since.filter(|_| st.in_flight.is_empty()).map(|since| since.elapsed());
        if idle_for.is_some_and(|idle_for| idle_for >= idle) {
            child.stop_child(&mut st);
            st.gpu_first.clear();
            let fallback_pending = st.fallback_stop.is_some();
            child.release(st);
            if fallback_pending { continue; }
            return;
        }
        child.release(st);
    }
}
