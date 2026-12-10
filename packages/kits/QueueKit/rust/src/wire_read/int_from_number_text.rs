// int_from_number_text: the integer a JSON number's text stands for, by `read_int`'s rule.

/// 2^53: below it every integer is exact in a Double, so a number written
/// with a fraction or exponent reads the same value however it is parsed.
const EXACT_DOUBLE: u64 = 1 << 53;

/// The integer a JSON number's text stands for, by `read_int`'s rule, or why
/// it is refused. `text` has passed serde_json's number grammar when it is a
/// number at all; anything that is not (a string, true) is refused here.
pub(super) fn int_from_number_text(text: &str) -> Result<i128, &'static str> {
    let (negative, rest) = match text.strip_prefix('-') {
        Some(r) => (true, r),
        None => (false, text),
    };
    let int_end = rest.find(|c: char| !c.is_ascii_digit()).unwrap_or(rest.len());
    let (int_digits, mut tail) = rest.split_at(int_end);
    if int_digits.is_empty() {
        return Err("is not an integer");
    }
    let mut frac_digits = "";
    if let Some(t) = tail.strip_prefix('.') {
        let end = t.find(|c: char| !c.is_ascii_digit()).unwrap_or(t.len());
        frac_digits = &t[..end];
        tail = &t[end..];
    }
    // The exponent saturates far beyond any digit count a file can hold, so
    // `1e99999999999999999999` is decided without overflow.
    let mut exponent: i64 = 0;
    let has_exponent = tail.starts_with(['e', 'E']);
    if has_exponent {
        let t = &tail[1..];
        let (sign, digits) = match t.as_bytes().first() {
            Some(b'-') => (-1i64, &t[1..]),
            Some(b'+') => (1, &t[1..]),
            _ => (1, t),
        };
        if digits.is_empty() || !digits.bytes().all(|b| b.is_ascii_digit()) {
            return Err("is not an integer");
        }
        for b in digits.bytes() {
            exponent = (exponent * 10 + (b - b'0') as i64).min(1 << 40);
        }
        exponent *= sign;
    } else if !tail.is_empty() {
        return Err("is not an integer");
    }
    if !has_exponent && !text.contains('.') {
        // Written as an integer: exact. More than 20 digits is beyond i64 and
        // u32 alike, so it is out of range without being built.
        if int_digits.len() > 20 {
            return Ok(if negative { i128::MIN } else { i128::MAX });
        }
        let magnitude: i128 = int_digits.parse().map_err(|_| "is not an integer")?;
        return Ok(if negative { -magnitude } else { magnitude });
    }

    // Written with a fraction or exponent: value = digits x 10^scale.
    let all: String = format!("{int_digits}{frac_digits}");
    let digits = all.trim_start_matches('0');
    if digits.is_empty() {
        return Ok(0);
    }
    let trimmed = digits.trim_end_matches('0');
    let scale = exponent - frac_digits.len() as i64 + (digits.len() - trimmed.len()) as i64;
    if scale < 0 {
        return Err("is not an integer");
    }
    // trimmed x 10^scale has trimmed.len() + scale digits; 17 or more is at
    // least 10^16, above 2^53.
    if trimmed.len() as i64 + scale > 16 {
        return Err("written with a fraction or exponent at or above 2^53");
    }
    let mut magnitude: u64 = trimmed.parse().map_err(|_| "is not an integer")?;
    for _ in 0..scale {
        magnitude *= 10;
    }
    if magnitude >= EXACT_DOUBLE {
        return Err("written with a fraction or exponent at or above 2^53");
    }
    Ok(if negative { -(magnitude as i128) } else { magnitude as i128 })
}
