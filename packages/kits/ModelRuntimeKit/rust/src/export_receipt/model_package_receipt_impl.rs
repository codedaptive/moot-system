use std::path::{Path, PathBuf};
use crate::parse_first_wins_json;
use super::{read_bytes, ModelPackageReceipt, ModelPackageReceiptError, FILE_NAME, SCHEMA_VERSION};

impl ModelPackageReceipt {
    /// The receipt location for a package or member directory.
    pub fn path_in(directory: &Path) -> PathBuf {
        directory.join(FILE_NAME)
    }

    /// The receipt location for a backend configured by its model asset's own
    /// path (the GLiClass classifier, LLMLingua-2) or whose package directory
    /// holds both ports' assets (the standalone Arctic selector): beside the
    /// asset, named `<asset file name>.export-receipt.json`, so one directory
    /// can hold several assets each with its own receipt. None when the path
    /// is relative, has a `.` or `..` component, or has no file name (`/`):
    /// the receipt is looked up in exactly the directory the configuration
    /// names, never in one a path rewrite would reach. The receipt names no
    /// asset, so it is bound to the asset by this location only.
    pub fn path_beside(asset: &Path) -> Option<PathBuf> {
        let text = asset.to_str()?;
        if !text.starts_with('/') || text.split('/').any(|part| part == ".." || part == ".") {
            return None;
        }
        let name = asset.file_name()?.to_str()?;
        Some(asset.with_file_name(format!("{name}.{FILE_NAME}")))
    }

    /// Read and validate the receipt in `directory`.
    pub fn in_directory(directory: &Path) -> Result<Self, ModelPackageReceiptError> {
        Self::from_slice(&read_bytes(&Self::path_in(directory))?)
    }

    /// Parse and validate receipt bytes: a JSON object whose repeated key keeps
    /// its first value; `as_u64` is `None` for a float token (`1024.0`, `1e3`),
    /// a negative or a non-number.
    pub fn from_slice(bytes: &[u8]) -> Result<Self, ModelPackageReceiptError> {
        let invalid = |reason: &str| ModelPackageReceiptError::Invalid(format!("model package receipt {reason}"));
        let root = parse_first_wins_json(bytes);
        let entries = root.as_ref().and_then(|value| value.as_object()).ok_or_else(|| invalid("does not parse"))?;
        let integer = |name: &str| entries.get(name).and_then(|value| value.as_u64());
        if integer("schema_version") != Some(SCHEMA_VERSION) {
            return Err(invalid("schema is unsupported"));
        }
        match integer("measured_peak_bytes").and_then(|v| i64::try_from(v).ok()).filter(|v| *v > 0) {
            Some(measured_peak_bytes) => Ok(Self { measured_peak_bytes }),
            None => Err(invalid("holds an empty or nonpositive value")),
        }
    }
}
