import Foundation

/// Why a receipt beside a model could not be read. Each case carries its whole
/// message. Rust twin: `model_runtime_kit::export_receipt::ModelPackageReceiptError`.
public enum ModelPackageReceiptError: Error, Sendable, Equatable, CustomStringConvertible {
    /// The receipt is missing or could not be read.
    case unavailable(String)
    /// The receipt is not a bounded regular file, or its contents are refused.
    case invalid(String)

    public var description: String {
        switch self {
        case .unavailable(let message), .invalid(let message): message
        }
    }
}
