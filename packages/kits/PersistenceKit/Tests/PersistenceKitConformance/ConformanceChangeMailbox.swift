// ConformanceChangeMailbox.swift

import PersistenceKit

actor ConformanceChangeMailbox {
    nonisolated let arrivals: AsyncStream<TableChange>
    private let post: AsyncStream<TableChange>.Continuation

    init() {
        (arrivals, post) = AsyncStream<TableChange>.makeStream()
    }

    func append(_ change: TableChange) {
        post.yield(change)
    }

    func finish() {
        post.finish()
    }
}

/// Reads every change `stream` yields into a fresh mailbox, on its own task. The caller
/// cancels the returned task once it has read the changes it needs.
func collectChanges(
    _ stream: AsyncStream<TableChange>
) -> (ConformanceChangeMailbox, Task<Void, Never>) {
    let mailbox = ConformanceChangeMailbox()
    let reader = Task {
        for await change in stream { await mailbox.append(change) }
        await mailbox.finish()
    }
    return (mailbox, reader)
}
