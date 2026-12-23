import CryptoKit
import Foundation

/// A JSON value whose bytes do not depend on hash seeds, insertion order or
/// the process. Integers keep their exact text; other numbers are read as
/// `Double` and written in its shortest exact form.
public indirect enum JSONNode: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(String)
    case string(String)
    case array([JSONNode])
    case object([String: JSONNode])

    public subscript(key: String) -> JSONNode? {
        if case .object(let members) = self { return members[key] }
        return nil
    }

    public var arrayValue: [JSONNode]? {
        if case .array(let items) = self { return items }
        return nil
    }

    public var stringValue: String? {
        if case .string(let text) = self { return text }
        return nil
    }

    public var intValue: Int? {
        if case .number(let text) = self { return Int(text) }
        return nil
    }

    /// Exact: text compares byte for byte (UTF-8), so two spellings Swift's
    /// `String ==` treats as canonically equivalent still differ.
    public static func == (lhs: JSONNode, rhs: JSONNode) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): true
        case (.bool(let a), .bool(let b)): a == b
        case (.number(let a), .number(let b)): a.utf8.elementsEqual(b.utf8)
        case (.string(let a), .string(let b)): a.utf8.elementsEqual(b.utf8)
        case (.array(let a), .array(let b)): a.count == b.count && zip(a, b).allSatisfy { $0 == $1 }
        case (.object(let a), .object(let b)):
            a.count == b.count && zip(Self.ordered(a), Self.ordered(b)).allSatisfy { x, y in
                x.key.utf8.elementsEqual(y.key.utf8) && x.value == y.value
            }
        default: false
        }
    }

    private static func ordered(_ members: [String: JSONNode]) -> [(key: String, value: JSONNode)] {
        members.sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
    }

    /// The members of two objects paired by their exact UTF-8 key bytes, in
    /// byte order, so keys Swift's `String ==` would merge stay apart.
    static func pairs(_ a: [String: JSONNode], _ b: [String: JSONNode]) -> [(key: String, a: JSONNode?, b: JSONNode?)] {
        var merged: [[UInt8]: (key: String, a: JSONNode?, b: JSONNode?)] = [:]
        for (key, value) in a { merged[Array(key.utf8), default: (key: key, a: nil, b: nil)].a = value }
        for (key, value) in b { merged[Array(key.utf8), default: (key: key, a: nil, b: nil)].b = value }
        return merged.sorted { $0.key.lexicographicallyPrecedes($1.key) }.map(\.value)
    }

    /// Follow a dotted path of object keys, e.g. `player.credits`.
    public func value(at path: String) -> JSONNode? {
        var node: JSONNode? = self
        for key in path.split(separator: ".") { node = node?[String(key)] }
        return node
    }
}

/// Decodes any JSON document generically, keeping integers exact.
extension JSONNode: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .number(String(value))
        } else if let value = try? container.decode(UInt64.self) {
            self = .number(String(value))
        } else if let value = try? container.decode(Double.self) {
            self = .number(try CanonicalJSON.numberText(value, path: decoder.codingPath))
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONNode].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONNode].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        // Written by `CanonicalJSON.serialize`; this path keeps the shape for
        // an ordinary encoder.
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let text):
            if let value = Int64(text) { try container.encode(value) }
            else if let value = UInt64(text) { try container.encode(value) }
            else if let value = Double(text) { try container.encode(value) }
            else { throw EncodingError.invalidValue(text, .init(codingPath: encoder.codingPath, debugDescription: "Not a number.")) }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

/// Canonical JSON for replay files, digests and comparisons.
///
/// `.decodable` writes exactly the shapes `JSONEncoder` writes, so
/// `JSONDecoder` reads the result back into the same engine values, but it
/// sorts object keys, set elements and the key/value pairs of dictionaries
/// that `JSONEncoder` would write as arrays in hash order.
///
/// `.readable` writes those dictionaries as objects keyed by the key's own
/// string (or its compact JSON), for digests and path-level differences.
/// It is never decoded back into engine values.
public enum CanonicalJSON {
    public enum Mode: Sendable { case decodable, readable }

    public static func node<T: Encodable>(_ value: T, mode: Mode) throws -> JSONNode {
        try NodeEncoder(mode: mode, codingPath: []).box(value)
    }

    public static func data<T: Encodable>(_ value: T, mode: Mode = .decodable, pretty: Bool = true) throws -> Data {
        Data(serialize(try node(value, mode: mode), pretty: pretty).utf8)
    }

    public static func digest(_ node: JSONNode) -> String {
        SHA256.hash(data: Data(serialize(node, pretty: false).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public static func digest<T: Encodable>(_ value: T) throws -> String {
        digest(try node(value, mode: .readable))
    }

    /// Byte order of UTF-8, independent of locale and Unicode normalization.
    static func ordered(_ a: String, _ b: String) -> Bool {
        a.utf8.lexicographicallyPrecedes(b.utf8)
    }

    public static func serialize(_ node: JSONNode, pretty: Bool) -> String {
        var out = ""
        write(node, into: &out, pretty: pretty, depth: 0)
        if pretty { out += "\n" }
        return out
    }

    private static func write(_ node: JSONNode, into out: inout String, pretty: Bool, depth: Int) {
        let indent = pretty ? String(repeating: "  ", count: depth + 1) : ""
        let closing = pretty ? String(repeating: "  ", count: depth) : ""
        let newline = pretty ? "\n" : ""
        switch node {
        case .null: out += "null"
        case .bool(let value): out += value ? "true" : "false"
        case .number(let text): out += text
        case .string(let text): quote(text, into: &out)
        case .array(let items):
            guard !items.isEmpty else { out += "[]"; return }
            out += "[" + newline
            for (index, item) in items.enumerated() {
                out += indent
                write(item, into: &out, pretty: pretty, depth: depth + 1)
                out += (index == items.count - 1 ? "" : ",") + newline
            }
            out += closing + "]"
        case .object(let members):
            guard !members.isEmpty else { out += "{}"; return }
            out += "{" + newline
            let keys = members.keys.sorted(by: ordered)
            for (index, key) in keys.enumerated() {
                out += indent
                quote(key, into: &out)
                out += pretty ? ": " : ":"
                write(members[key]!, into: &out, pretty: pretty, depth: depth + 1)
                out += (index == keys.count - 1 ? "" : ",") + newline
            }
            out += closing + "}"
        }
    }

    private static func quote(_ text: String, into out: inout String) {
        out += "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20:
                out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
    }

    /// Integral values that fit `Int64` or `UInt64` are written as integers,
    /// everything else as Swift's shortest round-tripping text, so a value
    /// reads back (see `JSONNode.init(from:)`) to the same text. Negative
    /// zero is written as `0`: digests treat it like positive zero, as
    /// `==` does. Non-finite values are refused, as `JSONEncoder` refuses them.
    static func numberText(_ value: Double, path: [CodingKey]) throws -> String {
        guard value.isFinite else {
            throw EncodingError.invalidValue(value, .init(codingPath: path, debugDescription: "Non-finite number."))
        }
        if value.rounded(.towardZero) == value {
            if value >= -9.223_372_036_854_775_808e18, value < 9.223_372_036_854_775_808e18 { return String(Int64(value)) }
            if value > 0, value < 1.844_674_407_370_955_161_6e19 { return String(UInt64(value)) }
        }
        return "\(value)"
    }
}

// MARK: - Unordered collections

/// Dictionaries and sets encode in hash order, which differs per process.
private protocol UnorderedPairs {}
private protocol UnorderedElements {}
extension Dictionary: UnorderedPairs {}
extension Set: UnorderedElements {}

// MARK: - Encoder

/// Mutable tree built while a value encodes itself. Members and items are
/// mutated in place, so large containers stay linear to build.
private final class NodeRef {
    /// `unclaimed` is a slot no container has written yet, e.g. a super
    /// encoder: the first container request decides its shape.
    enum Kind { case unclaimed, value, object, array }

    var kind: Kind
    var value: JSONNode = .null
    var members: [String: NodeRef] = [:]
    var items: [NodeRef] = []

    init(_ kind: Kind) { self.kind = kind }
    init(value: JSONNode) { kind = .value; self.value = value }

    func materialize() -> JSONNode {
        switch kind {
        case .unclaimed: .object([:])
        case .value: value
        case .object: .object(members.mapValues { $0.materialize() })
        case .array: .array(items.map { $0.materialize() })
        }
    }
}

private struct IndexKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init(_ index: Int) { stringValue = "Index \(index)"; intValue = index }
    init?(stringValue: String) { self.stringValue = stringValue; intValue = nil }
    init?(intValue: Int) { self.init(intValue) }
}

private final class NodeEncoder: Encoder {
    let mode: CanonicalJSON.Mode
    let codingPath: [CodingKey]
    var userInfo: [CodingUserInfoKey: Any] { [:] }
    /// Set by the first container request. Nil means nothing was encoded.
    var root: NodeRef?

    init(mode: CanonicalJSON.Mode, codingPath: [CodingKey], root: NodeRef? = nil) {
        self.mode = mode
        self.codingPath = codingPath
        self.root = root
    }

    func result() -> JSONNode {
        root?.materialize() ?? .object([:])
    }

    private func claim(_ kind: NodeRef.Kind) -> NodeRef {
        let ref = root ?? NodeRef(kind)
        root = ref
        if ref.kind == .unclaimed || ref.kind == .value { ref.kind = kind }
        return ref
    }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        KeyedEncodingContainer(KeyedNodeContainer<Key>(encoder: self, ref: claim(.object), codingPath: codingPath))
    }

    func unkeyedContainer() -> UnkeyedEncodingContainer {
        UnkeyedNodeContainer(encoder: self, ref: claim(.array), codingPath: codingPath)
    }

    func singleValueContainer() -> SingleValueEncodingContainer {
        SingleNodeContainer(encoder: self, codingPath: codingPath)
    }

    /// Encode one nested value at `path`, with JSONEncoder's special cases.
    func box<T: Encodable>(_ value: T, at path: [CodingKey]? = nil) throws -> JSONNode {
        let path = path ?? codingPath
        if let data = value as? Data { return .string(data.base64EncodedString()) }
        if let url = value as? URL { return .string(url.absoluteString) }
        if let decimal = value as? Decimal {
            guard decimal.isFinite else {
                throw EncodingError.invalidValue(decimal, .init(codingPath: path, debugDescription: "Non-finite number."))
            }
            return .number(decimal.description)
        }
        if let number = value as? Double { return .number(try CanonicalJSON.numberText(number, path: path)) }
        if let number = value as? Float { return .number(try CanonicalJSON.numberText(Double(number), path: path)) }
        let nested = NodeEncoder(mode: mode, codingPath: path)
        try value.encode(to: nested)
        let node = nested.result()
        if value is UnorderedElements, case .array(let items) = node {
            return .array(items.sorted { CanonicalJSON.ordered(Self.key($0), Self.key($1)) })
        }
        if value is UnorderedPairs, case .array(let items) = node {
            return try pairs(items, path: path)
        }
        return node
    }

    private static func key(_ node: JSONNode) -> String {
        CanonicalJSON.serialize(node, pretty: false)
    }

    /// `JSONEncoder` writes a dictionary whose keys are not strings or ints
    /// as `[key, value, key, value…]` in hash order.
    private func pairs(_ items: [JSONNode], path: [CodingKey]) throws -> JSONNode {
        guard items.count.isMultiple(of: 2) else {
            throw EncodingError.invalidValue(items, .init(codingPath: path, debugDescription: "Unpaired dictionary entries."))
        }
        let entries = stride(from: 0, to: items.count, by: 2).map { (key: items[$0], value: items[$0 + 1]) }
        switch mode {
        case .decodable:
            let sorted = entries.sorted { CanonicalJSON.ordered(Self.key($0.key), Self.key($1.key)) }
            return .array(sorted.flatMap { [$0.key, $0.value] })
        case .readable:
            var members: [String: JSONNode] = [:]
            for entry in entries {
                let name = entry.key.stringValue ?? Self.key(entry.key)
                guard members.updateValue(entry.value, forKey: name) == nil else {
                    throw EncodingError.invalidValue(name, .init(codingPath: path, debugDescription: "Two dictionary keys encode alike."))
                }
            }
            return .object(members)
        }
    }
}

private struct KeyedNodeContainer<Key: CodingKey>: KeyedEncodingContainerProtocol {
    let encoder: NodeEncoder
    let ref: NodeRef
    let codingPath: [CodingKey]

    private func set(_ node: NodeRef, for key: Key) { ref.members[key.stringValue] = node }
    private func put(_ node: JSONNode, for key: Key) { set(NodeRef(value: node), for: key) }

    mutating func encodeNil(forKey key: Key) throws { put(.null, for: key) }
    mutating func encode(_ value: Bool, forKey key: Key) throws { put(.bool(value), for: key) }
    mutating func encode(_ value: String, forKey key: Key) throws { put(.string(value), for: key) }
    mutating func encode(_ value: Double, forKey key: Key) throws {
        put(.number(try CanonicalJSON.numberText(value, path: codingPath + [key])), for: key)
    }
    mutating func encode(_ value: Float, forKey key: Key) throws {
        put(.number(try CanonicalJSON.numberText(Double(value), path: codingPath + [key])), for: key)
    }
    mutating func encode(_ value: Int, forKey key: Key) throws { put(.number(String(value)), for: key) }
    mutating func encode(_ value: Int8, forKey key: Key) throws { put(.number(String(value)), for: key) }
    mutating func encode(_ value: Int16, forKey key: Key) throws { put(.number(String(value)), for: key) }
    mutating func encode(_ value: Int32, forKey key: Key) throws { put(.number(String(value)), for: key) }
    mutating func encode(_ value: Int64, forKey key: Key) throws { put(.number(String(value)), for: key) }
    mutating func encode(_ value: UInt, forKey key: Key) throws { put(.number(String(value)), for: key) }
    mutating func encode(_ value: UInt8, forKey key: Key) throws { put(.number(String(value)), for: key) }
    mutating func encode(_ value: UInt16, forKey key: Key) throws { put(.number(String(value)), for: key) }
    mutating func encode(_ value: UInt32, forKey key: Key) throws { put(.number(String(value)), for: key) }
    mutating func encode(_ value: UInt64, forKey key: Key) throws { put(.number(String(value)), for: key) }
    mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws {
        put(try encoder.box(value, at: codingPath + [key]), for: key)
    }

    mutating func nestedContainer<NestedKey: CodingKey>(
        keyedBy keyType: NestedKey.Type, forKey key: Key
    ) -> KeyedEncodingContainer<NestedKey> {
        let child = NodeRef(.object)
        set(child, for: key)
        return KeyedEncodingContainer(KeyedNodeContainer<NestedKey>(encoder: encoder, ref: child, codingPath: codingPath + [key]))
    }

    mutating func nestedUnkeyedContainer(forKey key: Key) -> UnkeyedEncodingContainer {
        let child = NodeRef(.array)
        set(child, for: key)
        return UnkeyedNodeContainer(encoder: encoder, ref: child, codingPath: codingPath + [key])
    }

    mutating func superEncoder() -> Encoder {
        let child = NodeRef(.unclaimed)
        ref.members["super"] = child
        return NodeEncoder(mode: encoder.mode, codingPath: codingPath + [IndexKey(stringValue: "super")!], root: child)
    }

    mutating func superEncoder(forKey key: Key) -> Encoder {
        let child = NodeRef(.unclaimed)
        set(child, for: key)
        return NodeEncoder(mode: encoder.mode, codingPath: codingPath + [key], root: child)
    }
}

private struct UnkeyedNodeContainer: UnkeyedEncodingContainer {
    let encoder: NodeEncoder
    let ref: NodeRef
    let codingPath: [CodingKey]

    var count: Int { ref.items.count }

    private func append(_ node: NodeRef) { ref.items.append(node) }
    private func put(_ node: JSONNode) { append(NodeRef(value: node)) }
    private var nextPath: [CodingKey] { codingPath + [IndexKey(count)] }

    mutating func encodeNil() throws { put(.null) }
    mutating func encode(_ value: Bool) throws { put(.bool(value)) }
    mutating func encode(_ value: String) throws { put(.string(value)) }
    mutating func encode(_ value: Double) throws { put(.number(try CanonicalJSON.numberText(value, path: nextPath))) }
    mutating func encode(_ value: Float) throws { put(.number(try CanonicalJSON.numberText(Double(value), path: nextPath))) }
    mutating func encode(_ value: Int) throws { put(.number(String(value))) }
    mutating func encode(_ value: Int8) throws { put(.number(String(value))) }
    mutating func encode(_ value: Int16) throws { put(.number(String(value))) }
    mutating func encode(_ value: Int32) throws { put(.number(String(value))) }
    mutating func encode(_ value: Int64) throws { put(.number(String(value))) }
    mutating func encode(_ value: UInt) throws { put(.number(String(value))) }
    mutating func encode(_ value: UInt8) throws { put(.number(String(value))) }
    mutating func encode(_ value: UInt16) throws { put(.number(String(value))) }
    mutating func encode(_ value: UInt32) throws { put(.number(String(value))) }
    mutating func encode(_ value: UInt64) throws { put(.number(String(value))) }
    mutating func encode<T: Encodable>(_ value: T) throws { put(try encoder.box(value, at: nextPath)) }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy keyType: NestedKey.Type) -> KeyedEncodingContainer<NestedKey> {
        let path = nextPath
        let child = NodeRef(.object)
        append(child)
        return KeyedEncodingContainer(KeyedNodeContainer<NestedKey>(encoder: encoder, ref: child, codingPath: path))
    }

    mutating func nestedUnkeyedContainer() -> UnkeyedEncodingContainer {
        let path = nextPath
        let child = NodeRef(.array)
        append(child)
        return UnkeyedNodeContainer(encoder: encoder, ref: child, codingPath: path)
    }

    mutating func superEncoder() -> Encoder {
        let path = nextPath
        let child = NodeRef(.unclaimed)
        append(child)
        return NodeEncoder(mode: encoder.mode, codingPath: path, root: child)
    }
}

private struct SingleNodeContainer: SingleValueEncodingContainer {
    let encoder: NodeEncoder
    let codingPath: [CodingKey]

    private func put(_ node: JSONNode) {
        let ref = encoder.root ?? NodeRef(.value)
        ref.kind = .value
        ref.value = node
        encoder.root = ref
    }

    mutating func encodeNil() throws { put(.null) }
    mutating func encode(_ value: Bool) throws { put(.bool(value)) }
    mutating func encode(_ value: String) throws { put(.string(value)) }
    mutating func encode(_ value: Double) throws { put(.number(try CanonicalJSON.numberText(value, path: codingPath))) }
    mutating func encode(_ value: Float) throws { put(.number(try CanonicalJSON.numberText(Double(value), path: codingPath))) }
    mutating func encode(_ value: Int) throws { put(.number(String(value))) }
    mutating func encode(_ value: Int8) throws { put(.number(String(value))) }
    mutating func encode(_ value: Int16) throws { put(.number(String(value))) }
    mutating func encode(_ value: Int32) throws { put(.number(String(value))) }
    mutating func encode(_ value: Int64) throws { put(.number(String(value))) }
    mutating func encode(_ value: UInt) throws { put(.number(String(value))) }
    mutating func encode(_ value: UInt8) throws { put(.number(String(value))) }
    mutating func encode(_ value: UInt16) throws { put(.number(String(value))) }
    mutating func encode(_ value: UInt32) throws { put(.number(String(value))) }
    mutating func encode(_ value: UInt64) throws { put(.number(String(value))) }
    mutating func encode<T: Encodable>(_ value: T) throws { put(try encoder.box(value, at: codingPath)) }
}
