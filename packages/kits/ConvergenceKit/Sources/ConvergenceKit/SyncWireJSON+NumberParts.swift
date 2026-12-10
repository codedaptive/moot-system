extension SyncWireJSON {
    struct NumberParts {
        let negative: Bool
        let integer: Range<Int>
        let fraction: Range<Int>
        let exponent: Int
    }
}
