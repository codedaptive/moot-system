// isEstateIDSchemaName.swift
//
// The pre-R-10 estate-ID schema name forms.

/// True when `name` is one of the two pre-R-10 estate-ID schema forms: `pk_`
/// followed by 32 hex digits, or by the hyphenated 8-4-4-4-12 UUID. Hex
/// digits are accepted in either case, and the `pk_` prefix is lower case
/// only. Every other name is refused.
///
/// The check reads UTF-8 bytes, not Characters. A Character can hide a
/// combining mark inside what looks like one of the plain forms, and the
/// schema name is compared as the server stores it.
func isEstateIDSchemaName(_ name: String) -> Bool {
    let bytes = Array(name.utf8)
    let prefix = Array("pk_".utf8)
    guard bytes.starts(with: prefix) else { return false }
    let body = bytes.dropFirst(prefix.count)
    switch body.count {
    case 32:
        return body.allSatisfy(isASCIIHexByte)
    case 36:
        // The hyphens follow the 8th, 12th, 16th and 20th hex digits.
        return body.enumerated().allSatisfy { offset, byte in
            switch offset {
            case 8, 13, 18, 23: return byte == 0x2D
            default: return isASCIIHexByte(byte)
            }
        }
    default:
        return false
    }
}

private func isASCIIHexByte(_ byte: UInt8) -> Bool {
    (0x30...0x39).contains(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
}
