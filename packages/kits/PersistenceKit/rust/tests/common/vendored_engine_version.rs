const SQLITE3_H_PATH: &str = "packages/libs/SQLCipher/Sources/SQLCipher/include/sqlite3.h";
const SQLITE3_C_PATH: &str = "packages/libs/SQLCipher/Sources/SQLCipher/sqlite3.c";

const SQLITE3_H: &str = include_str!("../../../../../libs/SQLCipher/Sources/SQLCipher/include/sqlite3.h");
const SQLITE3_C: &str = include_str!("../../../../../libs/SQLCipher/Sources/SQLCipher/sqlite3.c");

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VendoredEngineVersion {
    pub sqlite_version: String,
    pub sqlite_version_number: i32,
    pub cipher_version: String,
}

pub fn vendored_engine_version() -> VendoredEngineVersion {
    let sqlite_version = define_value(SQLITE3_H, SQLITE3_H_PATH, "SQLITE_VERSION");
    let sqlite_version_number = define_value(SQLITE3_H, SQLITE3_H_PATH, "SQLITE_VERSION_NUMBER");
    let cipher_number = define_value(SQLITE3_C, SQLITE3_C_PATH, "CIPHER_VERSION_NUMBER");
    let cipher_build = define_value(SQLITE3_C, SQLITE3_C_PATH, "CIPHER_VERSION_BUILD");
    VendoredEngineVersion {
        sqlite_version: sqlite_version.trim_matches('"').to_string(),
        sqlite_version_number: sqlite_version_number.parse().unwrap_or_else(|e| {
            panic!("SQLITE_VERSION_NUMBER `{sqlite_version_number}` in {SQLITE3_H_PATH} is not an i32: {e}")
        }),
        cipher_version: format!("{cipher_number} {cipher_build}"),
    }
}

fn define_value<'a>(source: &'a str, path: &str, name: &str) -> &'a str {
    source
        .lines()
        .filter(|line| line.starts_with("#define"))
        .find_map(|line| {
            let mut tokens = line.split_whitespace().skip(1);
            match (tokens.next(), tokens.next()) {
                (Some(token), Some(value)) if token == name => Some(value),
                _ => None,
            }
        })
        .unwrap_or_else(|| panic!("#define {name} not found in {path}"))
}
