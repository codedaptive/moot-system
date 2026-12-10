// StatsStore+Schema.swift
//
// StatsStore.schema: the PersistenceKit schema declaration (tables, indices, migrations).
// Over 150 lines: it is one declaration, and its migration ladder reads as one piece.

import PersistenceKit

extension StatsStore {
    /// The PersistenceKit schema declaration for the stats store.
    ///
    /// Four tables:
    /// - `metric_samples`: metric observations (name, value, tags JSON, ts, dropbox_id)
    /// - `event_samples`: topology events (kind, noun_type, row_id, estate, ts, dropbox_id)
    /// - `control`: global monitoring flag + retention metadata (key-value pairs)
    /// - `topology_snapshots`: one row per estate holding the latest governor-computed
    ///   topology payload (estate TEXT PRIMARY KEY, generated_at TEXT, payload TEXT,
    ///   topology_fingerprint TEXT NULL).
    ///   The autonomic governor writes here on its topology duty cycle; ARIA /api/graph
    ///   and moot-mgr serve bytes from this table directly (no compute on read).
    public static let schema = SchemaDeclaration(
        kitID: "ObserverSink",
        version: schemaVersion,
        tables: [
            // MARK: metric_samples
            //
            // One row per metric observation emitted via Intellectus.report(.metric(...)).
            // `tags` is stored as JSON TEXT so the schema accommodates any tag map without
            // a secondary table. The store boundary encodes/decodes [String:String] to/from
            // JSON. `ts` is TEXT (ISO-8601) per the schema invariant.
            TableDeclaration(
                name: StatsStoreSchema.metricSamplesTable,
                columns: [
                    // Synthetic UUID primary key — the store assigns it; callers never supply it.
                    .uuid("row_id"),
                    .text(StatsStoreSchema.nameColumn),
                    .float(StatsStoreSchema.valueColumn),
                    // JSON-encoded tag map. TEXT (not a native JSON column) for broadest
                    // SQLite compat; the JSON structure is simple (flat string-string map).
                    .text(StatsStoreSchema.tagsColumn),
                    // Timestamp as TEXT (ISO-8601 UTC). The epoch-seconds Double is
                    // converted at the store boundary.
                    .timestamp(StatsStoreSchema.tsColumn),
                    // Identifies which consumer produced this row.
                    .text(StatsStoreSchema.dropboxIDColumn),
                ],
                primaryKey: ["row_id"]
            ),

            // MARK: event_samples
            //
            // One row per topology event emitted via Intellectus.report(.event(...)).
            // `kind` is stored as the EventKind raw string ("capture" or "think") so
            // the manager can filter or group without needing to decode an integer ordinal.
            // `noun_type` is stored as INTEGER (Int64) matching SubstrateTypes NounType
            // ordinal semantics. `ts` is TEXT (ISO-8601) per the schema invariant.
            TableDeclaration(
                name: StatsStoreSchema.eventSamplesTable,
                columns: [
                    .uuid("row_id"),
                    .text(StatsStoreSchema.kindColumn),
                    // NounType ordinal (Int) from SubstrateTypes, passed as Int here
                    // to keep IntellectusLib zero-dependency at the emission site.
                    .int(StatsStoreSchema.nounTypeColumn),
                    .text(StatsStoreSchema.rowIDColumn),
                    .text(StatsStoreSchema.estateColumn),
                    .timestamp(StatsStoreSchema.tsColumn),
                    .text(StatsStoreSchema.dropboxIDColumn),
                ],
                primaryKey: ["row_id"]
            ),

            // MARK: control
            //
            // Key-value store for global state:
            //   "monitoring" → "1" (on) | "0" (off)
            //   "monitoring_source" → "default" | "user" | "unknown"
            //   "retention_cutoff" → ISO-8601 TEXT of the last retention pass cutoff
            //
            // "monitoring" is written through setMonitoringEnabled(_:) and read by the
            // sink. The store writes "retention_cutoff" on each retention pass (both
            // deleteMetricsBefore and deleteEventsBefore record the caller-supplied
            // cutoff) so the dashboard can display when the last roll-off occurred
            // without querying the sample tables.
            //
            TableDeclaration(
                name: StatsStoreSchema.controlTable,
                columns: [
                    .text(StatsStoreSchema.keyColumn),
                    // Always TEXT; callers parse as needed.
                    .text(StatsStoreSchema.controlValueColumn),
                ],
                primaryKey: [StatsStoreSchema.keyColumn]
            ),

            // MARK: topology_snapshots
            //
            // One row per estate. The autonomic governor upserts here after each
            // topology-recompute duty cycle. `estate` is the PRIMARY KEY so the
            // latest-wins upsert overwrites the previous row without accumulating
            // history (only the current snapshot is served).
            //
            // `generated_at` is TEXT (ISO-8601 UTC) per the schema timestamp invariant.
            // `payload` is TEXT storing the JSON-encoded ARIAGraphPayload bytes produced
            // by the governor. The HTTP server and moot-mgr serve these bytes verbatim —
            // no re-encoding on read.
            TableDeclaration(
                name: StatsStoreSchema.topologySnapshotsTable,
                columns: [
                    .text(StatsStoreSchema.estateColumn),
                    .timestamp(StatsStoreSchema.generatedAtColumn),
                    // JSON payload bytes (TEXT). Served verbatim; no decode on read path.
                    .text(StatsStoreSchema.payloadColumn),
                    // Nullable: snapshots written without a fingerprint read back as nil.
                    .text(StatsStoreSchema.topologyFingerprintColumn, nullable: true),
                ],
                primaryKey: [StatsStoreSchema.estateColumn]
            ),
        ],
        indices: [
            // Index on metric_samples.ts for retention's two ts range predicates:
            // `ts < cutoff OR ts >= retentionCeilingSecondFloor`.
            IndexDeclaration(
                name: "idx_metric_samples_ts",
                table: StatsStoreSchema.metricSamplesTable,
                columns: [StatsStoreSchema.tsColumn]
            ),
            // Index on event_samples.ts for the same retention predicates.
            IndexDeclaration(
                name: "idx_event_samples_ts",
                table: StatsStoreSchema.eventSamplesTable,
                columns: [StatsStoreSchema.tsColumn]
            ),
            // Composite index for per-(dropbox_id, name) queries ordered by ts.
            // Its leading column also supports dropbox_id-only predicates.
            IndexDeclaration(
                name: "idx_metric_samples_dropbox_name_ts",
                table: StatsStoreSchema.metricSamplesTable,
                columns: [StatsStoreSchema.dropboxIDColumn, StatsStoreSchema.nameColumn, StatsStoreSchema.tsColumn]
            ),
            // Index on metric_samples.(name, ts) for name-only predicates.
            // The v6 EXPLAIN test checks that a name-only query uses this index.
            IndexDeclaration(
                name: "idx_metric_samples_name_ts",
                table: StatsStoreSchema.metricSamplesTable,
                columns: [StatsStoreSchema.nameColumn, StatsStoreSchema.tsColumn]
            ),
        ],
        migrations: [
            // v1 → v2: add topology_snapshots table.
            // Additive migration — no existing rows are touched. The new table
            // starts empty; the governor populates it on its next duty cycle.
            Migration(
                fromVersion: 1,
                toVersion: 2,
                operations: [
                    .createTable(TableDeclaration(
                        name: StatsStoreSchema.topologySnapshotsTable,
                        columns: [
                            .text(StatsStoreSchema.estateColumn),
                            .timestamp(StatsStoreSchema.generatedAtColumn),
                            .text(StatsStoreSchema.payloadColumn),
                        ],
                        primaryKey: [StatsStoreSchema.estateColumn]
                    )),
                ]
            ),
            // v2 → v3: add the nullable topology_fingerprint column.
            // Additive migration — existing snapshot rows keep their payload and
            // read back the fingerprint as nil (governor recomputes once, then
            // backfills the fingerprint on its next topology duty cycle).
            Migration(
                fromVersion: 2,
                toVersion: 3,
                operations: [
                    .addColumn(
                        table: StatsStoreSchema.topologySnapshotsTable,
                        column: .text(StatsStoreSchema.topologyFingerprintColumn, nullable: true)
                    ),
                ]
            ),
            // v3 → v4: add dropbox_id index on metric_samples.
            // Additive migration — no existing rows are touched. The index is
            // for per-dropbox predicates, including COUNT(*) queries.
            Migration(
                fromVersion: 3,
                toVersion: 4,
                operations: [
                    .addIndex(IndexDeclaration(
                        name: "idx_metric_samples_dropbox_id",
                        table: StatsStoreSchema.metricSamplesTable,
                        columns: [StatsStoreSchema.dropboxIDColumn]
                    )),
                ]
            ),
            // v4 → v5: replace single-column dropbox_id index with composite index.
            // Drop idx_metric_samples_dropbox_id and add the composite
            // idx_metric_samples_dropbox_name_ts (dropbox_id, name, ts).
            // Keep dropbox_id first for dropbox-only predicates, with name and ts
            // following for the per-pair latest-sample queries.
            Migration(
                fromVersion: 4,
                toVersion: 5,
                operations: [
                    .dropIndex(name: "idx_metric_samples_dropbox_id"),
                    .addIndex(IndexDeclaration(
                        name: "idx_metric_samples_dropbox_name_ts",
                        table: StatsStoreSchema.metricSamplesTable,
                        columns: [StatsStoreSchema.dropboxIDColumn, StatsStoreSchema.nameColumn, StatsStoreSchema.tsColumn]
                    )),
                ]
            ),
            // v5 → v6: add idx_metric_samples_name_ts on metric_samples.(name, ts).
            // Additive migration — no row is rewritten; the index is populated from
            // the rows already present. This gives name-only queryMetricsByNames
            // predicates an index with name as the leading column. The v6 EXPLAIN
            // test checks its use for a name-only query, not the plan without it.
            Migration(
                fromVersion: 5,
                toVersion: 6,
                operations: [
                    .addIndex(IndexDeclaration(
                        name: "idx_metric_samples_name_ts",
                        table: StatsStoreSchema.metricSamplesTable,
                        columns: [StatsStoreSchema.nameColumn, StatsStoreSchema.tsColumn]
                    )),
                ]
            ),
        ]
    )
}
