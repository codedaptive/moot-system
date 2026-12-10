import Foundation

/// The guard `CoreAIModelLoad` runs a Neural Engine compile under. The process
/// that owns one sets it (`CoreAIModelLoad.engineGuard`): mootx01 adapts
/// CorpusKit's `CoreAIEngineGuard`, which reads this process's log after the
/// compile and throws when the engine refused it, so a refused compile is never
/// used under the engine's label. The Rust port has no Core AI and no twin.
public protocol CoreAIEngineCompileGuard: Sendable {
    /// Run `load`, the engine compile of `asset`, and return its value, or
    /// throw when the engine refused the compile.
    func compile<T>(_ asset: URL, _ load: () async throws -> T) async throws -> T
}
