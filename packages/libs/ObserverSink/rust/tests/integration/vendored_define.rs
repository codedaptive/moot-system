pub(crate) fn vendored_define(file: &str, name: &str) -> String {
    let path = format!(
        "{}/../../SQLCipher/Sources/SQLCipher/{file}",
        env!("CARGO_MANIFEST_DIR")
    );
    let source = std::fs::read_to_string(&path)
        .unwrap_or_else(|err| panic!("cannot read vendored amalgamation {path}: {err}"));
    let prefix = format!("#define {name} ");
    let value = source
        .lines()
        .find_map(|line| line.strip_prefix(prefix.as_str()))
        .unwrap_or_else(|| panic!("no `#define {name}` line in {path}"))
        .trim()
        .trim_matches('"')
        .to_owned();
    assert!(!value.is_empty(), "`#define {name}` in {path} has an empty value");
    value
}
