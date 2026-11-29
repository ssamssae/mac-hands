enum ValidatedTool: Equatable {
    case openApp(String)
    case observe(app: String, window: Int, maxElements: Int)
    case focusWindow(app: String, window: Int)
    case press(app: String, elementID: Int, snapshot: Int)
    case click(app: String, x: Double, y: Double, button: MouseButton, count: Int, snapshot: Int)
    case typeText(app: String, text: String)
    case typeSecret(app: String, source: String, key: String?)
    case key(app: String, combo: KeyCombo)
    case scroll(app: String, amount: Int)
    case waitForText(app: String, text: String, appear: Bool, timeout: Double)

    var toolName: String {
        switch self {
        case .openApp: return "open_app"
        case .observe: return "observe"
        case .focusWindow: return "focus_window"
        case .press: return "press"
        case .click: return "click"
        case .typeText: return "type_text"
        case .typeSecret: return "type_secret"
        case .key: return "key"
        case .scroll: return "scroll"
        case .waitForText: return "wait_for_text"
        }
    }

    var app: String {
        switch self {
        case .openApp(let app): return app
        case .observe(let app, _, _): return app
        case .focusWindow(let app, _): return app
        case .press(let app, _, _): return app
        case .click(let app, _, _, _, _, _): return app
        case .typeText(let app, _): return app
        case .typeSecret(let app, _, _): return app
        case .key(let app, _): return app
        case .scroll(let app, _): return app
        case .waitForText(let app, _, _, _): return app
        }
    }
}

struct UnknownToolError: Error {
    let name: String
}

enum Tools {
    static func listResult() -> JSONValue {
        .object([
            "tools": .array(specs.map { spec in
                .object([
                    "name": .string(spec.name),
                    "description": .string(spec.summary),
                    "inputSchema": spec.schema,
                ])
            }),
        ])
    }

    static func validate(name: String, arguments: [String: JSONValue]) throws -> ValidatedTool {
        switch name {
        case "open_app":
            return .openApp(try requireApp(arguments))
        case "observe":
            let window = try intArg(arguments, "window", default: 0)
            let maxElements = try intArg(arguments, "max_elements", default: 300)
            guard window >= 0 else {
                throw ToolError(code: "bad_args", message: "window must be >= 0")
            }
            guard maxElements >= 0 else {
                throw ToolError(code: "bad_args", message: "max_elements must be >= 0")
            }
            return .observe(app: try requireApp(arguments), window: window, maxElements: maxElements)
        case "focus_window":
            let window = try intArg(arguments, "window")
            guard window >= 0 else {
                throw ToolError(code: "bad_args", message: "window must be >= 0")
            }
            return .focusWindow(app: try requireApp(arguments), window: window)
        case "press":
            return .press(
                app: try requireApp(arguments),
                elementID: try intArg(arguments, "element_id"),
                snapshot: try intArg(arguments, "snapshot")
            )
        case "click":
            let count = try intArg(arguments, "count", default: 1)
            guard count >= 1 else {
                throw ToolError(code: "bad_args", message: "count must be >= 1")
            }
            return .click(
                app: try requireApp(arguments),
                x: try doubleArg(arguments, "x"),
                y: try doubleArg(arguments, "y"),
                button: try buttonArg(arguments),
                count: count,
                snapshot: try intArg(arguments, "snapshot")
            )
        case "type_text":
            return .typeText(app: try requireApp(arguments), text: try requireString(arguments, "text"))
        case "type_secret":
            // No text argument: a secret passed as text would already sit in the conversation.
            guard arguments.keys.allSatisfy(["app", "source", "key"].contains) else {
                throw ToolError(code: "bad_args",
                                message: "type_secret takes only app, source and key: put the secret in a file and pass its path as source")
            }
            let app = try requireApp(arguments)
            let source = try requireString(arguments, "source")
            guard source.hasPrefix("/") else {
                throw ToolError(code: "bad_args", message: "source must be an absolute path")
            }
            var key: String?
            if arguments["key"] != nil {
                key = try requireString(arguments, "key")
            }
            try checkSecretKeyArgument(source: source, key: key)
            return .typeSecret(app: app, source: source, key: key)
        case "key":
            let app = try requireApp(arguments)
            let combo = try requireString(arguments, "combo")
            return .key(app: app, combo: try parseKeyCombo(combo))
        case "scroll":
            return .scroll(app: try requireApp(arguments), amount: try intArg(arguments, "amount"))
        case "wait_for_text":
            let timeout = try doubleArg(arguments, "timeout_s", default: 10, maximum: 30)
            guard timeout >= 0 else {
                throw ToolError(code: "bad_args", message: "timeout_s must be >= 0")
            }
            return .waitForText(
                app: try requireApp(arguments),
                text: try requireString(arguments, "text"),
                appear: try boolArg(arguments, "appear", default: true),
                timeout: timeout
            )
        default:
            throw UnknownToolError(name: name)
        }
    }

    private static let specs: [Spec] = [
        Spec(
            name: "open_app",
            summary: "Activate an app by name or bundle id.",
            schema: objectSchema(
                properties: ["app": prop("string", "App name or bundle id.")],
                required: ["app"]
            )
        ),
        Spec(
            name: "observe",
            summary: "Return one window screenshot and its accessibility elements.",
            schema: objectSchema(
                properties: [
                    "app": prop("string", "App name or bundle id."),
                    "window": prop("integer", "Window index.", default: .number(0)),
                    "max_elements": prop("integer", "Maximum elements to return.", default: .number(300)),
                ],
                required: ["app"]
            )
        ),
        Spec(
            name: "focus_window",
            summary: "Make one window of the app its focused window so text and keys go there. Does not bring the app to the front or move the cursor. Window numbers change afterwards: observe again.",
            schema: objectSchema(
                properties: [
                    "app": prop("string", "App name or bundle id."),
                    "window": prop("integer", "Window index from observe."),
                ],
                required: ["app", "window"]
            )
        ),
        Spec(
            name: "press",
            summary: "Press an accessibility element from an observe snapshot.",
            schema: objectSchema(
                properties: [
                    "app": prop("string", "App name or bundle id."),
                    "element_id": prop("integer", "Element id from observe."),
                    "snapshot": prop("integer", "Snapshot generation from observe."),
                ],
                required: ["app", "element_id", "snapshot"]
            )
        ),
        Spec(
            name: "click",
            summary: "Click a screenshot pixel inside the target window.",
            schema: objectSchema(
                properties: [
                    "app": prop("string", "App name or bundle id."),
                    "x": prop("number", "Screenshot x pixel."),
                    "y": prop("number", "Screenshot y pixel."),
                    "button": prop(
                        "string",
                        "Mouse button.",
                        default: .string("left"),
                        enumValues: ["left", "right"]
                    ),
                    "count": prop("integer", "Click count.", default: .number(1)),
                    "snapshot": prop("integer", "Snapshot generation from observe."),
                ],
                required: ["app", "x", "y", "snapshot"]
            )
        ),
        Spec(
            name: "type_text",
            summary: "Type text into the target app. Does not use the clipboard.",
            schema: objectSchema(
                properties: [
                    "app": prop("string", "App name or bundle id."),
                    "text": prop("string", "Text to type."),
                ],
                required: ["app", "text"]
            )
        ),
        Spec(
            name: "type_secret",
            summary: "Type a password from a secret file into the focused password field of the target app. "
                + "Takes only the file's path, never the text: the server reads the file itself. "
                + "Types only into a password field (AXSecureTextField) of the last observed window; anything else is "
                + "not_password_field. It checks from the field's caret or character count that the secret went in; "
                + "if not, not_typed (clear the field before trying again). "
                + "The value is never returned or logged. The file must be inside ~/.claude/secrets "
                + "or a --secret-root folder, not a symbolic link, owned by you, mode 600 or 400, at most 64 KB, one line.",
            schema: objectSchema(
                properties: [
                    "app": prop("string", "App name or bundle id."),
                    "source": prop("string", "Absolute path of the secret file. A plain file is typed whole, minus one trailing newline."),
                    "key": prop("string", "Only for a .json file, and required there: the top-level string field to type."),
                ],
                required: ["app", "source"]
            )
        ),
        Spec(
            name: "key",
            summary: "Press a key or a modifier chord.",
            schema: objectSchema(
                properties: [
                    "app": prop("string", "App name or bundle id."),
                    "combo": prop("string", "Key chord such as cmd+k, return, or escape."),
                ],
                required: ["app", "combo"]
            )
        ),
        Spec(
            name: "scroll",
            summary: "Scroll inside the target window.",
            schema: objectSchema(
                properties: [
                    "app": prop("string", "App name or bundle id."),
                    "amount": prop("integer", "Scroll amount. Negative scrolls the other way."),
                ],
                required: ["app", "amount"]
            )
        ),
        Spec(
            name: "wait_for_text",
            summary: "Wait until text appears or disappears in the target app.",
            schema: objectSchema(
                properties: [
                    "app": prop("string", "App name or bundle id."),
                    "text": prop("string", "Text to watch for."),
                    "appear": prop("boolean", "True waits until the text appears.", default: .bool(true)),
                    "timeout_s": prop("number", "Seconds to wait.", default: .number(10), maximum: 30),
                ],
                required: ["app", "text"]
            )
        ),
    ]
}

private struct Spec {
    let name: String
    let summary: String
    let schema: JSONValue
}

private func objectSchema(properties: [String: JSONValue], required: [String]) -> JSONValue {
    .object([
        "type": .string("object"),
        "properties": .object(properties),
        "required": .array(required.map { .string($0) }),
    ])
}

private func prop(
    _ type: String,
    _ description: String,
    default defaultValue: JSONValue? = nil,
    enumValues: [String]? = nil,
    maximum: Double? = nil
) -> JSONValue {
    var fields: [String: JSONValue] = [
        "type": .string(type),
        "description": .string(description),
    ]
    if let defaultValue {
        fields["default"] = defaultValue
    }
    if let enumValues {
        fields["enum"] = .array(enumValues.map { .string($0) })
    }
    if let maximum {
        fields["maximum"] = .number(maximum)
    }
    return .object(fields)
}

private func requireString(_ args: [String: JSONValue], _ key: String) throws -> String {
    guard let value = args[key] else {
        throw ToolError(code: "bad_args", message: "missing \(key)")
    }
    guard let string = value.stringValue else {
        throw ToolError(code: "bad_args", message: "\(key) must be a string")
    }
    return string
}

private func requireApp(_ args: [String: JSONValue]) throws -> String {
    let app = try requireString(args, "app")
    guard !app.isEmpty else {
        throw ToolError(code: "bad_args", message: "app is empty")
    }
    return app
}

private func intArg(_ args: [String: JSONValue], _ key: String, default defaultValue: Int? = nil) throws -> Int {
    guard let value = args[key] else {
        if let defaultValue { return defaultValue }
        throw ToolError(code: "bad_args", message: "missing \(key)")
    }
    guard let int = value.intValue() else {
        throw ToolError(code: "bad_args", message: "\(key) must be an integer")
    }
    return int
}

private func doubleArg(
    _ args: [String: JSONValue],
    _ key: String,
    default defaultValue: Double? = nil,
    maximum: Double? = nil
) throws -> Double {
    guard let value = args[key] else {
        if let defaultValue { return defaultValue }
        throw ToolError(code: "bad_args", message: "missing \(key)")
    }
    guard let number = value.numberValue, number.isFinite else {
        throw ToolError(code: "bad_args", message: "\(key) must be a number")
    }
    if let maximum, number > maximum {
        throw ToolError(code: "bad_args", message: "\(key) exceeds \(Int(maximum))")
    }
    return number
}

private func boolArg(_ args: [String: JSONValue], _ key: String, default defaultValue: Bool) throws -> Bool {
    guard let value = args[key] else { return defaultValue }
    guard let bool = value.boolValue else {
        throw ToolError(code: "bad_args", message: "\(key) must be a boolean")
    }
    return bool
}

private func buttonArg(_ args: [String: JSONValue]) throws -> MouseButton {
    guard let value = args["button"] else { return .left }
    guard let raw = value.stringValue, let button = MouseButton(rawValue: raw) else {
        throw ToolError(code: "bad_args", message: "button must be left or right")
    }
    return button
}
