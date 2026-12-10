// PostgreSQLPool.swift
//
// PostgreSQL connection pool for one storage's database. PersistenceKit-owned, fixed
// size, configured via EstateConfiguration per Q6. One database is one
// estate (ruling R-10): the pool makes sure the estate schema exists once,
// before its first connection is handed out, and pins every connection's
// search_path to it.

import Foundation
import PersistenceKit
@preconcurrency import PostgresNIO
import NIOPosix
import NIOSSL
import Logging

/// `package` so `PersistenceKitPostgreSQLTestSupport` can reach
/// `parseConnectionString`; nothing outside this package sees the pool.
package actor PostgreSQLPool {
    let connectionString: String
    let poolSize: Int
    let connectionTimeout: TimeInterval
    private let idleTimeout: TimeInterval
    /// The estate schema every connection's search_path is pinned to
    /// (`PostgreSQLStorage.estateSchemaName`).
    let estateSchema: String
    /// Set once the estate schema is known to exist, so the existence check
    /// runs on the pool's first connection only, not on every one.
    var estateSchemaReady = false
    let eventLoopGroup: any EventLoopGroup

    var available: [PostgresConnection] = []
    var inUse: Int = 0
    var waiters: [CheckedContinuation<PostgresConnection, Error>] = []
    var isClosed = false

    init(connectionString: String,
         poolSize: Int,
         connectionTimeout: TimeInterval,
         idleTimeout: TimeInterval,
         estateSchema: String) {
        self.connectionString = connectionString
        self.poolSize = poolSize
        self.connectionTimeout = connectionTimeout
        self.idleTimeout = idleTimeout
        self.estateSchema = estateSchema
        self.eventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    }
}
