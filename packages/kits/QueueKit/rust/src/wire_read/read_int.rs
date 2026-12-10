// read_int: an integer member of a job file, read from its source text.

use serde_json::value::RawValue;

use super::int_from_number_text;

/// An integer member in `[low, high]`, read from its source text. A number
/// written as an integer reads exactly. One written with a fraction or
/// exponent reads only when it is exactly integral and its magnitude is below
/// 2^53, where a Double holds it exactly:
/// `1.0`, `1e2` and `1.5e1` read as 1, 100 and 15. Every other number, any
/// value out of range, and any non-number is refused, never truncated. The
/// number is never built at full size: `1e1000000` is decided from its
/// digit and exponent counts.
pub(crate) fn read_int(raw: Option<&RawValue>, field: &str, low: i64, high: i64)
    -> Result<i64, serde_json::Error>
{
    use serde::de::Error;
    let raw = raw.ok_or_else(|| serde_json::Error::custom(format!("missing '{field}'")))?;
    match int_from_number_text(raw.get()) {
        Ok(v) if (low as i128..=high as i128).contains(&v) => Ok(v as i64),
        Ok(_) => Err(serde_json::Error::custom(format!("'{field}' out of range"))),
        Err(why) => Err(serde_json::Error::custom(format!("'{field}' {why}"))),
    }
}
