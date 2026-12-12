use super::*;

impl LLMLinguaOnnxBackendFactory {
    /// The backend for `descriptor` and where its session loaded. The int8
    /// form runs on the CPU provider (requested `cpu`). The
    /// fp16 form walks the compute ladder from the Neural Engine: on macOS
    /// Core ML with the engine (checked by `engine_check`), then Core ML with
    /// the GPU, then the CPU provider; elsewhere the CPU provider, the engine
    /// and GPU rungs recorded as absent from this build. A rung whose session
    /// cannot be created, or whose engine plan was refused, moves to the next;
    /// in a process under the Wait rule (`model_runtime_kit::process_policy`)
    /// a refused engine plan ends the load instead, `ResourceDenied`.
    pub fn load_placed(&self, descriptor: &ModelPackageDescriptor)
        -> Result<(Box<dyn ModelRuntimeBackend>, LLMLinguaPlacement), RuntimeFailure> {
        // BOS, EOS and PAD ids of the framing the window uses (ABI v2, the tested dataset
        // adapter): mBERT 101/102/0, XLM-R 3/3/3. The XLM-R tokenizer's own special-token
        // registry would give 0/2/1; the export pins 3/3/3 (`tools/export_llmlingua_onnx.py`,
        // `DATASET_SPECIAL_IDS`).
        // The vocabulary bound (exclusive) is the base vocabulary (119,547 mBERT,
        // 250,002 XLM-R) plus the 100 `[NEWi]` alias ids the scorer reserves after it;
        // the Swift window (`LLMLinguaWindow`) refuses ids past the same bound.
        let (special, vocabulary) = match descriptor.architecture.as_str() {
            "llmlingua2-mbert-onnx" => ((101,102,0), 119_647),
            "llmlingua2-xlmr-onnx" => ((3,3,3), 250_102),
            _ => return Err(RuntimeFailure::UnsupportedPackage),
        };
        let Some(form) = Form::parse(&descriptor.precision) else { return Err(RuntimeFailure::UnsupportedPackage); };
        if descriptor.backend_abi != "onnx-llmlingua2-token-scores-v2" || !descriptor.supported_task_kinds.contains("token-scoring")
            || !descriptor.supported_task_kinds.contains("structured-generation") {
            return Err(RuntimeFailure::UnsupportedPackage);
        }
        descriptor.validate_assets()?;
        let models: Vec<_> = descriptor.assets.iter().filter(|a| a.name.ends_with(".onnx")).collect();
        if models.len() != 1 { return Err(RuntimeFailure::AssetMismatch); }
        self.initialize()?;
        let model_path = PathBuf::from(&models[0].path);
        let create = |providers: Vec<ort::execution_providers::ExecutionProviderDispatch>| {
            Session::builder().and_then(|b| b.with_intra_threads(self.intra_threads.max(1)))
                .and_then(|b| b.with_inter_threads(1))
                .and_then(|b| if providers.is_empty() { Ok(b) } else { b.with_execution_providers(providers) })
                .and_then(|b| b.commit_from_file(&model_path))
                .map_err(|error| error.to_string())
        };
        let (requested, absent, rungs) = match form {
            Form::Int8 => ("cpu", Vec::new(), vec![("cpu", Vec::new())]),
            Form::Fp16 => fp16_rungs(),
        };
        let rule = WalkRule::of_process(&descriptor.package_id);
        let (session, placement) = walk_under_rule(requested, &absent, rungs, rule, |unit, providers| {
            let started = Instant::now();
            // Core ML failing the engine's plan under contention is a refusal, like a refused plan.
            let session = create(providers).map_err(|error| if unit == "neural-engine"
                && model_runtime_kit::process_policy::is_coreml_contention(&error) { RungFailure::Refused(error) }
                else { RungFailure::Failed(error) })?;
            if unit == "neural-engine" {
                if let Some(evidence) = self.engine_check.as_ref().and_then(|check| check(started, &coreml_cache(), &model_path)) {
                    drop(session);
                    return Err(RungFailure::Refused(evidence));
                }
            }
            Ok(session)
        })?;
        if form == Form::Int8 {
            // Export writes this metadata only after verifying quantized graph ops.
            let precision = session.metadata().and_then(|m| m.custom("moot.precision"))
                .map_err(|_| RuntimeFailure::AssetMismatch)?;
            if precision.as_deref() != Some(PRECISION_INT8) { return Err(RuntimeFailure::AssetMismatch); }
        }
        let names = input_names(&session, form)?;
        let output = match form {
            Form::Int8 => if session.outputs.iter().any(|o|o.name=="logits") { "logits".to_string() }
                else if session.outputs.len()==1 {session.outputs[0].name.clone()}
                else { return Err(RuntimeFailure::UnsupportedPackage); },
            Form::Fp16 => if session.outputs.iter().any(|o|o.name=="keep_logit") { "keep_logit".to_string() }
                else { return Err(RuntimeFailure::UnsupportedPackage); },
        };
        Ok((Box::new(LLMLinguaOnnxBackend {session:Some(session), names, output, special, vocabulary, form}), placement))
    }
}

/// The session's input names, in its order, when every input is one `form`
/// accepts, of its element type and a [1, 512] shape (either dimension may be
/// dynamic), and every input the form requires is present; else
/// `UnsupportedPackage`. Int8 takes int64 `input_ids`, `attention_mask` and an
/// optional `token_type_ids`. Fp16 takes exactly `FP16_INPUTS`, all float16:
/// the Neural Engine refuses int32 inputs, so the ids arrive as float16-exact
/// base-64 digit planes beside the mask.
fn input_names(session: &Session, form: Form) -> Result<Vec<String>, RuntimeFailure> {
    let (accepted, required, element): (&[&str], &[&str], _) = match form {
        Form::Int8 => (&["input_ids", "attention_mask", "token_type_ids"], &["input_ids", "attention_mask"], TensorElementType::Int64),
        Form::Fp16 => (&FP16_INPUTS, &FP16_INPUTS, TensorElementType::Float16),
    };
    let fits = |shape: &[i64]| shape.len()==2 && (shape[0]==1 || shape[0]==-1) && (shape[1]==WINDOW as i64 || shape[1]==-1);
    let mut names = Vec::new();
    for input in &session.inputs {
        let typed = matches!(&input.input_type, ValueType::Tensor {ty, shape, ..} if *ty == element && fits(shape));
        if !typed || !accepted.contains(&input.name.as_str()) { return Err(RuntimeFailure::UnsupportedPackage); }
        names.push(input.name.clone());
    }
    if !required.iter().all(|r| names.iter().any(|n| n == r)) { return Err(RuntimeFailure::UnsupportedPackage); }
    Ok(names)
}
