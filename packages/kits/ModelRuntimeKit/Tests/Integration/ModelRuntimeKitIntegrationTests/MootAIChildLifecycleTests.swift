#if os(macOS)
import Foundation
import Testing
@testable import ModelRuntimeKit

private typealias W = MootAIProtocol

/// When the child starts again: a GPU-first restart, a recycle, an idle exit
/// and a change of hosting.
@Suite("MootAIChild lifecycle")
struct MootAIChildLifecycleTests: MootAIChildFixtures {

/// A model left waiting (the Neural Engine refused it) restarts the child with
/// that model GPU-first and resends the load: child 1 answers the load (1) as
/// waiting; child 2, started with `--gpu-first p-model`, answers the resend (2).
@Test("a waiting answer restarts the child with the model GPU-first and resends the request")
func aWaitingModelRestartsGPUFirst() async throws {
    let timing = ChildPhaseTiming()
    defer { timing.report("aWaitingModelRestartsGPUFirst") }
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at: root) }
    var waiting = W.Response.failure(requestID: 1, error: "the Neural Engine refused p", errorCode: "waiting")
    waiting.loadState = [ModelLoadStatus(model: "p", state: .waiting,
        reason: "no ANE resources; restart mootai with --gpu-first \"p-model\"")]
    try frames([waiting], in: root, "waiting.bin")
    try frames([ack(2)], in: root, "ack.bin")
    let mootai = try child(#"echo "$@" >> "$0/arguments"; if [ "$1" = "--gpu-first" ]; then next; /bin/cat "$0/ack.bin"; "#
        + #"exec /bin/cat > /dev/null; fi; next; /bin/cat "$0/waiting.bin"; exec /bin/cat > /dev/null"#, in: root)
    timing.mark("backend-call")
    _ = try await mootai.backend(descriptor: try descriptor("p"), judgeTemplateSHA256: nil)
    timing.mark("backend-return")
    #expect(await mootai.childLaunches() == 2)
    let arguments = try String(contentsOf: root.appendingPathComponent("arguments"), encoding: .utf8)
    #expect(arguments == "\n--gpu-first p-model\n")
}

/// The request-count recycle: with `maximumRequests` 2, the load (1) and the
/// first classification (2) end the first child; the next classification
/// starts a fresh one, which loads the package again (3) and answers (4).
@Test("a child is recycled after its maximum answers")
func aChildIsRecycledAfterItsMaximumAnswers() async throws {
    let timing = ChildPhaseTiming()
    defer { timing.report("aChildIsRecycledAfterItsMaximumAnswers") }
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at: root) }
    try frames([ack(1)], in: root, "ack1.bin")
    try frames([classified(2)], in: root, "two.bin")
    try frames([ack(3)], in: root, "ack3.bin")
    try frames([classified(4)], in: root, "four.bin")
    let mootai = try child(#"if [ -e "$0/started" ]; then next; /bin/cat "$0/ack3.bin"; next; /bin/cat "$0/four.bin"; "#
        + #"exec /bin/cat > /dev/null; fi; /usr/bin/touch "$0/started"; next; /bin/cat "$0/ack1.bin"; "#
        + #"next; /bin/cat "$0/two.bin"; exec /bin/cat > /dev/null"#, in: root,
        limits: MootAIChildLimits(maximumRequests: 2))
    timing.mark("backend-call")
    let backend = try await mootai.backend(descriptor: try descriptor("p"), judgeTemplateSHA256: nil)
    timing.mark("backend-return")
    timing.mark("classification-1-call")
    _ = try await backend.classify(request())
    timing.mark("classification-1-return")
    #expect(await mootai.childLaunches() == 1)
    timing.mark("classification-2-call")
    _ = try await backend.classify(request())
    timing.mark("classification-2-return")
    #expect(await mootai.childLaunches() == 2)
}

/// The idle exit: with nothing in flight for `idleSeconds`, the child exits
/// and nothing answers `health` until a request starts a new one.
@Test("an idle child exits and health then reports no child")
func anIdleChildExits() async throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at: root) }
    var health = W.Response(protocolVersion: W.version, requestID: 2, result: nil, rawOutput: nil, error: nil)
    health.slots = ChipSlotCount(neuralEngine: 2, gpu: 2, cpu: 2)
    health.loadState = [ModelLoadStatus(model: "p", state: .running, unit: .neuralEngine)]
    try frames([ack(1)], in: root, "ack.bin")
    try frames([health], in: root, "health.bin")
    // The answering process measures as the child: it is exec'd before it answers, so the
    // memory read right after the answer never meets the shell mid-exec.
    let mootai = try child(#"next; /bin/cat "$0/ack.bin"; next; exec /bin/cat "$0/health.bin" -"#, in: root,
                           limits: MootAIChildLimits(idleSeconds: 1))
    _ = try await mootai.backend(descriptor: try descriptor("p"), judgeTemplateSHA256: nil)
    let reported = await mootai.health()
    #expect(reported?.slots == ChipSlotCount(neuralEngine: 2, gpu: 2, cpu: 2))
    #expect(reported?.loadStates == [ModelLoadStatus(model: "p", state: .running, unit: .neuralEngine)])
    #expect(reported?.residentBytes != nil)
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while await mootai.isRunning() {
        try #require(ContinuousClock.now < deadline, "the idle child did not exit")
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await mootai.health() == nil)
    #expect(await mootai.childLaunches() == 1)
}

/// A change of hosting restarts a running child between requests, with the
/// new start arguments: here the encoder's directory.
@Test("a hosting change restarts the child with the new arguments")
func aHostingChangeRestartsTheChild() async throws {
    let timing = ChildPhaseTiming()
    defer { timing.report("aHostingChangeRestartsTheChild") }
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at: root) }
    try frames([ack(1)], in: root, "ack1.bin")
    try frames([ack(2, "q")], in: root, "ack2.bin")
    let mootai = try child(#"echo "$@" >> "$0/arguments"; if [ "$1" = "--span-encoder" ]; then next; /bin/cat "$0/ack2.bin"; "#
        + #"exec /bin/cat > /dev/null; fi; next; /bin/cat "$0/ack1.bin"; exec /bin/cat > /dev/null"#, in: root)
    timing.mark("backend-p-call")
    _ = try await mootai.backend(descriptor: try descriptor("p"), judgeTemplateSHA256: nil)
    timing.mark("backend-p-return")
    timing.mark("hosting-change-call")
    await mootai.host { $0.spanEncoder = URL(fileURLWithPath: "/models/arctic") }
    timing.mark("hosting-change-return")
    timing.mark("backend-q-call")
    _ = try await mootai.backend(descriptor: try descriptor("q"), judgeTemplateSHA256: nil)
    timing.mark("backend-q-return")
    #expect(await mootai.childLaunches() == 2)
    let arguments = try String(contentsOf: root.appendingPathComponent("arguments"), encoding: .utf8)
    #expect(arguments == "\n--span-encoder /models/arctic\n")
}
}
#endif
