// swift-tools-version:6.2
//
// Package.swift — ObserverSink
//
// ObserverSink is the reusable PersistenceKit-backed telemetry sink for
// the MOOTx01 manager pipeline.
//
// What lives here:
//   StatsStore        — SQLite schema, open/migrate, retention.
//   PersistenceStatsSink — StatsSink conformance: serialises each
//                         StatSample into the correct StatsStore table
//                         and honours the global on/off flag row.
//
// Architecture:
//   - Consumers install PersistenceStatsSink in Intellectus (IntellectusLib).
//   - Each consumer writes its dropbox directly into the shared stats store.
//     PersistenceKit opens the file in WAL mode: readers run beside one writer,
//     and writers from different processes take turns under busy_timeout.
//   - The on/off signal is a flag row in the control table; the sink reads
//     it on each receive() call and short-circuits when monitoring is off.
//
// Dependency hierarchy (no inversion):
//   IntellectusLib (floor) → PersistenceKit (kit) → ObserverSink (this lib)
//
// Dependency direction:
//   IntellectusLib and PersistenceKit (with PersistenceKitSQLite) are upstream
//   of this package. Neither lists ObserverSink as a dependency.
//
// Platform floor: macOS 27.0 / iOS 27.0, matching the `platforms` declared
// below and the IntellectusLib and PersistenceKit floors.

import PackageDescription
import Foundation

let group = ProcessInfo.processInfo.environment["GROUP"]

var dependencies: [Package.Dependency] = [
    .package(name: "MootProductIdentity", path: "../MootProductIdentity"),
    // IntellectusLib: the StatsSink protocol and StatSample datum.
    // Zero-dep floor library; layering is correct (ObserverSink is downstream).
    .package(path: "../../libs/IntellectusLib"),
    // PersistenceKit: Storage protocol, SchemaDeclaration, RowStore.
    // PersistenceKitSQLite: SQLiteStorage backend.
    // Both are required because the store serialises samples into SQLite.
    .package(path: "../../kits/PersistenceKit"),
]

var targets: [Target] = [
    .target(
        name: "ObserverSink",
        dependencies: [
            .product(name: "MootProductIdentity", package: "MootProductIdentity"),
            "IntellectusLib",
            "PersistenceKit",
            .product(name: "PersistenceKitSQLite", package: "PersistenceKit"),
        ],
        path: "Sources/ObserverSink"
    ),
    .testTarget(
        name: "ObserverSinkTests",
        dependencies: [
            "ObserverSink",
            "PersistenceKit",
        ],
        path: "Tests/ObserverSinkTests"
    ),
]
// moot-test exports GROUP for group runs and unsets it for unit, so a unit run never declares or compiles this target.
if group == "integration" {
    // SQLCipher: only the integration target links it, so a unit run does not resolve it.
    dependencies.append(.package(name: "SQLCipher", path: "../SQLCipher"))
    targets.append(.testTarget(
        name: "ObserverSinkIntegrationTests",
        dependencies: [
            "ObserverSink",
            "IntellectusLib",
            "PersistenceKit",
            .product(name: "PersistenceKitSQLite", package: "PersistenceKit"),
            // SQLCipher: migration, clamp, seed-race, tag-byte and timestamp tests use
            // the C API for raw database reads and writes. Migration tests verify
            // idx_metric_samples_ts, idx_metric_samples_dropbox_name_ts and
            // idx_metric_samples_name_ts exist, and idx_metric_samples_dropbox_id is absent.
            // One SQLite engine per package: this must be the same vendored engine
            // PersistenceKitSQLite links. Using the system SQLite3 module would put
            // two separate sqlite3_* symbol sets in this package and corrupt the
            // database file.
            .product(name: "SQLCipher", package: "SQLCipher"),
        ],
        path: "Tests/Integration/ObserverSinkIntegrationTests"
    ))
}

let package = Package(
    name: "ObserverSink",
    platforms: [
        .macOS("27.0"),
        .iOS("27.0"),
    ],
    products: [
        .library(
            name: "ObserverSink",
            targets: ["ObserverSink"]
        ),
    ],
    dependencies: dependencies,
    targets: targets
)
