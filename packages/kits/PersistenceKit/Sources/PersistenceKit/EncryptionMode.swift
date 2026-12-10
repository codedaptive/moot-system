// EncryptionMode.swift
//
// At-rest encryption modes 1–3 per
// federation disclosure controls Appendix A.2.
// These types (this one and `EstateEncryptionConfig`) live in PersistenceKit core (not LocusKit) because the
// SQLite backend consumes them and the kit dependency runs one way
// (LocusKit → PersistenceKit). LocusKit already imports PersistenceKit, so the
// types stay visible to it.
//
// Mode 4 (database + threshold) is the FedRAMP-tier experimental gate
// and is deliberately NOT a case here: see Appendix A.3 ("the capability
// is absent from the build"). Adding a fourth case is a deliberate,
// reviewed act, not a silent extension.

import Foundation

/// The estate's at-rest encryption mode. One mechanism, three
/// key-distribution choices — not three systems (Appendix A.2).
public enum EncryptionMode: Sendable, Equatable {
    /// Mode 1 — plaintext at rest; encryption happens only at the share
    /// fence. The content column is stored verbatim and crypto is a no-op.
    case plaintext
    /// Mode 2 — per-row content ciphertext under a per-row or per-estate
    /// key; the row carries the key identifier.
    case rowEncryption
    /// Mode 3 — whole-database at-rest encryption under a per-install key
    /// (hardware-wrapped where available). On Apple the entire SQLite file —
    /// schema included — is encrypted by SQLCipher at the connection layer via
    /// `PRAGMA key`; the per-row content seam is a no-op for this mode because
    /// the file itself, schema and content, is ciphertext on disk.
    case fullDatabase
}
