#if (os(macOS) || os(iOS)) && canImport(CoreAI)
import CoreAI
import Foundation
import ModelRuntimeKit

/// The two LLMLingua-2 Core AI export forms, chosen by the descriptor's precision.
enum LLMLinguaAssetForm: Equatable, Sendable {
    /// w8a16 or fp32: one `main` entry point taking Int32 `input_ids`,
    /// `attention_mask` and `token_type_ids` [1, 512] and returning float32
    /// `logits` [1, 512, 2]. Int32 inputs and float32 activations keep this
    /// graph off the Neural Engine, so it loads with the GPU preference.
    case singleGraph
    /// fp16 Neural Engine export (`tools/encoder-models/export-llmlingua-coreai.py`):
    /// `embed_l512` maps Int32 `input_ids` [1, 512] to fp16 `embeddings`
    /// [1, 512, hidden]; `encode_l512` takes those embeddings and a Float16
    /// `attention_mask` [1, 512] and returns `keep_logit` [1, 512] fp16, the
    /// keep logit minus the drop logit. It is the logit difference, not the
    /// probability, because fp16 steps by about 0.0005 near 1.0 and would tie
    /// tokens the scorer ranks against each other. The split exists because
    /// the Neural Engine refuses Int32 inputs and both vocabularies (about
    /// 120,000 and 250,002) exceed 16-bit ids, so the id lookup runs off the
    /// engine and the 12 or 24 encoder layers run on it. `encode_l512` masks
    /// with a finite -1e4 because fp16 tops out at 65,504 and the usual
    /// finfo.min mask overflows to NaN.
    case neuralEngineSplit

    init?(precision: String) {
        switch precision {
        case "w8a16", "fp32": self = .singleGraph
        case "fp16": self = .neuralEngineSplit
        default: return nil
        }
    }
}
#endif
