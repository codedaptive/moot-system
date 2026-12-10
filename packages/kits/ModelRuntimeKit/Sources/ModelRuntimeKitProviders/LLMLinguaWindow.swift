#if (os(macOS) || os(iOS)) && canImport(CoreAI)
import CoreAI
import Foundation
import ModelRuntimeKit

/// One validated, right-padded 512-token LLMLingua window.
struct LLMLinguaWindow: Equatable, Sendable {
    /// Every model input is exactly this long; the exports have no dynamic length.
    static let length = 512
    /// The supplied ids up to the first padding position.
    let active: [Int]
    /// `active` padded on the right to `length` with the model's pad id.
    let paddedIDs: [Int32]

    /// Validates the rendered scorer input against ABI v2 and pads it.
    ///
    /// ABI v2 reproduces the tested Microsoft TokenClfDataset exactly: it
    /// converts literal BERT boundary strings even for XLM-R (unknown ID 3),
    /// so XLM-R windows start, end and pad with 3, and mBERT windows use
    /// [CLS] 101, [SEP] 102 and pad 0.
    init(input: [String: Any], isXLM: Bool) throws {
        guard let supplied = (input["ids"] ?? input["input_ids"]) as? [Int],
              supplied.count >= 2, supplied.count <= Self.length else {
            throw RuntimeFailure.inferenceFailed
        }
        let suppliedMask = input["attention_mask"] as? [Int] ?? Array(repeating: 1, count: supplied.count)
        let activeCount = suppliedMask.prefix(while: { $0 == 1 }).count
        let pad = isXLM ? 3 : 0
        guard suppliedMask.count == supplied.count, activeCount >= 2,
              suppliedMask.dropFirst(activeCount).allSatisfy({ $0 == 0 }),
              supplied.dropFirst(activeCount).allSatisfy({ $0 == pad }) else {
            throw RuntimeFailure.inferenceFailed
        }
        let raw = Array(supplied.prefix(activeCount))
        // Optional `truncated_eos` (false when absent). True requires all 512 active ids and waives the check
        // that the last id is the EOS id. The scorer sends it for a 511-token content window with BOS and no appended EOS.
        let truncatedEOS = input["truncated_eos"] as? Bool == true
        // Each id must lie below the accepted bound: the expected base vocabulary (119,547 mBERT, 250,002 XLM-R)
        // plus the 100 alias ids reserved after it, giving 119,647 and 250,102.
        guard (!truncatedEOS || raw.count == Self.length), raw.first == (isXLM ? 3 : 101),
              (truncatedEOS || raw.last == (isXLM ? 3 : 102)),
              raw.allSatisfy({ $0 >= 0 && $0 < (isXLM ? 250_102 : 119_647) }) else {
            throw RuntimeFailure.inferenceFailed
        }
        active = raw
        // TokenClfDataset pads on the RIGHT, independently of tokenizer.padding_side.
        paddedIDs = raw.map(Int32.init) + Array(repeating: Int32(pad), count: Self.length - raw.count)
    }

    /// 1 for each active position, 0 for padding, in the mask's scalar type.
    func mask<Scalar: Numeric>(_: Scalar.Type) -> [Scalar] {
        Array(repeating: 1, count: active.count) + Array(repeating: 0, count: Self.length - active.count)
    }
}
#endif
