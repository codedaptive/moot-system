//! `Relation`: one relation the move works on, read from the catalog.

/// One relation the move works on, read from the catalog before any change.
pub(super) struct Relation {
    /// The estate-ID schema the relation is in. With `name`, this addresses
    /// the relation through the rename pass: a rename changes only the renamed
    /// relation's own name, so the pair read from the catalog stays valid for
    /// every other relation until that relation's own turn.
    pub(super) schema: String,
    /// The relation's name before the rename.
    pub(super) name: String,
    /// `pg_class.relkind` as text: r, p, v, m, S, f, i or I.
    pub(super) kind: String,
    /// A sequence owned by a column (`deptype` auto or identity). It moves
    /// with its table, so the move does not touch it on its own.
    pub(super) owned: bool,
    /// Set by the naming pass, which renames the relation to this name in its
    /// source schema. Empty until that pass has reached the relation.
    pub(super) archived_name: String,
}
