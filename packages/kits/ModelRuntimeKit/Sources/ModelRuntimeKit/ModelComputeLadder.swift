import Foundation

/// The compute ladder every model load walks. A model starts at its preferred
/// unit and only moves down: the Neural Engine, then the GPU, then the CPU as
/// the last resort. A move down is recorded with the reason the unit above
/// refused (`ModelPlacement`); it is never silent.
/// Rust twin: `model_runtime_kit::load_on_ladder` and `rung_reason`.
public enum ModelComputeLadder {
    /// The first line of `error`'s description: one rung's reason.
    public static func reason(_ error: any Error) -> String {
        String(String(describing: error).split(separator: "\n", maxSplits: 1).first ?? "")
    }

    /// Load through `attempt` on `preferred`, then on each later unit of
    /// `preferred.fallbackOrder` until one succeeds. Every attempt is a fresh
    /// load on its unit; nothing a failed rung produced is reused. The
    /// placement is recorded in `placements` and returned. With
    /// `isEngineRefusal`, an engine rung failing with an error it calls a
    /// refusal ends the walk: nothing is loaded on a later unit in this
    /// process. Any other engine failure walks on.
    ///
    /// - Throws: cancellation at once; `ModelEngineRefusal` when the engine
    ///   rung was refused and `isEngineRefusal` is set, or when `attempt`
    ///   itself throws one (a rung its caller bars); the last unit's error
    ///   when every unit fails.
    public static func load<T>(
        model: String,
        preferring preferred: ModelComputeUnit,
        recordingIn placements: ModelPlacements = .shared,
        stoppingAt isEngineRefusal: (@Sendable (any Error) -> Bool)? = nil,
        isolation: isolated (any Actor)? = #isolation,
        _ attempt: (ModelComputeUnit) async throws -> T
    ) async throws -> (value: T, placement: ModelPlacement) {
        var refusals: [String] = []
        var last: (any Error)?
        for unit in preferred.fallbackOrder {
            do {
                let value = try await attempt(unit)
                let placement = ModelPlacement(model: model, requestedUnit: preferred, unit: unit,
                    fallbackReason: refusals.isEmpty ? nil : refusals.joined(separator: "; "))
                placements.record(placement)
                return (value, placement)
            } catch is CancellationError {
                throw CancellationError()
            } catch let refused as ModelEngineRefusal {
                // A rung the caller refused outright (a GPU rung barred after a refusal) ends the walk.
                throw refused
            } catch {
                if unit == .neuralEngine, let isEngineRefusal, isEngineRefusal(error) {
                    throw ModelEngineRefusal(model: model, reason: reason(error))
                }
                refusals.append("\(unit.rawValue): \(reason(error))")
                last = error
            }
        }
        throw last ?? CancellationError()
    }
}
