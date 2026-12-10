import Testing

extension TimestampRangeVectorTests {
    // MARK: - Decode: refused, exponent past the limit

    /// The exponent check runs first, so a zero value with a huge exponent is refused
    /// on the exponent as written.
    @Test("decodeRefusesZeroWithHugeExponent: 0e400 is refused on its exponent, though its value is 0")
    func decodeRefusesZeroWithHugeExponent() {
        expectDecodeRefusal("0e400", containing: RefusalMessage.exponentOutOfRange)
    }

    @Test("decodeRefusesExponentPastLimit: 1e128 is refused on its exponent")
    func decodeRefusesExponentPastLimit() {
        expectDecodeRefusal("1e128", containing: RefusalMessage.exponentOutOfRange)
    }

    @Test("decodeRefusesNegativeExponentPastLimit: 1e-200 is refused on its exponent")
    func decodeRefusesNegativeExponentPastLimit() {
        expectDecodeRefusal("1e-200", containing: RefusalMessage.exponentOutOfRange)
    }

    @Test("decodeRefuses1e400: 1e400 is refused on its exponent")
    func decodeRefuses1e400() {
        expectDecodeRefusal("1e400", containing: RefusalMessage.exponentOutOfRange)
    }

    @Test("decodeRefusesZeroWithNegativeExponentPastLimit: 0e-128 is refused on its exponent, though its value is 0")
    func decodeRefusesZeroWithNegativeExponentPastLimit() {
        expectDecodeRefusal("0e-128", containing: RefusalMessage.exponentOutOfRange)
    }

    /// The exponent digits carry leading zeros, and the exponent as written is 128.
    @Test("decodeRefusesLeadingZeroExponentPastLimit: 1e0000000000000000000128 is refused on its exponent")
    func decodeRefusesLeadingZeroExponentPastLimit() {
        expectDecodeRefusal("1e0000000000000000000128", containing: RefusalMessage.exponentOutOfRange)
    }
}
