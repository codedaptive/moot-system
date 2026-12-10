//! evaluate_predicate_3v: a predicate on a row under SQLite three-valued logic.

use super::non_null::non_null;
use super::predicate_comparison_null::predicate_comparison_null;
use super::predicate_eq::predicate_eq;
use super::predicate_order::predicate_order;
use crate::predicate::{like_matches, StoragePredicate};
use crate::types::TypedValue;
use std::collections::BTreeMap;

/// `predicate` on `row` under SQLite three-valued logic: `Some(true)` TRUE,
/// `Some(false)` FALSE, `None` UNKNOWN.
///
/// - A comparison (`Eq`, `Neq`, `Lt`, `Lte`, `Gt`, `Gte`) is UNKNOWN for an
///   absent column, `Null` or scalar NaN on either side. Int and Float compare
///   by exact numeric value. Other pairs use `stored_eq` /
///   `compare_typed_values`, including their nested-array policy; a pair that
///   does not order makes an ordering predicate FALSE.
/// - `In(column, values)`: an empty list is FALSE on every row, NULL and NaN
///   included (SQLite `x IN ()`; the SQLite compilers render `1=0`, the
///   PostgreSQL compilers `FALSE`). Otherwise a NULL or scalar NaN column is
///   UNKNOWN. A matching member is TRUE, including across Int and Float;
///   failing that, a `Null` or scalar NaN member makes it UNKNOWN, and none
///   FALSE.
/// - `LikePattern` and the bitmask operators are UNKNOWN on a NULL column and
///   otherwise their two-valued result (FALSE on a value of the wrong type).
/// - `IsNull`, `IsNotNull`, `IsTrue` and `IsFalse` are never UNKNOWN.
/// - `Not` keeps UNKNOWN; `And` is FALSE if any conjunct is FALSE, else
///   UNKNOWN if any is UNKNOWN, else TRUE (an empty `And` is TRUE); `Or` is
///   TRUE if any disjunct is TRUE, else UNKNOWN if any is UNKNOWN, else FALSE
///   (an empty `Or` is FALSE).
pub(super) fn evaluate_predicate_3v(
    predicate: &StoragePredicate,
    row: &BTreeMap<String, TypedValue>,
) -> Option<bool> {
    use std::cmp::Ordering;
    match predicate {
        StoragePredicate::And(preds) => {
            let mut unknown = false;
            for p in preds {
                match evaluate_predicate_3v(p, row) {
                    Some(false) => return Some(false),
                    None => unknown = true,
                    Some(true) => {}
                }
            }
            if unknown { None } else { Some(true) }
        }
        StoragePredicate::Or(preds) => {
            let mut unknown = false;
            for p in preds {
                match evaluate_predicate_3v(p, row) {
                    Some(true) => return Some(true),
                    None => unknown = true,
                    Some(false) => {}
                }
            }
            if unknown { None } else { Some(false) }
        }
        StoragePredicate::Not(inner) => evaluate_predicate_3v(inner, row).map(|b| !b),
        StoragePredicate::IsTrue => Some(true),
        StoragePredicate::IsFalse => Some(false),
        // The literal wrapper changes only how SQL backends render the values.
        StoragePredicate::Literal(inner) => evaluate_predicate_3v(inner, row),
        StoragePredicate::Eq(col, value) => {
            compare_non_null(row, &col.name, value, predicate_eq)
        }
        StoragePredicate::Neq(col, value) => {
            compare_non_null(row, &col.name, value, |v, x| !predicate_eq(v, x))
        }
        StoragePredicate::Lt(col, value) => compare_non_null(row, &col.name, value, |v, x| {
            predicate_order(v, x) == Some(Ordering::Less)
        }),
        StoragePredicate::Lte(col, value) => compare_non_null(row, &col.name, value, |v, x| {
            matches!(predicate_order(v, x), Some(Ordering::Less | Ordering::Equal))
        }),
        StoragePredicate::Gt(col, value) => compare_non_null(row, &col.name, value, |v, x| {
            predicate_order(v, x) == Some(Ordering::Greater)
        }),
        StoragePredicate::Gte(col, value) => compare_non_null(row, &col.name, value, |v, x| {
            matches!(predicate_order(v, x), Some(Ordering::Greater | Ordering::Equal))
        }),
        StoragePredicate::IsNull(col) => Some(non_null(row, &col.name).is_none()),
        StoragePredicate::IsNotNull(col) => Some(non_null(row, &col.name).is_some()),
        StoragePredicate::In(col, values) => {
            if values.is_empty() {
                return Some(false);
            }
            let v = non_null(row, &col.name)?;
            if predicate_comparison_null(v) {
                return None;
            }
            let mut null_member = false;
            for x in values {
                if predicate_comparison_null(x) {
                    null_member = true;
                } else if predicate_eq(v, x) {
                    return Some(true);
                }
            }
            if null_member { None } else { Some(false) }
        }
        StoragePredicate::LikePattern(col, pattern, escape) => match non_null(row, &col.name)? {
            TypedValue::Text(s) => Some(like_matches(s, pattern, *escape)),
            _ => Some(false),
        },
        StoragePredicate::BitmaskAll { column, mask } => match non_null(row, &column.name)? {
            TypedValue::Bitmap(b) | TypedValue::Int(b) => Some((b & mask) == *mask),
            _ => Some(false),
        },
        StoragePredicate::BitmaskAny { column, mask } => match non_null(row, &column.name)? {
            TypedValue::Bitmap(b) | TypedValue::Int(b) => Some((b & mask) != 0),
            _ => Some(false),
        },
        StoragePredicate::BitmaskNone { column, mask } => match non_null(row, &column.name)? {
            TypedValue::Bitmap(b) | TypedValue::Int(b) => Some((b & mask) == 0),
            _ => Some(false),
        },
        StoragePredicate::BitwiseEq {
            column,
            expected,
            mask,
        } => match non_null(row, &column.name)? {
            TypedValue::Bitmap(b) | TypedValue::Int(b) => Some((b & mask) == *expected),
            _ => Some(false),
        },
    }
}

/// A comparison under SQLite three-valued logic: an absent column, `Null` or
/// scalar NaN on either side is UNKNOWN; otherwise apply `test`.
fn compare_non_null(
    row: &BTreeMap<String, TypedValue>,
    column: &str,
    operand: &TypedValue,
    test: impl Fn(&TypedValue, &TypedValue) -> bool,
) -> Option<bool> {
    let v = non_null(row, column)?;
    if predicate_comparison_null(v) || predicate_comparison_null(operand) {
        return None;
    }
    Some(test(v, operand))
}
