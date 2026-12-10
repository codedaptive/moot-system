//! Native ONNX Runtime token classification, two package forms
//! (RUST_ONNX_ENCODER_SPEC Part 4):
//!
//! - `dynamic-int8-w8a8`: int64 ids and mask, `logits` [1, 512, 2]; W8/A8
//!   matrix multiplication, deliberately not advertised as Apple's W8/A16
//!   recipe. Installed packages keep this form.
//! - `fp16`: the Neural Engine export (`export-onnx.py --kind
//!   token-classifier`): int32 `input_ids` [1, 512], float16
//!   `attention_mask`, one `keep_logit` [1, 512] fp16 output, the keep logit
//!   minus the drop logit; keep probability = 1 / (1 + exp(-keep_logit)) in
//!   f64. On macOS it loads on
//!   the compute ladder:
//!   Core ML with the Neural Engine, then Core ML with the GPU, then the CPU
//!   provider, each rung a fresh session, the placement recorded
//!   (`LLMLinguaPlacement`) and logged once. A refused engine plan (Core ML
//!   builds it elsewhere without an error) is caught by the caller's engine
//!   check (`with_engine_check`) and moves the load to the GPU rung.
//!
//! ONNX Runtime is initialized once per process by `onnx_runtime_lib`; the
//! factory's library path (or `ORT_DYLIB_PATH`) is handed to it.
use model_runtime_kit::{now_millis, ClassificationRequest, ModelPackageDescriptor,
    ModelRuntimeBackend, ModelRuntimeBackendFactory, RuntimeClassification, RuntimeFailure,
    RuntimeGeneration, RuntimeMemorySample, StructuredGenerationRequest};
use ort::{session::Session, tensor::TensorElementType, value::{Tensor, ValueType}};
use serde::Deserialize;
use std::{path::{Path, PathBuf}, sync::{Arc, atomic::{AtomicBool, Ordering}}, time::Instant};

const PRECISION_INT8: &str = "dynamic-int8-w8a8";
const PRECISION_FP16: &str = "fp16";
const WINDOW: usize = 512;

mod coreml_cache;
mod display_for_llmlingua_placement;
mod engine_check;
mod form;
mod form_impl;
mod fp16_rungs;
mod llmlingua_host_registration;
mod keep_probabilities;
mod load_llmlingua_onnx_backend;
mod llmlingua_onnx_backend;
mod llmlingua_onnx_backend_factory;
mod llmlingua_onnx_backend_factory_impl;
mod llmlingua_onnx_backend_factory_load_placed_impl;
mod llmlingua_placement;
mod model_runtime_backend_factory_for_llmlingua_onnx_backend_factory;
mod model_runtime_backend_for_llmlingua_onnx_backend;
mod prepare;
mod probabilities;
mod rung;
mod rung_failure;
mod score_input;
mod walk_rule;
mod walk_rule_impl;
mod walk_rungs;
mod walk_under_rule;
#[cfg(test)]
mod tests;

pub use engine_check::EngineCheck;
pub use llmlingua_host_registration::llmlingua_host_registration;
pub use llmlingua_onnx_backend_factory::LLMLinguaOnnxBackendFactory;
pub use llmlingua_placement::LLMLinguaPlacement;
pub use load_llmlingua_onnx_backend::load_llmlingua_onnx_backend;
use coreml_cache::coreml_cache;
use form::Form;
use fp16_rungs::fp16_rungs;
use keep_probabilities::keep_probabilities;
use llmlingua_onnx_backend::LLMLinguaOnnxBackend;
use prepare::prepare;
use probabilities::probabilities;
use rung::Rung;
use rung_failure::RungFailure;
use score_input::ScoreInput;
use walk_rule::WalkRule;
use walk_rungs::walk_rungs;
use walk_under_rule::walk_under_rule;
