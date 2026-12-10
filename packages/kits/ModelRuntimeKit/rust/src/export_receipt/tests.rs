use std::path::{Path, PathBuf};
use super::*;

fn invalid(reason: &str) -> ModelPackageReceiptError {
    ModelPackageReceiptError::Invalid(format!("model package receipt {reason}"))
}

/// Swift twin: `ModelPackageReceiptTests` "a member or judge receipt reads its measured peak".
#[test]
fn a_member_or_judge_receipt_reads_its_measured_peak() {
    assert_eq!(ModelPackageReceipt::from_slice(br#"{"schema_version":1,"measured_peak_bytes":517996544,"runs":3,"method":"m"}"#).unwrap(),
        ModelPackageReceipt { measured_peak_bytes: 517_996_544 });
    for (bytes, reason) in [(&br#"{"schema_version":2,"measured_peak_bytes":1}"#[..], "schema is unsupported"),
                            (br#"{"schema_version":1}"#, "holds an empty or nonpositive value"),
                            (br#"{"schema_version":1,"measured_peak_bytes":0}"#, "holds an empty or nonpositive value"),
                            (br#"{"schema_version":1,"measured_peak_bytes":1.0}"#, "holds an empty or nonpositive value"),
                            (br#"{"schema_version":1,"measured_peak_bytes":-1}"#, "holds an empty or nonpositive value"),
                            (br#"{"schema_version":1,"measured_peak_bytes":9223372036854775808}"#, "holds an empty or nonpositive value"),
                            (br#"{"schema_version":1,"measured_peak_bytes":18446744073709551616}"#, "holds an empty or nonpositive value"),
                            (br#"[1]"#, "does not parse")] {
        assert_eq!(ModelPackageReceipt::from_slice(bytes), Err(invalid(reason)));
    }
    // A repeated key keeps its first value, as Swift's JSONSerialization does.
    assert_eq!(ModelPackageReceipt::from_slice(br#"{"schema_version":1,"measured_peak_bytes":7,"measured_peak_bytes":9}"#).unwrap(),
        ModelPackageReceipt { measured_peak_bytes: 7 });
}

/// The strict spelling every export receipt is read with: a trailing comma, a
/// byte order mark, UTF-16 or text that is not JSON does not parse.
#[test]
fn a_receipt_out_of_strict_spelling_does_not_parse() {
    for bad in [
        &br#"{"schema_version":1,"measured_peak_bytes":1,}"#[..],
        b"\xEF\xBB\xBF{\"schema_version\":1,\"measured_peak_bytes\":1}",
        b"{\0\"\0s\0\"\0:\x001\0}\0",
        br#"not json"#,
    ] {
        assert_eq!(ModelPackageReceipt::from_slice(bad), Err(invalid("does not parse")), "{}", String::from_utf8_lossy(bad));
    }
}

/// Swift twin: `ModelPackageReceiptTests` "a model asset's receipt sits beside it, named for it".
#[test]
fn a_model_assets_receipt_sits_beside_it_named_for_it() {
    assert_eq!(ModelPackageReceipt::path_beside(Path::new("/m/llmlingua2-mbert/mbert-w8.aimodel")),
        Some(PathBuf::from("/m/llmlingua2-mbert/mbert-w8.aimodel.export-receipt.json")));
    assert_eq!(ModelPackageReceipt::path_beside(Path::new("/m/gliclass-hf/model.safetensors")),
        Some(PathBuf::from("/m/gliclass-hf/model.safetensors.export-receipt.json")));
    // No file name, a relative path, or a `.` / `..` component: no location.
    assert_eq!(ModelPackageReceipt::path_beside(Path::new("/")), None);
    for path in ["/m/x/..", "/m/../x", "/m/./x", "m/x"] {
        assert_eq!(ModelPackageReceipt::path_beside(Path::new(path)), None, "{path}");
    }
}

#[cfg(unix)]
#[test]
fn a_symlinked_or_oversized_receipt_is_refused_unread() {
    let dir = std::env::temp_dir().join(format!("model-receipt-bounds-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&dir).unwrap();
    let target = dir.join("target.json");
    std::fs::write(&target, br#"{"schema_version":1,"measured_peak_bytes":7}"#).unwrap();
    std::os::unix::fs::symlink(&target, dir.join(FILE_NAME)).unwrap();
    assert_eq!(ModelPackageReceipt::in_directory(&dir), Err(ModelPackageReceiptError::Invalid(
        "export receipt is not a regular file within the size bound".into())));
    std::fs::remove_file(dir.join(FILE_NAME)).unwrap();
    std::fs::write(dir.join(FILE_NAME), vec![b' '; (MAXIMUM_BYTES + 1) as usize]).unwrap();
    assert!(matches!(ModelPackageReceipt::in_directory(&dir), Err(ModelPackageReceiptError::Invalid(_))));
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn the_receipt_is_read_in_its_directory_and_its_absence_is_unavailable() {
    let dir = std::env::temp_dir().join(format!("model-receipt-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&dir).unwrap();
    assert_eq!(ModelPackageReceipt::path_in(&dir), dir.join("export-receipt.json"));
    let missing = ModelPackageReceipt::in_directory(&dir).unwrap_err();
    assert_eq!(missing, ModelPackageReceiptError::Unavailable("export receipt is missing beside the model".into()));
    // The Display is the message alone, as Swift's description.
    assert_eq!(missing.to_string(), "export receipt is missing beside the model");
    std::fs::write(dir.join(FILE_NAME), br#"{"schema_version":1,"measured_peak_bytes":7}"#).unwrap();
    assert_eq!(ModelPackageReceipt::in_directory(&dir).unwrap().measured_peak_bytes, 7);
    std::fs::remove_dir_all(&dir).unwrap();
}
