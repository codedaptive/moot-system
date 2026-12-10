//! What an audit chronology repair changed.

/// Changes applied by an explicit audit chronology repair.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AuditChronologyRepairReport {
    /// HLC tuples recovered from packed HLC, including every row when a split column was missing.
    pub rows_repaired: i64,
    /// Actually rebuilt index names, in lexical order.
    pub rebuilt_indexes: Vec<String>,
}
