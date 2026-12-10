//! Setup for the kit-ID tests: the kit IDs, the layouts and their ladders, and the PostgreSQL storage.

use super::*;

pub(super) const OLD_KIT: &str = "OldKit";
pub(super) const NEW_KIT: &str = "NewKit";

/// The IDs S-115 refuses. The two `cafe` spellings are one word in NFD and NFC.
/// The two padded IDs show the check is byte-exact: trimming would accept them.
pub(super) const REFUSED_KIT_IDS: [&str; 11] = [
    "",
    "cafe\u{0301}",
    "caf\u{00e9}",
    "has space",
    "\u{0000}",
    "\u{001f}",
    "\u{007f}",
    "\u{03bb}",
    "\u{1f680}",
    " PlainKit",
    "PlainKit ",
];

/// The IDs S-115 accepts: a plain ID, both inclusive boundaries, the punctuation
/// run, and every printable byte.
pub(super) fn accepted_kit_ids() -> Vec<String> {
    vec![
        "PlainKit".to_string(),
        "!".to_string(),
        "~".to_string(),
        "!kit:.-_/~'\"[]".to_string(),
        (0x21u8..=0x7e).map(char::from).collect(),
    ]
}

// ─────────────────────────────────────────────────────────────────
// Layouts
// ─────────────────────────────────────────────────────────────────

pub(super) fn uuid_table(name: &str) -> TableDeclaration {
    TableDeclaration::new(name, vec![ColumnDeclaration::uuid("id")], vec!["id".to_string()])
}

pub(super) fn base_tables() -> Vec<TableDeclaration> {
    vec![uuid_table("drawers"), uuid_table("nodes")]
}

/// Version 1 of the base layout: `drawers` and `nodes`, with one empty hop.
pub(super) fn base_v1(kit: &str) -> SchemaDeclaration {
    SchemaDeclaration::new(kit, 1, base_tables()).with_migrations(vec![Migration {
        from_version: 0,
        to_version: 1,
        operations: vec![],
    }])
}

/// The version 2 layout a refused call would apply: `drawers` gains a nullable
/// `payload_id` and `extra` is created. If the call were accepted, both changes
/// would show in the state read by `snapshot_state`.
pub(super) fn base_v2(kit: &str) -> SchemaDeclaration {
    let payload = ColumnDeclaration::uuid("payload_id").nullable();
    SchemaDeclaration::new(
        kit,
        2,
        vec![
            TableDeclaration::new(
                "drawers",
                vec![ColumnDeclaration::uuid("id"), payload.clone()],
                vec!["id".to_string()],
            ),
            uuid_table("nodes"),
            uuid_table("extra"),
        ],
    )
    .with_migrations(vec![
        Migration { from_version: 0, to_version: 1, operations: vec![] },
        Migration {
            from_version: 1,
            to_version: 2,
            operations: vec![
                SchemaOperation::AddColumn { table: "drawers".to_string(), column: payload },
                SchemaOperation::CreateTable(uuid_table("extra")),
            ],
        },
    ])
}

pub(super) fn things_table() -> TableDeclaration {
    TableDeclaration::new(
        "things",
        vec![ColumnDeclaration::uuid("id"), ColumnDeclaration::text("label")],
        vec!["id".to_string()],
    )
}

/// `kit` at version 20 over `things`, with no hops: the stored state a replay runs on.
pub(super) fn things_at(kit: &str) -> SchemaDeclaration {
    SchemaDeclaration::new(kit, 20, vec![things_table()])
}

/// A ladder from version 10 to 20 that adds the nullable column `a` to `things`.
pub(super) fn things_ladder(kit: &str) -> SchemaDeclaration {
    SchemaDeclaration::new(kit, 20, vec![things_table()]).with_migrations(vec![Migration {
        from_version: 10,
        to_version: 20,
        operations: vec![SchemaOperation::AddColumn {
            table: "things".to_string(),
            column: ColumnDeclaration::text("a").nullable(),
        }],
    }])
}

pub(super) fn drawer_row() -> BTreeMap<String, TypedValue> {
    BTreeMap::from([("id".to_string(), TypedValue::Uuid(Uuid::new_v4()))])
}

/// An estate with `OldKit` at version 1 and one `drawers` row.
pub(super) fn populate(storage: &dyn Storage) {
    storage.open(&base_v1(OLD_KIT)).expect("open OldKit v1");
    storage.row_store().insert("drawers", drawer_row()).expect("insert a drawer");
}

pub(super) fn pg_storage(url: &str) -> PostgresStorage {
    let mut config = EstateConfiguration::new(
        Uuid::new_v4(),
        BackendConfiguration::Postgresql {
            connection_string: url.to_string(),
            pool_size: 2,
            connection_timeout_secs: 5.0,
            idle_timeout_secs: 30.0,
        },
    );
    config.cache_config = EstateCacheConfig::disabled();
    PostgresStorage::new(config).expect("connect postgres")
}
