import Foundation

public indirect enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
            return
        }
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
            return
        }
        if let value = try? container.decode(Double.self) {
            self = .number(value)
            return
        }
        if let value = try? container.decode(String.self) {
            self = .string(value)
            return
        }
        if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
            return
        }
        if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
            return
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "unsupported JSON value"
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .number(let value):
            if let intValue = value.exactJSONInt {
                try container.encode(intValue)
            } else {
                try container.encode(value)
            }
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var numberValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    func intValue() -> Int? {
        guard let numberValue else { return nil }
        return numberValue.exactJSONInt
    }

    func compactJSON() -> String {
        let object = foundationObject()
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.sortedKeys, .withoutEscapingSlashes]
              ),
              let text = String(data: data, encoding: .utf8) else {
            return #"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"encode error"}}"#
        }
        return text.filter { $0 != "\n" && $0 != "\r" }
    }

    static func parse(_ text: String) -> JSONValue? {
        guard let data = text.data(using: .utf8) else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        return JSONValue(foundation: object)
    }

    init(foundation any: Any) {
        if any is NSNull {
            self = .null
            return
        }
        if let number = any as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else {
                self = .number(number.doubleValue)
            }
            return
        }
        if let value = any as? String {
            self = .string(value)
            return
        }
        if let value = any as? [Any] {
            self = .array(value.map { JSONValue(foundation: $0) })
            return
        }
        if let value = any as? [String: Any] {
            self = .object(value.mapValues { JSONValue(foundation: $0) })
            return
        }
        self = .null
    }

    func foundationObject() -> Any {
        switch self {
        case .null:
            return NSNull()
        case .bool(let value):
            return value
        case .number(let value):
            if let intValue = value.exactJSONInt {
                return intValue
            }
            return value
        case .string(let value):
            return value
        case .array(let value):
            return value.map { $0.foundationObject() }
        case .object(let value):
            return value.mapValues { $0.foundationObject() }
        }
    }
}

public struct RPCRequest: Equatable, Sendable {
    public let id: JSONValue?
    public let method: String
    public let params: [String: JSONValue]

    public init(id: JSONValue?, method: String, params: [String: JSONValue]) {
        self.id = id
        self.method = method
        self.params = params
    }
}

struct JSONRPCParseError: Error {
    let message: String
}

public func parseLine(_ line: String) throws -> RPCRequest {
    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let data = trimmed.data(using: .utf8) else {
        throw JSONRPCParseError(message: "line is not utf-8")
    }
    let parsed: Any
    do {
        parsed = try JSONSerialization.jsonObject(with: data)
    } catch {
        throw JSONRPCParseError(message: "invalid json")
    }
    guard let object = parsed as? [String: Any] else {
        throw JSONRPCParseError(message: "request must be a json object")
    }
    guard (object["jsonrpc"] as? String) == "2.0" else {
        throw JSONRPCParseError(message: "jsonrpc must be 2.0")
    }
    guard let method = object["method"] as? String, !method.isEmpty else {
        throw JSONRPCParseError(message: "missing method")
    }

    let id: JSONValue?
    if let rawID = object["id"] {
        id = JSONValue(foundation: rawID)
    } else {
        id = nil
    }

    let params: [String: JSONValue]
    if let rawParams = object["params"] {
        if rawParams is NSNull {
            params = [:]
        } else if let dictionary = rawParams as? [String: Any] {
            params = dictionary.mapValues { JSONValue(foundation: $0) }
        } else {
            throw JSONRPCParseError(message: "params must be an object")
        }
    } else {
        params = [:]
    }
    return RPCRequest(id: id, method: method, params: params)
}

public func encodeResult(id: JSONValue, _ result: JSONValue) -> String {
    JSONValue.object([
        "jsonrpc": .string("2.0"),
        "id": id,
        "result": result,
    ]).compactJSON()
}

public func encodeError(id: JSONValue?, code: Int, message: String) -> String {
    JSONValue.object([
        "jsonrpc": .string("2.0"),
        "id": id ?? .null,
        "error": .object([
            "code": .number(Double(code)),
            "message": .string(message),
        ]),
    ]).compactJSON()
}

private extension Double {
    var exactJSONInt: Int? {
        guard isFinite, rounded() == self else { return nil }
        guard self >= -9_007_199_254_740_992, self <= 9_007_199_254_740_992 else { return nil }
        return Int(self)
    }
}
