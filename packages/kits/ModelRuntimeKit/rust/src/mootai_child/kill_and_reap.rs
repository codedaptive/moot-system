use std::process::Child;
use std::sync::{Mutex, Weak};
use std::time::{Duration, Instant};
use super::{record_overdue, OverdueStop, Polled, ReapPolicy, Shared};

/// Kill `process` (pid `process_id`) with SIGKILL (which a wedged model cannot
/// ignore) and poll its reap. Each look (`ReapPolicy::look`) polls first: the
/// SIGKILL goes with the first poll that reads the child running, and a poll
/// that failed sends none. The reap deadline, `policy.period`, is counted from
/// the end of the first look (after the SIGKILL when it was sent, and at that
/// same point when the poll failed and none went out), not from the start of the
/// stop; it bounds the start's wait, not the reap (S-196). Past it with the
/// child still unreaped, the stop is recorded in `State.overdue_stop` (under the
/// state lock, waking the waiting starts) so a start is refused at once; the
/// looks then go on until a poll confirms the exit. The confirmation is a read
/// exit status or ECHILD (another process reaped the child); any other poll
/// error leaves the stop pending, and the looks go on. The caller's `StopEnded`
/// then lowers the count and clears the record. Each look takes the `Child`
/// mutex with a blocking `lock`. The lifecycle holds that mutex for one
/// nonblocking poll at a time (and a look's SIGKILL), and a memory sample
/// (`MootAIChild::sampled_resident_bytes`) holds it across its poll and its read
/// of the resident size (`resident_bytes_of`: `proc_pidinfo` on macOS, the
/// `/proc/<pid>/status` read on Linux), so a look can wait for that read; no
/// holder waits on the child.
/// It polls `try_wait` instead of blocking in `wait` so the reap can be held by
/// `policy` in tests, and so the `Child` mutex is free between looks for the
/// samplers' `try_lock`. The signal and deadline are stored in the caller's
/// `StopEnded` guard as they occur, so a panic in a later look cannot erase
/// either committed effect when the guard hands the stop to its successor.
pub(super) fn kill_and_reap(process: &Mutex<Child>, process_id: u32, shared: &Weak<Shared>, policy: &ReapPolicy,
                 signalled: &mut bool, reap_deadline: &mut Option<Instant>) {
    let mut overdue = false;
    loop {
        let polled = policy.look(&mut process.lock().unwrap_or_else(|poisoned| poisoned.into_inner()), signalled);
        // Armed once, right after the first look: that look is the kill phase's
        // first, and the SIGKILL has gone when it read the child running.
        let reap_deadline = *reap_deadline.get_or_insert_with(|| Instant::now() + policy.period);
        match polled {
            Polled::Exited => return,
            Polled::Running | Polled::Failed(_) => {
                if !overdue && Instant::now() >= reap_deadline {
                    overdue = true;
                    record_overdue(shared, OverdueStop { process_id, waited_seconds: policy.period.as_secs_f64() });
                }
                // 10 ms between looks, as in `kill_now`: starts may be waiting on
                // this stop in `ready_child` until the reap or the deadline, so
                // this thread sees either within about 10 ms; the `Child` mutex
                // is free between looks.
                std::thread::sleep(Duration::from_millis(10));
            }
        }
    }
}
