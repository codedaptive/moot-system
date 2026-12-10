use std::sync::{Arc, Condvar, Mutex};
use super::{Inner, idle_eligible};

/// Remove due backends under the manager lock, then unload outside it. The
/// unloading fence keeps a new reservation from racing a child shutdown.
pub(super) fn unload_due(inner:&Arc<Mutex<Inner>>,wake:&Arc<Condvar>,now:i64,idle_millis:i64) {
    let due={
        let mut state=inner.lock().unwrap();
        let ids:Vec<_>=state.loaded.iter().filter(|(id,loaded)|
            idle_eligible(&state,id) && now.saturating_sub(loaded.last_use)>=idle_millis.max(0))
            .map(|(id,_)|id.clone()).collect();
        ids.into_iter().filter_map(|id|{
            state.unloading.insert(id.clone());
            state.loaded.remove(&id).map(|loaded|(id,loaded.backend))
        }).collect::<Vec<_>>()
    };
    for (id,backend) in due {
        backend.lock().unwrap().unload();
        inner.lock().unwrap().unloading.remove(&id);
        wake.notify_all();
    }
}
