#if os(macOS) && canImport(CoreAI)
import CoreAI
import Foundation
import ModelRuntimeKit
import OSLog
import Synchronization

/// A Core AI asset's load on the compute ladder (`ModelComputeLadder`,
/// MODELRUNTIMEKIT_SPEC § The compute ladder), for any kit's loader:
/// `LLMLinguaHostRegistration` loads LLMLingua through `load`.
///
/// A load starts at the model's preferred unit and only moves down: the
/// Neural Engine, then the GPU, then the CPU (`.cpuOnly`). Each rung is a
/// fresh load on its unit; nothing a failed rung produced is reused, and a
/// rung is not retried on its unit. The SDK offers only a preferred unit (no
/// engine-only option and no query of the unit a graph landed on).
///
/// The engine rung alone runs under `engineGuard` when the process set one.
/// Core AI answers an engine without resources (`Code=54 "no ANE resources"`)
/// either by throwing or by compiling the whole graph for the GPU without an
/// error; the guard catches the second case and throws, so a refused compile
/// is never used under the engine's label. Both are a refused rung: the next
/// load prefers the GPU, and its placement is the unit it asked for. The GPU
/// and CPU rungs ask for no engine and are not guarded.
///
/// In a process whose engine refusal rule is `.wait`
/// (`ModelProcessPolicy.engineRefusalRule`, set by `mootai`), an engine
/// refusal (`ModelProcessPolicy.isEngineRefusal`) ends the load with
/// `ModelEngineRefusal` instead: a GPU load right after an engine refusal
/// aborts the process inside Apple's MPSGraph. A model the process starts
/// GPU-first (`ModelProcessPolicy.gpuFirstModels`, by `name`) prefers the GPU
/// instead of the engine.
///
/// Every load logs one line: its placement (`ModelPlacement.description`), a
/// fault when it fell back. A missing asset fails at once, on no unit.
/// Placement is the load path, not a proof; a stack sample showing
/// `ANERegionCallOpHandler` (engine) or Metal frames (GPU) is the proof.
/// The Rust port has no Core AI and no twin.
public enum CoreAIModelLoad {
    // The product's one log subsystem (MootProductIdentity.Logging.subsystem), spelled out so this kit
    // depends on no product library.
    static let logger = Logger(subsystem: "com.mootx01.kit", category: "ModelRuntimeKitProviders")

    private static let processGuard = Mutex<(any CoreAIEngineCompileGuard)?>(nil)

    /// The guard every engine rung in this process runs under, set once by the
    /// process before its first load; nil runs the engine rung unguarded.
    public static var engineGuard: (any CoreAIEngineCompileGuard)? {
        get { processGuard.withLock { $0 } }
        set { processGuard.withLock { $0 = newValue } }
    }

    /// The Core AI options a rung asks for: the engine or the GPU preferred,
    /// or the CPU only.
    static func options(_ unit: ModelComputeUnit) -> SpecializationOptions {
        switch unit {
        case .neuralEngine: SpecializationOptions(preferredComputeUnitKind: .neuralEngine)
        case .gpu: SpecializationOptions(preferredComputeUnitKind: .gpu)
        case .cpu: .cpuOnly
        }
    }

    /// `compile`, the load of the asset at `url` with a rung's options, on the
    /// ladder from `preferred`: the engine rung under `engineGuard`, the
    /// placement recorded in `placements` and logged once. `name` labels the
    /// log line and the placement.
    ///
    /// `rule`, `gpuFirst`, `refusedInProcess` and `noteRefusal` are the
    /// process's (`ModelProcessPolicy`) unless a test passes its own.
    ///
    /// - Throws: `RuntimeFailure.unavailableBackend` at once when no asset
    ///   exists at `url`; `ModelEngineRefusal` under `.wait` when the engine
    ///   refused (noted process-wide) or a GPU rung follows a refusal in this
    ///   process; otherwise the last rung's error when every unit fails.
    public static func load<T>(_ url: URL, name: String, preferring preferred: ModelComputeUnit,
                               recordingIn placements: ModelPlacements = .shared,
                               rule: ModelProcessPolicy.EngineRefusalRule = ModelProcessPolicy.engineRefusalRule,
                               gpuFirst: Set<String> = ModelProcessPolicy.gpuFirstModels,
                               refusedInProcess: @Sendable () -> Bool = { ModelProcessPolicy.engineRefusedInProcess },
                               noteRefusal: () -> Void = { ModelProcessPolicy.noteEngineRefusal() },
                               _ compile: (SpecializationOptions) async throws -> T) async throws -> T {
        guard FileManager.default.fileExists(atPath: url.path) else {
            logger.error("\(name, privacy: .public): no asset at \(url.path, privacy: .public)")
            throw RuntimeFailure.unavailableBackend
        }
        let preferred = preferred == .neuralEngine && gpuFirst.contains(name) ? .gpu : preferred
        let waits = rule == .wait
        let engineGuard = engineGuard
        do {
            let (value, placement) = try await ModelComputeLadder.load(
                model: name, preferring: preferred, recordingIn: placements,
                stoppingAt: waits ? ModelProcessPolicy.isEngineRefusal : nil) { unit in
                if waits, unit == .gpu, refusedInProcess() {
                    throw ModelEngineRefusal(model: name, reason: ModelProcessPolicy.gpuLoadBarredReason)
                }
                guard unit == .neuralEngine, let engineGuard else { return try await compile(options(unit)) }
                return try await engineGuard.compile(url) { try await compile(options(unit)) }
            }
            if placement.fellBack {
                logger.fault("\(placement.description, privacy: .public)")
            } else {
                logger.info("\(placement.description, privacy: .public)")
            }
            return value
        } catch let refused as ModelEngineRefusal {
            if refused.reason != ModelProcessPolicy.gpuLoadBarredReason { noteRefusal() }
            logger.fault("\(name, privacy: .public): \(refused.description, privacy: .public)")
            throw refused
        } catch {
            logger.error("\(name, privacy: .public): every unit from \(preferred.rawValue, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    /// The model at `url` on the ladder from `preferred` (`load`), or, when
    /// `modelStandIn` is set for the task, what the stand-in returns for
    /// `url`, `preferred` and `name`.
    public static func model(contentsOf url: URL, preferring preferred: ModelComputeUnit, name: String,
                             recordingIn placements: ModelPlacements = .shared) async throws -> AIModel {
        if let standIn = modelStandIn { return try await standIn(url, preferred, name) }
        return try await load(url, name: name, preferring: preferred, recordingIn: placements) { options in
            try await AIModel(contentsOf: url, options: options)
        }
    }
}
#endif
