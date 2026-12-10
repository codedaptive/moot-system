//! Setup for the admission tests: the constants, the kit's schemas, the scratch paths and the SQLite configuration.

use super::*;

/// The kit every fixture and initializer opens.
pub(super) const KIT: &str = "admission";

/// The version the kit is opened at, so a ledger read of `Version(3)` can only
/// come from that open (a fresh ledger would read `Version(0)` or `Absent`).
pub(super) const KIT_VERSION: i32 = 3;

/// The table the kit declares.
pub(super) const ITEMS: &str = "items";

/// The first 16 bytes of every plaintext SQLite file.
pub(super) const PLAINTEXT_MAGIC: &[u8; 16] = b"SQLite format 3\0";

/// Header bytes 18-19 (file format write/read version) of a rollback-journal file.
pub(super) const ROLLBACK_HEADER: [u8; 2] = [1, 1];

/// Header bytes 18-19 of a WAL file.
pub(super) const WAL_HEADER: [u8; 2] = [2, 2];

/// The busy timeout every configuration carries.
pub(super) const BUSY_TIMEOUT_SECS: f64 = 5.0;

/// The fixed instant `repair_audit_chronology` is given (2026-01-01T00:00:00Z,
/// in epoch milliseconds).
pub(super) const REPAIR_NOW_MS: i64 = 1_767_225_600_000;

// ─────────────────────────────────────────────────────────────────
// Shared helpers
// ─────────────────────────────────────────────────────────────────

/// `items(id TEXT PRIMARY KEY, val TEXT)`.
pub(super) fn items_table() -> TableDeclaration {
    TableDeclaration::new(
        ITEMS,
        vec![ColumnDeclaration::text("id"), ColumnDeclaration::text("val")],
        vec!["id".to_string()],
    )
}

/// Kit `admission` at `KIT_VERSION`, declaring `items`.
pub(super) fn schema() -> SchemaDeclaration {
    SchemaDeclaration::new(KIT, KIT_VERSION, vec![items_table()])
}

/// Kit `admission` one version up, with the hop that gets it there. Its
/// `migrate` must write (a new table and a ledger row), so a refusal is
/// observable.
pub(super) fn schema_next() -> SchemaDeclaration {
    SchemaDeclaration::new(KIT, KIT_VERSION + 1, vec![items_table()]).with_migrations(vec![Migration {
        from_version: KIT_VERSION,
        to_version: KIT_VERSION + 1,
        operations: vec![SchemaOperation::Custom {
            sqlite: Some(r#"CREATE TABLE "extra" ("id" TEXT)"#.to_string()),
            postgresql: None,
        }],
    }])
}

/// A kit the estate has never seen; its `open` must create a ledger row.
pub(super) fn other_kit() -> SchemaDeclaration {
    SchemaDeclaration::new("admission_other", 1, vec![])
}

/// A kit whose one hop violates an immediate foreign key. Its `open` fails with
/// SQLite's "FOREIGN KEY constraint failed" exactly when `foreign_keys` is on
/// for the connection, so it reads the per-connection pragma through the
/// public API (no other connection can observe it).
pub(super) fn foreign_key_probe() -> SchemaDeclaration {
    SchemaDeclaration::new("admission_fk_probe", 1, vec![]).with_migrations(vec![Migration {
        from_version: 0,
        to_version: 1,
        operations: vec![SchemaOperation::Custom {
            sqlite: Some(
                r#"CREATE TABLE "fk_parent" ("id" INTEGER PRIMARY KEY);
                   CREATE TABLE "fk_child" ("id" INTEGER PRIMARY KEY,
                       "parent_id" INTEGER REFERENCES "fk_parent"("id"));
                   INSERT INTO "fk_child" ("id", "parent_id") VALUES (1, 99)"#
                    .to_string(),
            ),
            postgresql: None,
        }],
    }])
}

/// The backup folder inside the scratch directory, a sibling of the estate
/// directory, so no test writes into `$HOME`.
pub(super) fn backup_in(scratch: &ScratchDir) -> InstallKeyBackup {
    InstallKeyBackup::Directory(backup_dir(scratch))
}

/// The backup folder's path.
pub(super) fn backup_dir(scratch: &ScratchDir) -> PathBuf {
    scratch.path().join("backup")
}

/// The estate directory inside the scratch directory, created.
pub(super) fn estates_in(scratch: &ScratchDir) -> PathBuf {
    let dir = scratch.path().join("estates");
    std::fs::create_dir_all(&dir).expect("create estates dir");
    dir
}

/// A SQLite configuration for `path` with the given encryption and the
/// scratch backup location.
pub(super) fn config(path: &Path, backup: &InstallKeyBackup, encryption: EstateEncryptionConfig) -> EstateConfiguration {
    let mut config = EstateConfiguration::new(
        uuid::Uuid::new_v4(),
        BackendConfiguration::Sqlite {
            path: path.to_string_lossy().into_owned(),
            busy_timeout_secs: BUSY_TIMEOUT_SECS,
        },
    )
    .with_install_key_backup(backup.clone());
    config.encryption_config = encryption;
    config
}

/// A fixed 32-byte configured key.
pub(super) fn configured_key() -> Vec<u8> {
    (0u8..32).map(|b| b.wrapping_mul(11).wrapping_add(5)).collect()
}

/// `PRAGMA key` for raw key bytes, in the `"x'<hex>'"` form the backend uses.
pub(super) fn key_pragma(key: &[u8]) -> String {
    let hex: String = key.iter().map(|b| format!("{b:02x}")).collect();
    format!("PRAGMA key = \"x'{hex}'\";")
}
