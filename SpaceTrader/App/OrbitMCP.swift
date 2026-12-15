#if os(macOS)
import Foundation

/// This entry point runs before SwiftUI constructs a GameStore. It can
/// advertise capabilities with the game closed but has no save repository.
enum OrbitMCP {
    typealias Object = [String: Any]
    static let current = "2026-07-28"
    static let legacy = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let versionKey = "io.modelcontextprotocol/protocolVersion"
    private static let server = ["name": "orbit", "title": "Orbit · System Wire", "version": "1.0.0"]

    static func run() {
        // Read bounded UTF-8 lines. A malformed frame must not poison the
        // following request or write diagnostics to the protocol stream.
        var line = Data(), oversized = false
        func deliver() -> Bool {
            let output = oversized ? failure(nil, -32600, "Request too large") : reply(line)
            guard let output else { return true }
            do { try FileHandle.standardOutput.write(contentsOf: output + [10]); return true }
            catch { return false }
        }
        while true {
            let chunk = FileHandle.standardInput.availableData
            if chunk.isEmpty {
                if !line.isEmpty || oversized { _ = deliver() }
                return
            }
            for byte in chunk {
                if byte == 10 {
                    guard autoreleasepool(invoking: deliver) else { return }
                    line.removeAll(keepingCapacity: true)
                    oversized = false
                } else if line.count < WireSocket.limit {
                    line.append(byte)
                } else { oversized = true }
            }
        }
    }

    static func encode(_ object: Object) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys])) ?? Data()
    }

    static func toolError(_ message: String) -> Data {
        encode(["isError": true, "content": [["type": "text", "text": message]]])
    }

    static func toolResult(_ object: Object) -> Data {
        let json = String(decoding: encode(object), as: UTF8.self)
        return encode(["content": [["type": "text", "text": json]], "structuredContent": object])
    }

    static func object(_ value: some Encodable) throws -> Object {
        let data = try JSONEncoder().encode(value)
        guard let payload = try JSONSerialization.jsonObject(with: data) as? Object else { throw WireSocket.Failure.truncated }
        return payload
    }

    private static func failure(_ id: Any?, _ code: Int, _ message: String, data: Object? = nil) -> Data {
        var error: Object = ["code": code, "message": message]
        error["data"] = data
        return encode(["jsonrpc": "2.0", "id": id ?? NSNull(), "error": error])
    }

    static func reply(_ line: Data, call: (Data) throws -> Data = { try WireSocket.call($0) }) -> Data? {
        guard let json = try? JSONSerialization.jsonObject(with: line, options: .fragmentsAllowed) else {
            return failure(nil, -32700, "Parse error")
        }
        guard let request = json as? Object, request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else { return failure(nil, -32600, "Invalid request") }
        guard let id = request["id"] else { return nil }
        guard id is String || (id as? NSNumber).map({ CFGetTypeID($0) != CFBooleanGetTypeID() }) == true else {
            return failure(nil, -32600, "Invalid request ID")
        }
        guard let params = (request["params"] ?? Object()) as? Object else {
            return failure(id, -32602, "Expected an object of parameters")
        }
        let version = (params["_meta"] as? Object)?[versionKey] as? String
        let supported = [current] + legacy
        if let version, !supported.contains(version) {
            return failure(id, -32022, "Unsupported protocol version", data: ["requested": version, "supported": supported])
        }
        var result: Object
        switch method {
        case "server/discover":
            result = ["supportedVersions": supported, "capabilities": ["tools": Object()],
                      "_meta": ["io.modelcontextprotocol/serverInfo": server]]
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            result = ["serverInfo": server, "capabilities": ["tools": Object()],
                      "protocolVersion": legacy.contains(requested) ? requested : legacy[0]]
        case "ping": result = [:]
        case "tools/list": result = ["tools": WireTool.allCases.map(\.schema)]
        case "tools/call":
            guard let name = params["name"] as? String, WireTool(rawValue: name) != nil,
                  let args = (params["arguments"] ?? Object()) as? Object else {
                return failure(id, -32602, "Unknown Orbit tool or invalid arguments")
            }
            do {
                let response = try call(encode(["name": name, "arguments": args]))
                guard let value = try JSONSerialization.jsonObject(with: response) as? Object else {
                    throw WireSocket.Failure.truncated
                }
                result = value
            } catch {
                result = ["isError": true, "content": [["type": "text", "text": error.localizedDescription]]]
            }
        default: return failure(id, -32601, "Method not found")
        }
        if version == current || method == "server/discover" { result["resultType"] = "complete" }
        return encode(["jsonrpc": "2.0", "id": id, "result": result])
    }
}
#endif
