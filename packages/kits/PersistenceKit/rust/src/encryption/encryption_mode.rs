//! `EncryptionMode`: the estate's at-rest encryption mode.

/// The estate's at-rest encryption mode. One AEAD mechanism, three
/// key-distribution choices — not three systems.
///
/// Mode 4 (database + threshold) is deliberately absent: adding a fourth
/// case is a deliberate, reviewed act, not a silent extension.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EncryptionMode {
    /// Mode 1 — plaintext at rest; encryption happens only at the share
    /// fence. The content column is stored verbatim; crypto is a no-op.
    Plaintext,
    /// Mode 2 — per-row content ciphertext under a per-row or per-estate
    /// key; the row carries the key identifier.
    RowEncryption,
    /// Mode 3 — whole-database at-rest encryption under a per-install key.
    /// The entire SQLite file (including page 1, the schema) is encrypted by
    /// SQLCipher at the connection layer via `PRAGMA key`; the per-row content
    /// seam is a no-op for this mode because the file itself — schema and
    /// content — is ciphertext on disk.
    FullDatabase,
}
