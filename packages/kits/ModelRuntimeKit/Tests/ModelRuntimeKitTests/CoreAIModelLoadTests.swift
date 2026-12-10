#if os(macOS) && canImport(CoreAI)
import CoreAI
import Foundation
import ModelRuntimeKit
import Synchronization
import Testing
@testable import ModelRuntimeKitProviders

/// The Core AI load on the compute ladder (`CoreAIModelLoad`), driven by
/// scripted rungs and a scripted engine guard; no real model is loaded. The
/// guard is process-wide, so these tests run one at a time and put it back.
/// The Rust port has no Neural Engine rung and no twin.
@Suite("Core AI model load", .serialized)
struct CoreAIModelLoadTests {
    /// The refusal the scripted guard throws after the engine compile, as a
    /// guard that read Core AI's GPU fallback from the log does.
    private struct CompileRefused: Error, CustomStringConvertible {
        var description: String { "the Neural Engine refused the compile of model.aimodel (transient)" }
    }

    /// A guard that runs the compile, counts it, and throws `CompileRefused`
    /// when `refuses`.
    private final class ScriptedGuard: CoreAIEngineCompileGuard {
        let refuses: Bool
        private let calls = Mutex(0)
        init(refuses: Bool) { self.refuses = refuses }
        var count: Int { calls.withLock { $0 } }
        func compile<T>(_ asset: URL, _ load: () async throws -> T) async throws -> T {
            calls.withLock { $0 += 1 }
            let value = try await load()
            if refuses { throw CompileRefused() }
            return value
        }
    }

    /// Counts compiles across the closures of one test.
    private final class UnitLog: Sendable {
        private let value = Mutex(0)
        var count: Int { value.withLock { $0 } }
        /// Count one compile; the count after it.
        @discardableResult func append(_ options: SpecializationOptions) -> Int { value.withLock { $0 += 1; return $0 } }
    }

    /// An asset directory that exists, so the load passes its asset check.
    private static func asset() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ladder-\(UUID().uuidString)/model.aimodel")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `body` with `engineGuard` set to `scripted`, put back after.
    private static func guarded<T>(_ scripted: ScriptedGuard?, _ body: () async throws -> T) async rethrows -> T {
        let saved = CoreAIModelLoad.engineGuard
        CoreAIModelLoad.engineGuard = scripted
        defer { CoreAIModelLoad.engineGuard = saved }
        return try await body()
    }

    @Test("an engine-refused compile loads on the GPU, with the fallback recorded")
    func anEngineRefusalLoadsOnTheGPU() async throws {
        let url = try Self.asset()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let scripted = ScriptedGuard(refuses: true), placements = ModelPlacements(), units = UnitLog()
        let value = try await Self.guarded(scripted) {
            try await CoreAIModelLoad.load(url, name: "gliclass finder member age", preferring: .neuralEngine,
                                           recordingIn: placements, rule: .fallBack, gpuFirst: [],
                                           refusedInProcess: { false }) { options in
                // The guard discards the engine rung's program; the GPU rung's is used.
                units.append(options) == 1 ? "a GPU program under the engine's label" : "the GPU rung's program"
            }
        }
        #expect(value == "the GPU rung's program")
        // The guard ran for the engine rung only; the GPU rung asks for no engine.
        #expect(scripted.count == 1 && units.count == 2)
        #expect(placements.all() == [ModelPlacement(model: "gliclass finder member age", requestedUnit: .neuralEngine,
            unit: .gpu, fallbackReason: "neural-engine: the Neural Engine refused the compile of model.aimodel (transient)")])
    }

    @Test("CoreAIModelLoad under the wait rule: a refused engine stops the load, a GPU-first name starts at the GPU, a GPU rung after a refusal is barred")
    func theLoadFollowsTheProcessRules() async throws {
        let url = try Self.asset()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let refusal = NSError(domain: "com.apple.CoreAI", code: 54,
                              userInfo: [NSLocalizedDescriptionKey: "Program load failed — no ANE resources (transient; retry)"])
        let units = UnitLog()
        try await Self.guarded(nil) {
            // Wait: the refused engine ends the load; nothing is compiled on the GPU.
            var notes = 0
            await #expect(throws: ModelEngineRefusal.self) {
                _ = try await CoreAIModelLoad.load(url, name: "member", preferring: .neuralEngine, recordingIn: ModelPlacements(),
                                                   rule: .wait, gpuFirst: [], refusedInProcess: { false },
                                                   noteRefusal: { notes += 1 }) { options -> Int in
                    units.append(options); throw refusal
                }
            }
            #expect(units.count == 1 && notes == 1)
            // The default walks on to the GPU after the same refusal.
            let fallen = try await CoreAIModelLoad.load(url, name: "member", preferring: .neuralEngine, recordingIn: ModelPlacements(),
                                                        rule: .fallBack, gpuFirst: [], refusedInProcess: { true }) { options -> Int in
                if units.append(options) == 2 { throw refusal }
                return 7
            }
            #expect(fallen == 7 && units.count == 3)
            // A GPU-first name starts at the GPU: one compile, no engine attempt.
            _ = try await CoreAIModelLoad.load(url, name: "judge", preferring: .neuralEngine, recordingIn: ModelPlacements(),
                                               rule: .wait, gpuFirst: ["judge"], refusedInProcess: { false }) { options -> Int in
                units.append(options); return 1
            }
            #expect(units.count == 4)
            // After a refusal in the process, a GPU rung is barred under wait.
            await #expect(throws: ModelEngineRefusal(model: "tiny", reason: ModelProcessPolicy.gpuLoadBarredReason)) {
                _ = try await CoreAIModelLoad.load(url, name: "tiny", preferring: .gpu, recordingIn: ModelPlacements(),
                                                   rule: .wait, gpuFirst: [], refusedInProcess: { true },
                                                   noteRefusal: { notes += 1 }) { options -> Int in
                    units.append(options); return 1
                }
            }
            // A barred rung is no new refusal: nothing more is noted.
            #expect(units.count == 4 && notes == 1)
        }
    }

    @Test("an engine resource error thrown by Core AI (Code=54) loads on the GPU")
    func aThrownEngineRefusalLoadsOnTheGPU() async throws {
        let url = try Self.asset()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let placements = ModelPlacements(), units = UnitLog()
        let value = try await Self.guarded(nil) {
            try await CoreAIModelLoad.load(url, name: "arctic finder member age", preferring: .neuralEngine,
                                           recordingIn: placements, rule: .fallBack, gpuFirst: [],
                                           refusedInProcess: { false }) { options -> String in
                if units.append(options) == 1 {
                    throw NSError(domain: "com.apple.CoreAI", code: 54,
                                  userInfo: [NSLocalizedDescriptionKey: "Program load failed — no ANE resources (transient; retry)"])
                }
                return "the GPU rung's program"
            }
        }
        #expect(value == "the GPU rung's program")
        #expect(placements.all().map(\.unit) == [.gpu])
        #expect(placements.all().first?.fallbackReason?.hasPrefix("neural-engine: ") == true)
        #expect(placements.all().first?.fallbackReason?.contains("no ANE resources") == true)
    }

    @Test("a GPU-preferred model never tries the engine")
    func aGPUPreferredModelNeverTriesTheEngine() async throws {
        let url = try Self.asset()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        // Through the shared load: the engine guard, which only the engine rung runs under, never runs.
        let scripted = ScriptedGuard(refuses: true), placements = ModelPlacements()
        let value = try await Self.guarded(scripted) {
            try await CoreAIModelLoad.load(url, name: "bonsai base", preferring: .gpu, recordingIn: placements,
                                           rule: .fallBack, gpuFirst: [], refusedInProcess: { false }) { _ in "gpu" }
        }
        #expect(value == "gpu" && scripted.count == 0)
        #expect(placements.all() == [ModelPlacement(model: "bonsai base", requestedUnit: .gpu, unit: .gpu, fallbackReason: nil)])
    }
}
#endif
