import Foundation

/// Exact timestamp-number handling shared by every sync JSON wire entry point.
/// Foundation does not expose number text and can round a fractional literal to
/// an integer, so timestamp validation must precede JSONDecoder's numeric reads.
package enum SyncWireJSON {
    /// Judges and canonicalizes timestamp payloads before decoding the wire value.
    package static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONDecoder().decode(type, from: canonicalizeTimestampPayloads(data))
    }

    /// Scans JSON and rewrites only numeric timestamp payloads to integer text.
    /// Other bytes, including whitespace, escapes and unrelated numbers, survive
    /// unchanged. Malformed JSON and refused timestamps throw dataCorrupted.
    package static func canonicalizeTimestampPayloads(_ data: Data) throws -> Data {
        guard String(data: data, encoding: .utf8) != nil else { throw invalidJSON() }
        var scanner = Scanner(bytes: Array(data))
        return try scanner.canonicalize()
    }

    /// Judges a JSON number's exact decimal value, without forming a float.
    /// Checks exponent, integrality, then the inclusive ±2^53 range, in that order.
    package static func judgeTimestampLiteral(_ text: Substring) throws -> Int64 {
        let bytes = Array(text.utf8)
        var index = 0
        let number = try readNumber(in: bytes, at: &index)
        guard index == bytes.count else { throw invalidJSON() }
        guard abs(number.exponent) <= 127 else {
            throw refusal("timestamp seconds exponent out of range")
        }

        let mantissa = Array(bytes[number.integer]) + Array(bytes[number.fraction])
        var first = 0
        while first < mantissa.count, mantissa[first] == 48 { first += 1 }
        // Exponent validation deliberately precedes this zero shortcut: 0e400
        // is refused on its spelling even though its mathematical value is zero.
        guard first < mantissa.count else { return 0 }
        var end = mantissa.count
        while mantissa[end - 1] == 48 { end -= 1 }
        let trailingZeros = mantissa.count - end
        let scale: Int
        if trailingZeros >= number.fraction.count {
            let integerZeros = trailingZeros - number.fraction.count
            guard number.exponent >= 0 || integerZeros >= -number.exponent else {
                throw refusal("timestamp seconds must be an integer")
            }
            let (sum, overflow) = integerZeros.addingReportingOverflow(number.exponent)
            guard !overflow else { throw refusal("timestamp seconds out of range") }
            scale = sum
        } else {
            let fractionalDigits = number.fraction.count - trailingZeros
            guard number.exponent >= fractionalDigits else {
                throw refusal("timestamp seconds must be an integer")
            }
            scale = number.exponent - fractionalDigits
        }

        // Count digits before multiplying or appending zeros. At most 16 digits
        // fit the wire range, and every 16-digit magnitude fits safely in Int64.
        let significantDigits = end - first
        guard significantDigits <= 16, scale <= 16 - significantDigits else {
            throw refusal("timestamp seconds out of range")
        }
        var magnitude: Int64 = 0
        for digit in mantissa[first..<end] { magnitude = magnitude * 10 + Int64(digit - 48) }
        for _ in 0..<scale { magnitude *= 10 }
        guard magnitude <= 9_007_199_254_740_992 else {
            throw refusal("timestamp seconds out of range")
        }
        return number.negative ? -magnitude : magnitude
    }
}
