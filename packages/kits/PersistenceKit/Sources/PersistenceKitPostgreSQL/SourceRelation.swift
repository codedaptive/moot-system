// SourceRelation.swift
//
// One relation of an estate-ID schema, as the archive reads it.

/// One relation of an estate-ID schema, as the archive reads it from the
/// catalog.
struct SourceRelation {
    let schema: String
    let name: String
    /// The `pg_class.relkind` letter: r, p, v, m, S, f, i or I.
    let relkind: String
    /// True for a sequence owned by a column (serial or identity). Such a
    /// sequence moves with its table, so the archive does not move it itself.
    let owned: Bool
}
