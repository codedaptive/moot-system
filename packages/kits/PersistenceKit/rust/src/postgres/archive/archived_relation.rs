//! `ArchivedRelation`: one relation the archive moved.

/// One relation the archive moved: where it was, and the name it has now.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct ArchivedRelation {
    /// The estate-ID schema the relation was in before the move.
    pub source_schema: String,
    /// The relation's name before the move.
    pub source_name: String,
    /// The name the relation has inside `moot_archive`.
    pub archived_name: String,
}
