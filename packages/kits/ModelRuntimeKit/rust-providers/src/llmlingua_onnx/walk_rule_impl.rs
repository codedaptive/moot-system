use super::*;

impl WalkRule {
    /// The process's rules for `package_id` (`process_policy`).
    pub(super) fn of_process(package_id: &str) -> Self {
        use model_runtime_kit::process_policy::{engine_refusal_rule, gpu_first_models};
        Self::of(engine_refusal_rule(), &gpu_first_models(), package_id)
    }

    /// The rules under `rule` with `gpu_first` the GPU-first models: LLMLingua
    /// starts GPU-first when its load label (`LLMLINGUA_LOAD_LABEL`) or its
    /// package id is named.
    pub(super) fn of(rule: model_runtime_kit::process_policy::EngineRefusalRule, gpu_first: &std::collections::BTreeSet<String>,
          package_id: &str) -> Self {
        use model_runtime_kit::process_policy::{EngineRefusalRule, LLMLINGUA_LOAD_LABEL};
        Self { waits: rule == EngineRefusalRule::Wait,
            gpu_first: gpu_first.contains(LLMLINGUA_LOAD_LABEL) || gpu_first.contains(package_id) }
    }
}
