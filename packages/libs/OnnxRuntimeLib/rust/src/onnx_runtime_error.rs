use std::path::PathBuf;

/// Why initialization was refused. Nothing falls back to another runtime
/// (the spec's rule: one encoder on, no automatic fallback).
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum OnnxRuntimeError {
    /// No path was configured and `ORT_DYLIB_PATH` is unset.
    NoLibraryPath,
    /// The path is relative, or no regular file is there.
    LibraryNotFound(PathBuf),
    /// The canonical path does not convert to a string without loss
    /// (`to_str()` is `None`). `ort` takes the path only as a string, so the
    /// path is refused rather than converted (R-249).
    LibraryPathNotUtf8(PathBuf),
    /// The runtime is already loaded from another library.
    AlreadyLoadedFrom { loaded: PathBuf, requested: PathBuf },
    /// `ort` refused the library (wrong architecture, missing dependency,
    /// an incompatible API version), or its loader panicked. Every later
    /// request that passes the path checks returns this variant with the first
    /// refused path.
    LoadFailed(PathBuf),
}
