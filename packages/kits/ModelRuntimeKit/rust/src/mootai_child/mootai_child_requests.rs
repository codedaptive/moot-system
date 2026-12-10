use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::MutexGuard;
use std::time::Instant;
use crate::protocol::WorkerRequest;
use crate::{RuntimeFailure, SLOTS_PER_CHIP};
use super::{unit_of, InFlight, MootAIChild, MootAIFailure, Outcome, State};

impl MootAIChild {
    /// Write one request to the running child; its id and the child's serial.
    pub(super) fn send(&self, st: &mut State, build: &dyn Fn(u64) -> WorkerRequest, model: Option<&str>, package_id: Option<&str>,
            answers_work: bool) -> (u64, u64) {
        let id = st.next_request_id;
        st.next_request_id += 1;
        let unit = model.and_then(|model| unit_of(st, model));
        if let Some(unit) = unit { *st.free.entry(unit).or_insert(SLOTS_PER_CHIP as i64) -= 1; }
        let serial = st.child.as_ref().map_or(0, |running| running.serial);
        st.in_flight.insert(id, InFlight { package_id: package_id.map(String::from), unit, answers_work, serial,
            abandoned: false });
        st.idle_since = None;
        if let Some(running) = &st.child {
            // The writer stops only after a write failed, and that failure ends this child and answers the
            // request as died; a send it can no longer take needs nothing more.
            let _ = running.requests.send(build(id));
        }
        (id, serial)
    }

    /// Wait for how request `id` on child `serial` ended: its answer, its
    /// child's death or protocol fault, its caller's cancellation, or its
    /// watchdog at `deadline`, which kills the child.
    pub(super) fn await_outcome<'a>(&'a self, mut st: MutexGuard<'a, State>, id: u64, serial: u64, deadline: Instant,
                         cancelled: &AtomicBool) -> (MutexGuard<'a, State>, Result<Outcome, MootAIFailure>) {
        loop {
            if let Some(outcome) = st.outcomes.remove(&id) { return (st, Ok(outcome)); }
            if cancelled.load(Ordering::Acquire) {
                if let Some(entry) = st.in_flight.get_mut(&id) { entry.abandoned = true; }
                return (st, Err(MootAIFailure::Runtime(RuntimeFailure::Cancelled)));
            }
            let now = Instant::now();
            if now >= deadline {
                if st.in_flight.get(&id).is_some_and(|entry| entry.serial == serial) {
                    st.in_flight.remove(&id);
                    self.child_ended(&mut st, serial, &format!("request {id} outlived its watchdog"), None, false);
                }
                return (st, Err(MootAIFailure::TimedOut("mootai request deadline exceeded".into())));
            }
            st = self.wait(st, (deadline - now).min(Self::POLL));
        }
    }
}
