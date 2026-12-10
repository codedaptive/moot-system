//! The InMemory dataset predicate evaluator, under SQLite three-valued logic.

use std::collections::BTreeMap;
use super::predicate_compare::{dataset_compare_non_null, dataset_non_null, dataset_predicate_eq, dataset_predicate_less};
use crate::inmemory::predicate_comparison_null;
use crate::predicate::{like_matches, StoragePredicate};
use crate::types::TypedValue;

/// Whether `pred` selects `row`: its result under SQLite three-valued logic
/// (`inmemory_evaluate_predicate_3v`) is TRUE. An UNKNOWN at the top, as for
/// a NULL compared with anything, is no match, as a SQL `WHERE` treats it.
pub(super) fn inmemory_evaluate_predicate(
    pred: &StoragePredicate,
    row: &BTreeMap<String, TypedValue>,
) -> bool {
    inmemory_evaluate_predicate_3v(pred, row) == Some(true)
}

/// Evaluate a `StoragePredicate` against an in-memory dataset row under
/// SQLite three-valued logic: `Some(true)` TRUE, `Some(false)` FALSE, `None`
/// UNKNOWN. The NULL and composition rules are the row store's
/// (`inmemory::evaluate_predicate_3v`). Two things are this store's own: the
/// comparison of two non-null values, and `BitmaskNone` on a non-null value
/// that is not an Int or Bitmap, TRUE here and FALSE in the row store.
///
/// - A comparison (`Eq`, `Neq`, `Lt`, `Lte`, `Gt`, `Gte`) is UNKNOWN for an
///   absent column, `Null` or scalar NaN on either side. Int and Float compare
///   by exact numeric value, with equal values satisfying `Eq`, `Lte` and
///   `Gte`, unlike the total sort's Int-first tiebreak (I-26).
///   Other pairs use derived `PartialEq` for equality and
///   `dataset_predicate_less` for ordering; nested array elements keep their
///   derived equality, and a pair that does not order makes `Lt` / `Gt` FALSE.
/// - `In(column, values)`: an empty list is FALSE on every row, NULL and NaN
///   included (SQLite `x IN ()`; the SQLite compilers render `1=0`, the
///   PostgreSQL compilers `FALSE`). Otherwise a NULL or scalar NaN column is
///   UNKNOWN. A matching member is TRUE, including across Int and Float;
///   failing that, a `Null` or scalar NaN member makes it UNKNOWN, and none
///   FALSE.
/// - `LikePattern` (the shared matcher `predicate::like_matches`, as the row
///   store uses; `Like` is that rule with no escape) and the bitmask
///   operators are UNKNOWN on a NULL column, `BitmaskNone` included.
///   Otherwise `LikePattern` matches a Text and the bitmask operators test
///   an Int or Bitmap; on a non-null value of any other type `LikePattern`,
///   `BitmaskAll`, `BitmaskAny` and `BitwiseEq` are FALSE and `BitmaskNone`
///   is TRUE.
/// - `IsNull`, `IsNotNull`, `IsTrue` and `IsFalse` are never UNKNOWN.
/// - `Not` keeps UNKNOWN; `And` is FALSE if any conjunct is FALSE, else
///   UNKNOWN if any is UNKNOWN, else TRUE (an empty `And` is TRUE); `Or` is
///   TRUE if any disjunct is TRUE, else UNKNOWN if any is UNKNOWN, else FALSE
///   (an empty `Or` is FALSE).
fn inmemory_evaluate_predicate_3v(
    pred: &StoragePredicate,
    row: &BTreeMap<String, TypedValue>,
) -> Option<bool> {
    use StoragePredicate::*;
    match pred {
        IsTrue => Some(true),
        IsFalse => Some(false),
        // The literal wrapper changes only how SQL backends render the values.
        Literal(inner) => inmemory_evaluate_predicate_3v(inner, row),
        And(preds) => {
            let mut unknown = false;
            for p in preds {
                match inmemory_evaluate_predicate_3v(p, row) {
                    Some(false) => return Some(false),
                    None => unknown = true,
                    Some(true) => {}
                }
            }
            if unknown { None } else { Some(true) }
        }
        Or(preds) => {
            let mut unknown = false;
            for p in preds {
                match inmemory_evaluate_predicate_3v(p, row) {
                    Some(true) => return Some(true),
                    None => unknown = true,
                    Some(false) => {}
                }
            }
            if unknown { None } else { Some(false) }
        }
        Not(inner) => inmemory_evaluate_predicate_3v(inner, row).map(|b| !b),
        Eq(c, v) => dataset_compare_non_null(row, &c.name, v, dataset_predicate_eq),
        Neq(c, v) => dataset_compare_non_null(row, &c.name, v, |rv, v| !dataset_predicate_eq(rv, v)),
        Lt(c, v) => dataset_compare_non_null(row, &c.name, v, |rv, v| {
            dataset_predicate_less(rv, v) && !dataset_predicate_less(v, rv)
        }),
        Lte(c, v) => dataset_compare_non_null(row, &c.name, v, |rv, v| {
            dataset_predicate_eq(rv, v) || dataset_predicate_less(rv, v)
        }),
        Gt(c, v) => dataset_compare_non_null(row, &c.name, v, |rv, v| {
            dataset_predicate_less(v, rv) && !dataset_predicate_less(rv, v)
        }),
        Gte(c, v) => dataset_compare_non_null(row, &c.name, v, |rv, v| {
            dataset_predicate_eq(rv, v) || dataset_predicate_less(v, rv)
        }),
        IsNull(c) => Some(dataset_non_null(row, &c.name).is_none()),
        IsNotNull(c) => Some(dataset_non_null(row, &c.name).is_some()),
        In(c, values) => {
            if values.is_empty() {
                return Some(false);
            }
            let rv = dataset_non_null(row, &c.name)?;
            if predicate_comparison_null(rv) {
                return None;
            }
            let mut null_member = false;
            for x in values {
                if predicate_comparison_null(x) {
                    null_member = true;
                } else if dataset_predicate_eq(rv, x) {
                    return Some(true);
                }
            }
            if null_member { None } else { Some(false) }
        }
        LikePattern(c, pattern, escape) => match dataset_non_null(row, &c.name)? {
            TypedValue::Text(text) => Some(like_matches(text, pattern, *escape)),
            _ => Some(false),
        },
        BitmaskAll { column, mask } => match dataset_non_null(row, &column.name)? {
            TypedValue::Int(i) | TypedValue::Bitmap(i) => Some((i & mask) == *mask),
            _ => Some(false),
        },
        BitmaskAny { column, mask } => match dataset_non_null(row, &column.name)? {
            TypedValue::Int(i) | TypedValue::Bitmap(i) => Some((i & mask) != 0),
            _ => Some(false),
        },
        BitmaskNone { column, mask } => match dataset_non_null(row, &column.name)? {
            TypedValue::Int(i) | TypedValue::Bitmap(i) => Some((i & mask) == 0),
            // A non-null value of another type has no bits set here.
            _ => Some(true),
        },
        BitwiseEq { column, expected, mask } => match dataset_non_null(row, &column.name)? {
            TypedValue::Int(i) | TypedValue::Bitmap(i) => Some((i & mask) == *expected),
            _ => Some(false),
        },
    }
}
