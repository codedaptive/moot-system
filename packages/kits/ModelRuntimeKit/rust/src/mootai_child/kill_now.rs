use std::process::Child;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use super::{poll_failure_notice, reap_in_background, Polled, ReapPolicy};

/// Kill `process` at once (SIGKILL, which a wedged model cannot ignore) and
/// reap it, for the one end that no start can be refused by: a `Shared` being
/// dropped, whose child (or retained fallback stop) has no later start to wait
/// for it, so there is no pending count to keep and no refusal to record. The
/// wait for the exit is bounded all the same, by the reap deadline counted from
/// the end of the first look as in `kill_and_reap`: a child still unreaped then
/// goes to a detached reaper thread (`reap_in_background`) and the drop goes on,
/// so a stuck child cannot hold the thread that dropped the last clone. Every
/// other end, a launch that failed after its spawn included, goes through
/// `MootAIChild::begin_stop`, whose refusal and background reap are S-196.
///
/// Like every lifecycle kill it signals only after a poll reads the child
/// running (`ReapPolicy::look`), and `signalled` says a SIGKILL was already
/// sent (by a retained fallback stop), so none is sent twice. A poll that fails
/// (ECHILD aside, which is an exit) sends nothing and waits for nothing: the
/// pid may no longer be this process's child, so the handle is dropped (which
/// neither signals nor reaps) and the error is reported on standard error.
pub(super) fn kill_now(process: &Arc<Mutex<Child>>, policy: &ReapPolicy, mut signalled: bool) {
    let mut deadline: Option<Instant> = None;
    loop {
        let polled = {
            let mut child = process.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
            let polled = policy.look(&mut child, &mut signalled);
            if let Polled::Failed(error) = &polled {
                eprintln!("{}", poll_failure_notice(child.id(), error, signalled));
            }
            polled
        };
        // Armed after the first look, which sent the SIGKILL if it read the child running.
        let deadline = *deadline.get_or_insert_with(|| Instant::now() + policy.period);
        match polled {
            Polled::Exited | Polled::Failed(_) => return,
            Polled::Running if Instant::now() >= deadline => {
                reap_in_background(process, policy);
                return;
            }
            // 10 ms between looks: the thread dropping `Shared` waits here, so a
            // child that exits soon after its SIGKILL is reaped without a long
            // sleep; the mutex is released between looks.
            Polled::Running => std::thread::sleep(Duration::from_millis(10)),
        }
    }
}
