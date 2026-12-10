// StorageErrorTests.swift
//
// Description pins for every pre-existing StorageError case and representative
// equality coverage. Literal descriptions preserve the synthesized enum form,
// including string escaping and module-qualified ColumnType payloads.
// Swift-only: existingCaseDescriptionsArePinned, edgePayloadDescriptionsArePinned
// and columnTypeDescriptionsArePinned pin Swift's synthesized enum rendering,
// which has no Rust equivalent. reflectedDescriptionIsTheDescription pins Swift's
// CustomStringConvertible fallback for reflection, also without a Rust equivalent.

import Testing
import Foundation
import PersistenceKit

struct StorageErrorTests {

    /// These literals capture the synthesized enum descriptions before adding a
    /// custom description, so every existing case keeps its byte-level contract.
    /// In these vectors, `undeclaredColumn` is the one case with a hand-written
    /// description (S-190), and its text is the same in the Rust port.
    @Test func existingCaseDescriptionsArePinned() {
        let vectors: [(StorageError, String)] = [
            (.backendUnavailable(reason: "x"), #"backendUnavailable(reason: "x")"#),
            (.schemaMismatch(expected: 1, actual: 2), "schemaMismatch(expected: 1, actual: 2)"),
            (.migrationFailed(version: 3, reason: "x"), #"migrationFailed(version: 3, reason: "x")"#),
            (.constraintViolation(detail: "x"), #"constraintViolation(detail: "x")"#),
            (.poolExhausted(timeout: 1.5), "poolExhausted(timeout: 1.5)"),
            (.transactionConflict(detail: "x"), #"transactionConflict(detail: "x")"#),
            (.transactionEnded(detail: "x"), #"transactionEnded(detail: "x")"#),
            (.typeMismatch(column: "c", expected: .text, actual: "a"),
             #"typeMismatch(column: "c", expected: PersistenceKit.ColumnType.text, actual: "a")"#),
            (.rowNotFound(table: "t", key: "k"), #"rowNotFound(table: "t", key: "k")"#),
            (.duplicateKey(table: "t", key: "k"), #"duplicateKey(table: "t", key: "k")"#),
            (.invalidQuery(detail: "x"), #"invalidQuery(detail: "x")"#),
            (.appendOnlyViolation(table: "t"), #"appendOnlyViolation(table: "t")"#),
            (.backendError(underlying: "x"), #"backendError(underlying: "x")"#),
            (.corruptStoredValue(table: "t", column: "c", storedText: "x"),
             #"corruptStoredValue(table: "t", column: "c", storedText: "x")"#),
            (.invalidConfiguration(reason: "x"), #"invalidConfiguration(reason: "x")"#),
            (.featureGated(feature: "x"), #"featureGated(feature: "x")"#),
            (.invalidIdentifier(name: "x"), #"invalidIdentifier(name: "x")"#),
            (.undeclaredColumn(table: "items", column: "ghost"),
             "projected read refused: table items does not declare column ghost"),
        ]
        for (error, expected) in vectors {
            #expect(Array(String(describing: error).utf8) == Array(expected.utf8), "expected \(expected)")
        }
    }

    /// Every string-bearing case pins escaping and Unicode; the multi-field
    /// cases also pin empty payloads independently of their field labels.
    @Test func edgePayloadDescriptionsArePinned() {
        let edge = "quotes \" slash \\ newline \n café 雪"
        let vectors: [(StorageError, String)] = [
            (.backendUnavailable(reason: edge), #"backendUnavailable(reason: "quotes \" slash \\ newline \n café 雪")"#),
            (.migrationFailed(version: -1, reason: edge), #"migrationFailed(version: -1, reason: "quotes \" slash \\ newline \n café 雪")"#),
            (.constraintViolation(detail: edge), #"constraintViolation(detail: "quotes \" slash \\ newline \n café 雪")"#),
            (.transactionConflict(detail: edge), #"transactionConflict(detail: "quotes \" slash \\ newline \n café 雪")"#),
            (.transactionEnded(detail: edge), #"transactionEnded(detail: "quotes \" slash \\ newline \n café 雪")"#),
            (.typeMismatch(column: edge, expected: .int, actual: ""),
             #"typeMismatch(column: "quotes \" slash \\ newline \n café 雪", expected: PersistenceKit.ColumnType.int, actual: "")"#),
            (.typeMismatch(column: "", expected: .int, actual: edge),
             #"typeMismatch(column: "", expected: PersistenceKit.ColumnType.int, actual: "quotes \" slash \\ newline \n café 雪")"#),
            (.rowNotFound(table: edge, key: ""), #"rowNotFound(table: "quotes \" slash \\ newline \n café 雪", key: "")"#),
            (.rowNotFound(table: "", key: edge), #"rowNotFound(table: "", key: "quotes \" slash \\ newline \n café 雪")"#),
            (.duplicateKey(table: edge, key: ""), #"duplicateKey(table: "quotes \" slash \\ newline \n café 雪", key: "")"#),
            (.duplicateKey(table: "", key: edge), #"duplicateKey(table: "", key: "quotes \" slash \\ newline \n café 雪")"#),
            (.invalidQuery(detail: edge), #"invalidQuery(detail: "quotes \" slash \\ newline \n café 雪")"#),
            (.appendOnlyViolation(table: edge), #"appendOnlyViolation(table: "quotes \" slash \\ newline \n café 雪")"#),
            (.backendError(underlying: edge), #"backendError(underlying: "quotes \" slash \\ newline \n café 雪")"#),
            (.backendError(underlying: ""), #"backendError(underlying: "")"#),
            (.corruptStoredValue(table: edge, column: "", storedText: ""),
             #"corruptStoredValue(table: "quotes \" slash \\ newline \n café 雪", column: "", storedText: "")"#),
            (.corruptStoredValue(table: "", column: edge, storedText: ""),
             #"corruptStoredValue(table: "", column: "quotes \" slash \\ newline \n café 雪", storedText: "")"#),
            (.corruptStoredValue(table: "", column: "", storedText: edge),
             #"corruptStoredValue(table: "", column: "", storedText: "quotes \" slash \\ newline \n café 雪")"#),
            (.invalidConfiguration(reason: edge), #"invalidConfiguration(reason: "quotes \" slash \\ newline \n café 雪")"#),
            (.featureGated(feature: edge), #"featureGated(feature: "quotes \" slash \\ newline \n café 雪")"#),
            (.invalidIdentifier(name: edge), #"invalidIdentifier(name: "quotes \" slash \\ newline \n café 雪")"#),
        ]
        for (error, expected) in vectors {
            #expect(Array(String(describing: error).utf8) == Array(expected.utf8), "expected \(expected)")
        }
    }

    /// ColumnType is reflected with its module-qualified name inside the enum.
    @Test func columnTypeDescriptionsArePinned() {
        let vectors: [(ColumnType, String)] = [
            (.uuid, #"typeMismatch(column: "", expected: PersistenceKit.ColumnType.uuid, actual: "")"#),
            (.bitmap, #"typeMismatch(column: "", expected: PersistenceKit.ColumnType.bitmap, actual: "")"#),
            (.text, #"typeMismatch(column: "", expected: PersistenceKit.ColumnType.text, actual: "")"#),
            (.timestamp, #"typeMismatch(column: "", expected: PersistenceKit.ColumnType.timestamp, actual: "")"#),
            (.float, #"typeMismatch(column: "", expected: PersistenceKit.ColumnType.float, actual: "")"#),
            (.int, #"typeMismatch(column: "", expected: PersistenceKit.ColumnType.int, actual: "")"#),
            (.bool, #"typeMismatch(column: "", expected: PersistenceKit.ColumnType.bool, actual: "")"#),
            (.blob, #"typeMismatch(column: "", expected: PersistenceKit.ColumnType.blob, actual: "")"#),
            (.json, #"typeMismatch(column: "", expected: PersistenceKit.ColumnType.json, actual: "")"#),
            (.hlc, #"typeMismatch(column: "", expected: PersistenceKit.ColumnType.hlc, actual: "")"#),
            (.fingerprint, #"typeMismatch(column: "", expected: PersistenceKit.ColumnType.fingerprint, actual: "")"#),
        ]
        for (type, expected) in vectors {
            let error = StorageError.typeMismatch(column: "", expected: type, actual: "")
            #expect(Array(String(describing: error).utf8) == Array(expected.utf8), "expected \(expected)")
        }
    }

    /// Reflection uses the custom description without a StorageError type qualifier.
    @Test func reflectedDescriptionIsTheDescription() {
        #expect(String(reflecting: StorageError.backendError(underlying: "x")) == #"backendError(underlying: "x")"#)
    }

    @Test func samePayloadEquals() {
        #expect(StorageError.backendUnavailable(reason: "x") == .backendUnavailable(reason: "x"))
        #expect(StorageError.migrationFailed(version: 2, reason: "boom") == .migrationFailed(version: 2, reason: "boom"))
        #expect(StorageError.constraintViolation(detail: "c") == .constraintViolation(detail: "c"))
        #expect(StorageError.poolExhausted(timeout: 5.0) == .poolExhausted(timeout: 5.0))
        #expect(StorageError.typeMismatch(column: "c", expected: .int, actual: "text")
                == .typeMismatch(column: "c", expected: .int, actual: "text"))
        #expect(StorageError.rowNotFound(table: "t", key: "k") == .rowNotFound(table: "t", key: "k"))
        #expect(StorageError.appendOnlyViolation(table: "ledger") == .appendOnlyViolation(table: "ledger"))
        #expect(StorageError.backendError(underlying: "e") == .backendError(underlying: "e"))
    }

    @Test func differingPayloadDiffers() {
        #expect(StorageError.backendUnavailable(reason: "x") != .backendUnavailable(reason: "y"))
        #expect(StorageError.poolExhausted(timeout: 5.0) != .poolExhausted(timeout: 30.0))
        #expect(StorageError.appendOnlyViolation(table: "a") != .appendOnlyViolation(table: "b"))
        // The expected ColumnType participates in equality.
        #expect(StorageError.typeMismatch(column: "c", expected: .int, actual: "text")
                != .typeMismatch(column: "c", expected: .bool, actual: "text"))
    }

    @Test func differentCasesDiffer() {
        #expect(StorageError.schemaMismatch(expected: 1, actual: 2) != .backendError(underlying: "x"))
        #expect(StorageError.constraintViolation(detail: "d") != .invalidQuery(detail: "d"))
        #expect(StorageError.transactionConflict(detail: "t") != .duplicateKey(table: "t", key: "t"))
    }
}
