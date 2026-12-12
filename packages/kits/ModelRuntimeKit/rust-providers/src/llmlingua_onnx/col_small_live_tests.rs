//! The COL small fp16 ONNX package scored live, for the model lab's receipt
//! tool. The three texts are the lab record
//! `onnx-forms/COL-small-onnx-fp16-digits.json`'s; their ids come from its
//! `inputs.npz` and their kept positions (keep probability > 0.5,
//! keep_logit > 0) from its `engine_outputs.npz`.
//!
//! Run, with `MOOT_COL_SMALL_ONNX_ASSET` the package's `.onnx` file (its
//! external weights beside it) and `ORT_DYLIB_PATH` the ONNX Runtime library:
//! `make zone-test-one DIR=packages/kits/ModelRuntimeKit/rust-providers
//! CARGO_TEST_ARGS="--lib col_small_fp16_scores_the_record_texts -- --ignored --nocapture"`.
//! `MOOT_RECEIPT_HOLD_SECONDS`, when set, keeps scoring windows that many
//! seconds after the checks, while the lab samples this process's peak.
use super::*;
use sha2::{Digest, Sha256};
use std::io::Read;

/// Each text's ids and the positions the record keeps.
const TEXTS: [(&[u32], &[usize]); 3] = [
    (&[101, 13583, 13059, 10114, 18846, 10106, 11144, 22171, 11011, 10111, 13457, 11424, 10160, 10105, 93409, 119, 102],
        &[1, 2, 4, 6, 7, 8, 10, 11, 14, 16]),
    (&[101, 10117, 51551, 10110, 54261, 10129, 37374, 11948, 51551, 10708, 10464, 46514, 10142, 22419, 119, 102],
        &[2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 15]),
    (&[101, 12489, 12172, 13583, 19068, 10978, 10105, 46437, 13600, 43765, 10135, 67067, 136, 102],
        &[3, 4, 7, 8, 9, 11, 13]),
];

/// The asset for the file at `path`, its digest streamed in 1 MiB chunks so
/// the weights never sit in this process's memory (the lab measures its peak).
fn streamed_asset(path: &Path) -> model_runtime_kit::ModelAsset {
    let mut file = std::fs::File::open(path).expect("open asset");
    let (mut hasher, mut buffer, mut bytes) = (Sha256::new(), vec![0u8; 1 << 20], 0i64);
    loop {
        let n = file.read(&mut buffer).expect("read asset");
        if n == 0 { break; }
        hasher.update(&buffer[..n]);
        bytes += n as i64;
    }
    let sha256 = hasher.finalize().iter().map(|b| format!("{b:02x}")).collect::<String>();
    let name = path.file_name().expect("file name").to_string_lossy().into_owned();
    model_runtime_kit::ModelAsset::new(name, path.to_string_lossy(), sha256, bytes)
}

fn scores(backend: &mut dyn ModelRuntimeBackend, ids: &[u32]) -> Vec<f64> {
    let request = StructuredGenerationRequest { request_id: uuid::Uuid::new_v4(),
        rendered_input: serde_json::to_vec(&serde_json::json!({"ids": ids})).expect("input"),
        maximum_output_tokens: 512, deadline_millis: now_millis() + 120_000 };
    let output: serde_json::Value = serde_json::from_slice(&backend.generate(&request, &AtomicBool::new(false))
        .expect("generate").bytes).expect("output");
    output["scores"].as_array().expect("scores").iter().map(|s| s.as_f64().expect("score")).collect()
}

#[test]
#[ignore = "requires ONNX Runtime and the COL small fp16 ONNX package"]
fn col_small_fp16_scores_the_record_texts() {
    let model = std::fs::canonicalize(std::env::var_os("MOOT_COL_SMALL_ONNX_ASSET").expect("MOOT_COL_SMALL_ONNX_ASSET"))
        .expect("model path");
    let mut files: Vec<PathBuf> = std::fs::read_dir(model.parent().expect("model directory")).expect("list directory")
        .map(|entry| entry.expect("entry").path()).filter(|path| path.is_file()).collect();
    files.sort();
    let assets: Vec<_> = files.iter().map(|path| streamed_asset(path)).collect();
    let mut descriptor = ModelPackageDescriptor { package_id: String::new(), checkpoint_revision: "col-small-onnx-fp16-digits".into(),
        tokenizer_hash: String::new(), architecture: "llmlingua2-mbert-onnx".into(), precision: PRECISION_FP16.into(),
        backend_abi: "onnx-llmlingua2-token-scores-v2".into(), adapter_version: "1".into(),
        supported_task_kinds: ["token-scoring".into(), "structured-generation".into()].into_iter().collect(),
        languages: ["multilingual".into()].into_iter().collect(), input_limit: 512, output_limit: 512,
        installed_bytes: assets.iter().map(|a| a.bytes).sum(), estimated_peak_bytes: 2_000_000_000, assets };
    descriptor.package_id = descriptor.derived_package_id().expect("package id");
    let (mut backend, placement) = LLMLinguaOnnxBackendFactory::default().load_placed(&descriptor).expect("load");
    for (text, (ids, kept)) in TEXTS.iter().enumerate() {
        let scores = scores(backend.as_mut(), ids);
        println!("COL_SMALL_LIVE {}", serde_json::json!({"placement": placement.to_string(), "port": "rust",
            "scores": scores, "text": text}));
        assert_eq!(scores.len(), ids.len(), "text {text}: one score per id");
        assert!(scores.iter().all(|s| s.is_finite() && (0.0..=1.0).contains(s)), "text {text}: scores in [0, 1]");
        let actual: Vec<usize> = scores.iter().enumerate().filter(|(_, &s)| s > 0.5).map(|(i, _)| i).collect();
        assert_eq!(actual, *kept, "text {text}: kept positions");
    }
    let hold = std::env::var("MOOT_RECEIPT_HOLD_SECONDS").ok().and_then(|s| s.parse::<u64>().ok()).unwrap_or(0);
    let started = Instant::now();
    while started.elapsed().as_secs() < hold {
        for (ids, _) in TEXTS { scores(backend.as_mut(), ids); }
    }
    backend.unload();
}
