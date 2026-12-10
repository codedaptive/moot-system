import Foundation
import Testing
@testable import ModelRuntimeKit

/// The compute ladder: every model load starts at its preferred unit and
/// moves down, neural-engine, gpu, cpu, recording why. Driven by scripted
/// rungs; no real model is loaded. Rust twin: `model_runtime_kit` ladder tests.

/// The rungs a scripted load was asked for, in order.
private final class Rungs: @unchecked Sendable {
    private let lock = NSLock()
    private var units: [ModelComputeUnit] = []
    var asked: [ModelComputeUnit] { lock.withLock { units } }
    func ask(_ unit: ModelComputeUnit) { lock.withLock { units.append(unit) } }
}

private struct RungFailed: Error, Equatable, CustomStringConvertible {
    let unit: ModelComputeUnit
    var description: String { "\(unit.rawValue) load failed" }
}

/// The compute-unit spellings and fallback ladders round-trip in declared order.
@Test func theLadderOrderAndSpelling() {
    #expect(ModelComputeUnit.allCases.map(\.rawValue) == ["neural-engine", "gpu", "cpu"])
    #expect(ModelComputeUnit(rawValue: "neural_engine") == nil)
    for unit in ModelComputeUnit.allCases {
        #expect(ModelComputeUnit(rawValue: unit.rawValue) == unit)
    }
    #expect(ModelComputeUnit.neuralEngine.fallbackOrder == [.neuralEngine, .gpu, .cpu])
    #expect(ModelComputeUnit.gpu.fallbackOrder == [.gpu, .cpu])
    #expect(ModelComputeUnit.cpu.fallbackOrder == [.cpu])
}

@Test("a ladder stopping at an engine refusal loads nothing on a later unit; another engine failure walks on")
func aStoppingLadderEndsAtTheEngine() async throws {
    let placements = ModelPlacements()
    var units: [ModelComputeUnit] = []
    let refusal = NSError(domain: "com.apple.CoreAI", code: 54, userInfo: [NSLocalizedDescriptionKey: "no ANE resources"])
    await #expect(throws: ModelEngineRefusal(model: "arctic finder member age", reason: ModelComputeLadder.reason(refusal))) {
        _ = try await ModelComputeLadder.load(model: "arctic finder member age", preferring: .neuralEngine,
                                              recordingIn: placements, stoppingAt: { $0 as NSError == refusal }) { unit -> Int in
            units.append(unit)
            throw refusal
        }
    }
    #expect(units == [.neuralEngine] && placements.all().isEmpty)
    // An engine failure that is no refusal (a broken asset) walks on to the GPU.
    let broken = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "no entrypoint"])
    let (walked, lower) = try await ModelComputeLadder.load(model: "member", preferring: .neuralEngine, recordingIn: placements,
                                                            stoppingAt: { $0 as NSError == refusal }) { unit -> String in
        if unit == .neuralEngine { throw broken }
        return unit.rawValue
    }
    #expect(walked == "gpu" && lower.unit == .gpu && lower.fellBack)
    // A GPU-first load never meets the engine, so the rule does not touch it.
    let (value, placement) = try await ModelComputeLadder.load(model: "judge", preferring: .gpu, recordingIn: placements,
                                                               stoppingAt: { _ in true }) { unit in unit.rawValue }
    #expect(value == "gpu" && placement.unit == .gpu && !placement.fellBack)
}

@Test("a GPU failure loads on the CPU")
func aGPUFailureLoadsOnTheCPU() async throws {
    let rungs = Rungs(), placements = ModelPlacements()
    let (value, placement) = try await ModelComputeLadder.load(model: "bonsai heads", preferring: .gpu, recordingIn: placements) { unit in
        rungs.ask(unit)
        guard unit == .cpu else { throw RungFailed(unit: unit) }
        return "cpu"
    }
    #expect(value == "cpu")
    #expect(rungs.asked == [.gpu, .cpu])
    #expect(placement == ModelPlacement(model: "bonsai heads", requestedUnit: .gpu, unit: .cpu, fallbackReason: "gpu: gpu load failed"))
    #expect(placements.all() == [placement])
}

@Test("every unit failing throws the last error and records nothing")
func everyUnitFailingThrowsTheLastError() async throws {
    let rungs = Rungs(), placements = ModelPlacements()
    await #expect(throws: RungFailed(unit: .cpu)) {
        _ = try await ModelComputeLadder.load(model: "tiny", preferring: .neuralEngine, recordingIn: placements) { unit -> Int in
            rungs.ask(unit)
            throw RungFailed(unit: unit)
        }
    }
    #expect(rungs.asked == [.neuralEngine, .gpu, .cpu])
    #expect(placements.all().isEmpty)
}
