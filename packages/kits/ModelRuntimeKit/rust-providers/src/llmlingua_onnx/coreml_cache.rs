use super::*;

/// Where Core ML keeps compiled graphs for this user (the encoders' cache too).
pub(super) fn coreml_cache() -> PathBuf {
    std::env::var_os("HOME").map(PathBuf::from).unwrap_or_else(std::env::temp_dir)
        .join("Library/Caches/mootx01/onnx-coreml")
}
