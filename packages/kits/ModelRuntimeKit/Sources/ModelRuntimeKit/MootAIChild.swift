#if os(macOS)
import Foundation
import Synchronization

/// The daemon's side of its mootai child (MODELRUNTIMEKIT_SPEC § The mootai
/// child): one child per process, over a private pipe, hosting every model the
/// process runs. Rust twin: `model_runtime_kit::mootai_child`. The actor's
/// members are in its `MootAIChild+<Topic>.swift` extensions.
///
/// **Requests.** Many run at once, matched to their answers by request id.
/// Each is sent only into a free slot of the chip its model runs on: every
/// answer reports the free slots per chip, and a send takes one until the next
/// answer reports again. A chip the child still answers `noSlot` for is waited
/// on and resent. A request for a model with no known chip yet is sent; the
/// child places it.
///
/// **Packages.** A classifier, judge, selector or LLMLingua package is loaded
/// in the child before its first request, and again in every new child.
///
/// **Failures.** A child that dies, or that a watchdog kills, fails nothing by
/// itself: its requests in flight are resent once to a fresh child; a second
/// death of the same request fails it. A request past its watchdog fails with
/// `timedOut` and kills the child, since it may be wedged on the engine. A
/// protocol fault (a frame that does not decode, an answer of another
/// protocol version, as a mootai of another build refuses this parent, or an
/// answer to no request in flight) also ends the child, but fails its
/// requests in flight with `malformedResponse` and resends none: a fresh child
/// of the same executable would answer the same way.
/// `maximumDeathsInARow` children that die with no work answered between them
/// open a breaker: every request fails at once with `unavailableBackend` until
/// `cooldownSeconds` after the last death, measured on a clock that never runs
/// backwards. A child that crashes by itself (`crashSignals`) while it holds
/// packages' requests reports each of those packages to `onChildDeath`, once,
/// so the product can clear their compiled caches before the next load.
///
/// **Refusals.** An answer that leaves its model `waiting` (the Neural Engine
/// refused it, and the child loads nothing on the GPU after a refusal) restarts
/// the child, once its requests in flight have answered, with that model
/// started GPU-first (`--gpu-first`), and resends the request; a model refused
/// again is returned as the child answered: a classify or generate whose final
/// answer is `resourceDenied` beside errorCode `waiting` throws
/// `ModelEngineRefusal` (`checkedRun`); any other answer that names a
/// `RuntimeFailure` (a classifier load, or `resourceDenied` with no errorCode)
/// is thrown as that failure, and one that names none (the Tiny's, encode,
/// score) is answered as waiting. The GPU-first set lasts until the child exits
/// idle, so the engine is tried again only between batches.
///
/// **Lifecycle.** The child starts on the first request and when the hosting
/// changes is restarted between requests (`host`). It exits after
/// `MootAIChildLimits.idleSeconds` with nothing in flight, and is recycled
/// after `maximumRequests` answers.
///
/// **Stops and reaps.** A stop closes the child's stdin and waits up to the
/// graceful-exit period (`setGracefulExitSeconds`, 5 s by default) for it to
/// exit, then kills it and waits up to the same period again for the kill to
/// be reaped. Both waits run synchronously in the actor, so a stop holds the
/// actor for at most twice that period; a child that exits earlier releases it
/// earlier. A child still unreaped when the reap deadline passes (stuck in
/// uninterruptible sleep) is not waited for further: the actor is released, the
/// child stays pending (`unreapedProcessID`) and still attached to the memory
/// probe, and a background task reaps it. While it is pending a start throws
/// `MootAIFailure.previousChildNotExited` at once and launches nothing, so two
/// children are never resident together (S-191).
public actor MootAIChild {
    // Rust normally waits for stops on its own stop thread; Swift must not hold
    // a shared cooperative-pool thread. This actor's blocking stop waits run on
    // its own serial dispatch queue instead (S-355), not a guaranteed private thread.
    private let queue = DispatchSerialQueue(label: MootAIChild.subsystem + ".MootAIChild")

    /// The actor's serial executor, keeping blocking stop waits off the cooperative pool.
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// The mootai executable.
    public nonisolated let executableURL: URL
    let argumentsPrefix: [String]
    let limits: MootAIChildLimits
    /// Seconds on a monotonic clock (system uptime), so a wall-clock change
    /// cannot stretch or shorten the breaker's cooldown.
    let uptime: @Sendable () -> TimeInterval
    let onChildDeath: (@Sendable (ModelPackageDescriptor) -> Void)?
    /// Who reports the child's memory, and the identity of the running child it
    /// reads. Held outside the actor's isolation: a stop that waits for the child
    /// to exit holds the actor (up to the graceful period plus the reap
    /// deadline), and a memory sample must not wait behind it. It names the
    /// stopping child until that child is reaped, and no child after.
    nonisolated let memory = MootAIMemoryProbe()
    /// Backend classification entries, observable even while a stop holds the actor.
    nonisolated let classificationArrivals = Mutex<UInt64>(0)

    var hosting = MootAIHosting()
    var gpuFirst: Set<String> = []
    var child: MootAIProcess?
    var launches: UInt64 = 0
    var nextRequestID: UInt64 = 1
    var inFlight: [UInt64: InFlight] = [:]
    /// Free slots per chip from the latest answer, less the sends since; empty before the first answer.
    var free: [ModelComputeUnit: Int] = [:]
    /// Every model's load state from the latest answer.
    var states: [String: ModelLoadStatus] = [:]
    /// The child must be replaced once its requests in flight have answered.
    var restartDue = false
    /// Every package loaded through this child, with what its load sends.
    var packages: [String: MootAIProtocol.ClassifierLoad] = [:]
    /// The packages loaded in the current child, and those being loaded.
    var childPackages: Set<String> = []
    var loadingPackages: Set<String> = []
    /// Seconds a graceful stop waits for the child to exit after its stdin
    /// closes before it kills it, and then the seconds the reap of the kill is
    /// given (the reap deadline); applies to children launched after a change
    /// (`setGracefulExitSeconds`).
    var gracefulExitSeconds = MootAIProcess.gracefulExitSeconds
    /// The reap observation handed to each child launched after `setReapObservation`:
    /// whether a process counts as still running. Its reaps (the wait after the
    /// kill, and the background reap of a child past its deadline) consult it.
    var reapObservation: @Sendable (Process) -> Bool = { $0.isRunning }
    /// A killed child not reaped by its reap deadline: still resident, so it
    /// stays counted until its exit is seen, by the background reap or by the
    /// check a start and `unreapedProcessID` make first (`confirmPendingReap`).
    /// Nil when none. While it is set `child` is nil; a start checks the
    /// observation and throws instead of launching if the record remains.
    var pendingReap: PendingReap?
    /// Maps the pid of a freshly launched child to the pid `launch` presents to
    /// the pipe-peer authentication as this launch's child. The identity is the
    /// pid itself; only tests replace it (`setCandidateProcessID`).
    var candidateProcessID: @Sendable (pid_t) -> pid_t = { $0 }
    var deathsInARow = 0
    var lastDeath: TimeInterval?
    /// Waiters for any change: an answer, a death, a stop.
    var waiters: [CheckedContinuation<Void, Never>] = []
    var waitingForSlot = 0
    /// Bumped by every request, so an idle reap knows a request came after it was scheduled.
    var useGeneration: UInt64 = 0

    /// A child of `executableURL` started with `argumentsPrefix` and the
    /// hosting's arguments, under `limits`, reporting a package whose request
    /// a crashed child held to `onChildDeath` (nil: no report). `uptime` is a
    /// seam for tests.
    ///
    /// - Throws: `MootAIFailure.unavailable` when the executable is not a
    ///   regular file with an exec bit set (symlinks followed), or when the
    ///   prefix is empty.
    public init(executableURL: URL, argumentsPrefix: [String] = ["serve"], limits: MootAIChildLimits = .standard,
                uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                onChildDeath: (@Sendable (ModelPackageDescriptor) -> Void)? = nil) throws {
        guard executableURL.isFileURL, MootAIChild.isExecutableFile(executableURL),
              !argumentsPrefix.isEmpty else {
            throw MootAIFailure.unavailable("mootai executable is unavailable")
        }
        self.executableURL = executableURL
        self.argumentsPrefix = argumentsPrefix
        self.limits = limits
        self.uptime = uptime
        self.onChildDeath = onChildDeath
    }
}
#endif
