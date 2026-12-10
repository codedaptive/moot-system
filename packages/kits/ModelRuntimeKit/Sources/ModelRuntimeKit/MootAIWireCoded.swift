import Foundation

/// An error that crosses the mootai wire with a code of its own:
/// `MootAIProtocol.Response.classifierFailure` sets the answer's `errorCode`
/// to `wireCode`, so the error keeps its code through the classifier worker
/// loop. On the mootai child a failed classifier load answers with the
/// package's load-state code instead, and a refused classify or generate run
/// with it, or none when the package has none (`MootAIWire.classifierAnswer`).
public protocol MootAIWireCoded: Error {
    /// The code the answer's `errorCode` carries.
    var wireCode: String { get }
}
