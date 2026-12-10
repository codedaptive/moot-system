use super::*;

/// The fp16 package's ladder on macOS: Core ML (MLProgram, static shapes,
/// compiled models cached under the user's caches) with the Neural Engine,
/// then Core ML with the GPU, then the CPU provider. `error_on_failure` makes
/// a provider that refuses the graph fail the session, so the rung is refused
/// rather than run quietly on ONNX Runtime's CPU fallback under its label.
#[cfg(target_os = "macos")]
pub(super) fn fp16_rungs() -> (&'static str, Vec<&'static str>, Vec<Rung>) {
    use ort::execution_providers::coreml::{CoreMLComputeUnits, CoreMLExecutionProvider, CoreMLModelFormat};
    let cache = coreml_cache();
    let _ = std::fs::create_dir_all(&cache);
    let coreml = |units: CoreMLComputeUnits| vec![CoreMLExecutionProvider::default()
        .with_model_format(CoreMLModelFormat::MLProgram)
        .with_compute_units(units)
        .with_static_input_shapes(true)
        .with_model_cache_dir(cache.to_string_lossy())
        .build()
        .error_on_failure()];
    ("neural-engine", Vec::new(), vec![
        ("neural-engine", coreml(CoreMLComputeUnits::CPUAndNeuralEngine)),
        ("gpu", coreml(CoreMLComputeUnits::CPUAndGPU)),
        ("cpu", vec![ort::execution_providers::CPUExecutionProvider::default().build()]),
    ])
}
/// The fp16 package elsewhere: the CPU provider, the engine and GPU rungs
/// absent from this build.
#[cfg(not(target_os = "macos"))]
pub(super) fn fp16_rungs() -> (&'static str, Vec<&'static str>, Vec<Rung>) {
    ("neural-engine", vec!["neural-engine", "gpu"],
     vec![("cpu", vec![ort::execution_providers::CPUExecutionProvider::default().build()])])
}
