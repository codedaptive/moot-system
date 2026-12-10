//! `AUDIT_LAYOUT_KIT_ID`: the kit id of the PostgreSQL audit-layout ladder.

/// Kit id of the PostgreSQL audit-layout ladder (ruling R-35,
/// PERSISTENCEKIT_SPEC B-10). Its ledger row is
/// `_storagekit_meta` `schema_version:persistence-kit-audit`.
pub const AUDIT_LAYOUT_KIT_ID: &str = "persistence-kit-audit";
