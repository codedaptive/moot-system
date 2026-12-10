// CKSideSchema+Ensure.swift
//
// The public side-schema entry points: ensure(storage:) and the explicit
// sync_hlc_wire upgrade repair.

import Foundation
import PersistenceKit

extension CKSideSchema {

    // MARK: - Public ensure

    /// Ensure all ConvergenceKit side tables exist on `storage`. Idempotent;
    /// safe to call on every enable(). Uses migrate(to:), which is additive
    /// (IF NOT EXISTS on all backends) and never replaces the application schema.
    ///
    /// The declaration covers every side table, including `_ck_change_token`,
    /// `_ck_sync_meta_cols` and `_ck_device_identity`. DeviceIdentityStore's
    /// ensureSchema(storage:) delegates here. This performs schema setup only:
    /// existing NULL `sync_hlc_wire` cells remain unchanged. Packed-only rows
    /// require the separate explicit upgrade repair before runtime sync reads.
    public static func ensure(storage: any Storage) async throws {
        try await storage.migrate(to: declaration)
    }

    // MARK: - sync_hlc_wire backfill

    /// Explicit upgrade-only repair of `sync_hlc_wire` from the legacy `sync_hlc`
    /// packed column for pre-v10 data, including the shipped v1.0.33 schema.
    ///
    /// The caller must first ensure the side schema and keep runtime sync
    /// quiescent until repair completes, before runtime sync reads. Neither
    /// `ensure(storage:)` nor engine enable invokes this repair automatically.
    ///
    /// Idempotent: only rows where `sync_hlc_wire IS NULL` are queried. Rows with
    /// text composite keys and an integer `sync_hlc` receive reconstructed wire
    /// bytes; existing wire values and other columns remain unchanged. A fresh
    /// current schema or a completed repair produces a no-op empty query.
    /// Storage errors propagate to the upgrade caller.
    ///
    /// Uses `LegacyPackedHLCMigration.reconstruct(fromLegacyPacked:)` — see
    /// that file for the recoverability proof. Reconstruction is exact (not
    /// an approximation) for every row this system has ever legitimately
    /// written; there is no partial/best-effort case to handle here.
    public static func backfillSyncHLCWireIfNeeded(storage: any Storage) async throws {
        let rows = try await storage.rowStore.query(
            table: syncMetaTable,
            where: .isNull(Column(table: syncMetaTable, name: "sync_hlc_wire"))
        )
        guard !rows.isEmpty else { return }
        for row in rows {
            guard
                case .text(let tableName) = row["table_name"],
                case .text(let primaryKey) = row["primary_key"],
                case .int(let legacyPacked) = row["sync_hlc"]
            else { continue }
            let reconstructed = LegacyPackedHLCMigration.reconstruct(fromLegacyPacked: legacyPacked)
            _ = try await storage.rowStore.upsertSync(
                table: syncMetaTable,
                values: [
                    "table_name":    .text(tableName),
                    "primary_key":   .text(primaryKey),
                    "sync_hlc_wire": .blob(Data(reconstructed.wireBytes)),
                ],
                conflictColumns: ["table_name", "primary_key"]
            )
        }
    }
}
