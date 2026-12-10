#if os(macOS) && canImport(CoreAI)
import CoreAI
import Foundation
import ModelRuntimeKit

extension CoreAIModelLoad {
    /// A test's stand-in for `model(contentsOf:preferring:name:recordingIn:)`.
    /// When set for a task (and the tasks it starts, which inherit it),
    /// `model` hands it the asset URL, the unit the caller asked to prefer and
    /// the name, and returns what it returns, without Core AI, the asset
    /// check, the GPU-first remap or a placement. Never set outside tests.
    @TaskLocal public static var modelStandIn: (@Sendable (URL, ModelComputeUnit, String) async throws -> AIModel)?
}
#endif
