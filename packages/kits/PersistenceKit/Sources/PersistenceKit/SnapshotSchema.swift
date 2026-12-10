// SnapshotSchema.swift
//
// The schema declarations of the snapshot registry and attestation tables.

import Foundation

/// Schema declarations for snapshot registry and attestations tables.
/// Kits include these in their SchemaDeclaration.tables array.
public enum SnapshotSchema {
    /// `snapshot_registry` table: (snapshot_id TEXT PK, hlc HLC NOT NULL,
    /// label TEXT NULLABLE, created_at TIMESTAMP NOT NULL).
    public static let registryTable = TableDeclaration(
        name: SnapshotTables.registry,
        columns: [
            .text("snapshot_id"),
            .hlc("hlc"),
            .text("label", nullable: true),
            .timestamp("created_at"),
        ],
        primaryKey: ["snapshot_id"]
    )

    /// `snapshot_attestations` table: (snapshot_id TEXT NOT NULL FK,
    /// subject_kind TEXT NOT NULL, subject_id TEXT NOT NULL,
    /// merkle_root TEXT NOT NULL, key_version INT NULLABLE,
    /// PK(snapshot_id, subject_kind, subject_id)).
    public static let attestationsTable = TableDeclaration(
        name: SnapshotTables.attestations,
        columns: [
            .text("snapshot_id"),
            .text("subject_kind"),
            .text("subject_id"),
            .text("merkle_root"),
            .int("key_version", nullable: true),
        ],
        primaryKey: ["snapshot_id", "subject_kind", "subject_id"]
    )
}
