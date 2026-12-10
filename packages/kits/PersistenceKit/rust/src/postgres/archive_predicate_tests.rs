//! The estate-ID archive schema predicate, without a server.

use super::archive::is_estate_id_schema_name;

/// The lower-case simple form of an old estate-ID schema name.
const OLD_FORM_SIMPLE: &str = "pk_0123456789abcdef0123456789abcdef";
/// The upper-case hyphenated form of an old estate-ID schema name.
const OLD_FORM_HYPHENATED: &str = "pk_01234567-89AB-CDEF-0123-456789ABCDEF";

/// Names the predicate must accept. The mixed-case vectors cover letter case
/// within each form; the `pk_` prefix is lower-case in both.
const ACCEPTED: [&str; 2] = [
    "pk_0123456789abcdef0123456789ABCDEF",
    "pk_01234567-89ab-cdef-0123-456789ABCDEF",
];

/// Names the predicate must leave alone, each with the reason it is not an
/// estate-ID schema.
const REJECTED: [&str; 7] = [
    // No hex at all.
    "pk_foo",
    // 31 hex digits: one short of the simple form.
    "pk_0123456789abcdef0123456789abcde",
    // 33 hex digits: one over the simple form.
    "pk_0123456789abcdef0123456789abcdef0",
    // The prefix is case-sensitive.
    "PK_0123456789abcdef0123456789abcdef",
    // The estate schema itself.
    "moot",
    // The archive schema itself.
    "moot_archive",
    // 'g' is not a hex digit.
    "pk_01234567-89ab-cdef-0123-456789abcdeg",
];

/// Both old forms are accepted, every other vector is refused, and the
/// 31- and 33-digit vectors have the lengths their comments state.
#[test]
fn predicate_accepts_both_old_forms_and_refuses_every_other_name() {
    assert!(is_estate_id_schema_name(OLD_FORM_SIMPLE));
    assert!(is_estate_id_schema_name(OLD_FORM_HYPHENATED));
    for name in ACCEPTED {
        assert!(is_estate_id_schema_name(name), "{name} is an estate-ID schema");
    }
    for name in REJECTED {
        assert!(!is_estate_id_schema_name(name), "{name} is not an estate-ID schema");
    }
    assert_eq!(REJECTED[1].len() - "pk_".len(), 31, "the 31-digit vector");
    assert_eq!(REJECTED[2].len() - "pk_".len(), 33, "the 33-digit vector");
}
