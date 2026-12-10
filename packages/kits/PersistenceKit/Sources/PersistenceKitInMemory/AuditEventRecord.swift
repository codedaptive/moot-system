// AuditEventRecord.swift

import Foundation
import PersistenceKit
import SubstrateTypes

struct AuditEventRecord: Sendable {
    let event: AuditEvent
    var key: String { "\(event.eventID.uuidString):\(event.hlc.packed)" }
}
