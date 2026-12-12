import Foundation

struct VendoredEngineVersion: Equatable, Sendable {
    let sqliteVersion: String
    let sqliteVersionNumber: Int32
    let cipherVersion: String

    enum LoadError: Error, Equatable, CustomStringConvertible {
        case missingDefine(name: String, file: String)
        case notAnInt32(name: String, value: String, file: String)

        var description: String {
            switch self {
            case let .missingDefine(name, file):
                "#define \(name) not found in \(file)"
            case let .notAnInt32(name, value, file):
                "#define \(name) in \(file) is \(value), not an Int32"
            }
        }
    }

    static func load() throws -> VendoredEngineVersion {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/SQLCipher", isDirectory: true)
        let header = sources.appendingPathComponent("include/sqlite3.h")
        let amalgamation = sources.appendingPathComponent("sqlite3.c")

        let headerDefines = try Defines(
            ["SQLITE_VERSION", "SQLITE_VERSION_NUMBER"], in: header)
        let cipherDefines = try Defines(
            ["CIPHER_VERSION_NUMBER", "CIPHER_VERSION_BUILD"], in: amalgamation)

        let numberText = try headerDefines.value("SQLITE_VERSION_NUMBER")
        guard let number = Int32(numberText) else {
            throw LoadError.notAnInt32(
                name: "SQLITE_VERSION_NUMBER", value: numberText, file: header.path)
        }
        let cipherNumber = try cipherDefines.value("CIPHER_VERSION_NUMBER")
        let cipherBuild = try cipherDefines.value("CIPHER_VERSION_BUILD")
        return VendoredEngineVersion(
            sqliteVersion: try headerDefines.value("SQLITE_VERSION")
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"")),
            sqliteVersionNumber: number,
            cipherVersion: "\(cipherNumber) \(cipherBuild)"
        )
    }
}

private struct Defines {
    let file: String
    let values: [String: String]

    init(_ names: Set<String>, in url: URL) throws {
        let directive = Array("#define".utf8)
        var found: [String: String] = [:]
        for line in try Data(contentsOf: url).split(separator: UInt8(ascii: "\n"))
        where line.starts(with: directive) {
            let tokens = String(decoding: line, as: UTF8.self)
                .split(whereSeparator: \.isWhitespace)
            guard tokens.count > 2, tokens[0] == "#define" else { continue }
            let name = String(tokens[1])
            guard names.contains(name), found[name] == nil else { continue }
            found[name] = tokens.dropFirst(2).joined(separator: " ")
        }
        file = url.path
        values = found
    }

    func value(_ name: String) throws -> String {
        guard let value = values[name] else {
            throw VendoredEngineVersion.LoadError.missingDefine(name: name, file: file)
        }
        return value
    }
}
