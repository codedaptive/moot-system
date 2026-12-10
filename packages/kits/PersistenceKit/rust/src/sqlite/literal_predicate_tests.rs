//! Unit tests: literal predicates.

use super::*;
use crate::types::Column;

/// `StoragePredicate::Literal` compiles to the literal rendering, in
/// parentheses, and binds nothing; the terms around it still bind.
#[test]
fn literal_compiles_without_bindings() {
    let held = StoragePredicate::And(vec![
        StoragePredicate::Gte(Column::new("facts", "state"), TypedValue::Int(16)),
        StoragePredicate::BitmaskAll { column: Column::new("facts", "flags"), mask: 1 << 14 },
    ]);
    let mut binds = Vec::new();
    let sql = compile_predicate(&StoragePredicate::And(vec![
        StoragePredicate::Literal(Box::new(held)),
        StoragePredicate::IsNotNull(Column::new("facts", "id")),
    ]), &mut binds).unwrap();
    assert_eq!(sql, r#"((("state" >= 16 AND ("flags" & 16384) = 16384)) AND "id" IS NOT NULL)"#);
    assert!(binds.is_empty());
    let in_list = StoragePredicate::In(Column::new("facts", "id"), vec![TypedValue::Int(1)]);
    assert!(compile_predicate(&StoragePredicate::Literal(Box::new(in_list)), &mut binds).is_err());
}
