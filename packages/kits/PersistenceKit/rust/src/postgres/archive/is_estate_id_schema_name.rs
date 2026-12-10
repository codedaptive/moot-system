//! `is_estate_id_schema_name`: the predicate for the `pk_<estate id>` schemas the archive moves.

/// Whether `name` is an estate-ID schema the archive moves: `pk_` followed by
/// the estate ID's hex, either its 32 simple digits or its 8-4-4-4-12
/// hyphenated form. Hex digits are accepted in either case. The `pk_` prefix
/// is lower-case only, as the earlier backend wrote it. Every other name is
/// refused, including `moot`, `moot_archive`, and any `pk_` name of another
/// length or with a non-hex character.
pub(crate) fn is_estate_id_schema_name(name: &str) -> bool {
    let Some(hex) = name.strip_prefix("pk_") else {
        return false;
    };
    let bytes = hex.as_bytes();
    match bytes.len() {
        32 => bytes.iter().all(u8::is_ascii_hexdigit),
        // Hyphens sit at the 8-4-4-4-12 group boundaries, offsets 8, 13, 18, 23.
        36 => bytes.iter().enumerate().all(|(i, &b)| {
            if matches!(i, 8 | 13 | 18 | 23) {
                b == b'-'
            } else {
                b.is_ascii_hexdigit()
            }
        }),
        _ => false,
    }
}
