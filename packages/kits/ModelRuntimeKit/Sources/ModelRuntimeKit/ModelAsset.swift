import Foundation

public struct ModelAsset: Codable, Sendable, Equatable {
    public let name: String
    public let path: String
    public let sha256: String
    public let bytes: Int64
    /// Stores the asset's fields as given; no value is checked here.
    /// `ModelPackageDescriptor.validateIdentity()` requires a non-empty name, an
    /// absolute path, a digest and a non-negative byte count.
    public init(name: String, path: String, sha256: String, bytes: Int64) {
        self.name = name; self.path = path; self.sha256 = sha256; self.bytes = bytes
    }
}
