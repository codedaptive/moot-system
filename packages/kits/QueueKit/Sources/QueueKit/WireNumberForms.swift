// WireNumberForms.swift
//
// The number forms of one JSON document by position, built by the strict pre-scan.

import Foundation

/// The numbers of one JSON document, by position: for each value that is a
/// container or a number, the first occurrence at its coding path. Built by
/// `WireJSONScan.scan(_:)`, handed to one JSONDecoder call through its
/// `userInfo`, and read by `CodableValue.init(from:)`.
///
/// `@unchecked Sendable`: `userInfo` values must be Sendable. An instance is
/// created for one `decode` call, which runs synchronously on one thread, and
/// is never shared; its lookup cache is mutated only during that call.
final class WireNumberForms: @unchecked Sendable {
    /// The `userInfo` key `CodableValue` reads the forms from.
    static let userInfoKey = CodingUserInfoKey(rawValue: "QueueKit.wireNumberForms")!

    enum Member: Hashable {
        case key(String)
        case index(Int)
    }

    struct Edge: Hashable {
        let parent: Int
        let member: Member
    }

    enum Slot {
        /// A container, by node id.
        case container(Int)
        /// A number; `text` is nil when it was written as an integer, else
        /// the number as written.
        case number(text: String?)
    }

    /// How many values the map holds (containers, fractional numbers, numbers
    /// that are object members).
    var recordedCount: Int { slots.count }

    /// The node id of the root container, nil when the root is a scalar.
    let root: Int?
    /// Whether each node id is an array (else an object).
    let isArray: [Bool]
    /// The first value recorded at each edge: containers, fractional numbers,
    /// and numbers that are object members. Strings, literals, and integral
    /// array elements are not recorded; an unrecorded number reads as
    /// written-as-integer.
    let slots: [Edge: Slot]

    /// The containers resolved by the previous lookup, root first.
    private var cache: [(member: Member, node: Int)] = []

    /// The document itself when it is a bare number (a `CodableValue` decoded
    /// at the root, coding path empty).
    let rootNumber: Slot?

    init(root: Int?, rootNumber: Slot?, isArray: [Bool], slots: [Edge: Slot]) {
        self.root = root
        self.rootNumber = rootNumber
        self.isArray = isArray
        self.slots = slots
    }

    private func member(_ key: CodingKey, under parent: Int) -> Member {
        // The parent's kind decides how a key reads: a dictionary key "0"
        // also carries intValue 0, an array index carries stringValue
        // "Index 0", so neither field alone is unambiguous.
        isArray[parent] ? .index(key.intValue ?? -1) : .key(key.stringValue)
    }

    /// The slot at `path`, or nil when nothing was recorded there.
    func slot(at path: [CodingKey]) -> Slot? {
        guard let leaf = path.last else { return rootNumber }
        guard var node = root else { return nil }
        let containers = path.dropLast()
        var depth = 0
        // Reuse the prefix the previous lookup resolved.
        while depth < containers.count, depth < cache.count,
              cache[depth].member == member(containers[containers.startIndex + depth], under: node) {
            node = cache[depth].node
            depth += 1
        }
        cache.removeSubrange(depth...)
        while depth < containers.count {
            let m = member(containers[containers.startIndex + depth], under: node)
            guard case .container(let child)? = slots[Edge(parent: node, member: m)] else { return nil }
            cache.append((m, child))
            node = child
            depth += 1
        }
        return slots[Edge(parent: node, member: member(leaf, under: node))]
    }

    /// False when the number at `path` was written with a fraction or an
    /// exponent; true when it was written as an integer or is unknown.
    func writtenAsInteger(at path: [CodingKey]) -> Bool {
        if case .number(text: .some)? = slot(at: path) { return false }
        return true
    }

    /// The text of the number at `path` when it was written with a fraction
    /// or an exponent.
    func fractionalText(at path: [CodingKey]) -> String? {
        if case .number(let text?)? = slot(at: path) { return text }
        return nil
    }
}
