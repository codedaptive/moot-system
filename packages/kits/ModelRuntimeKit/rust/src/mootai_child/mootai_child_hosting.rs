use std::sync::atomic::AtomicBool;
use std::time::Duration;
use crate::protocol::{HealthRequest, WorkerRequest};
use super::{MootAIChild, MootAIHealth, MootAIHosting};

impl MootAIChild {
    /// Host what `change` makes of the hosting from the next start on. A
    /// change while a child runs restarts it once its requests in flight have
    /// answered.
    pub fn host(&self, change: impl FnOnce(&mut MootAIHosting)) {
        let mut st = self.lock();
        let mut next = st.hosting.clone();
        change(&mut next);
        if next != st.hosting {
            st.hosting = next;
            if st.child.is_some() { st.restart_due = true; }
        }
        self.release(st);
    }

    /// The hosting in force.
    pub fn current_hosting(&self) -> MootAIHosting { self.read(|st| st.hosting.clone()) }

    /// The child's latest answer about its models and chips, asked with a
    /// `health` request; `None` when no child runs (none is started to answer)
    /// or it does not answer. The round trip waits for the answer; the
    /// `resident_bytes` field is taken without waiting on any lock, so it is
    /// `None` while another thread holds the state or the child.
    pub fn health(&self) -> Option<MootAIHealth> {
        if !self.is_running() { return None; }
        let (response, _) = self.exchange(None, None, Duration::from_secs(30), false,
            &|id| WorkerRequest { health: Some(HealthRequest {}), ..WorkerRequest::empty(id) }, &AtomicBool::new(false)).ok()?;
        Some(MootAIHealth { slots: response.slots, load_states: response.load_state.unwrap_or_default(),
            resident_bytes: self.sampled_resident_bytes(None) })
    }

    /// Register `owner` (a package id or a hosted model's name) as one that
    /// asks for the child's memory.
    pub fn add_memory_owner(&self, owner: &str) {
        let mut st = self.lock();
        if !st.memory_owners.iter().any(|known| known == owner) { st.memory_owners.push(owner.into()); }
        self.release(st);
    }

    /// Stop `owner` asking for the child's memory.
    pub fn remove_memory_owner(&self, owner: &str) {
        let mut st = self.lock();
        st.memory_owners.retain(|known| known != owner);
        self.release(st);
    }

    /// The child's resident bytes for `owner`: reported to the first owner
    /// only, so a sum over owners counts the one process once; `None` for
    /// every other owner and while no child runs (a pending stop leaves none
    /// running, however long its reap takes). Returns at once: `None` also
    /// while the state or the child is held by another thread.
    pub fn resident_bytes(&self, owner: &str) -> Option<i64> { self.sampled_resident_bytes(Some(owner)) }
}
