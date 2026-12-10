// StoragePredicate+LiteralSQL.swift
//
// A predicate rendered as SQL with every value written as a literal.

import Foundation

public extension StoragePredicate {
    /// This predicate as a SQL boolean expression with every value written as
    /// a literal: integers as digits, text single-quoted with every `'`
    /// scalar doubled (`SQLQuoting.stringLiteral`).
    /// The one literal rendering partial-index DDL (SQLite and PostgreSQL),
    /// the layout signature and the `.literal` case of both predicate
    /// compilers share; both dialects accept it.
    ///
    /// - Throws: `StorageError.invalidIdentifier` for a column name outside
    ///   `[A-Za-z_][A-Za-z0-9_]*`; `StorageError.invalidQuery` for a case or
    ///   value a literal rendering cannot hold (`in`, `like`, `not`, a value
    ///   that is not an integer or text).
    func literalSQL() throws -> String {
        try Self.renderLiteral(self)
    }

    private static func renderLiteral(_ predicate: StoragePredicate) throws -> String {
        func column(_ c: Column) throws -> String {
            try validateSQLIdentifier(c.name)
            return SQLQuoting.identifier(c.name)
        }
        func literal(_ value: TypedValue) throws -> String {
            switch value {
            case .int(let i), .bitmap(let i): return String(i)
            case .text(let t): return SQLQuoting.stringLiteral(t)
            default: throw StorageError.invalidQuery(detail: "a literal predicate value must be an integer or text")
            }
        }
        switch predicate {
        case .and(let parts):
            return parts.isEmpty ? "1=1" : "(" + (try parts.map(renderLiteral)).joined(separator: " AND ") + ")"
        case .or(let parts):
            return parts.isEmpty ? "1=0" : "(" + (try parts.map(renderLiteral)).joined(separator: " OR ") + ")"
        case .isTrue: return "1=1"
        case .isFalse: return "1=0"
        case .eq(let c, let v): return "\(try column(c)) = \(try literal(v))"
        case .neq(let c, let v): return "\(try column(c)) != \(try literal(v))"
        case .lt(let c, let v): return "\(try column(c)) < \(try literal(v))"
        case .lte(let c, let v): return "\(try column(c)) <= \(try literal(v))"
        case .gt(let c, let v): return "\(try column(c)) > \(try literal(v))"
        case .gte(let c, let v): return "\(try column(c)) >= \(try literal(v))"
        case .isNull(let c): return "\(try column(c)) IS NULL"
        case .isNotNull(let c): return "\(try column(c)) IS NOT NULL"
        case .bitmaskAll(let c, let mask): return "(\(try column(c)) & \(mask)) = \(mask)"
        case .bitmaskAny(let c, let mask): return "(\(try column(c)) & \(mask)) != 0"
        case .bitmaskNone(let c, let mask): return "(\(try column(c)) & \(mask)) = 0"
        case .bitwiseEq(let c, let expected, let mask): return "(\(try column(c)) & \(mask)) = \(expected)"
        case .literal(let inner): return try renderLiteral(inner)
        case .not, .in, .like:
            throw StorageError.invalidQuery(detail: "a literal predicate cannot hold not, in or like")
        }
    }
}
