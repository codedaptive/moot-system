//! Pinned LLMLingua-2 token classification on Candle (multilingual BERT and XLM-R).
//! The checkpoint is loaded only after the manager verifies every asset hash.
use candle_core::{DType, Device, Tensor};
use candle_nn::{linear, Linear, Module, VarBuilder};
use candle_transformers::models::bert::{BertModel, Config};
use candle_transformers::models::xlm_roberta::{XLMRobertaModel, Config as XLMConfig};
use context_distill_lib::learned_evidence_compression::{
    EvidenceSpan, TokenKeepScore, TokenScoreRequest, TokenScoreResult, TokenScorer,
    LLMLinguaScoreResult, LLMLinguaWordScore, LLMLinguaTokenizerFamily, llmlingua_force_tokens,
};
use model_runtime_kit::{
    now_millis, ClassificationRequest, ModelPackageDescriptor, ModelRuntimeBackend,
    ModelRuntimeBackendFactory, ModelRuntimeManager, RuntimeClassification, RuntimeFailure,
    RuntimeGeneration, RuntimeMemorySample, RuntimePriority, RuntimeReserveRequest,
    StructuredGenerationRequest,
};
use serde::{Deserialize, Serialize};
use std::{io::Read, path::{Path, PathBuf}, sync::{Arc, atomic::{AtomicBool, Ordering}}};
use tokenizers::{Tokenizer, AddedToken, Decoder};
use crate::llmlingua_budget::LLMLinguaBudgetTokenizer;
use uuid::Uuid;

const MAX_TOKENS: usize = 512;
const RECIPE: &str = "llmlingua2-word-mean-v2";

mod dataset_delimiters;
mod default_for_llmlingua_candle_backend_factory;
mod encoder;
mod llmlingua_backend;
mod llmlingua_candle_backend_factory;
mod llmlingua_candle_backend_factory_impl;
mod llmlingua_runtime_token_scorer;
mod llmlingua_runtime_token_scorer_impl;
mod mapped_text;
mod mapped_text_impl;
mod model_runtime_backend_factory_for_llmlingua_candle_backend_factory;
mod model_runtime_backend_for_llmlingua_backend;
mod score_output;
mod token_scorer_for_llmlingua_runtime_token_scorer;
mod token_windows;
mod word;
mod word_impl;
#[cfg(test)]
mod window_tests;

pub use llmlingua_candle_backend_factory::LLMLinguaCandleBackendFactory;
pub use llmlingua_runtime_token_scorer::LLMLinguaRuntimeTokenScorer;
use dataset_delimiters::dataset_delimiters;
use encoder::Encoder;
use llmlingua_backend::LLMLinguaBackend;
use mapped_text::MappedText;
use score_output::ScoreOutput;
use token_windows::token_windows;
use word::Word;
