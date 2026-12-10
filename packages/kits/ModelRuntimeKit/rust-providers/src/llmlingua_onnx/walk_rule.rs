/// The process rules a walk follows (model_runtime_kit::process_policy).
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub(super) struct WalkRule {
    /// The Wait rule: a refused engine rung, or a GPU rung after a refusal in
    /// this process, ends the load as `ResourceDenied` (the host's waiting).
    pub(super) waits: bool,
    /// The package starts GPU-first (`--gpu-first llmlingua`, LLMLingua's load
    /// label, or its package id): no engine rung.
    pub(super) gpu_first: bool,
}
