// SQLiteConnection+Setup.swift
//
// The deferred setup, the no-checkpoint-on-close switch and the setup pragmas.

import Foundation
import EstateEncryption
import MootProductIdentity
import OSLog
import SubstrateTypes
import SQLCipher
import PersistenceKit
import PersistenceKitSQLiteConfig

extension SQLiteConnection {
    /// The setup an existing-file open (`init(existingFileAt:busyTimeout:)`)
    /// defers, run when the storage is activated. Refuses with `backendError`, before
    /// changing anything, when the connection is read-only at the OS level
    /// (`sqlite3_db_readonly`, e.g. a file of mode 0444 opened read-write). Then, in
    /// order: `PRAGMA query_only = 0`, `SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE` cleared,
    /// Data Protection and the 0600 lock (`protectEstateFiles(at:)`), and the setup
    /// pragmas (`applySetupPragmas()`) in the order `init` runs them. Afterwards the
    /// connection is configured exactly as one `init` opened.
    func runDeferredSetup() throws {
        guard let handle else { throw StorageError.backendError(underlying: "connection closed") }
        guard sqlite3_db_readonly(handle, "main") != 1 else {
            throw StorageError.backendError(
                underlying: "activate: \(url.lastPathComponent) is open read-only (the file or its directory is not writable); "
                    + "the deferred setup needs a writable estate")
        }
        try exec("PRAGMA query_only = 0;")
        try setNoCheckpointOnClose(false)
        Self.protectEstateFiles(at: url)
        try applySetupPragmas()
    }

    /// Set (`true`) or clear `SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE` on the open connection.
    /// Throws `backendError` when the connection is closed or SQLite refuses.
    func setNoCheckpointOnClose(_ on: Bool) throws {
        guard let handle else { throw StorageError.backendError(underlying: "connection closed") }
        let rc = persistencekit_sqlite_set_no_ckpt_on_close(handle, on ? 1 : 0)
        guard rc == SQLITE_OK else {
            throw StorageError.backendError(
                underlying: "setting no-checkpoint-on-close failed: \(String(cString: sqlite3_errstr(rc))); rc=\(rc)")
        }
    }

    /// The setup pragmas every writable open runs, in this order: WAL, NORMAL fsync,
    /// the automatic-checkpoint threshold, the WAL size limit, the busy timeout,
    /// foreign keys, the mmap window, `SQLITE_LIMIT_LENGTH`, then the configured
    /// cache size and temp store (`applyCacheAndTempStore()`). `journal_mode = WAL`
    /// is the first write to page 1 of an existing rollback-journal file (it sets
    /// header bytes 18-19 to 2).
    /// `PRAGMA busy_timeout` sets the timeout again; every open has already set it
    /// through the C API (`setBusyTimeout`), so `journal_mode = WAL` waits for a lock.
    func applySetupPragmas() throws {
        // Durability pragmas per SQLiteDurabilityTail (cookbook § 4.3.3):
        // WAL for crash-safe concurrent reads, NORMAL fsync, a passive
        // checkpoint every 1000 pages (it never shrinks the file), and
        // journal_size_limit, which truncates the WAL file when the first commit
        // after a log restart completes.
        try exec("PRAGMA journal_mode = WAL;")
        try exec("PRAGMA synchronous = NORMAL;")
        try exec("PRAGMA wal_autocheckpoint = \(Self.walAutocheckpointPages);")
        try exec("PRAGMA journal_size_limit = \(Self.journalSizeLimitBytes);")
        try exec("PRAGMA busy_timeout = \(Self.busyTimeoutMilliseconds(busyTimeout));")
        try exec("PRAGMA foreign_keys = ON;")
        // memory-map the database file so SQLite reads go through
        // the OS page cache instead of malloc'd copies. This is the single
        // change that eliminates multi-GB heap allocations for vector BLOBs
        // and BM25 term-frequency reads — the OS manages which pages are
        // resident in physical RAM based on actual access patterns. 2GB
        // mmap window covers any realistic estate size; pages beyond the
        // window fall back to normal read() I/O. Compatible with WAL mode
        // and SQLCipher (mmap applies after decryption).
        try exec("PRAGMA mmap_size = 2147483648;")

        // Raise SQLITE_LIMIT_LENGTH to the compile-time maximum. sqlite3_limit
        // clamps its new-val to SQLITE_MAX_LENGTH, so this call is only
        // meaningful because the SQLCipher target is built with
        // SQLITE_MAX_LENGTH=2147483645 (see
        // packages/libs/SQLCipher/Package.swift). With the stock 1e9 define
        // this line is a silent no-op, and a bind over 1e9 bytes fails.
        // Chunking bounds the BASIS blob;
        // this bounds everything else (matrix snapshots, migration progress
        // records) that can grow past 1 GB on a large estate.
        // sqlite3_limit returns the previous value; discarded intentionally.
        if let handle { _ = sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, 0x7ffffffd) }
        try applyCacheAndTempStore()
    }
}
