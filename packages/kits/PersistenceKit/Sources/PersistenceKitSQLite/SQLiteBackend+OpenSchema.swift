// SQLiteBackend+OpenSchema.swift
//
// The backend's schema open and openExisting registration.

import Foundation
import SQLCipher
import PersistenceKit
import EstateEncryption
import SubstrateTypes

extension SQLiteBackend {
    // MARK: - Schema and migrations

    func openExistingSchema(_ schema: SchemaDeclaration) throws {
        // An estate with no ledger is at version zero; the strict read throws
        // on a failed probe, a damaged ledger, or a row that is not an integer.
        let version = try currentSchemaVersion(kitID: schema.kitID)
        guard version == schema.version else {
            throw StorageError.constraintViolation(detail: "frozen schema requires migration: \(schema.kitID)")
        }
        for table in schema.tables {
            let statement = try connection.prepare("PRAGMA table_xinfo(\(SQLQuoting.identifier(table.name)))")
            var columns: [String: String] = [:]
            while try statement.step() {
                if let name = statement.columnText(1) { columns[name] = statement.columnText(2)?.uppercased() ?? "" }
            }
            statement.finalize()
            guard !columns.isEmpty, table.columns.allSatisfy({ column in
                let storedType = columns[column.name]
                // Shipped migrations (including Synapse vectors v6) declare
                // JSON extension columns as TEXT; fresh declarations use BLOB.
                // Both are supported persisted representations. Frozen opening
                // must admit either without rewriting a current estate.
                return storedType == SQLiteSchema.nativeType(column.type)
                    || (column.type == .json && storedType == "TEXT")
            }) else {
                throw StorageError.constraintViolation(detail: "frozen schema is incomplete: \(table.name)")
            }
        }
        try validateTableDeclarations(from: schema)
        registerTableDeclarations(from: schema, recordTransactionUndo: false)
    }

    func openSchema(_ schema: SchemaDeclaration) throws {
        try validateTableDeclarations(from: schema)
        // Internal tables first.
        try connection.exec(SQLiteSchema.migrationsTableSQL)
        try connection.exec(SQLiteSchema.blobTableSQL)

        // The shared runner creates or upgrades the audit table, checks for a ladder hole before creating user tables and
        // publishes each committed hop's layout for typed reads.
        try applyMigrations(schema)
    }
}
