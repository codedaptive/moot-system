import Foundation

extension SyncWireJSON {
    /// Reads the JSON number grammar; indices refer to the original byte buffer.
    static func readNumber(in bytes: [UInt8], at index: inout Int) throws -> NumberParts {
        let negative = index < bytes.count && bytes[index] == 45
        if negative { index += 1 }
        guard index < bytes.count else { throw invalidJSON() }
        let integerStart = index
        if bytes[index] == 48 {
            index += 1
        } else {
            guard bytes[index] >= 49, bytes[index] <= 57 else { throw invalidJSON() }
            while index < bytes.count, isDigit(bytes[index]) { index += 1 }
        }
        let integer = integerStart..<index
        var fraction = index..<index
        if index < bytes.count, bytes[index] == 46 {
            index += 1
            let start = index
            while index < bytes.count, isDigit(bytes[index]) { index += 1 }
            guard index > start else { throw invalidJSON() }
            fraction = start..<index
        }
        var exponent = 0
        if index < bytes.count, bytes[index] == 101 || bytes[index] == 69 {
            index += 1
            let exponentNegative = index < bytes.count && bytes[index] == 45
            if index < bytes.count, bytes[index] == 43 || bytes[index] == 45 { index += 1 }
            let start = index
            while index < bytes.count, isDigit(bytes[index]) {
                // The wire contract limits |e| to 127. Saturating at the first
                // disallowed magnitude (128) ignores leading zeros and handles
                // arbitrarily long exponent strings without integer overflow.
                exponent = min(128, exponent * 10 + Int(bytes[index] - 48))
                index += 1
            }
            guard index > start else { throw invalidJSON() }
            if exponentNegative { exponent = -exponent }
        }
        return NumberParts(negative: negative, integer: integer, fraction: fraction, exponent: exponent)
    }

    private static func isDigit(_ byte: UInt8) -> Bool { byte >= 48 && byte <= 57 }

    static func refusal(_ message: String) -> DecodingError {
        .dataCorrupted(.init(codingPath: [], debugDescription: message))
    }

    static func invalidJSON() -> DecodingError { refusal("Malformed sync wire JSON") }
}
