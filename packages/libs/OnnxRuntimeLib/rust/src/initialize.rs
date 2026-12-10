use std::path::{Path, PathBuf};

use crate::checked_library_path::checked_library_path;
use crate::runtime_state::STATE;
use crate::{OnnxRuntimeError, LIBRARY_PATH_ENVIRONMENT_KEY};

/// Load ONNX Runtime from `path`, else the configured path, else
/// `ORT_DYLIB_PATH`; return the canonical path loaded. The same canonical path
/// again succeeds; after a load, a different valid path is `AlreadyLoadedFrom`.
///
/// The checks run in this order, and the first one that applies decides:
/// 1. A `None` request with a runtime loaded returns the loaded path. The
///    configured path and `ORT_DYLIB_PATH` are not read.
/// 2. The path is resolved: the argument, else the configured path, else
///    `ORT_DYLIB_PATH`. With none of them, the result is `NoLibraryPath`.
/// 3. A relative path, a non-file, or a path that fails to canonicalize is `LibraryNotFound`.
/// 4. A canonical path that does not convert to a string without loss is
///    `LibraryPathNotUtf8`; `ort` takes the path only as a string (R-249).
/// 5. A remembered refusal returns `LoadFailed` with the first refused path, and
///    `ort` is not called.
/// 6. A loaded runtime is compared by canonical path: the same path is `Ok`, any
///    other is `AlreadyLoadedFrom`.
/// 7. Otherwise `ort` loads the library. A refusal, a loader panic, or a
///    `commit()` that returns `Ok(false)` (another environment was committed
///    first, outside this lib) is `LoadFailed` for this path, and this path
///    becomes the remembered refusal.
pub fn initialize(path: Option<&Path>) -> Result<PathBuf, OnnxRuntimeError> {
    // The lock is held through `ort`'s initialization and the `loaded` or `refused`
    // record that follows it, so concurrent calls make their load decisions one at a
    // time, and each sees the record the one before it left. Calls that return before
    // `ort` is reached record nothing.
    let mut state = STATE.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    // A caller that names no library accepts the runtime already loaded. The
    // configured path and ORT_DYLIB_PATH are not read here: once a runtime is
    // loaded they cannot change which library the process runs, and reading an
    // unset variable would report NoLibraryPath for a process that has one.
    if let (None, Some(loaded)) = (path, &state.loaded) {
        return Ok(loaded.clone());
    }
    let requested = match path {
        Some(path) => path.to_path_buf(),
        None => match &state.configured {
            Some(configured) => configured.clone(),
            None => std::env::var_os(LIBRARY_PATH_ENVIRONMENT_KEY)
                .map(PathBuf::from)
                .ok_or(OnnxRuntimeError::NoLibraryPath)?,
        },
    };
    if !requested.is_absolute() || !requested.is_file() {
        return Err(OnnxRuntimeError::LibraryNotFound(requested));
    }
    let canonical = requested
        .canonicalize()
        .map_err(|_| OnnxRuntimeError::LibraryNotFound(requested.clone()))?;
    // `ort` is given exactly this checked string, never a lossy conversion.
    let library = checked_library_path(&canonical)?;
    // Once a load is refused, the process keeps reporting the first refused
    // path and does not call `ort` again (see `RuntimeState::refused`).
    if let Some(refused) = &state.refused {
        return Err(OnnxRuntimeError::LoadFailed(refused.clone()));
    }
    if let Some(loaded) = &state.loaded {
        return if *loaded == canonical {
            Ok(canonical)
        } else {
            Err(OnnxRuntimeError::AlreadyLoadedFrom { loaded: loaded.clone(), requested: canonical })
        };
    }
    // ort's loader panics on a library with missing dependencies or the wrong
    // architecture; catch the unwind so that failure is returned as a refusal.
    // This conversion requires the unwind panic strategy: under `panic = "abort"`
    // the process terminates at the panic, and nothing is returned as `LoadFailed`.
    let committed = std::panic::catch_unwind(|| ort::init_from(library).commit());
    match committed {
        Ok(Ok(true)) => {
            state.loaded = Some(canonical.clone());
            Ok(canonical)
        }
        // Every other outcome is a refusal: a caught panic, an `Err` from
        // `commit`, and `Ok(false)`, where a caller that bypassed this lib
        // committed an environment first. Each is remembered, so the next
        // request reports this path rather than trying another (see
        // `RuntimeState::refused`).
        _ => {
            state.refused.get_or_insert_with(|| canonical.clone());
            Err(OnnxRuntimeError::LoadFailed(canonical))
        }
    }
}

#[cfg(test)]
#[path = "initialize_tests.rs"]
mod tests;
