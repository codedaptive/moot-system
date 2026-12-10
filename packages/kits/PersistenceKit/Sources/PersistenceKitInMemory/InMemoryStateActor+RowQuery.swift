// InMemoryStateActor+RowQuery.swift
//
// Row query and count (called by InMemoryRowStore), and the predicate match
// they share with update and delete.

import Foundation
import PersistenceKit
import SubstrateTypes

extension InMemoryStateActor {
    func queryRows(
        table: String,
        where predicate: StoragePredicate?,
        orderBy: [OrderClause],
        limit: Int?,
        offset: Int?,
        columns: [String]?
    ) throws -> [StorageRow] {
        // The projection check runs first, as it does on SQLite and PostgreSQL:
        // a malformed table or column name fails as `invalidIdentifier` and a
        // name the table's declaration does not carry fails as
        // `undeclaredColumn` (S-190), so an undeclared name is refused rather
        // than omitted from the returned row. A table that does not exist has
        // no declaration (nil set): the check passes after the identifier
        // checks and the not-found error below stands.
        let t = state.tables[table]
        try validateProjectedColumns(
            table: table, columns: columns ?? [],
            declared: t?.declaration.projectableColumnNames)
        guard let t else {
            throw StorageError.invalidQuery(detail: "query: table \(table) not found")
        }
        // Column projection (no-blob read): when `columns` is non-empty, keep
        // only those keys in each returned row so an unnamed column (e.g.
        // "content") is absent — mirroring the SQLite projected SELECT. Both
        // nil and an empty list are a full read (S-171: an empty projection is
        // never an empty row), so every backend and both ports agree. Predicate
        // evaluation and ordering still see the full in-memory row; only the
        // RETURNED row is narrowed, after the predicate/sort, so a projected
        // query can still filter or order on an unprojected column.
        let projected: Set<String>? = columns.flatMap { $0.isEmpty ? nil : Set($0) }
        // Match the full rows first so the predicate, ordering, and pagination
        // all see every column (SQLite's ORDER BY can reference a non-selected
        // column); projection is applied last, to the rows actually returned.
        var matched: [[String: TypedValue]]
        if let predicate {
            matched = matchingRows(table: table, where: predicate).map(\.1)
        } else {
            matched = Array(t.rows.values)
        }
        if !orderBy.isEmpty {
            // ORDER BY uses datasetSortCompare's total order (SPEC I-26, B-4),
            // shared by the InMemory row and dataset stores in both ports;
            // NaN, signed zero and mixed types all have defined positions.
            // PredicateEvaluator is separate: scalar ints/floats compare by
            // exact numeric value, and scalar NaN makes a comparison UNKNOWN.
            matched.sort { lhs, rhs in
                for clause in orderBy {
                    let lv = lhs[clause.column.name] ?? .null
                    let rv = rhs[clause.column.name] ?? .null
                    let c = datasetSortCompare(lv, rv)
                    if c != 0 {
                        return clause.direction == .ascending ? c < 0 : c > 0
                    }
                }
                return false
            }
        }
        if let off = offset, off > 0 { matched = Array(matched.dropFirst(off)) }
        // A negative limit means no limit, as SQLite reads `LIMIT -1` and the
        // dataset store applies it; `prefix` would trap.
        if let lim = limit, lim >= 0 { matched = Array(matched.prefix(lim)) }
        return matched.map { row in
            guard let projected else { return StorageRow(values: row) }
            return StorageRow(values: row.filter { projected.contains($0.key) })
        }
    }

    func countRows(table: String, where predicate: StoragePredicate?) throws -> Int {
        guard let t = state.tables[table] else {
            throw StorageError.invalidQuery(detail: "count: table \(table) not found")
        }
        if let p = predicate {
            return matchingRows(table: table, where: p).count
        }
        return t.rows.count
    }

    /// The rows of `table` that `predicate` matches, with their identities, for
    /// query, count, update and delete. A predicate the table's index answers
    /// (`InMemoryKeyIndex.candidates`) runs on its candidates only; any other
    /// runs on every row. The full predicate is evaluated on each row either
    /// way, so a candidate the rest of the predicate excludes is not matched,
    /// and `rowsEvaluated` counts each evaluation. The order is unspecified on
    /// both paths (the candidates are a Set, the rows a Dictionary).
    ///
    /// The table is read inside this function, so no copy of it outlives the
    /// call: a caller that then writes the table in place does not copy its rows.
    func matchingRows(
        table: String,
        where predicate: StoragePredicate
    ) -> [(InMemoryRowIdentity, [String: TypedValue])] {
        guard let t = state.tables[table] else { return [] }
        var matches: [(InMemoryRowIdentity, [String: TypedValue])] = []
        if let candidates = t.keyIndex.candidates(predicate: predicate) {
            for k in candidates {
                guard let row = t.rows[k] else { continue }
                rowsEvaluated += 1
                if PredicateEvaluator.evaluate(predicate, against: row) { matches.append((k, row)) }
            }
        } else {
            for (k, row) in t.rows {
                rowsEvaluated += 1
                if PredicateEvaluator.evaluate(predicate, against: row) { matches.append((k, row)) }
            }
        }
        return matches
    }
}
