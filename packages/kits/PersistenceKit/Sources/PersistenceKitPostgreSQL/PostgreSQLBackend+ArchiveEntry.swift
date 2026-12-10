// PostgreSQLBackend+ArchiveEntry.swift
//
// The archive of pre-R-10 estate-ID schemas. An estate that predates the
// fixed `moot` schema (ruling R-10) lives in a `pk_<estate id>` schema. The
// archive moves every relation of those schemas into `moot_archive` under an
// `a_<md5>` name, and writes one manifest row per move. Nothing is dropped.
// The Rust port runs the same algorithm (rust/src/postgres/archive.rs), and
// both ports' tests read the same vectors.
//
// This file: the entry point, its lock and transaction.

import PersistenceKit
@preconcurrency import PostgresNIO

extension PostgreSQLBackend {
    /// The archive entry point. It runs on one pooled connection that holds
    /// the estate-open advisory lock, so no open or migration runs beside it.
    /// The lock is session-level, so it is taken before BEGIN and released
    /// after COMMIT or ROLLBACK, on the same connection.
    func archiveEstateIDSchemas() async throws -> [ArchivedRelation] {
        let conn: PostgresConnection
        do {
            conn = try await pool.acquire()
        } catch {
            throw Self.archiveFailure(error)
        }
        do {
            try await conn.executeSimple("SELECT pg_advisory_lock(\(Self.estateOpenLockKey))", logger: logger)
        } catch {
            await pool.release(conn)
            throw Self.archiveFailure(error)
        }
        let moved: [ArchivedRelation]
        do {
            moved = try await archiveUnderLock(conn)
        } catch {
            await releaseOpenLock(conn)
            throw Self.archiveFailure(error)
        }
        await releaseOpenLock(conn)
        return moved
    }

    /// Every failure the archive raises reaches the caller as a backend error
    /// whose message starts with "archive: ". A backend error keeps its text
    /// after the prefix. Any other error is shown by its description after the
    /// prefix, so a typed error such as the duplicate key the manifest's
    /// primary key raises (`duplicateKey`) is still a backend error to the
    /// caller, with the table it names in the text.
    private static func archiveFailure(_ error: Error) -> StorageError {
        if let storageError = error as? StorageError, case let .backendError(underlying) = storageError {
            return .backendError(underlying: "archive: \(underlying)")
        }
        return .backendError(underlying: "archive: \(error)")
    }

    /// BEGIN, the archive, COMMIT. A failure rolls the whole archive back, so
    /// a half-moved estate is never left behind.
    private func archiveUnderLock(_ conn: PostgresConnection) async throws -> [ArchivedRelation] {
        try await conn.executeSimple("BEGIN", logger: logger)
        do {
            let moved = try await archiveInTransaction(conn)
            try await conn.executeSimple("COMMIT", logger: logger)
            return moved
        } catch {
            try? await conn.executeSimple("ROLLBACK", logger: logger)
            throw error
        }
    }
}
