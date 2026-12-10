/// One ladder rung: its unit and the providers its session registers (none:
/// ONNX Runtime's own CPU execution).
pub(super) type Rung = (&'static str, Vec<ort::execution_providers::ExecutionProviderDispatch>);
