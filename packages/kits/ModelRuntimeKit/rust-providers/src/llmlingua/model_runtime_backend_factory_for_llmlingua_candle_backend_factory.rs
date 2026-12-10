use super::*;

fn asset(descriptor: &ModelPackageDescriptor, suffix: &str) -> Result<PathBuf, RuntimeFailure> {
    descriptor.assets.iter().find(|value| value.name.ends_with(suffix))
        .map(|value| PathBuf::from(&value.path)).ok_or(RuntimeFailure::AssetMismatch)
}
impl ModelRuntimeBackendFactory for LLMLinguaCandleBackendFactory {
    fn load(&self, descriptor: &ModelPackageDescriptor) -> Result<Box<dyn ModelRuntimeBackend>, RuntimeFailure> {
        if !["llmlingua2-mbert-candle", "llmlingua2-xlmr-candle"].contains(&descriptor.architecture.as_str())
            || !descriptor.supported_task_kinds.contains("token-scoring")
            || !descriptor.supported_task_kinds.contains("structured-generation") {
            return Err(RuntimeFailure::UnsupportedPackage);
        }
        descriptor.validate_assets()?;
        let weights = asset(descriptor, "model.safetensors")?;
        let config_path = asset(descriptor, "config.json")?;
        let raw = std::fs::read(config_path).map_err(|_| RuntimeFailure::AssetMismatch)?;
        if !["fp32", "fp16"].contains(&descriptor.precision.as_str()) {
            return Err(RuntimeFailure::UnsupportedPackage);
        }
        validate_storage_precision(&weights, &descriptor.precision)?;
        // Storage precision is independent of execution precision. Candle's
        // XLM-R attention mask is F32; both packages execute in F32 consistently.
        let vb = unsafe { VarBuilder::from_mmaped_safetensors(&[weights], DType::F32, &self.device) }
            .map_err(|_| RuntimeFailure::InferenceFailed)?;
        let (encoder, hidden_size, special) = if descriptor.architecture == "llmlingua2-xlmr-candle" {
            let config: XLMConfig = serde_json::from_slice(&raw).map_err(|_| RuntimeFailure::AssetMismatch)?;
            if config.hidden_size != 1024 || config.num_hidden_layers != 24
                || config.max_position_embeddings < 514 || config.pad_token_id != 1 {
                return Err(RuntimeFailure::UnsupportedPackage);
            }
            (Encoder::Xlm(XLMRobertaModel::new(&config, vb.pp("roberta"))
                .map_err(|_| RuntimeFailure::InferenceFailed)?), config.hidden_size, (3,3))
        } else {
            let config: Config = serde_json::from_slice(&raw).map_err(|_| RuntimeFailure::AssetMismatch)?;
            if config.hidden_size != 768 || config.num_hidden_layers != 12
                || config.max_position_embeddings < MAX_TOKENS { return Err(RuntimeFailure::UnsupportedPackage); }
            (Encoder::Bert(BertModel::load(vb.pp("bert"), &config)
                .map_err(|_| RuntimeFailure::InferenceFailed)?), config.hidden_size, (101,102))
        };
        let classifier = linear(hidden_size, 2, vb.pp("classifier"))
            .map_err(|_| RuntimeFailure::InferenceFailed)?;
        Ok(Box::new(LLMLinguaBackend { model: Some((encoder, classifier)), device: self.device.clone(), special }))
    }
}

/// A requested precision must describe installed tensors, not a UI label.
fn validate_storage_precision(path:&Path, precision:&str)->Result<(),RuntimeFailure> {
    let mut file=std::fs::File::open(path).map_err(|_|RuntimeFailure::AssetMismatch)?;
    let mut length=[0u8;8];file.read_exact(&mut length).map_err(|_|RuntimeFailure::AssetMismatch)?;
    let length=u64::from_le_bytes(length);
    if length>16*1024*1024 {return Err(RuntimeFailure::AssetMismatch);}
    let mut header=vec![0u8;length as usize];file.read_exact(&mut header).map_err(|_|RuntimeFailure::AssetMismatch)?;
    let header:serde_json::Value=serde_json::from_slice(&header).map_err(|_|RuntimeFailure::AssetMismatch)?;
    let expected=if precision=="fp16" {"F16"} else {"F32"};
    let mut weights=0;
    for (name,tensor) in header.as_object().ok_or(RuntimeFailure::AssetMismatch)? {
        if name=="__metadata__" {continue;}
        let dtype=tensor.get("dtype").and_then(|v|v.as_str()).ok_or(RuntimeFailure::AssetMismatch)?;
        if dtype.starts_with('F') || dtype=="BF16" {
            if dtype!=expected {return Err(RuntimeFailure::AssetMismatch);}
            weights+=1;
        }
    }
    if weights==0 {return Err(RuntimeFailure::AssetMismatch);} Ok(())
}
