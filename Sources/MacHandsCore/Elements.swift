import Foundation

/// One accessibility element as `observe` reports it. Coordinates are screenshot pixels.
public struct ElementItem: Codable, Equatable, Sendable {
    public var id: Int
    public var role: String
    public var title: String
    public var description: String
    public var value: String?
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public var enabled: Bool
    public var focused: Bool

    public init(
        id: Int,
        role: String,
        title: String,
        description: String,
        value: String?,
        x: Double,
        y: Double,
        w: Double,
        h: Double,
        enabled: Bool,
        focused: Bool
    ) {
        self.id = id
        self.role = role
        self.title = title
        self.description = description
        self.value = value
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.enabled = enabled
        self.focused = focused
    }
}

/// Longest `value` sent to the client (characters).
public let elementValueLimit = 200

/// JSON array of elements sorted by id: no `value` for `AXSecureTextField`, values cut to 200
/// characters, at most `max` items, then `{"truncated":true}` when items were left out or the walk was `cut`.
public func encodeElements(_ items: [ElementItem], max: Int, cut: Bool = false) -> String {
    let sorted = items.sorted { $0.id < $1.id }
    var entries: [ElementEntry] = sorted.prefix(Swift.max(0, max)).map { item in
        var copy = item
        if copy.role == "AXSecureTextField" {
            copy.value = nil
        } else if let value = copy.value, value.count > elementValueLimit {
            copy.value = String(value.prefix(elementValueLimit))
        }
        return .item(copy)
    }
    if sorted.count > max || cut {
        entries.append(.truncated)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(entries), let text = String(data: data, encoding: .utf8) else {
        return "[]"
    }
    return text
}

private enum ElementEntry: Encodable {
    case item(ElementItem)
    case truncated

    private enum Key: String, CodingKey {
        case truncated
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .item(let item):
            try item.encode(to: encoder)
        case .truncated:
            var container = encoder.container(keyedBy: Key.self)
            try container.encode(true, forKey: .truncated)
        }
    }
}
