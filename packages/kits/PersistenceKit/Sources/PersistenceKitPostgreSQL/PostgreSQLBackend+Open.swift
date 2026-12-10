// PostgreSQLBackend+Open.swift
//
// PostgreSQLBackend open under the estate open lock.

import Foundation
import SubstrateTypes
import PersistenceKit
@preconcurrency import PostgresNIO
import Logging

extension PostgreSQLBackend {

    func open(schema: SchemaDeclaration) async throws {
        let conn = try await pool.acquire()
        do {
            try await conn.executeSimple("SELECT pg_advisory_lock(\(Self.estateOpenLockKey))", logger: logger)
        } catch {
            await pool.release(conn)
            throw error
        }
        do {
            try await applySchema(schema, connection: conn)
        } catch {
            await releaseOpenLock(conn)
            throw error
        }
        // Migration uses its own connection, not the owner's transaction. Each
        // committed hop has published its layout; successful completion publishes
        // the full declaration, merged against the current actor state.
        self.schemaDeclaration = Self.mergedDeclarations(schemaDeclaration, schema)
        await releaseOpenLock(conn)
    }

    /// Release the open lock and return the connection to the pool. When
    /// the unlock fails the session's lock state is unknown, so the
    /// connection is taken out of service: closing it ends the session, and
    /// the server drops every lock the session held. The archive releases
    /// its lock the same way.
    func releaseOpenLock(_ conn: PostgresConnection) async {
        do {
            try await conn.executeSimple("SELECT pg_advisory_unlock(\(Self.estateOpenLockKey))", logger: logger)
            await pool.release(conn)
        } catch {
            await pool.discard(conn)
        }
    }
}
