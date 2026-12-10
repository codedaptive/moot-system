//! `make_schema()`: the stats store's schema declaration (tables, indices, migration ladder).
//! Over 150 lines because it is one declaration: the tables, indices and migrations read as one
//! value, and its nested `col_*` helpers stay inside it.

use persistence_kit::{
    ColumnDeclaration, ColumnType, IndexDeclaration, Migration, SchemaDeclaration,
    SchemaOperation, TableDeclaration,
};

use super::{StatsStore, StatsStoreSchema};

pub(super) fn make_schema() -> SchemaDeclaration {
    fn col_uuid(name: &str) -> ColumnDeclaration {
        ColumnDeclaration {
            name: name.to_string(),
            column_type: ColumnType::Uuid,
            nullable: false,
            default_value: None,
            role: None,
        }
    }
    fn col_text(name: &str) -> ColumnDeclaration {
        ColumnDeclaration {
            name: name.to_string(),
            column_type: ColumnType::Text,
            nullable: false,
            default_value: None,
            role: None,
        }
    }
    fn col_text_nullable(name: &str) -> ColumnDeclaration {
        ColumnDeclaration {
            name: name.to_string(),
            column_type: ColumnType::Text,
            nullable: true,
            default_value: None,
            role: None,
        }
    }
    fn col_float(name: &str) -> ColumnDeclaration {
        ColumnDeclaration {
            name: name.to_string(),
            column_type: ColumnType::Float,
            nullable: false,
            default_value: None,
            role: None,
        }
    }
    fn col_int(name: &str) -> ColumnDeclaration {
        ColumnDeclaration {
            name: name.to_string(),
            column_type: ColumnType::Int,
            nullable: false,
            default_value: None,
            role: None,
        }
    }
    fn col_timestamp(name: &str) -> ColumnDeclaration {
        ColumnDeclaration {
            name: name.to_string(),
            column_type: ColumnType::Timestamp,
            nullable: false,
            default_value: None,
            role: None,
        }
    }

    SchemaDeclaration {
        kit_id: "ObserverSink".to_string(),
        version: StatsStore::SCHEMA_VERSION,
        tables: vec![
            // MARK: metric_samples
            //
            // One row per metric observation. `tags` is JSON TEXT for the flat
            // string-string map. `ts` is TEXT (ISO-8601) per the schema invariant.
            TableDeclaration {
                name: StatsStoreSchema::METRIC_SAMPLES_TABLE.to_string(),
                columns: vec![
                    col_uuid("row_id"),
                    col_text(StatsStoreSchema::NAME_COLUMN),
                    col_float(StatsStoreSchema::VALUE_COLUMN),
                    col_text(StatsStoreSchema::TAGS_COLUMN),
                    col_timestamp(StatsStoreSchema::TS_COLUMN),
                    col_text(StatsStoreSchema::DROPBOX_ID_COLUMN),
                ],
                primary_key: vec!["row_id".to_string()],
                unique_constraints: vec![],
                generated_columns: vec![],
                append_only: false,
                hashable: false,
            },

            // MARK: event_samples
            //
            // One row per topology event. `estate_row_id` is the substrate
            // entity's UUID string (distinct from the synthetic PK "row_id").
            TableDeclaration {
                name: StatsStoreSchema::EVENT_SAMPLES_TABLE.to_string(),
                columns: vec![
                    col_uuid("row_id"),
                    col_text(StatsStoreSchema::KIND_COLUMN),
                    col_int(StatsStoreSchema::NOUN_TYPE_COLUMN),
                    col_text(StatsStoreSchema::ROW_ID_COLUMN),
                    col_text(StatsStoreSchema::ESTATE_COLUMN),
                    col_timestamp(StatsStoreSchema::TS_COLUMN),
                    col_text(StatsStoreSchema::DROPBOX_ID_COLUMN),
                ],
                primary_key: vec!["row_id".to_string()],
                unique_constraints: vec![],
                generated_columns: vec![],
                append_only: false,
                hashable: false,
            },

            // MARK: control
            //
            // Key-value pairs. key is the primary key (upsert semantics).
            TableDeclaration {
                name: StatsStoreSchema::CONTROL_TABLE.to_string(),
                columns: vec![
                    col_text(StatsStoreSchema::KEY_COLUMN),
                    col_text(StatsStoreSchema::CONTROL_VALUE_COLUMN),
                ],
                primary_key: vec![StatsStoreSchema::KEY_COLUMN.to_string()],
                unique_constraints: vec![],
                generated_columns: vec![],
                append_only: false,
                hashable: false,
            },

            // MARK: topology_snapshots
            //
            // One row per estate. The autonomic governor upserts here after each
            // topology-recompute duty cycle. `estate` is the PRIMARY KEY so each
            // write overwrites the previous row — no history accumulation.
            // `generated_at` is TEXT (ISO-8601 UTC) per the schema timestamp invariant.
            // `payload` is TEXT storing JSON-encoded ARIAGraphPayload bytes served verbatim.
            TableDeclaration {
                name: StatsStoreSchema::TOPOLOGY_SNAPSHOTS_TABLE.to_string(),
                columns: vec![
                    // Estate identifier — one row per estate, primary key.
                    col_text(StatsStoreSchema::ESTATE_COLUMN),
                    // ISO-8601 TEXT timestamp when the governor produced this snapshot.
                    col_timestamp(StatsStoreSchema::GENERATED_AT_COLUMN),
                    // JSON payload bytes (TEXT). Served verbatim; no decode on read path.
                    col_text(StatsStoreSchema::PAYLOAD_COLUMN),
                    // Stable topology-inputs fingerprint. Nullable: rows that predate the
                    // column, and snapshots written without a fingerprint, read back as None.
                    col_text_nullable(StatsStoreSchema::TOPOLOGY_FINGERPRINT_COLUMN),
                ],
                primary_key: vec![StatsStoreSchema::ESTATE_COLUMN.to_string()],
                unique_constraints: vec![],
                generated_columns: vec![],
                append_only: false,
                hashable: false,
            },
        ],
        indices: vec![
            // Index on metric_samples.ts for fast retention deletes.
            IndexDeclaration::new(
                "idx_metric_samples_ts".to_string(),
                StatsStoreSchema::METRIC_SAMPLES_TABLE.to_string(),
                vec![StatsStoreSchema::TS_COLUMN.to_string()],
            ),
            // Index on event_samples.ts for fast retention deletes.
            IndexDeclaration::new(
                "idx_event_samples_ts".to_string(),
                StatsStoreSchema::EVENT_SAMPLES_TABLE.to_string(),
                vec![StatsStoreSchema::TS_COLUMN.to_string()],
            ),
            // Composite index on metric_samples.(dropbox_id, name, ts), declared for
            // the `WHERE dropbox_id=? AND name=? ORDER BY ts DESC LIMIT 1` probes of
            // `query_latest_metrics_by_names_and_dropboxes`. Its leading column also
            // matches dropbox_id-only predicates (for example
            // `query_metric_aggregates_by_dropbox`). It does not lead with name, so
            // name-only predicates have idx_metric_samples_name_ts instead.
            IndexDeclaration::new(
                "idx_metric_samples_dropbox_name_ts".to_string(),
                StatsStoreSchema::METRIC_SAMPLES_TABLE.to_string(),
                vec![
                    StatsStoreSchema::DROPBOX_ID_COLUMN.to_string(),
                    StatsStoreSchema::NAME_COLUMN.to_string(),
                    StatsStoreSchema::TS_COLUMN.to_string(),
                ],
            ),
            // Index on metric_samples.(name, ts) for name-only predicates, such as
            // `WHERE name IN (...)` with no dropbox_id; the composite above leads with
            // dropbox_id. The name-only EXPLAIN test checks for this index
            // in the plan (conformance.rs `name_only_metric_query_uses_name_index`).
            IndexDeclaration::new(
                "idx_metric_samples_name_ts".to_string(),
                StatsStoreSchema::METRIC_SAMPLES_TABLE.to_string(),
                vec![
                    StatsStoreSchema::NAME_COLUMN.to_string(),
                    StatsStoreSchema::TS_COLUMN.to_string(),
                ],
            ),
        ],
        migrations: vec![
            // v1 → v2: add topology_snapshots table.
            // Additive migration — no existing rows are touched. The new table
            // starts empty; the governor populates it on its first duty cycle.
            Migration {
                from_version: 1,
                to_version: 2,
                operations: vec![
                    SchemaOperation::CreateTable(TableDeclaration {
                        name: StatsStoreSchema::TOPOLOGY_SNAPSHOTS_TABLE.to_string(),
                        columns: vec![
                            col_text(StatsStoreSchema::ESTATE_COLUMN),
                            col_timestamp(StatsStoreSchema::GENERATED_AT_COLUMN),
                            col_text(StatsStoreSchema::PAYLOAD_COLUMN),
                        ],
                        primary_key: vec![StatsStoreSchema::ESTATE_COLUMN.to_string()],
                        unique_constraints: vec![],
                        generated_columns: vec![],
                        append_only: false,
                        hashable: false,
                    }),
                ],
            },
            // v2 → v3: add the nullable topology_fingerprint column.
            // Additive migration — existing snapshot rows keep their payload and
            // read back the fingerprint as None (governor recomputes once, then
            // backfills the fingerprint on its next topology duty cycle).
            //
            // NOTE: a fresh SQLite store is created at the latest layout before the
            // declared steps replay; AddColumn skips a column that is already present.
            Migration {
                from_version: 2,
                to_version: 3,
                operations: vec![
                    SchemaOperation::AddColumn {
                        table: StatsStoreSchema::TOPOLOGY_SNAPSHOTS_TABLE.to_string(),
                        column: col_text_nullable(StatsStoreSchema::TOPOLOGY_FINGERPRINT_COLUMN),
                    },
                ],
            },
            // v3 → v4: add dropbox_id index on metric_samples.
            // Additive migration — no existing rows are touched. The index is
            // declared for the per-dropbox COUNT(*) predicate on dropbox_id.
            Migration {
                from_version: 3,
                to_version: 4,
                operations: vec![
                    SchemaOperation::AddIndex(IndexDeclaration::new(
                        "idx_metric_samples_dropbox_id".to_string(),
                        StatsStoreSchema::METRIC_SAMPLES_TABLE.to_string(),
                        vec![StatsStoreSchema::DROPBOX_ID_COLUMN.to_string()],
                    )),
                ],
            },
            // v4 → v5: replace single-column dropbox_id index with composite index.
            // Drop idx_metric_samples_dropbox_id and add composite
            // idx_metric_samples_dropbox_name_ts (dropbox_id, name, ts).
            // The composite leads with dropbox_id, so it matches the dropbox_id-only
            // predicates the dropped index was declared for, and its (dropbox_id, name, ts)
            // order matches the per-(dropbox, name) ORDER BY ts DESC LIMIT 1 probes
            // of query_latest_metrics_by_names_and_dropboxes.
            Migration {
                from_version: 4,
                to_version: 5,
                operations: vec![
                    SchemaOperation::DropIndex {
                        name: "idx_metric_samples_dropbox_id".to_string(),
                    },
                    SchemaOperation::AddIndex(IndexDeclaration::new(
                        "idx_metric_samples_dropbox_name_ts".to_string(),
                        StatsStoreSchema::METRIC_SAMPLES_TABLE.to_string(),
                        vec![
                            StatsStoreSchema::DROPBOX_ID_COLUMN.to_string(),
                            StatsStoreSchema::NAME_COLUMN.to_string(),
                            StatsStoreSchema::TS_COLUMN.to_string(),
                        ],
                    )),
                ],
            },
            // v5 → v6: add idx_metric_samples_name_ts on metric_samples.(name, ts).
            // Additive migration. No existing row is rewritten; the index is populated
            // from the rows already present. The composite
            // idx_metric_samples_dropbox_name_ts leads with dropbox_id, so name-only
            // query_metrics_by_names (dropbox_id None) has this (name, ts) index; an
            // EXPLAIN test checks its plan (conformance.rs `name_only_metric_query_uses_name_index`).
            Migration {
                from_version: 5,
                to_version: 6,
                operations: vec![SchemaOperation::AddIndex(IndexDeclaration::new(
                    "idx_metric_samples_name_ts".to_string(),
                    StatsStoreSchema::METRIC_SAMPLES_TABLE.to_string(),
                    vec![
                        StatsStoreSchema::NAME_COLUMN.to_string(),
                        StatsStoreSchema::TS_COLUMN.to_string(),
                    ],
                ))],
            },
        ],
    }
}

/// Every schema declaration this crate ships has a migration ladder that ends
/// exactly at its declared version (PERSISTENCEKIT_SPEC I-7,
/// `SchemaDeclaration::ladder_ends_at_declared_version`). A ladder that stopped
/// below would let the runner stamp the declared version past operations that
/// never ran. A new declaration joins this list.
#[cfg(test)]
mod ladder_end_tests {

    #[test]
    fn every_ladder_ends_at_its_declared_version() {
        let declarations: Vec<(&str, persistence_kit::SchemaDeclaration)> = vec![
            ("StatsStore", super::make_schema()),
        ];
        for (name, declaration) in declarations {
            let end = declaration.migrations.iter().map(|m| m.to_version).max();
            assert!(
                declaration.ladder_ends_at_declared_version(),
                "{name}: declared {}, ladder ends at {end:?}",
                declaration.version
            );
        }
    }
}
