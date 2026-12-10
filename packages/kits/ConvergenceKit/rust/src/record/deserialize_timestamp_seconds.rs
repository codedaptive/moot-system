use serde::de::{self, Visitor};
use serde_json::value::RawValue;
use std::fmt;
use super::max_timestamp_seconds::MAX_TIMESTAMP_SECONDS;

/// Judges a validated JSON number in exponent, integer, then range order.
fn parse_timestamp_seconds(text: &str) -> Result<i64, &'static str> {
    let (negative, unsigned) = match text.strip_prefix('-') {
        Some(unsigned) => (true, unsigned),
        None => (false, text),
    };
    let (mantissa, exponent_text) = unsigned.split_once(['e', 'E']).unwrap_or((unsigned, "0"));
    let (negative_exponent, exponent_digits) = match exponent_text.as_bytes()[0] {
        b'-' => (true, &exponent_text[1..]),
        b'+' => (false, &exponent_text[1..]),
        _ => (false, exponent_text),
    };
    // Saturation preserves the >127 decision even for arbitrarily long
    // exponents, while leading zeros do not contribute to the magnitude.
    let exponent = exponent_digits.bytes().fold(0u8, |value, digit| {
        value.saturating_mul(10).saturating_add(digit - b'0')
    });
    if exponent > 127 {
        return Err("timestamp seconds exponent out of range");
    }

    let fractional_digits = mantissa.split_once('.').map_or(0, |(_, fraction)| fraction.len());
    let digits = mantissa.replace('.', "");
    let significant = digits.trim_start_matches('0');
    if significant.is_empty() {
        return Ok(0);
    }
    let normalized = significant.trim_end_matches('0');
    let trailing_zeros = significant.len() - normalized.len();
    let exponent = usize::from(exponent);
    // Compute e - frac + trailing_zeros with unsigned counts. An overflowing
    // denominator cannot be cancelled; an overflowing positive shift is integral
    // but out of range. No input-length narrowing or signed count can wrap.
    let shift = if negative_exponent {
        fractional_digits.checked_add(exponent)
            .and_then(|denominator| trailing_zeros.checked_sub(denominator))
            .ok_or("timestamp seconds must be an integer")?
    } else if fractional_digits > exponent {
        trailing_zeros.checked_sub(fractional_digits - exponent)
            .ok_or("timestamp seconds must be an integer")?
    } else {
        trailing_zeros.checked_add(exponent - fractional_digits)
            .ok_or("timestamp seconds out of range")?
    };
    // At most 16 decimal digits can fit the bound. Check before accumulating
    // or multiplying, so neither an enormous mantissa nor 10^127 can overflow.
    if normalized.len().saturating_add(shift) > 16 {
        return Err("timestamp seconds out of range");
    }
    let mut magnitude = normalized.bytes().fold(0u64, |value, digit| {
        value * 10 + u64::from(digit - b'0')
    });
    for _ in 0..shift {
        magnitude *= 10;
    }
    if magnitude > MAX_TIMESTAMP_SECONDS {
        return Err("timestamp seconds out of range");
    }
    // The checked magnitude is below i64::MAX, so narrowing and negation are exact.
    let seconds = magnitude as i64;
    Ok(if negative { -seconds } else { seconds })
}

/// Keeps non-number type errors separate from the exact-decimal numeric rule.
pub(super) fn deserialize_timestamp_seconds(raw: &RawValue) -> Result<i64, serde_json::Error> {
    struct TimestampTypeVisitor;

    impl<'de> Visitor<'de> for TimestampTypeVisitor {
        type Value = i64;

        fn expecting(&self, formatter: &mut fmt::Formatter) -> fmt::Result {
            formatter.write_str("an integer timestamp in seconds within -2^53..=2^53")
        }
    }

    // RawValue has validated JSON grammar without forming a float. Only number
    // tokens enter the decimal parser; other types keep the timestamp type error.
    let text = raw.get();
    if matches!(text.as_bytes()[0], b'-' | b'0'..=b'9') {
        parse_timestamp_seconds(text).map_err(de::Error::custom)
    } else {
        serde::Deserializer::deserialize_any(
            &mut serde_json::Deserializer::from_str(text),
            TimestampTypeVisitor,
        )
    }
}
