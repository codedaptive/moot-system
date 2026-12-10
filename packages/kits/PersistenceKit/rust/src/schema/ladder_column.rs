//! `LadderColumn`: one column a migration ladder adds.

/// One column a migration ladder adds: the check target of a schema repair.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct LadderColumn {
    pub table: String,
    pub column: String,
}

impl std::fmt::Display for LadderColumn {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}.{}", self.table, self.column)
    }
}
