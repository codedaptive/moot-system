//! At-rest encryption types and the swappable AEAD seam.
//!
//! The ciphertext layout below is the wire format both ports read and write.
//!
//! # Design
//!
//! The `AeadProvider` trait is the FedRAMP swap point: a future
//! FIPS-validated hand-rolled AEAD drops in by implementing this trait,
//! with ZERO changes to `RowCrypto` or any storage call site.
//!
//! `AesGcmAeadProvider` is the default concrete provider, backed by
//! the `aes-gcm` RustCrypto crate (the C-1 per-crate exception).
//!
//! # Ciphertext layout
//!
//! `[12-byte nonce][16-byte GCM tag][ciphertext]`
//!
//! This is the layout both ports share. An alternate provider MUST produce and
//! consume the same layout so persisted rows are cross-decryptable.
//!
//! # Nonce discipline
//!
//! `AesGcmAeadProvider::encrypt` generates a fresh random 96-bit nonce
//! per call (never reused under a given key — the fundamental GCM safety
//! requirement). The nonce is stored as the first 12 bytes of every
//! ciphertext envelope.
//!
//! # Key security
//!
//! Keys are never logged or stored beyond the scope of the encrypt/decrypt
//! call. The `EncryptionMode` / `EstateEncryptionConfig` types carry raw
//! `Vec<u8>` key bytes at the `pub(crate)` visibility level, not exported
//! in the public API.

// Install key custody (R-12), owned by EstateEncryption and exposed through
// this kit (rulings R-33, R-34): the open path loads, only the installer and
// the first-encryption path create, only an estate's removal removes, and the
// explicit repair replaces a wrong-length key file or recreates an absent one
// from the backup's record, and refuses a key file it cannot read (rulings R-79,
// R-200, R-237).
pub use estate_encryption::{
    create_install_key, install_key_path, load_install_key, remove_install_key, repair_install_key,
    InstallKeyBackup, InstallKeyRepair, InstallKeySource, LoadedInstallKey,
};

// The R-93 pre-encryption orphan guard, owned by EstateEncryption and exposed
// through this kit for the same reason as key custody (rulings R-34, R-26): an
// app does not reach past the kit that owns the storage layer. A caller about to
// create an estate on an absent path runs it first; its refusal is
// `MigrationError::PreEncryptionOrphan`, named by callers through this kit's
// `estate_migration::MigrationError` re-export.
pub use estate_encryption::check_pre_encryption_orphan;

/// The whole-file key file name, beside the estate `.sqlite` files
/// (`<estates-dir>/db.key`); both resident services resolve the identical path
/// so they share one key. Its presence does not decide how an estate opens:
/// the file does (ruling R-32, `decide_file_key`). A key there makes a new
/// estate keyed and marks a plaintext one as pending.
pub const INSTALL_KEY_FILE: &str = "db.key";

mod aead_provider;
mod aes_gcm_aead_provider;
mod apply_install_encryption_to_conn_with_backup;
mod attach_with_install_key;
mod create_key_file_atomic;
mod decide_admission_key;
mod decide_file_key;
mod encryption_mode;
mod ensure_install_key;
mod estate_encryption_config;
mod estate_encryption_error;
mod file_key_decision;
mod install_key_path_occupied;
mod key_pragma_failure;
mod raw_key_hex_literal;
mod refusal;
mod refuse_empty_file_with_other_links;
mod refuse_pre_encryption_orphan;
mod row_crypto;
mod sqlite_open_v2;

pub use aead_provider::AeadProvider;
pub use aes_gcm_aead_provider::AesGcmAeadProvider;
pub use apply_install_encryption_to_conn_with_backup::apply_install_encryption_to_conn_with_backup;
pub use attach_with_install_key::attach_with_install_key;
pub use encryption_mode::EncryptionMode;
pub use ensure_install_key::ensure_install_key;
pub use estate_encryption_config::EstateEncryptionConfig;
pub use install_key_path_occupied::install_key_path_occupied;
pub use row_crypto::RowCrypto;
pub use sqlite_open_v2::sqlite_open_v2;

// Crate-internal items, at the `crate::encryption::<name>` paths the backends,
// the admission open and this module's own files use.
pub(crate) use decide_admission_key::decide_admission_key;
pub(crate) use decide_file_key::decide_file_key;
pub(crate) use estate_encryption_error::{estate_encryption_error, install_key_scan_error};
pub(crate) use file_key_decision::FileKeyDecision;
pub(crate) use key_pragma_failure::key_pragma_failure;
pub(crate) use raw_key_hex_literal::{raw_key_hex_literal, RAW_KEY_BYTE_COUNT};
#[cfg(test)]
pub(crate) use raw_key_hex_literal::RAW_KEY_REFUSAL;
pub(crate) use refuse_empty_file_with_other_links::refuse_empty_file_with_other_links;
pub(crate) use refuse_pre_encryption_orphan::refuse_pre_encryption_orphan;

#[cfg(test)]
mod install_key_helper_tests;

#[cfg(test)]
mod key_form_tests;

#[cfg(test)]
mod sqlite_open_routing_tests;
