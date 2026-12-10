use std::collections::BTreeSet;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};
use crate::protocol::{WorkerRequest, WorkerResponse};
use crate::{ModelLoadStatus, RuntimeFailure, SLOTS_PER_CHIP};
use super::{checked, unit_of, MootAIChild, MootAIFailure, Outcome};

impl MootAIChild {
    /// One request about `model` (a package id or a hosted model's name;
    /// `None` for one that takes no slot), built by `build` from its request
    /// id, with its answer and the serial of the child that answered it.
    /// `package_id` names a package the request needs loaded first. An answer
    /// with no error to a request that `answers_work` resets the breaker's
    /// count. A cancelled caller stops waiting (`RuntimeFailure::Cancelled`);
    /// its request, if the child has it, runs on and its answer is dropped.
    /// Public for a kit's own client of the child (for example
    /// FactExtractionKit's Tiny client), which builds its own requests.
    /// Swift twin: `MootAIChild.exchange`.
    pub fn exchange(&self, model: Option<&str>, package_id: Option<&str>, timeout: Duration, answers_work: bool,
                build: &dyn Fn(u64) -> WorkerRequest, cancelled: &AtomicBool)
        -> Result<(WorkerResponse, u64), MootAIFailure> {
        let mut deaths = 0;
        let mut restarted_for: BTreeSet<String> = BTreeSet::new();
        loop {
            if cancelled.load(Ordering::Acquire) { return Err(MootAIFailure::Runtime(RuntimeFailure::Cancelled)); }
            let st = self.lock();
            let (mut st, ready) = self.ready_child(st, cancelled);
            if let Err(failure) = ready {
                self.release(st);
                return Err(failure);
            }
            if let Some(package_id) = package_id {
                if !st.child_packages.contains(package_id) {
                    let known = st.packages.contains_key(package_id);
                    self.release(st);
                    if !known { return Err(MootAIFailure::Runtime(RuntimeFailure::UnsupportedPackage)); }
                    self.ensure_loaded(package_id, cancelled)?;
                    continue;
                }
            }
            // No free slot on the model's chip: wait for an answer to free one. With nothing in flight
            // the count is stale (no answer is coming), so the request goes and the child decides.
            if let Some(unit) = model.and_then(|model| unit_of(&st, model)) {
                if st.free.get(&unit).copied().unwrap_or(SLOTS_PER_CHIP as i64) <= 0 && !st.in_flight.is_empty() {
                    st.waiting_for_slot += 1;
                    st = self.wait(st, Self::POLL);
                    st.waiting_for_slot -= 1;
                    self.release(st);
                    continue;
                }
            }
            let (id, serial) = self.send(&mut st, build, model, package_id, answers_work);
            let (st, outcome) = self.await_outcome(st, id, serial, Instant::now() + timeout, cancelled);
            self.release(st);
            match outcome? {
                Outcome::Answered(response) => {
                    match response.error_code.as_deref() {
                        Some("noSlot") => {
                            let st = self.lock();
                            if st.in_flight.is_empty() {
                                self.release(st);
                                std::thread::sleep(Duration::from_millis(50));
                            } else {
                                let st = self.wait(st, Self::POLL);
                                self.release(st);
                            }
                            continue;
                        }
                        Some("waiting") => {
                            let value = model.and_then(|model| response.load_state.iter().flatten()
                                .find(|status| status.model == model)).and_then(ModelLoadStatus::gpu_first_value);
                            if let Some(value) = value.filter(|value| restarted_for.insert(value.clone())) {
                                eprintln!("mootai: {} is waiting on the Neural Engine; restarting with --gpu-first {value}",
                                    model.unwrap_or_default());
                                let mut st = self.lock();
                                st.gpu_first.insert(value);
                                st.restart_due = true;
                                self.release(st);
                                continue;
                            }
                        }
                        _ => {}
                    }
                    return checked(response).map(|response| (response, serial));
                }
                Outcome::Died(reason) => {
                    deaths += 1;
                    if deaths >= Self::ATTEMPTS {
                        return Err(MootAIFailure::InferenceFailed(
                            format!("mootai child died twice on one request: {reason}")));
                    }
                }
                Outcome::ProtocolFault(reason) => {
                    return Err(MootAIFailure::MalformedResponse(
                        format!("mootai answered out of protocol: {reason}")));
                }
            }
        }
    }
}
