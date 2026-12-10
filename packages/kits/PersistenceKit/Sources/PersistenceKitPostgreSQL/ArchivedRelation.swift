// ArchivedRelation.swift
//
// One relation the archive of pre-R-10 estate-ID schemas moved.

import PersistenceKit

/// One relation the archive moved: where it was, and the name it has now in
/// `PostgreSQLStorage.archiveSchemaName`.
public struct ArchivedRelation: Sendable, Hashable {
    /// The schema the relation was in before the move: a `pk_<estate id>`
    /// schema.
    public let sourceSchema: String
    /// The relation's name before the move.
    public let sourceName: String
    /// The name the relation has in the archive schema.
    public let archivedName: String

    public init(sourceSchema: String, sourceName: String, archivedName: String) {
        self.sourceSchema = sourceSchema
        self.sourceName = sourceName
        self.archivedName = archivedName
    }
}
