// EstateConfiguration+ReplacingEncryption.swift
//
// An `EstateConfiguration` with its encryption replaced.

import Foundation

extension EstateConfiguration {
    /// This configuration with its encryption replaced, every other field
    /// kept. The SQLite backend uses it when a configured full-database key
    /// meets a plaintext file (ruling R-32).
    public func replacingEncryption(_ encryption: EstateEncryptionConfig) -> EstateConfiguration {
        EstateConfiguration(
            estateID: estateID,
            backend: backend,
            encryptionConfig: encryption,
            cacheConfig: cacheConfig,
            novelTokenTagger: novelTokenTagger,
            residencyHint: residencyHint,
            sqliteCacheSize: sqliteCacheSize,
            sqliteTempStore: sqliteTempStore
        )
    }
}
