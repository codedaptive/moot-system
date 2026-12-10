//! The one owner of ONNX Runtime initialization (RUST_ONNX_ENCODER_SPEC
//! Part 1).
//!
//! `ort::init_from(path).commit()` returns `Ok(true)` only for the first
//! environment a process commits; later commits return `Ok(false)` and keep
//! the first library. CorpusKit (the Arctic span encoder and the MiniLM cross
//! encoder) and ModelRuntimeKit (LLMLingua-2) both run ONNX graphs and do not
//! depend on each other, so whichever loaded second would read `Ok(false)` and
//! report its model unavailable. This lib sits below both: one path per
//! process, the same path again is success, a different path is a refusal, and
//! the application names the path once.
//!
//! The path is the one passed to `initialize`, else the one named through
//! `configure_library_path`, else `ORT_DYLIB_PATH`. A relative or missing path
//! is a refusal, never a search, and so is a path that is not valid UTF-8
//! (`ort` takes the path only as a string). Once a runtime is loaded, `initialize(None)`
//! returns that runtime and reads neither the configured path nor the
//! variable. Once a load has been refused, every later request that passes the
//! path checks is refused with the first refused path. AriaMcpKit calls
//! `configure_library_path` with the estate's `ort_library` before the serve,
//! the estate host and the dream runner open an estate, and the `mootx01`
//! command dispatch makes the same call before it routes any command
//! (SPEC § 6, G-1 (a)).

mod checked_library_path;
mod configure_library_path;
mod initialize;
mod library_path_environment_key;
mod loaded_library_path;
mod onnx_runtime_error;
mod onnx_runtime_error_display;
mod onnx_runtime_error_std_error;
mod runtime_state;

pub use configure_library_path::configure_library_path;
pub use initialize::initialize;
pub use library_path_environment_key::LIBRARY_PATH_ENVIRONMENT_KEY;
pub use loaded_library_path::loaded_library_path;
pub use onnx_runtime_error::OnnxRuntimeError;
