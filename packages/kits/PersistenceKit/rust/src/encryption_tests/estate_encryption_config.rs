//! `EstateEncryptionConfig` construction: the key and identifier each mode mints.

use super::*;

// ─────────────────────────────────────────────────────────────────────────────
// Section 1 — EstateEncryptionConfig construction
// ─────────────────────────────────────────────────────────────────────────────

#[test]
fn plaintext_config_mints_no_key() {
    let config = EstateEncryptionConfig::plaintext();
    assert_eq!(config.mode, EncryptionMode::Plaintext);
    assert!(config.key_identifier.is_none());
    assert!(config.key.is_none());
}

#[test]
fn row_encryption_config_generates_key_and_identifier() {
    let config = EstateEncryptionConfig::row_encryption();
    assert_eq!(config.mode, EncryptionMode::RowEncryption);
    assert!(config.key_identifier.is_some());
    assert!(!config.key_identifier.as_ref().unwrap().is_empty());
    assert!(config.key.is_some());
    // AES-GCM-256 key is 32 bytes.
    assert_eq!(config.key.as_ref().unwrap().len(), 32);
}

#[test]
fn full_database_config_generates_key_and_identifier() {
    let config = EstateEncryptionConfig::full_database();
    assert_eq!(config.mode, EncryptionMode::FullDatabase);
    assert!(config.key_identifier.is_some());
    assert!(!config.key_identifier.as_ref().unwrap().is_empty());
    assert!(config.key.is_some());
    assert_eq!(config.key.as_ref().unwrap().len(), 32);
}
