extension EstateEncryptionMigrator {
    /// The lowest SQLite this port accepts, in `SQLITE_VERSION_NUMBER` form
    /// (`X * 1_000_000 + Y * 1_000 + Z`). The value is 3.53.1, the version the
    /// vendored SQLCipher 4.16.0 amalgamation reports: its `sqlite3.h` and `sqlite3.c`
    /// both define `SQLITE_VERSION_NUMBER` as 3053001. It is the version this port
    /// links today, measured from that build, not a minimum the port was tested
    /// against at older releases. The live-engine test requires the linked library to be
    /// exactly this version, so a SQLCipher bump fails that test until the SPEC and this
    /// constant change together.
    public static let sqliteVersionFloor: Int32 = 3_053_001
}
