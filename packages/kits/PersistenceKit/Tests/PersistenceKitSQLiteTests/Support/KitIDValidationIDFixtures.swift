// KitIDValidationIDFixtures.swift
// SQLiteKitIDValidationTests setup: the refused and accepted kit IDs, the kit and table lists, and the table layouts.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension SQLiteKitIDValidationTests {

    /// Refused IDs shared byte for byte with Rust. Embedded, leading and trailing
    /// spaces are distinct refusal cases; neither end of an ID is trimmed.
    static let invalidKitIDs = [
        "", "cafe\u{0301}", "caf\u{00e9}", "has space", "\u{0000}", "\u{001f}", "\u{007f}", "\u{03bb}", "\u{1f680}",
        " PlainKit", "PlainKit ",
    ]

    /// Kit IDs the rule accepts: an ordinary ID, both inclusive boundaries, the
    /// punctuation set, and every printable byte in one ID.
    static let validKitIDs = [
        "PlainKit", "!", "~", "!kit:.-_/~'\"[]",
        String(decoding: Array(UInt8(0x21)...UInt8(0x7E)), as: UTF8.self),
    ]

    /// The kits the populated estate holds.
    static let populatedKits = ["OldKit", "Bystander", "NewKit"]

    /// The kits a rename case reads: the populated ones plus two that never exist.
    static let renameKits = ["OldKit", "Bystander", "NewKit", "FreshNew", "NoSuchKit"]

    /// The tables the registration cases read.
    static let refusedTables = ["drawers", "kit_id_refused_probe"]

    /// `drawers` in the base layout.
    static let drawersBase = TableDeclaration(
        name: "drawers", columns: [.uuid("id"), .text("name")], primaryKey: ["id"])

    /// `drawers` with a nullable `ref_id`: the layout one ADD COLUMN hop reaches. It differs from the base layout.
    static let drawersChanged = TableDeclaration(
        name: "drawers", columns: [.uuid("id"), .text("name"), .uuid("ref_id", nullable: true)], primaryKey: ["id"])

    /// The table the refused registrations would create: declared wide, with a note column.
    static let refusedWide = TableDeclaration(
        name: "kit_id_refused_probe", columns: [.uuid("id"), .text("note")], primaryKey: ["id"])

    /// The same table declared narrow. A registration that left the wide layout behind conflicts with this.
    static let refusedNarrow = TableDeclaration(
        name: "kit_id_refused_probe", columns: [.uuid("id")], primaryKey: ["id"])

    /// The replay ladder's probe table.
    static let renameProbe = TableDeclaration(
        name: "rename_probe", columns: [.uuid("id"), .text("note")], primaryKey: ["id"])

    /// A table only the refused replay declares; a later declaration of another layout shows whether it registered it.
    static let replayProbe = TableDeclaration(
        name: "replay_probe", columns: [.uuid("id"), .text("note")], primaryKey: ["id"])

    /// `replay_probe` with one column: a layout that differs from `replayProbe`.
    static let replayProbeNarrow = TableDeclaration(
        name: "replay_probe", columns: [.uuid("id")], primaryKey: ["id"])
}
