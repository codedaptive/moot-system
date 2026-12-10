/// The measured-peak receipt a finder member directory or a Bonsai judge
/// package carries (`export-receipt.json` in the directory), or a model asset
/// carries beside itself (`path_beside`: the GLiClass classifier, LLMLingua-2
/// and the standalone Arctic selector). The export writes it (the reference generator,
/// `extractor/measured_receipt.py`, and `shared/common/backend_receipts.py` on top of it for the
/// backends beside an asset: the worst `phys_footprint_peak` of three
/// fresh-process runs of the member's or the judge's live test through this
/// product's engine, or of the backend's live test through this product's
/// runtime); the product reads it and never substitutes an estimate for it.
///
/// - `measured_peak_bytes`: the package's admission charge. The measurement is
///   the whole test process's peak, so it includes that process's own baseline
///   beside the model: it over-counts, never under-counts, what the model adds.
///
/// Reading rules are this module's (`read_bytes`, first-wins JSON, JSON
/// integers only, unknown keys such as `runs` and `method` ignored).
/// Swift twin: `ModelPackageReceipt`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ModelPackageReceipt {
    pub measured_peak_bytes: i64,
}
