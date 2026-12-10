use super::*;
use std::sync::atomic::AtomicUsize;

struct CountingBackend {
    resident: Option<i64>,
    worker: Option<i64>,
    samples: Arc<AtomicUsize>,
}

impl ModelRuntimeBackend for CountingBackend {
    fn classify(&mut self, _: &ClassificationRequest, _: &AtomicBool)
        -> Result<RuntimeClassification, RuntimeFailure> {
        Err(RuntimeFailure::InferenceFailed)
    }

    fn generate(&mut self, _: &StructuredGenerationRequest, _: &AtomicBool)
        -> Result<RuntimeGeneration, RuntimeFailure> {
        Err(RuntimeFailure::InferenceFailed)
    }

    fn observed_memory(&self, now_millis: i64) -> RuntimeMemorySample {
        self.samples.fetch_add(1, Ordering::SeqCst);
        RuntimeMemorySample {
            resident_bytes: self.resident,
            worker_bytes: self.worker,
            sampled_at_millis: now_millis,
        }
    }

    fn unload(&mut self) {}
}

struct NoFactory;

impl ModelRuntimeBackendFactory for NoFactory {
    fn load(&self, _: &ModelPackageDescriptor)
        -> Result<Box<dyn ModelRuntimeBackend>, RuntimeFailure> {
        Err(RuntimeFailure::UnavailableBackend)
    }
}

fn seed_loaded(manager: &ModelRuntimeManager, id: &str, resident: i64, worker: i64,
    samples: &Arc<AtomicUsize>) -> Arc<Mutex<Box<dyn ModelRuntimeBackend>>> {
    let backend = Arc::new(Mutex::new(Box::new(CountingBackend {
        resident: Some(resident), worker: Some(worker), samples: Arc::clone(samples),
    }) as Box<dyn ModelRuntimeBackend>));
    {
        let mut inner = manager.inner.lock().unwrap();
        inner.loaded.insert(id.into(), Loaded {
            backend: Arc::clone(&backend), last_use: now_millis(),
        });
    }
    backend
}

fn seed_busy_handoff(manager: &ModelRuntimeManager, samples: &Arc<AtomicUsize>)
    -> Arc<Mutex<Box<dyn ModelRuntimeBackend>>> {
    let backend = seed_loaded(manager, "busy-pkg", 5, 7, samples);
    {
        let mut inner = manager.inner.lock().unwrap();
        let request_id = Uuid::new_v4();
        inner.busy.insert("busy-pkg".into());
        inner.waiters.push(Waiter {
            package_id: "busy-pkg".into(), request_id,
            priority: RuntimePriority::Foreground, granted: true,
        });
        inner.active.insert(request_id, (
            "busy-pkg".into(), Uuid::new_v4(), Arc::new(AtomicBool::new(false)),
        ));
    }
    backend
}

// Direct seeding makes the granted-waiter hand-off gap deterministic without a production hook.
// Busy remains set while the backend mutex is free, so try_lock alone cannot exclude sampling.
#[test]
fn status_counts_a_busy_backend_with_a_free_mutex_as_unobserved_without_sampling() {
    // A one-hour idle timeout keeps loaded backends resident throughout these status probes.
    let manager = ModelRuntimeManager::new(1_000, RuntimeHostPolicy::Worker,
        Arc::new(NoFactory), 3_600_000);
    let samples = Arc::new(AtomicUsize::new(0));
    let backend = seed_busy_handoff(&manager, &samples);
    let free = backend.try_lock().is_ok();
    assert!(free, "the busy hand-off backend mutex must be free before status");

    let status = manager.status(now_millis());
    assert_eq!(status.observed_resident_bytes, None);
    assert_eq!(status.observed_worker_bytes, None);
    assert_eq!(status.unobserved_backends, 1);
    assert_eq!(samples.load(Ordering::SeqCst), 0);
    assert_eq!(status.physical_copies, 1);
    assert_eq!(status.loaded_packages, ["busy-pkg"]);
    assert_eq!(status.queued_requests, 1);
    assert_eq!(status.active_requests, 0);

    {
        let mut inner = manager.inner.lock().unwrap();
        inner.busy.remove("busy-pkg");
    }
    let status = manager.status(now_millis());
    assert_eq!(status.observed_resident_bytes, Some(5));
    assert_eq!(status.observed_worker_bytes, Some(7));
    assert_eq!(status.unobserved_backends, 0);
    assert_eq!(samples.load(Ordering::SeqCst), 1);
}

// The same directly seeded hand-off gap must not hide an idle sibling's memory sample.
#[test]
fn status_samples_an_idle_sibling_but_not_a_busy_backend_with_a_free_mutex() {
    let manager = ModelRuntimeManager::new(1_000, RuntimeHostPolicy::Worker,
        Arc::new(NoFactory), 3_600_000);
    let busy_samples = Arc::new(AtomicUsize::new(0));
    let idle_samples = Arc::new(AtomicUsize::new(0));
    let backend = seed_busy_handoff(&manager, &busy_samples);
    seed_loaded(&manager, "idle-pkg", 80, 120, &idle_samples);
    let free = backend.try_lock().is_ok();
    assert!(free, "the busy hand-off backend mutex must be free before status");

    let status = manager.status(now_millis());
    assert_eq!(status.observed_resident_bytes, Some(80));
    assert_eq!(status.observed_worker_bytes, Some(120));
    assert_eq!(status.unobserved_backends, 1);
    assert_eq!(busy_samples.load(Ordering::SeqCst), 0);
    assert_eq!(idle_samples.load(Ordering::SeqCst), 1);
    assert_eq!(status.physical_copies, 2);
}
