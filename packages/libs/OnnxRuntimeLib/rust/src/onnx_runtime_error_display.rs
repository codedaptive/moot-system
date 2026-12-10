use crate::OnnxRuntimeError;

impl std::fmt::Display for OnnxRuntimeError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::NoLibraryPath => write!(f, "no ONNX Runtime library: set ort_library or ORT_DYLIB_PATH"),
            Self::LibraryNotFound(path) => write!(f, "ONNX Runtime library not found at {}", path.display()),
            Self::LibraryPathNotUtf8(path) => {
                write!(f, "ONNX Runtime library path is not valid UTF-8 at {}", path.display())
            }
            Self::AlreadyLoadedFrom { loaded, requested } => write!(
                f,
                "ONNX Runtime is loaded from {}; {} was requested",
                loaded.display(),
                requested.display()
            ),
            Self::LoadFailed(path) => write!(f, "ONNX Runtime refused the library at {}", path.display()),
        }
    }
}

#[cfg(test)]
#[path = "onnx_runtime_error_display_tests.rs"]
mod tests;
