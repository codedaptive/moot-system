// KitIDValidationFactFixtures.swift
// SQLiteKitIDValidationTests setup: the state snapshot a refusal must leave unchanged, and the outcome checks.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension SQLiteKitIDValidationTests {

    /// Row facts retain every typed column value; other facts carry their read result.
    enum Fact: Equatable {
        case text(String)
        case rows([[String: TypedValue]])
    }

    /// The text of `body`, or the error it throws. A failed read is a fact too.
    private static func read(_ body: () async throws -> String) async -> Fact {
        do {
            return .text(try await body())
        } catch {
            return .text("threw \(error)")
        }
    }

    /// The facts a refused call must leave as they were: each kit's ledger reading, whether the
    /// database holds no tables, and each table's existence and complete typed rows, plus the physical columns.
    func facts(
        _ storage: any Storage, kits: [String], tables: [String], physical: () async throws -> String
    ) async -> [String: Fact] {
        var out: [String: Fact] = [:]
        out["hasNoTables"] = await Self.read { String(describing: try await storage.hasNoTables()) }
        for kit in kits {
            out["ledger \(kit.debugDescription)"] = await Self.read {
                String(describing: try await storage.schemaLedgerVersion(for: kit))
            }
        }
        for table in tables {
            out["exists \(table)"] = await Self.read { String(describing: try await storage.tableExists(table)) }
            do {
                // Every fixture table has a unique id; sort rows by it, then compare
                // complete typed maps, whose equality is independent of column order.
                out["rows \(table)"] = .rows(try await storage.rowStore.query(table: table, where: nil)
                    .map(\.values).sorted { String(reflecting: $0["id"]) < String(reflecting: $1["id"]) })
            } catch {
                out["rows \(table)"] = .text("threw \(error)")
            }
        }
        out["physical"] = await Self.read(physical)
        return out
    }

    /// The snapshot of `tables` and `kits`, with the physical columns of `drawers` read from `url`.
    func snapshot(
        _ storage: any Storage, _ url: URL, kits: [String], tables: [String]
    ) async -> [String: Fact] {
        await facts(storage, kits: kits, tables: tables, physical: { try self.physicalColumns(url) })
    }

    /// The keys whose values differ between `before` and `after`, with both values.
    static func changes(_ before: [String: Fact], _ after: [String: Fact]) -> [String] {
        Set(before.keys).union(after.keys).sorted().compactMap { key -> String? in
            guard before[key] != after[key] else { return nil }
            return "\(key): \(String(describing: before[key])) -> \(String(describing: after[key]))"
        }
    }

    /// Requires `body` to throw constraintViolation. Any other outcome is an issue.
    static func expectConstraintViolation(
        _ label: String, sourceLocation: SourceLocation = #_sourceLocation, _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            Issue.record("\(label): the call accepted an invalid kit ID", sourceLocation: sourceLocation)
        } catch StorageError.constraintViolation(detail: _) {
        } catch {
            Issue.record("\(label): expected constraintViolation, got \(error)", sourceLocation: sourceLocation)
        }
    }

    /// Requires `body` to succeed. A thrown error is an issue.
    static func expectAccepted(
        _ label: String, sourceLocation: SourceLocation = #_sourceLocation, _ body: () async throws -> Void
    ) async {
        do {
            try await body()
        } catch {
            Issue.record("\(label): expected acceptance, got \(error)", sourceLocation: sourceLocation)
        }
    }

    /// Requires `body` to throw invalidIdentifier naming `expected`, compared as UTF-8 bytes.
    static func expectInvalidIdentifier(
        _ label: String, named expected: String, sourceLocation: SourceLocation = #_sourceLocation,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            Issue.record("\(label): the call accepted an invalid identifier", sourceLocation: sourceLocation)
        } catch StorageError.invalidIdentifier(let name) {
            #expect(Array(name.utf8) == Array(expected.utf8),
                    "\(label): reported \(Array(name.utf8)), expected \(Array(expected.utf8))",
                    sourceLocation: sourceLocation)
        } catch {
            Issue.record("\(label): expected invalidIdentifier(name: \(expected)), got \(error)",
                         sourceLocation: sourceLocation)
        }
    }

    /// Each `(from, to)` rename must be refused with constraintViolation, and the facts of the
    /// kits and of `drawers` must not change.
    func expectRenamesRefused(_ storage: any Storage, _ url: URL, pairs: [(String, String)]) async {
        let kits = Set(Self.renameKits + pairs.flatMap { [$0.0, $0.1] }).sorted()
        var before = await snapshot(storage, url, kits: kits, tables: ["drawers"])
        for (from, to) in pairs {
            let label = "rename \(from.debugDescription) to \(to.debugDescription)"
            await Self.expectConstraintViolation(label) {
                _ = try await storage.renameSchemaKit(from: from, to: to)
            }
            let after = await snapshot(storage, url, kits: kits, tables: ["drawers"])
            let diff = Self.changes(before, after)
            #expect(diff.isEmpty, "\(label) changed state: \(diff)")
            before = after
        }
    }

    /// Inserts a sentinel into `table`, then requires it to be the stream's first change.
    /// Registration uses the narrow probe by default; rename uses drawers with its required name.
    func expectSentinelFirst(
        _ storage: any Storage, _ stream: AsyncStream<TableChange>,
        table: String = "kit_id_refused_probe", extraValues: [String: TypedValue] = [:]
    ) async throws {
        let sentinel = UUID()
        var values = extraValues
        values["id"] = .uuid(sentinel)
        _ = try await storage.rowStore.insert(table: table, values: values)
        var iterator = stream.makeAsyncIterator()
        let delivered = await iterator.next()
        #expect(delivered?.rowKey == sentinel,
                "the first change after the refusals must be the sentinel, got \(String(describing: delivered))")
    }
}
