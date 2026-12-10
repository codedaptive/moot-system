// CloudKitStateActor+Subscribers.swift
//

import Foundation
import ConvergenceKit
import PersistenceKit
import SubstrateTypes

extension CloudKitStateActor {
    func attachSubscriber(_ continuation: AsyncStream<SyncEvent>.Continuation) {
        subscribers.append(continuation)
    }

    func emit(_ event: SyncEvent) {
        for sub in subscribers {
            sub.yield(event)
        }
    }
}
