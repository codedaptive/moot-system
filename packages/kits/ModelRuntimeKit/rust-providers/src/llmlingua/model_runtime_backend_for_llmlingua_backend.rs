use super::*;

#[derive(Deserialize)]
struct ScoreInput { ids: Vec<u32> }
impl ModelRuntimeBackend for LLMLinguaBackend {
    fn classify(&mut self, _: &ClassificationRequest, _: &AtomicBool)
        -> Result<RuntimeClassification, RuntimeFailure> { Err(RuntimeFailure::UnsupportedPackage) }
    fn generate(&mut self, request: &StructuredGenerationRequest, cancelled: &AtomicBool)
        -> Result<RuntimeGeneration, RuntimeFailure> {
        if cancelled.load(Ordering::Acquire) { return Err(RuntimeFailure::Cancelled); }
        if request.deadline_millis <= now_millis() { return Err(RuntimeFailure::DeadlineExceeded); }
        let input: ScoreInput = serde_json::from_slice(&request.rendered_input)
            .map_err(|_| RuntimeFailure::InferenceFailed)?;
        let n = input.ids.len();
        if !(3..=MAX_TOKENS).contains(&n) || input.ids[0] != self.special.0 || (n < MAX_TOKENS && input.ids[n-1] != self.special.1)
            || request.maximum_output_tokens < n { return Err(RuntimeFailure::InferenceFailed); }
        let (model, classifier) = self.model.as_ref().ok_or(RuntimeFailure::UnavailableBackend)?;
        let ids = Tensor::from_vec(input.ids, (1,n), &self.device).map_err(|_| RuntimeFailure::InferenceFailed)?;
        let segments = Tensor::zeros((1,n), DType::U32, &self.device).map_err(|_| RuntimeFailure::InferenceFailed)?;
        let mask = Tensor::ones((1,n), DType::U32, &self.device).map_err(|_| RuntimeFailure::InferenceFailed)?;
        let hidden = match model {
            Encoder::Bert(model) => model.forward(&ids, &segments, Some(&mask)),
            Encoder::Xlm(model) => model.forward(&ids, &mask, &segments, None, None, None),
        }.map_err(|_| RuntimeFailure::InferenceFailed)?;
        let logits = classifier.forward(&hidden).map_err(|_| RuntimeFailure::InferenceFailed)?;
        let rows = logits.to_vec3::<f32>().map_err(|_| RuntimeFailure::InferenceFailed)?;
        let scores = rows.first().ok_or(RuntimeFailure::InferenceFailed)?.iter().map(|row| {
            let a = row[0] as f64; let b = row[1] as f64;
            let peak = a.max(b); let drop = (a-peak).exp(); let keep = (b-peak).exp();
            keep/(drop+keep)
        }).collect::<Vec<_>>();
        if scores.len()!=n || scores.iter().any(|value| !value.is_finite()) { return Err(RuntimeFailure::InferenceFailed); }
        if cancelled.load(Ordering::Acquire) { return Err(RuntimeFailure::Cancelled); }
        if request.deadline_millis <= now_millis() { return Err(RuntimeFailure::DeadlineExceeded); }
        Ok(RuntimeGeneration { bytes:serde_json::to_vec(&ScoreOutput { scores })
            .map_err(|_| RuntimeFailure::InferenceFailed)?, stop_reason:"token-scores".into(),
            input_tokens:None, output_tokens:None })
    }
    fn observed_memory(&self, now_millis:i64) -> RuntimeMemorySample {
        RuntimeMemorySample { resident_bytes:None, worker_bytes:None, sampled_at_millis:now_millis }
    }
    fn unload(&mut self) { self.model=None; }
}
