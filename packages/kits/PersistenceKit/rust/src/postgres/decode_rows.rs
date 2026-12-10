//! `decode_rows` and `RowReadMode`: result rows to `StorageRow`s, strict or skipping corrupt rows.

use super::*;

/// How `decode_rows` treats a row with a value that does not decode.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum RowReadMode {
    /// The first `CorruptStoredValue` fails the whole read (`query`).
    Strict,
    /// A row with a `CorruptStoredValue` is skipped, counted and logged, and
    /// every readable row is returned (`query_skip_corrupt`).
    SkipCorrupt,
}

/// Decode result rows through `read_value`, then the at-rest decryption
/// seam. Returns the rows and the number skipped (always 0 under
/// `Strict`). Only `CorruptStoredValue` from a cell is skipped under
/// `SkipCorrupt`; a decryption failure or any other error fails the read,
/// as on SQLite: those are systemic, not one bad row. The skip log names the
/// table, column and decode failure; the text never carries the stored value
/// (`read_value` withholds it).
pub(super) fn decode_rows(
    rows: &[postgres::Row],
    schema: Option<&SchemaDeclaration>,
    table: &str,
    encryption_config: &EstateEncryptionConfig,
    mode: RowReadMode,
    strip_key_id: bool,
) -> StorageResult<(Vec<StorageRow>, usize)> {
    let mut out = Vec::with_capacity(rows.len());
    let mut skipped = 0usize;
    'rows: for row in rows {
        let mut values: BTreeMap<String, TypedValue> = BTreeMap::new();
        for (i, col) in row.columns().iter().enumerate() {
            let name = col.name().to_string();
            let kit = table_column_type(schema, table, &name);
            match read_value(row, i, kit, table, &name) {
                Ok(value) => {
                    values.insert(name, value);
                }
                Err(StorageError::CorruptStoredValue { table: t, column: c, stored_text: detail })
                    if mode == RowReadMode::SkipCorrupt =>
                {
                    eprintln!(
                        "[persistence_kit] WARNING: query_skip_corrupt: skipping a row in table \
                         '{t}' (column='{c}': {detail}). The row is skipped in corpus scans \
                         until repaired."
                    );
                    skipped += 1;
                    continue 'rows;
                }
                Err(other) => return Err(other),
            }
        }
        let mut values = decrypted_for_read(values, table, encryption_config, &AesGcmAeadProvider)?;
        // Drop the keyID a projected read added on the caller's behalf, so the
        // row carries exactly the columns that were asked for.
        if strip_key_id {
            values.remove(KEY_ID_COL);
        }
        out.push(StorageRow::new(values));
    }
    Ok((out, skipped))
}
