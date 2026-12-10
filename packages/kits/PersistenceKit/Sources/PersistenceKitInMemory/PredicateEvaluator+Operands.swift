// PredicateEvaluator+Operands.swift
//
// Operand readings for PredicateEvaluator: predicate order and bitmask integer.

import Foundation
import PersistenceKit

extension PredicateEvaluator {
    /// The predicate order of a column value against an operand, or nil for
    /// UNKNOWN when either side is NULL or a scalar NaN. An absent column reads
    /// as NULL. The inner optional is nil for incompatible non-NULL types.
    /// Numeric policy applies only to scalar pairs, not to array elements or
    /// the stored-value comparison used by upsert.
    static func nonNullOrder(_ column: TypedValue?, _ operand: TypedValue) -> Int?? {
        let value = column ?? .null
        if value.isNull || operand.isNull { return nil }
        if case .float(let real) = value, real.isNaN { return nil }
        if case .float(let real) = operand, real.isNaN { return nil }
        switch (value, operand) {
        case (.int(let integer), .float(let real)):
            return .some(integerRealOrder(integer, real))
        case (.float(let real), .int(let integer)):
            return .some(-integerRealOrder(integer, real))
        default:
            return .some(TypedValueComparator.compare(value, operand))
        }
    }

    /// The exact order of an integer against a non-NaN float for predicates.
    private static func integerRealOrder(_ integer: Int64, _ real: Double) -> Int {
        // Exclude values outside [-2^63, 2^63), including infinities, before
        // truncating. Double(Int64.max) rounds up to the exclusive upper bound.
        if real < -9_223_372_036_854_775_808.0 { return 1 }
        if real >= 9_223_372_036_854_775_808.0 { return -1 }
        let truncated = Int64(real)
        if integer < truncated { return -1 }
        if integer > truncated { return 1 }
        // Only equal truncations need a floating comparison, so a rounded
        // integer cannot collapse distinct large integers into equality.
        let rounded = Double(integer)
        return rounded == real ? 0 : (rounded < real ? -1 : 1)
    }

    /// The integer a bitmask test reads from a column value, or nil when the
    /// value is NULL or absent (the test is UNKNOWN). The inner optional is
    /// nil for a non-NULL value with no integer reading, which fails the test.
    static func bitmaskOperand(_ column: TypedValue?) -> Int64?? {
        let value = column ?? .null
        if value.isNull { return nil }
        return .some(intValue(value))
    }

    /// The integer reading of a value for the bitmask tests: an int, a bitmap,
    /// or a bool as 0 or 1; nil for any other case.
    private static func intValue(_ v: TypedValue?) -> Int64? {
        guard let v else { return nil }
        switch v {
        case .int(let i): return i
        case .bitmap(let i): return i
        case .bool(let b): return b ? 1 : 0
        default: return nil
        }
    }
}
