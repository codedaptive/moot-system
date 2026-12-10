import Foundation

/// The measured-peak receipt a finder member directory or a Bonsai judge
/// package carries (`export-receipt.json` in the directory), or a model asset
/// carries beside itself (`url(beside:)`: the GLiClass classifier, LLMLingua-2
/// and the standalone Arctic selector). The export writes it (the reference
/// generator, `extractor/measured_receipt.py`, and
/// `shared/common/backend_receipts.py` on top of it for the backends beside an
/// asset: the worst `phys_footprint_peak` of three fresh-process runs of the
/// member's or the judge's live test through this product's engine, or of the
/// backend's live test through this product's runtime); the product reads it
/// and never substitutes an estimate for it.
///
/// - `measuredPeakBytes` (`measured_peak_bytes`): the package's admission
///   charge. The measurement is the whole test process's peak, so it includes
///   that process's own baseline beside the model: it over-counts, never
///   under-counts, what the model adds.
///
/// Reading rules are `ModelReceiptFile`'s: at most `maximumBytes`, no
/// symlink, `schema_version` 1, unknown keys (`runs`, `method`) ignored, a
/// repeated key keeps its first value, and integers are JSON integers.
///
/// Rust twin: `model_runtime_kit::export_receipt::ModelPackageReceipt`.
public struct ModelPackageReceipt: Sendable, Equatable {
    /// The receipt's file name in the package or member directory.
    public static let fileName = ModelReceiptFile.fileName
    /// The only receipt layout this product reads.
    public static let schemaVersion = 1

    /// The package's admission charge, `measured_peak_bytes`.
    public let measuredPeakBytes: Int64

    /// The receipt location for a package or member directory.
    public static func url(in directory: URL) -> URL {
        directory.appendingPathComponent(fileName)
    }

    /// The receipt location for a backend configured by its model asset's own
    /// path (the GLiClass classifier, LLMLingua-2) or whose package directory
    /// holds both ports' assets (the standalone Arctic selector): beside the
    /// asset, named `<asset file name>.export-receipt.json`, so one directory
    /// can hold several assets each with its own receipt. Nil when the path
    /// is relative, has a `.` or `..` component, or has no file name (`/`):
    /// the receipt is looked up in exactly the directory the configuration
    /// names, never in one a path rewrite would reach. The receipt names no
    /// asset, so it is bound to the asset by this location only.
    public static func url(beside asset: URL) -> URL? {
        let path = asset.relativePath
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard path.hasPrefix("/"), let name = components.last,
              !components.contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        return URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent(name + "." + fileName)
    }

    /// Read and validate the receipt in `directory`.
    ///
    /// - Throws: `ModelReceiptFile.readBytes`'s errors, then `init(data:)`'s.
    public init(in directory: URL) throws {
        try self.init(data: ModelReceiptFile.readBytes(at: Self.url(in: directory)))
    }

    /// Parse and validate receipt bytes.
    ///
    /// - Throws: `ModelPackageReceiptError.invalid` naming the fault.
    public init(data: Data) throws {
        func invalid(_ reason: String) -> ModelPackageReceiptError {
            .invalid("model package receipt \(reason)")
        }
        guard ModelReceiptFile.hasStrictSpelling(data),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw invalid("does not parse")
        }
        guard ModelReceiptFile.jsonInteger(root["schema_version"]) == Int64(Self.schemaVersion) else {
            throw invalid("schema is unsupported")
        }
        guard let peak = ModelReceiptFile.jsonInteger(root["measured_peak_bytes"]), peak > 0 else {
            throw invalid("holds an empty or nonpositive value")
        }
        measuredPeakBytes = peak
    }
}
