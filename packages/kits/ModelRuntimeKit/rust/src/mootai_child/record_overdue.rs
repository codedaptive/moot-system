use std::sync::Weak;
use super::{MootAIChild, OverdueStop, Shared};

/// Record `overdue` as the stop that is past its reap deadline and wake the
/// starts waiting on a pending stop, which then refuse.
pub(super) fn record_overdue(shared: &Weak<Shared>, overdue: OverdueStop) {
    let Some(shared) = shared.upgrade() else { return };
    let child = MootAIChild { shared };
    let mut st = child.lock();
    st.overdue_stop = Some(overdue);
    child.shared.changed.notify_all();
    child.release(st);
}
