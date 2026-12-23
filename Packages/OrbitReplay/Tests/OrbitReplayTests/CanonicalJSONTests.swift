import Foundation
import Testing
@testable import OrbitReplay

private struct Key: Codable, Hashable { var name: String }
private struct Box: Codable, Equatable {
    var byKey: [Key: Int]
    var tags: Set<String>
    var blob: Data
    var ratio: Double
    var whole: Double
    var big: UInt64
    var optional: Int?
}

struct CanonicalJSONTests {
    private func box(order: [String]) -> Box {
        var byKey: [Key: Int] = [:]
        for (index, name) in order.enumerated() { byKey[Key(name: name)] = index * 0 + name.count }
        var tags = Set<String>(minimumCapacity: order.count * 8)
        for name in order.reversed() { tags.insert(name) }
        return Box(byKey: byKey, tags: tags, blob: Data([0, 1, 254, 255]), ratio: 0.1, whole: 3, big: .max, optional: nil)
    }

    @Test func dictionariesAndSetsEncodeIdenticallyWhateverTheirHashOrder() throws {
        let names = (0..<64).map { "station.\($0)" }
        let a = try CanonicalJSON.data(box(order: names))
        let b = try CanonicalJSON.data(box(order: names.reversed()))
        #expect(a == b)
        // JSONEncoder's own shape is kept, so JSONDecoder reads it back.
        #expect(try JSONDecoder().decode(Box.self, from: a) == box(order: names))
    }

    @Test func readableModeKeysDictionariesByTheirKeyAndNeverDecodesBack() throws {
        let node = try CanonicalJSON.node(box(order: ["b", "a"]), mode: .readable)
        #expect(node["byKey"] == .object(["{\"name\":\"a\"}": .number("1"), "{\"name\":\"b\"}": .number("1")]))
        #expect(node["tags"] == .array([.string("a"), .string("b")]))
        #expect(node["blob"] == .string("AAH+/w=="))
        #expect(node["ratio"] == .number("0.1") && node["whole"] == .number("3"))
        #expect(node["big"] == .number("18446744073709551615"))
        #expect(node["optional"] == nil)
    }

    @Test func numbersReadBackToTheSameCanonicalText() throws {
        let data = try CanonicalJSON.data(box(order: ["x"]))
        let reread = try JSONDecoder().decode(JSONNode.self, from: data)
        #expect(reread == (try CanonicalJSON.node(box(order: ["x"]), mode: .decodable)))
        #expect(CanonicalJSON.serialize(reread, pretty: true) == String(decoding: data, as: UTF8.self))
    }

    @Test func nonFiniteNumbersAreRefusedLikeJSONEncoder() {
        var value = box(order: ["x"])
        value.ratio = .nan
        #expect(throws: EncodingError.self) { try CanonicalJSON.data(value) }
    }

    @Test func stringsEscapeControlCharactersAndKeepUnicode() throws {
        let text = "Rey “Okafor” \u{1}\n\\ ☄︎"
        let data = try CanonicalJSON.data([text], pretty: false)
        #expect(String(decoding: data, as: UTF8.self) == "[\"Rey “Okafor” \\u0001\\n\\\\ ☄︎\"]")
        #expect(try JSONDecoder().decode([String].self, from: data) == [text])
    }

    @Test func largeAndSmallDoublesReadBackToTheSameText() throws {
        let values: [Double] = [0x1p60, 1e19, 1.5e19, 1e20, -0x1p62, 1e-7, 0.1, 123.456, -0.0]
        let node = try CanonicalJSON.node(values, mode: .decodable)
        let reread = try JSONDecoder().decode(JSONNode.self, from: CanonicalJSON.data(values))
        #expect(reread == node)
        #expect(try JSONDecoder().decode([Double].self, from: CanonicalJSON.data(values)) == values)
    }

    @Test func superEncodersNestedContainersAndFoundationValuesKeepJSONEncoderShapes() throws {
        struct Base: Encodable {
            func encode(to encoder: Encoder) throws {
                var list = encoder.unkeyedContainer()
                try list.encode(1)
                var nested = list.nestedUnkeyedContainer()
                try nested.encode("x")
                var keyed = list.nestedContainer(keyedBy: Key.self)
                try keyed.encode(true, forKey: .flag)
            }
        }
        struct Derived: Encodable {
            let url = URL(string: "https://example.com/a?b=c")!
            let date = Date(timeIntervalSinceReferenceDate: 12.5)
            func encode(to encoder: Encoder) throws {
                var keyed = encoder.container(keyedBy: Key.self)
                try keyed.encode(url, forKey: .url)
                try keyed.encode(date, forKey: .date)
                try Base().encode(to: keyed.superEncoder())
                try Base().encode(to: keyed.superEncoder(forKey: .flag))
            }
        }
        enum Key: String, CodingKey { case flag, url, date }
        let ours = try JSONDecoder().decode(JSONNode.self, from: CanonicalJSON.data(Derived()))
        let theirs = try JSONDecoder().decode(JSONNode.self, from: JSONEncoder().encode(Derived()))
        #expect(ours == theirs)
        #expect(ours["super"] == .array([.number("1"), .array([.string("x")]), .object(["flag": .bool(true)])]))
    }

    @Test func textComparesByteForByte() {
        let composed = "Caf\u{E9}", decomposed = "Cafe\u{301}"
        #expect(composed == decomposed)  // Swift treats them as equal...
        #expect(JSONNode.string(composed) != .string(decomposed))  // ...a replay must not.
        #expect(JSONNode.object([composed: .null]) != .object([decomposed: .null]))
        #expect(JSONNode.object(["a": .array([.string(composed)])]) == .object(["a": .array([.string(composed)])]))
    }
}
