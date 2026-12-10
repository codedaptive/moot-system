//! A child that dies, crashes or hits its watchdog, and the breaker. Swift twins: `MootAIChildDeathTests.swift`, `MootAIChildBreakerTests.swift`.
use std::time::{Duration, Instant};
use crate::{ModelRuntimeBackend, RuntimeClassification, RuntimeFailure};
use super::test_support::*;
use super::super::*;

/// The child aborts (as an engine does on a refused program) while it holds a
/// classification: the parent lives, the package is reported for its compiled
/// cache, and the request is resent to a fresh child, which loads the package
/// again first. Child 1 answers the load (1) and aborts on the classification
/// (2); child 2 answers the reload (3) and the classification (4).
#[test]
fn an_aborted_request_is_resent_to_a_fresh_child() {
    let dir = scratch();
    let root = dir.path();
    frames(&[ack(1, "p")], root, "first.bin");
    frames(&[ack(3, "p")], root, "second-load.bin");
    frames(&[classified(4, 0.25)], root, "second-answer.bin");
    let deaths = DeathLog::default();
    let mootai = child_with(r#"if [ -e "$0/started" ]; then next; /bin/cat "$0/second-load.bin"; next; /bin/cat "$0/second-answer.bin"; exec /bin/cat > /dev/null; fi; /usr/bin/touch "$0/started"; next; /bin/cat "$0/first.bin"; next; kill -ABRT $$"#,
        root, MootAIChildLimits::default(), None, Some(&deaths));
    let mut backend = mootai.backend(&descriptor("p"), None).unwrap();
    let request = request();
    let answer = backend.classify(&request, &never()).unwrap();
    assert_eq!(answer, RuntimeClassification { request_id: request.request_id, scores: scores(0.25), covered_labels: 1, truncated: false });
    assert_eq!(mootai.child_launches(), 2);
    assert_eq!(deaths.all(), ["p"]);
    // One process is reported once: the first package loaded reports the child.
    // A sample never waits, so it reads None for the instant a watcher thread
    // holds the state; asking again lands it.
    assert!(eventually(|| backend.observed_memory(0).worker_bytes.is_some()));
    backend.unload();
    assert!(backend.observed_memory(0).worker_bytes.is_none());
    assert!(!mootai.is_running());
}

/// A child that closed its stdin makes the next frame's write fail: EPIPE, a
/// typed error, never a SIGPIPE that would end this test process. The resend's
/// reload is answered with the first child's frame (request 1), out of
/// protocol, so the request fails.
#[test]
fn a_write_to_a_child_with_no_reader_is_typed() {
    let dir = scratch();
    let root = dir.path();
    frames(&[ack(1, "p")], root, "ack.bin");
    let mootai = child(r#"next; /bin/cat "$0/ack.bin"; exec 0<&-; /usr/bin/touch "$0/closed"; exec /bin/sleep 5"#, root);
    let mut backend = mootai.backend(&descriptor("p"), None).unwrap();
    assert!(eventually(|| root.join("closed").exists()));
    assert_eq!(backend.classify(&request(), &never()).unwrap_err(), RuntimeFailure::MalformedOutput);
    assert_eq!(mootai.child_launches(), 2);
}

/// A refusal the engine repeats on every load would have each request start,
/// load and lose a child. Three children that end with no work answered
/// between them open the breaker: requests fail at once with
/// `UnavailableBackend` and start nothing, until the cooldown has passed. A
/// clock moved back counts as elapsed. Each failed request takes two children:
/// its first try and its resend. Each child reads its request before it exits,
/// so the request is always on the pipe when the child ends.
#[test]
fn deaths_in_a_row_open_the_breaker() {
    let dir = scratch();
    let clock = TestClock::new();
    let mootai = child_with("next; exit 1", dir.path(), MootAIChildLimits::default(), Some(clock.uptime()), None);
    let backend = |mootai: &MootAIChild| mootai.backend(&descriptor("p"), None).err().unwrap();
    assert!(matches!(backend(&mootai), MootAIFailure::InferenceFailed(_)));
    assert_eq!(mootai.child_launches(), 2);
    assert_eq!(backend(&mootai), MootAIFailure::Runtime(RuntimeFailure::UnavailableBackend));
    assert_eq!(mootai.child_launches(), 3);
    assert_eq!(backend(&mootai), MootAIFailure::Runtime(RuntimeFailure::UnavailableBackend));
    assert_eq!(mootai.child_launches(), 3);
    clock.advance(MootAIChild::COOLDOWN_SECONDS + 1.0);
    // One child after the cooldown; its death opens the breaker again at once (the count stays past three).
    assert_eq!(backend(&mootai), MootAIFailure::Runtime(RuntimeFailure::UnavailableBackend));
    assert_eq!(mootai.child_launches(), 4);
    // A clock moved back does not hold the breaker open.
    clock.advance(-1_000.0);
    assert_eq!(backend(&mootai), MootAIFailure::Runtime(RuntimeFailure::UnavailableBackend));
    assert_eq!(mootai.child_launches(), 5);
}

/// A refusal that strikes on the first prediction, after a load that worked,
/// is the shape the abort takes most often. Each child answers its load and
/// aborts on the classification; a load answered is not work answered, so the
/// third death opens the breaker. Loads are requests 1, 3, 5.
#[test]
fn load_then_abort_opens_the_breaker() {
    let dir = scratch();
    let root = dir.path();
    for (n, id) in [(1, 1), (2, 3), (3, 5)] { frames(&[ack(id, "p")], root, &format!("ack{n}.bin")); }
    let mootai = child(r#"n=$(( $(/bin/cat "$0/n" 2>/dev/null || echo 0) + 1 )); echo $n > "$0/n"; next; /bin/cat "$0/ack$n.bin"; next; kill -ABRT $$"#, root);
    let mut backend = mootai.backend(&descriptor("p"), None).unwrap();
    assert_eq!(backend.classify(&request(), &never()).unwrap_err(), RuntimeFailure::InferenceFailed);
    assert_eq!(backend.classify(&request(), &never()).unwrap_err(), RuntimeFailure::UnavailableBackend);
    assert_eq!(backend.classify(&request(), &never()).unwrap_err(), RuntimeFailure::UnavailableBackend);
    assert_eq!(mootai.child_launches(), 3);
}

/// A load that never answers is ended by the load watchdog, so one wedged
/// compile cannot hold every other model's requests; a watchdog's kill is the
/// parent's choice and reports no package.
#[test]
fn a_wedged_load_ends_at_its_watchdog_and_reports_nothing() {
    let dir = scratch();
    let deaths = DeathLog::default();
    let mootai = child_with("exec /bin/sleep 30", dir.path(), MootAIChildLimits::new(0, 0, 1), None, Some(&deaths));
    let start = Instant::now();
    assert_eq!(mootai.backend(&descriptor("q"), None).err().unwrap(),
        MootAIFailure::TimedOut("mootai request deadline exceeded".into()));
    assert!(start.elapsed() < Duration::from_secs(8));
    assert!(deaths.all().is_empty());
}

/// A child that exits, or is ended by a signal someone sends (SIGTERM, SIGINT
/// from a Ctrl-C), or answers a frame that does not decode, has not crashed on
/// the engine: no package is reported. After an exit or a sent signal the
/// resend's reload is answered with the first child's frame (request 1), out
/// of protocol, so the request fails; the frame that does not decode fails it
/// at once.
#[test]
fn endings_that_are_not_crashes_report_nothing() {
    let dir = scratch();
    let root = dir.path();
    frames(&[ack(1, "p")], root, "ack.bin");
    std::fs::write(root.join("garbage.bin"), [&[0u8, 0, 0, 3][..], b"{x}"].concat()).unwrap();
    // The garbage ending's sleep holds none of the shell's descriptors, so the sleep orphaned
    // when the protocol fault kills the shell keeps none of the test's output pipes open.
    for ending in ["kill -TERM $$", "kill -INT $$", "exit 1",
                   r#"/bin/cat "$0/garbage.bin"; /bin/sleep 1 </dev/null >/dev/null 2>&1; kill -ABRT $$"#] {
        let quiet = DeathLog::default();
        let mootai = child_with(&format!(r#"next; /bin/cat "$0/ack.bin"; next; {ending}"#), root,
            MootAIChildLimits::default(), None, Some(&quiet));
        let mut backend = mootai.backend(&descriptor("p"), None).unwrap();
        assert!(backend.classify(&request(), &never()).is_err(), "{ending}");
        assert!(quiet.all().is_empty(), "{ending}");
    }
}

/// A child that crashes during an unload reports nothing: an unload holds no
/// package's work. The second package keeps the child through the unload.
#[test]
fn a_crash_during_an_unload_reports_nothing() {
    let dir = scratch();
    let root = dir.path();
    frames(&[ack(1, "p")], root, "one.bin");
    frames(&[ack(2, "q")], root, "two.bin");
    let deaths = DeathLog::default();
    let mootai = child_with(r#"next; /bin/cat "$0/one.bin"; next; /bin/cat "$0/two.bin"; next; kill -ABRT $$"#, root,
        MootAIChildLimits::default(), None, Some(&deaths));
    let mut first = mootai.backend(&descriptor("p"), None).unwrap();
    let _second = mootai.backend(&descriptor("q"), None).unwrap();
    first.unload();
    assert!(deaths.all().is_empty());
}
