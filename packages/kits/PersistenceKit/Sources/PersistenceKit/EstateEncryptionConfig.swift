// EstateEncryptionConfig.swift
//
// Per-estate at-rest encryption configuration: the `EncryptionMode`, the key
// identifier and the data key.

import Foundation
import CryptoKit

/// Per-estate encryption configuration. Carries the mode, the public key
/// identifier recorded on each encrypted row, and the data key itself.
///
/// The key is `package`-scoped, not `public`: it must reach
/// `SQLiteBackend` in the sibling `PersistenceKitSQLite` target, but it is
/// never part of PersistenceKit's exported public API. (`internal` would not
/// cross the module boundary.) `.plaintext` mints neither key nor
/// identifier; the two encrypting modes mint a fresh 256-bit key and a
/// UUID identifier.
public struct EstateEncryptionConfig: Sendable {
    /// The at-rest encryption mode.
    public let mode: EncryptionMode
    /// Stable identifier recorded in the row's keyID column and the key
    /// registry. `nil` for `.plaintext`.
    public let keyIdentifier: String?
    /// The AES-GCM-256 data key. `package`-scoped so the SQLite backend can
    /// use it without exporting it. `nil` for `.plaintext`.
    package let key: SymmetricKey?

    /// Designated initializer. `package` so callers outside the package use
    /// the mode-based convenience initializer, which enforces the
    /// key/identifier invariants per mode.
    package init(mode: EncryptionMode, keyIdentifier: String?, key: SymmetricKey?) {
        self.mode = mode
        self.keyIdentifier = keyIdentifier
        self.key = key
    }

    /// Build a config for `mode`. `.plaintext` carries no key; the two
    /// encrypting modes generate a fresh full-entropy 256-bit key and a
    /// UUID key identifier (the FileVault / crypto-wallet model from
    /// Appendix A.1 — the key is generated for the user, never chosen as a
    /// passphrase).
    public init(_ mode: EncryptionMode) {
        switch mode {
        case .plaintext:
            self.init(mode: .plaintext, keyIdentifier: nil, key: nil)
        case .rowEncryption, .fullDatabase:
            self.init(
                mode: mode,
                keyIdentifier: UUID().uuidString,
                key: SymmetricKey(size: .bits256)
            )
        }
    }

    /// The default, zero-change configuration: plaintext at rest.
    public static let plaintext = EstateEncryptionConfig(.plaintext)

    /// Build a FullDatabase config from a caller-supplied 256-bit key — the
    /// per-install key loaded from the Keychain (Secure-Enclave-wrapped on
    /// Apple). Used by the resident services so every connection opens the
    /// estate with the same SQLCipher key.
    public static func fullDatabase(key: Data) -> EstateEncryptionConfig {
        EstateEncryptionConfig(
            mode: .fullDatabase,
            keyIdentifier: "install-whole-file",
            key: SymmetricKey(data: key)
        )
    }

    /// True only for the per-row encrypting mode (Mode 2 / RowEncryption).
    /// FullDatabase (Mode 3) protects the whole file via SQLCipher at the
    /// connection layer, so the per-row content/keyID seam is a no-op for it.
    package var usesRowCrypto: Bool { mode == .rowEncryption }

    /// The whole-file SQLCipher key as lowercase hex, for FullDatabase estates
    /// only (`nil` otherwise — no whole-file key, so a normal SQLite file). The
    /// SQLite backend issues `PRAGMA key = "x'<hex>'"`, which uses the bytes as
    /// the raw 256-bit cipher key (no passphrase KDF — the key is full-entropy).
    /// Never logged.
    ///
    /// Throws `StorageError.invalidConfiguration` (`SQLCipherRawKey.refusalReason`)
    /// when the FullDatabase key is not `SQLCipherRawKey.byteCount` bytes, so a
    /// key of the wrong length is refused where the estate or shard is opened.
    /// A zero-byte key in particular never becomes an empty hex, which every
    /// SQL site reads as "no key" and would open plaintext.
    package var fullDatabaseKeyHex: String? {
        get throws {
            guard mode == .fullDatabase, let key else { return nil }
            guard key.bitCount == SQLCipherRawKey.byteCount * 8 else {
                throw StorageError.invalidConfiguration(reason: SQLCipherRawKey.refusalReason)
            }
            return hex(of: key)
        }
    }

    /// Lowercase hex of the key bytes.
    private func hex(of key: SymmetricKey) -> String {
        key.withUnsafeBytes { raw in
            raw.map { String(format: "%02x", $0) }.joined()
        }
    }
}
