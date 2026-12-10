// LadderColumn.swift
//
// One column a migration ladder adds.

import Foundation

/// One column a migration ladder adds: the check target of a schema repair.
public struct LadderColumn: Sendable, Equatable, Hashable, CustomStringConvertible {
    public let table: String
    public let column: String

    public init(table: String, column: String) {
        self.table = table
        self.column = column
    }

    public var description: String { "\(table).\(column)" }
}
