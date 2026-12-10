// SQLiteFloorTests.swift
//
// The SQLite floor, the cipher check and their wiring into the three entry points, contract
// vectors F1 to F9. The Rust port uses the same vector ids; its floor literal is 3_053_001, equal
// to this port's, and the two stay separate constants, one named place per port.
//
// Three behaviours are under test here.
//
// The floor. `checkSQLiteVersion(linked:floor:)` refuses a linked SQLite below the floor with
// `sqliteVersionBelowFloor(linked:floor:)`, and passes at the floor. The floor is the version this
// port links today (SQLite 3.53.1 inside the vendored SQLCipher 4.16.0 amalgamation), not a minimum
// the port was tested against. F4 pins the live library to the floor exactly, so a SQLCipher bump
// fails F4 until the SPEC and `sqliteVersionFloor` change together.
//
// The cipher. `checkCipherLinked(cipherVersion:)` refuses nil and "" with `cipherNotLinked`. A
// build with no SQLCipher answers `PRAGMA cipher_version` with no row, and a migrate on it would
// write a plaintext estate, so the check refuses before anything is read or written.
//
// The cipher step. `cipherVersion(stepCode:columnText:errorMessage:)` is the decision the live check
// makes from the step result of `PRAGMA cipher_version`: a row gives the version, no row gives nil,
// and any other step code throws `sqlite(step: "cipher check")`. The four tests on it guard those
// branches. They are not contract vectors, so they carry no F id.
//
//
// The wiring into the entry points, F7 to F9, is in SQLiteFloorTests+Wiring.swift.
//
// Default lane, run through make:
//
//   make zone-test-one DIR=packages/libs/EstateEncryption SWIFT_TEST_ARGS="--filter SQLiteFloorTests"
//
// Every test works in a fresh temporary directory and removes it on exit, pass or fail.

import Foundation
import SQLCipher
import EstateEncryption
import Testing
@testable import EstateEncryption
import EstateEncryptionTestSupport

private typealias Migrator = EstateEncryptionMigrator
private typealias MigrationError = EstateEncryptionMigrator.MigrationError

/// F3. The pinned text of `sqliteVersionBelowFloor` for linked 3039004 against floor 3053001.
private let pinnedBelowFloorText =
    "the linked SQLite is 3.39.4 (3039004), below 3.53.1 (3053001), the lowest version this build supports; nothing was read or written"

/// F6. The pinned text of `cipherNotLinked`.
private let pinnedCipherNotLinkedText =
    "the linked SQLite has no cipher: PRAGMA cipher_version returned nothing, so an estate written now would be plaintext; nothing was read or written"

/// The cipher version SQLCipher reports on a private in-memory connection, closed before this
/// returns. Nil when the statement returns no row or a NULL, the same reading the live check uses.
private func liveCipherVersion() throws -> String? {
    var handle: OpaquePointer?
    let openRc = try EstateEncryptionMigrator.sqliteOpenV2(
        ":memory:", &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
    try #require(openRc == SQLITE_OK)
    defer { sqlite3_close_v2(handle) }
    var statement: OpaquePointer?
    try #require(sqlite3_prepare_v2(handle, "PRAGMA cipher_version;", -1, &statement, nil) == SQLITE_OK)
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else {
        return nil
    }
    // `sqlite3_column_bytes` is read after `sqlite3_column_text`, as SQLite requires for text.
    let count = Int(sqlite3_column_bytes(statement, 0))
    return String(decoding: UnsafeRawBufferPointer(start: text, count: count), as: UTF8.self)
}

@Suite("SQLite floor, cipher check and entry-point wiring (contract F1 to F9)")
struct SQLiteFloorTests {

    /// F1. A linked version equal to the floor passes. Equal is supported, so the floor itself is
    /// never refused.
    @Test("F1: a linked version equal to the floor passes")
    func f01EqualVersionPasses() {
        let sqliteFloor = Migrator.sqliteVersionFloor
        let thrown = thrownError {
            try Migrator.checkSQLiteVersion(linked: sqliteFloor, floor: sqliteFloor)
        }
        #expect(thrown == nil, "an equal version was refused: \(String(describing: thrown))")
    }

    /// F2. A linked version one below the floor is refused, and the error names both versions.
    @Test("F2: a linked version one below the floor throws sqliteVersionBelowFloor")
    func f02OneBelowFloorThrows() {
        let sqliteFloor = Migrator.sqliteVersionFloor
        #expect(throws: MigrationError.sqliteVersionBelowFloor(linked: sqliteFloor - 1, floor: sqliteFloor)) {
            try Migrator.checkSQLiteVersion(linked: sqliteFloor - 1, floor: sqliteFloor)
        }
    }

    /// F3. The refusal text is pinned verbatim. The sentence states the version this build
    /// supports and says nothing was read or written, which is what makes the refusal safe to show.
    @Test("F3: the below-floor message is pinned verbatim")
    func f03BelowFloorMessageIsPinned() {
        let thrown = thrownError {
            try Migrator.checkSQLiteVersion(linked: 3_039_004, floor: 3_053_001)
        }
        #expect(
            (thrown as? MigrationError)?.description == pinnedBelowFloorText,
            "the message was \(String(describing: (thrown as? MigrationError)?.description))")
    }

    /// F4. The live engine. The floor constant is the measured literal, and the linked library is
    /// exactly that version, not merely at least it. A SQLCipher bump therefore fails this vector
    /// until the SPEC and the constant are changed together. With no override set, the live check
    /// passes.
    @Test("F4: the linked SQLite is exactly the floor, and the live check passes")
    func f04LiveEngineIsTheFloor() {
        let linked = sqlite3_libversion_number()
        #expect(
            Migrator.sqliteVersionFloor == 3_053_001,
            "the floor constant is \(Migrator.sqliteVersionFloor), not the measured 3053001")
        #expect(
            linked >= Migrator.sqliteVersionFloor,
            "the linked SQLite \(linked) is below the floor \(Migrator.sqliteVersionFloor)")
        #expect(
            linked == Migrator.sqliteVersionFloor,
            "the linked SQLite is \(linked), not the floor \(Migrator.sqliteVersionFloor): a SQLCipher bump must update the SPEC and the floor together")
        let thrown = thrownError { try Migrator.checkLinkedEngine() }
        #expect(thrown == nil, "the live check refused this build: \(String(describing: thrown))")
    }

    /// F5. The cipher check. A nil or empty cipher version is refused, a named one passes, and
    /// the live `PRAGMA cipher_version` returns a non-empty string on the linked build.
    @Test("F5: a missing or empty cipher is refused, a named cipher passes, and the live cipher is non-empty")
    func f05CipherCheck() throws {
        #expect(throws: MigrationError.cipherNotLinked) {
            try Migrator.checkCipherLinked(cipherVersion: nil)
        }
        #expect(throws: MigrationError.cipherNotLinked) {
            try Migrator.checkCipherLinked(cipherVersion: "")
        }
        let named = thrownError {
            try Migrator.checkCipherLinked(cipherVersion: "4.16.0 community")
        }
        #expect(named == nil, "a named cipher was refused: \(String(describing: named))")
        let live = try liveCipherVersion()
        #expect(
            !(live ?? "").isEmpty,
            "PRAGMA cipher_version returned nothing on the linked build: \(String(describing: live))")
    }

    /// F6. The cipher refusal text is pinned verbatim. It names the consequence, a plaintext estate,
    /// because that is what a build without a cipher would write.
    @Test("F6: the cipherNotLinked message is pinned verbatim")
    func f06CipherNotLinkedMessageIsPinned() {
        let thrown = thrownError { try Migrator.checkCipherLinked(cipherVersion: nil) }
        #expect((thrown as? MigrationError) == MigrationError.cipherNotLinked)
        #expect(
            (thrown as? MigrationError)?.description == pinnedCipherNotLinkedText,
            "the message was \(String(describing: (thrown as? MigrationError)?.description))")
    }

    /// The cipher step, a row. `SQLITE_ROW` with a version returns that version unchanged.
    @Test("cipher step: SQLITE_ROW with a version returns the version")
    func cipherStepRowReturnsVersion() throws {
        let version = try Migrator.cipherVersion(
            stepCode: SQLITE_ROW, columnText: "4.16.0", errorMessage: "not an error")
        #expect(version == "4.16.0", "the version was \(String(describing: version))")
    }

    /// The cipher step, no row. `SQLITE_DONE` is the build with no cipher, so the result is nil.
    @Test("cipher step: SQLITE_DONE returns nil, the build has no cipher")
    func cipherStepDoneReturnsNil() throws {
        let version = try Migrator.cipherVersion(
            stepCode: SQLITE_DONE, columnText: nil, errorMessage: "not an error")
        #expect(version == nil, "the version was \(String(describing: version))")
    }

    /// The cipher step, a failure. `SQLITE_ERROR` throws with SQLite's message rather than
    /// returning nil, because nil reads as "no cipher" and would name the wrong cause.
    @Test("cipher step: SQLITE_ERROR throws sqlite(step: cipher check) with SQLite's message")
    func cipherStepErrorThrows() {
        #expect(throws: MigrationError.sqlite(step: "cipher check", detail: "no such table: pragma")) {
            _ = try Migrator.cipherVersion(
                stepCode: SQLITE_ERROR, columnText: nil, errorMessage: "no such table: pragma")
        }
    }

    /// The cipher step, a busy connection. `SQLITE_BUSY` is also a failure to run the statement,
    /// so it throws the same way and is not read as "no cipher".
    @Test("cipher step: SQLITE_BUSY throws sqlite(step: cipher check) with SQLite's message")
    func cipherStepBusyThrows() {
        #expect(throws: MigrationError.sqlite(step: "cipher check", detail: "database is locked")) {
            _ = try Migrator.cipherVersion(
                stepCode: SQLITE_BUSY, columnText: nil, errorMessage: "database is locked")
        }
    }
}
