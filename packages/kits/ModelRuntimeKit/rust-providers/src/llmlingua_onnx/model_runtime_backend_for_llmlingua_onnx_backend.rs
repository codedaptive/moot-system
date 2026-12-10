use super::*;

impl ModelRuntimeBackend for LLMLinguaOnnxBackend {
    fn classify(&mut self,_:&ClassificationRequest,_:&AtomicBool)->Result<RuntimeClassification,RuntimeFailure> {
        Err(RuntimeFailure::UnsupportedPackage)
    }
    fn generate(&mut self,request:&StructuredGenerationRequest,cancelled:&AtomicBool)->Result<RuntimeGeneration,RuntimeFailure> {
        if cancelled.load(Ordering::Acquire) {return Err(RuntimeFailure::Cancelled);}
        if request.deadline_millis<=now_millis() {return Err(RuntimeFailure::DeadlineExceeded);}
        let input:ScoreInput=serde_json::from_slice(&request.rendered_input).map_err(|_|RuntimeFailure::InferenceFailed)?;
        if request.maximum_output_tokens<input.ids.len() {return Err(RuntimeFailure::InferenceFailed);}
        let (ids,mask,input_length)=prepare(input,self.special)?;
        let session=self.session.as_mut().ok_or(RuntimeFailure::UnavailableBackend)?;
        let scores = match self.form {
            Form::Int8 => {
                let mut inputs=Vec::new();
                for name in &self.names {
                    let values=match name.as_str() {"input_ids"=>ids.clone(),"attention_mask"=>mask.clone(),_=>vec![0i64;WINDOW]};
                    let tensor=Tensor::from_array(([1usize,WINDOW],values)).map_err(|_|RuntimeFailure::InferenceFailed)?;
                    inputs.push((name.as_str(),tensor));
                }
                let outputs=session.run(inputs).map_err(|_|RuntimeFailure::InferenceFailed)?;
                let (shape,logits)=outputs.get(&self.output).ok_or(RuntimeFailure::InferenceFailed)?
                    .try_extract_tensor::<f32>().map_err(|_|RuntimeFailure::InferenceFailed)?;
                if **shape != [1,512,2] {return Err(RuntimeFailure::InferenceFailed);}
                probabilities(logits)?
            }
            Form::Fp16 => {
                let mut inputs: Vec<(std::borrow::Cow<'static,str>, ort::session::SessionInputValue<'static>)>=Vec::new();
                for name in &self.names {
                    let name: String = name.clone();
                    let value: ort::session::SessionInputValue<'static> = if name=="attention_mask" {
                        let mask: Vec<half::f16> = mask.iter().map(|&m| half::f16::from_f32(m as f32)).collect();
                        Tensor::from_array(([1usize,WINDOW],mask)).map_err(|_|RuntimeFailure::InferenceFailed)?.into()
                    } else {
                        let values: Vec<i32> = if name=="input_ids" { ids.iter().map(|&v| v as i32).collect() } else { vec![0i32;WINDOW] };
                        Tensor::from_array(([1usize,WINDOW],values)).map_err(|_|RuntimeFailure::InferenceFailed)?.into()
                    };
                    inputs.push((std::borrow::Cow::Owned(name), value));
                }
                let outputs=session.run(inputs).map_err(|_|RuntimeFailure::InferenceFailed)?;
                let (shape,keep)=outputs.get(&self.output).ok_or(RuntimeFailure::InferenceFailed)?
                    .try_extract_tensor::<half::f16>().map_err(|_|RuntimeFailure::InferenceFailed)?;
                if **shape != [1,WINDOW as i64] {return Err(RuntimeFailure::InferenceFailed);}
                keep_probabilities(keep)?
            }
        };
        if cancelled.load(Ordering::Acquire) {return Err(RuntimeFailure::Cancelled);}
        if request.deadline_millis<=now_millis() {return Err(RuntimeFailure::DeadlineExceeded);}
        Ok(RuntimeGeneration{bytes:serde_json::to_vec(&serde_json::json!({"scores":&scores[..input_length]}))
            .map_err(|_|RuntimeFailure::InferenceFailed)?,stop_reason:"token-scores".into(),input_tokens:None,output_tokens:None})
    }
    fn observed_memory(&self,now_millis:i64)->RuntimeMemorySample {
        RuntimeMemorySample{resident_bytes:None,worker_bytes:None,sampled_at_millis:now_millis}
    }
    fn unload(&mut self) {self.session=None;}
}
