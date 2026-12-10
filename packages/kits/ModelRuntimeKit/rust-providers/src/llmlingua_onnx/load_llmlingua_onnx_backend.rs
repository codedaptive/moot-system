use model_runtime_kit::process_policy::{self, LLMLINGUA_LOAD_LABEL};
use model_runtime_kit::{ModelComputeUnit, ModelPackageDescriptor, ModelPlacement, ModelPlacements, ModelRuntimeBackend,
    RuntimeFailure};
use super::{EngineCheck, Form, LLMLinguaOnnxBackendFactory};

/// Loads one LLMLingua-2 ONNX package through `LLMLinguaOnnxBackendFactory`.
/// It judges the precision first: one no form serves is `UnsupportedPackage`
/// whatever the assets (MODELRUNTIMEKIT_SPEC, "Refusal order"). Only then does
/// it take the package's `ort-library` asset (`AssetMismatch` without one), the
/// process's ONNX Runtime thread count and `engine_check` when one is given;
/// its placement is logged once and recorded as `llmlingua` in
/// `ModelPlacements::shared`. A process loading LLMLingua in-process can call it
/// with its own engine check.
/// Swift twin: `LLMLinguaHostRegistration.loadBackend(_:)`.
pub fn load_llmlingua_onnx_backend(descriptor: &ModelPackageDescriptor, engine_check: Option<EngineCheck>)
    -> Result<Box<dyn ModelRuntimeBackend>, RuntimeFailure> {
    Form::parse(&descriptor.precision).ok_or(RuntimeFailure::UnsupportedPackage)?;
    let library = descriptor.assets.iter().find(|asset| asset.name == "ort-library")
        .ok_or(RuntimeFailure::AssetMismatch)?;
    let factory = LLMLinguaOnnxBackendFactory::with_runtime_library(&library.path)
        .with_intra_threads(process_policy::onnx_intra_op_threads());
    let factory = match engine_check {
        Some(check) => factory.with_engine_check(check),
        None => factory,
    };
    let (backend, placement) = factory.load_placed(descriptor)?;
    eprintln!("mootx01: fact model {placement}");
    ModelPlacements::shared().record(ModelPlacement { model: LLMLINGUA_LOAD_LABEL.into(),
        requested_unit: ModelComputeUnit::named(placement.requested_unit).unwrap_or(ModelComputeUnit::Cpu),
        unit: ModelComputeUnit::named(placement.unit).unwrap_or(ModelComputeUnit::Cpu),
        fallback_reason: placement.fallback_reason });
    Ok(backend)
}
