import Foundation
@testable import ConvergenceKitCloudKit

extension CloudKitStateActor {
    /// cancelled, then throw CancellationError. A debouncer armed afterwards therefore never pushes on its own.
    func holdDrainSleep() {
        _drainSleep = { _ in
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            defer { continuation.finish() }
            for await _ in stream {}
            throw CancellationError()
        }
    }
}
