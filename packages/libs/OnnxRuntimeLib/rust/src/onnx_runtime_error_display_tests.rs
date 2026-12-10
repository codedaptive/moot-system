use std::path::PathBuf;

use crate::OnnxRuntimeError;

// The non-UTF-8 refusal names the path in its display text.
#[test]
fn not_utf8_text_names_the_path() {
    assert_eq!(
        OnnxRuntimeError::LibraryPathNotUtf8(PathBuf::from("/a/libonnxruntime.so")).to_string(),
        "ONNX Runtime library path is not valid UTF-8 at /a/libonnxruntime.so"
    );
}

#[test]
fn errors_name_the_path() {
    let text = OnnxRuntimeError::AlreadyLoadedFrom {
        loaded: PathBuf::from("/a/libonnxruntime.so"),
        requested: PathBuf::from("/b/libonnxruntime.so"),
    }
    .to_string();
    assert_eq!(text, "ONNX Runtime is loaded from /a/libonnxruntime.so; /b/libonnxruntime.so was requested");
    assert_eq!(OnnxRuntimeError::NoLibraryPath.to_string(), "no ONNX Runtime library: set ort_library or ORT_DYLIB_PATH");
}

#[test]
fn not_found_and_refused_texts_name_the_path() {
    assert_eq!(
        OnnxRuntimeError::LibraryNotFound(PathBuf::from("/a/libonnxruntime.so")).to_string(),
        "ONNX Runtime library not found at /a/libonnxruntime.so"
    );
    assert_eq!(
        OnnxRuntimeError::LoadFailed(PathBuf::from("/a/libonnxruntime.so")).to_string(),
        "ONNX Runtime refused the library at /a/libonnxruntime.so"
    );
}
