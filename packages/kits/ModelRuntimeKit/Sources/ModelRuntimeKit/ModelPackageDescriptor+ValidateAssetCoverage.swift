import Foundation

extension ModelPackageDescriptor {
    /// Ensure a native loader cannot read unlisted checkpoint members after
    /// the manager verified only the descriptor's listed files.
    public func validateAssetCoverage(roots: [URL]) throws {
        let listed = Set(assets.map(\.path))
        var required = Set<String>()
        for root in roots {
            guard root.isFileURL else { throw RuntimeFailure.assetMismatch }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) else {
                throw RuntimeFailure.assetMismatch
            }
            if isDirectory.boolValue {
                var traversalFailed = false
                guard let enumerator = FileManager.default.enumerator(at: root,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                    options: [], errorHandler: { _, _ in traversalFailed = true; return false }) else {
                    throw RuntimeFailure.assetMismatch
                }
                for case let file as URL in enumerator {
                    let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values.isSymbolicLink != true else { throw RuntimeFailure.assetMismatch }
                    if values.isRegularFile == true { required.insert(file.path) }
                }
                guard !traversalFailed else { throw RuntimeFailure.assetMismatch }
            } else { required.insert(root.path) }
        }
        guard required.isSubset(of: listed) else { throw RuntimeFailure.assetMismatch }
    }
}
