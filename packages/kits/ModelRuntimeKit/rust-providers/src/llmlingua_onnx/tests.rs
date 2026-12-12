use super::*;
#[test]
fn family_padding_masks_and_boundaries() {
    // Each family's bound (exclusive): base vocabulary plus 100 alias ids (Swift twin: `windowRejectsABIViolations`).
    for (special,vocabulary) in [((101,102,0),119_647),((3,3,3),250_102)] {
        let (ids,mask,length)=prepare(ScoreInput{ids:vec![special.0,42,special.1],attention_mask:None},special,vocabulary).unwrap();
        assert_eq!(length,3);assert_eq!(ids[3],special.2 as i64);assert_eq!(&mask[..3],&[1,1,1]);
        assert_eq!(mask.iter().sum::<i64>(),3);
        assert!(prepare(ScoreInput{ids:vec![special.0,special.1],attention_mask:None},special,vocabulary).is_err());
        assert!(prepare(ScoreInput{ids:vec![special.0;513],attention_mask:None},special,vocabulary).is_err());
        assert!(prepare(ScoreInput{ids:vec![7,42,special.1],attention_mask:None},special,vocabulary).is_err());
        assert!(prepare(ScoreInput{ids:vec![special.0,42,8],attention_mask:None},special,vocabulary).is_err());
        assert!(prepare(ScoreInput{ids:vec![special.0,42,special.1,9],attention_mask:Some(vec![1,1,1,0])},special,vocabulary).is_err());
        assert!(prepare(ScoreInput{ids:vec![special.0,42,special.1],attention_mask:Some(vec![1,0,1])},special,vocabulary).is_err());
        let mut full=vec![42;512];full[0]=special.0;
        assert!(prepare(ScoreInput{ids:full.clone(),attention_mask:None},special,vocabulary).is_ok());
        full.pop();assert!(prepare(ScoreInput{ids:full,attention_mask:None},special,vocabulary).is_err());
    }
    for (special,last_accepted,first_refused) in [((101,102,0),119_646,119_647),((3,3,3),250_101,250_102)] {
        let vocabulary=first_refused;
        assert!(prepare(ScoreInput{ids:vec![special.0,last_accepted,special.1],attention_mask:None},special,vocabulary).is_ok(),
            "{last_accepted} accepted");
        assert_eq!(prepare(ScoreInput{ids:vec![special.0,first_refused,special.1],attention_mask:None},special,vocabulary).err(),
            Some(RuntimeFailure::InferenceFailed),"{first_refused} refused");
    }
}
#[test]
fn stable_keep_class_and_bad_logits() {
    let mut logits=vec![0.;1024];logits[0]=10000.;logits[1]=10001.;
    let p=probabilities(&logits).unwrap();assert!((p[0]-0.7310585786).abs()<1e-9);
    assert!(probabilities(&logits[..1023]).is_err());
    logits[2]=f32::NAN;assert!(probabilities(&logits).is_err());
}
/// The compute ladder over scripted rungs: a refused
/// engine loads on the GPU, a refused GPU on the CPU, every refusal recorded.
#[test]
fn a_refused_engine_loads_on_the_gpu_and_a_refused_gpu_on_the_cpu() {
    let rungs = || vec![("neural-engine", ()), ("gpu", ()), ("cpu", ())];
    let (unit, placement) = walk_rungs("neural-engine", &[], rungs(), |unit, ()| {
        if unit == "neural-engine" { Err("the Neural Engine refused the plan".to_string()) } else { Ok(unit) }
    }).unwrap();
    assert_eq!(unit, "gpu");
    assert_eq!(placement, LLMLinguaPlacement { requested_unit: "neural-engine", unit: "gpu",
        fallback_reason: Some("neural-engine: the Neural Engine refused the plan".into()) });
    assert_eq!(placement.to_string(),
        "llmlingua: requested neural-engine, loaded on gpu (fallback: neural-engine: the Neural Engine refused the plan)");
    let (_, placement) = walk_rungs("neural-engine", &[], rungs(), |unit, ()| {
        if unit == "cpu" { Ok(()) } else { Err(format!("{unit} refused")) }
    }).unwrap();
    assert_eq!(placement.unit, "cpu");
    assert_eq!(placement.fallback_reason.as_deref(), Some("neural-engine: neural-engine refused; gpu: gpu refused"));
    // Every rung failing errors with the last; a build without a unit's provider says so first.
    assert_eq!(walk_rungs("neural-engine", &[], rungs(), |unit, ()| -> Result<(), String> { Err(format!("{unit} refused")) })
        .unwrap_err(), "cpu refused");
    let (_, placement) = walk_rungs("neural-engine", &["neural-engine", "gpu"], vec![("cpu", ())], |_, ()| Ok(())).unwrap();
    assert_eq!(placement.fallback_reason.as_deref(),
        Some("neural-engine: no neural-engine provider in this build; gpu: no gpu provider in this build"));
}
/// On macOS the fp16 ladder registers the engine, then the GPU, then the CPU provider.
#[cfg(target_os = "macos")]
#[test]
fn the_fp16_ladder_on_macos_is_engine_gpu_cpu() {
    let (requested, absent, rungs) = fp16_rungs();
    assert_eq!(requested, "neural-engine");
    assert!(absent.is_empty());
    assert_eq!(rungs.iter().map(|(unit, _)| *unit).collect::<Vec<_>>(), ["neural-engine", "gpu", "cpu"]);
}
/// One intra-op thread unless the hosting process passes its setting.
#[test]
fn the_intra_op_thread_count_is_one_unless_set() {
    assert_eq!(LLMLinguaOnnxBackendFactory::default().intra_threads.max(1), 1);
    assert_eq!(LLMLinguaOnnxBackendFactory::with_runtime_library("x").intra_threads, 1);
    assert_eq!(LLMLinguaOnnxBackendFactory::with_runtime_library("x").with_intra_threads(0).intra_threads, 1);
    assert_eq!(LLMLinguaOnnxBackendFactory::with_runtime_library("x").with_intra_threads(6).intra_threads, 6);
}
/// The Wait rule and GPU-first over scripted rungs (no ONNX Runtime needed):
/// the default walks on after a refusal; Wait ends the load at the refusal
/// and loads no later rung; GPU-first skips the engine and says so.
#[test]
fn the_walk_follows_the_process_rules() {
    let rungs = || vec![("neural-engine", 0), ("gpu", 1), ("cpu", 2)];
    fn refusing<'a>(tried: &'a std::cell::RefCell<Vec<&'static str>>)
        -> impl FnMut(&'static str, i32) -> Result<&'static str, RungFailure> + 'a {
        move |unit, _| {
            tried.borrow_mut().push(unit);
            if unit == "neural-engine" { Err(RungFailure::Refused("plan refused".into())) } else { Ok(unit) }
        }
    }
    let tried = std::cell::RefCell::new(Vec::new());
    let (unit, placement) = walk_under_rule("neural-engine", &[], rungs(), WalkRule::default(), refusing(&tried)).unwrap();
    assert_eq!((unit, placement.fallback_reason.as_deref()), ("gpu", Some("neural-engine: plan refused")));
    let tried = std::cell::RefCell::new(Vec::new());
    let first_gpu = WalkRule { waits: false, gpu_first: true };
    let (unit, placement) = walk_under_rule("neural-engine", &[], rungs(), first_gpu, refusing(&tried)).unwrap();
    assert_eq!((unit, placement.fallback_reason.as_deref()), ("gpu", Some("started GPU-first (--gpu-first)")));
    assert_eq!(*tried.borrow(), ["gpu"]);
    let tried = std::cell::RefCell::new(Vec::new());
    let waiting = WalkRule { waits: true, gpu_first: false };
    assert_eq!(walk_under_rule("neural-engine", &[], rungs(), waiting, refusing(&tried)).err(), Some(RuntimeFailure::ResourceDenied));
    assert_eq!(*tried.borrow(), ["neural-engine"]);
    // After that refusal (noted process-wide) a GPU-first package's GPU rung is barred too.
    let tried = std::cell::RefCell::new(Vec::new());
    let barred = WalkRule { waits: true, gpu_first: true };
    assert_eq!(walk_under_rule("neural-engine", &[], rungs(), barred, refusing(&tried)).err(), Some(RuntimeFailure::ResourceDenied));
    assert!(tried.borrow().is_empty());
}
/// `--gpu-first llmlingua` (the load label) or the package id
/// starts LLMLingua GPU-first; another name does not; Wait is read through.
#[test]
fn the_gpu_first_value_is_the_load_label_or_the_package_id() {
    use model_runtime_kit::process_policy::EngineRefusalRule::{FallBack, Wait};
    let named = |names: &[&str]| names.iter().map(|n| n.to_string()).collect::<std::collections::BTreeSet<_>>();
    assert_eq!(WalkRule::of(Wait, &named(&["llmlingua"]), "pkg"), WalkRule { waits: true, gpu_first: true });
    assert_eq!(WalkRule::of(FallBack, &named(&["pkg"]), "pkg"), WalkRule { waits: false, gpu_first: true });
    assert_eq!(WalkRule::of(Wait, &named(&["arctic-embed-s-w60"]), "pkg"), WalkRule { waits: true, gpu_first: false });
}
#[test]
fn missing_runtime_is_unavailable() {
    assert_eq!(LLMLinguaOnnxBackendFactory::with_runtime_library("relative/missing").initialize(), Err(RuntimeFailure::UnavailableBackend));
}
#[test]
fn fp16_keep_probabilities_are_the_logistic_of_the_keep_logit() {
    let mut logits = vec![half::f16::ZERO; WINDOW];
    logits[0] = half::f16::from_f32(1.0); logits[1] = half::f16::from_f32(-1.0);
    let p = keep_probabilities(&logits).unwrap();
    assert!((p[0] - 0.7310585786).abs() < 1e-3 && (p[1] - 0.2689414214).abs() < 1e-3 && (p[2] - 0.5).abs() < 1e-9);
    logits[3] = half::f16::from_f32(7.0); logits[4] = half::f16::from_f32(7.5);
    let near = keep_probabilities(&logits).unwrap();
    assert!(near[3] < near[4]);
    logits[2] = half::f16::NAN; assert!(keep_probabilities(&logits).is_err());
    logits[2] = half::f16::INFINITY; assert!(keep_probabilities(&logits).is_err());
    assert!(keep_probabilities(&logits[..WINDOW - 1]).is_err());
    assert_eq!((Form::parse(PRECISION_INT8), Form::parse(PRECISION_FP16), Form::parse("fp32")), (Some(Form::Int8), Some(Form::Fp16), None));
}
/// Opt-in integration proof against an exported real checkpoint. The fixture
/// contains independent Python ONNX Runtime scores, not synthetic logits.
#[test]
#[ignore = "requires installed ONNX Runtime and exported LLMLingua model"]
fn native_checkpoint_matches_reference_and_unloads() {
    let root=PathBuf::from(std::env::var_os("LLMLINGUA_ONNX_PROOF_DIR").expect("proof directory"));
    let assets:Vec<model_runtime_kit::ModelAsset>=serde_json::from_slice(&std::fs::read(root.join("assets.json")).unwrap()).unwrap();
    let mut descriptor=ModelPackageDescriptor{package_id:String::new(),checkpoint_revision:"local-onnx-export-proof".into(),
        tokenizer_hash:String::new(),architecture:std::env::var("LLMLINGUA_ONNX_PROOF_ARCH").unwrap_or_else(|_|"llmlingua2-mbert-onnx".into()),precision:PRECISION_INT8.into(),
        backend_abi:"onnx-llmlingua2-token-scores-v2".into(),adapter_version:"1".into(),
        supported_task_kinds:["token-scoring".into(),"structured-generation".into()].into_iter().collect(),
        languages:["multilingual".into()].into_iter().collect(),input_limit:512,output_limit:512,
        installed_bytes:assets.iter().map(|a|a.bytes).sum(),estimated_peak_bytes:2_000_000_000,assets};
    descriptor.package_id=descriptor.derived_package_id().unwrap();
    let reference:serde_json::Value=serde_json::from_slice(&std::fs::read(root.join("reference.json")).unwrap()).unwrap();
    let request=StructuredGenerationRequest{request_id:uuid::Uuid::new_v4(),rendered_input:serde_json::to_vec(&reference).unwrap(),
        maximum_output_tokens:512,deadline_millis:now_millis()+120_000};
    let mut backend=LLMLinguaOnnxBackendFactory::default().load(&descriptor).unwrap();
    let cancel=AtomicBool::new(false);
    let actual:serde_json::Value=serde_json::from_slice(&backend.generate(&request,&cancel).unwrap().bytes).unwrap();
    let actual=actual["scores"].as_array().unwrap();let expected=reference["scores"].as_array().unwrap();
    assert_eq!(actual.len(),512);
    for (a,b) in actual.iter().zip(expected) {assert!((a.as_f64().unwrap()-b.as_f64().unwrap()).abs()<1e-5);}
    cancel.store(true,Ordering::Release);assert!(matches!(backend.generate(&request,&cancel),Err(RuntimeFailure::Cancelled)));
    cancel.store(false,Ordering::Release);backend.unload();
    assert!(matches!(backend.generate(&request,&cancel),Err(RuntimeFailure::UnavailableBackend)));
}
/// The registration serves exactly the two ONNX architectures (Swift twin:
/// `LLMLinguaHostRegistration` serves the Core AI pair).
#[test]
fn the_host_registration_matches_the_onnx_architectures() {
    let registration=llmlingua_host_registration(None);
    assert_eq!(registration.name,"llmlingua2-onnx");
    for (architecture,expected) in [("llmlingua2-mbert-onnx",true),("llmlingua2-xlmr-onnx",true),
        ("llmlingua2-mbert-coreai",false),("gliclass-candle",false)] {
        let descriptor:ModelPackageDescriptor=serde_json::from_value(serde_json::json!({"packageID":"p",
            "checkpointRevision":"r","assets":[],"tokenizerHash":"","architecture":architecture,"precision":"fp16",
            "backendABI":"b","adapterVersion":"a","supportedTaskKinds":["token-scoring"],"languages":["en"],
            "inputLimit":512,"outputLimit":0,"installedBytes":0,"estimatedPeakBytes":1})).unwrap();
        assert_eq!((registration.matches)(&descriptor),expected,"{architecture}");
    }
}
/// A package is refused before anything loads (Swift twin: `llmlinguaLoadBackendRefusesBeforeLoading`), precision
/// first (MODELRUNTIMEKIT_SPEC, "Refusal order"): an unserved precision, int4, is `UnsupportedPackage` with or
/// without an `ort-library` asset (never opened); a served precision without that asset is `AssetMismatch`.
#[test]
fn llmlingua_load_backend_refuses_before_loading() {
    let ort=serde_json::json!([{"name":"ort-library","path":"unused","sha256":"","bytes":0}]);
    for (precision,assets,expected) in [("fp16",serde_json::json!([]),RuntimeFailure::AssetMismatch),
        ("int4",ort,RuntimeFailure::UnsupportedPackage),("int4",serde_json::json!([]),RuntimeFailure::UnsupportedPackage)] {
        let descriptor:ModelPackageDescriptor=serde_json::from_value(serde_json::json!({"packageID":"p",
            "checkpointRevision":"r","assets":assets,"tokenizerHash":"","architecture":"llmlingua2-mbert-onnx",
            "precision":precision,"backendABI":"b","adapterVersion":"a","supportedTaskKinds":["token-scoring"],
            "languages":["en"],"inputLimit":512,"outputLimit":0,"installedBytes":0,"estimatedPeakBytes":1})).unwrap();
        assert_eq!(load_llmlingua_onnx_backend(&descriptor,None).err(),Some(expected),"{precision}");
    }
}
