import Foundation

public final class MCPServer {
    private let backend: any Backend
    private let guardRail: any ToolGuard
    private let lock: ActionLock?
    private let log: ActionLog?
    private let secrets: SecretFileReader

    /// `lock` keeps one action at a time per Mac (look-only tools skip its external locks, `holdsExternalLock`);
    /// `log` records each call without typed text; `secretRoots` are the folders `type_secret` may read.
    public init(backend: any Backend, guardRail: any ToolGuard, lock: ActionLock? = nil, log: ActionLog? = nil,
                secretRoots: [String] = []) {
        self.backend = backend
        self.guardRail = guardRail
        self.lock = lock
        self.log = log
        secrets = SecretFileReader(roots: secretRoots)
    }

    public func handle(line: String) -> String? {
        if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }
        let request: RPCRequest
        do {
            request = try parseLine(line)
        } catch {
            return encodeError(id: nil, code: -32700, message: "parse error")
        }
        guard let id = request.id else {
            return nil
        }
        switch request.method {
        case "initialize":
            return encodeResult(id: id, initializeResult(request.params))
        case "ping":
            return encodeResult(id: id, .object([:]))
        case "tools/list":
            return encodeResult(id: id, Tools.listResult())
        case "tools/call":
            return callTool(id: id, params: request.params)
        default:
            return encodeError(id: id, code: -32601, message: "method not found")
        }
    }

    private func initializeResult(_ params: [String: JSONValue]) -> JSONValue {
        let requested = params["protocolVersion"]?.stringValue
        let version = (requested?.isEmpty == false ? requested : nil) ?? "2025-06-18"
        return .object([
            "protocolVersion": .string(version),
            "capabilities": .object([
                "tools": .object([:]),
            ]),
            "serverInfo": .object([
                "name": .string("mac-hands"),
                "version": .string("0.1.0"),
            ]),
        ])
    }

    private func callTool(id: JSONValue, params: [String: JSONValue]) -> String {
        guard let name = params["name"]?.stringValue else {
            return encodeError(id: id, code: -32602, message: "missing tool name")
        }
        let arguments: [String: JSONValue]
        if let raw = params["arguments"] {
            if case .null = raw {
                arguments = [:]
            } else if let object = raw.objectValue {
                arguments = object
            } else {
                return encodeError(id: id, code: -32602, message: "arguments must be an object")
            }
        } else {
            arguments = [:]
        }

        var validated: ValidatedTool?
        do {
            let call = try Tools.validate(name: name, arguments: arguments)
            validated = call
            let run = { () throws -> [ToolContent] in
                try self.guardRail.check(tool: call.toolName, app: call.app)
                return try self.dispatch(call)
            }
            let content = try lock.map { try $0.withLock(external: holdsExternalLock(tool: call.toolName), run) } ?? run()
            record(call, error: nil)
            return toolResult(id: id, content: content, isError: false)
        } catch is UnknownToolError {
            return encodeError(id: id, code: -32602, message: "unknown tool")
        } catch let error as ToolError {
            if let validated { record(validated, error: error.code) }
            return toolResult(
                id: id,
                content: [.text("\(error.code): \(error.message)")],
                isError: true
            )
        } catch {
            return encodeError(id: id, code: -32603, message: "internal error")
        }
    }

    /// One log line per validated call: never the typed text, only its character count; for a secret only the
    /// file path and key, not even the length.
    private func record(_ call: ValidatedTool, error: String?) {
        guard let log else { return }
        var chars: Int?
        var source: String?
        var key: String?
        switch call {
        case let .typeText(_, text):
            chars = text.count
        case let .typeSecret(_, path, field):
            source = path
            key = field
        default:
            break
        }
        log.record(tool: call.toolName, app: call.app, ok: error == nil, error: error, chars: chars, source: source, key: key)
    }

    private func dispatch(_ call: ValidatedTool) throws -> [ToolContent] {
        switch call {
        case .openApp(let app):
            return [.text(try backend.openApp(app))]
        case .observe(let app, let window, let maxElements):
            let observation = try backend.observe(app: app, window: window, maxElements: maxElements)
            return [.imagePNG(observation.imagePNG), .text(observationText(observation))]
        case .focusWindow(let app, let window):
            return [.text(try backend.focusWindow(app: app, window: window))]
        case .press(let app, let elementID, let snapshot):
            return [.text(try backend.press(app: app, elementID: elementID, snapshot: snapshot).text)]
        case .click(let app, let x, let y, let button, let count, let snapshot):
            return [.text(try backend.click(app: app, x: x, y: y, button: button, count: count, snapshot: snapshot).text)]
        case .typeText(let app, let text):
            try backend.typeText(app: app, text: text)
            return [.text("typed \(text.count) characters")]
        case .typeSecret(let app, let source, let key):
            // The file is read inside the backend, after its target checks; the answer says nothing about the value.
            try backend.typeSecret(app: app) { try secrets.read(source: source, key: key) }
            return [.text(#"{"ok":true,"typed":true}"#)]
        case .key(let app, let combo):
            try backend.key(app: app, combo: combo)
            return [.text("ok")]
        case .scroll(let app, let amount):
            try backend.scroll(app: app, amount: amount)
            return [.text("ok")]
        case .waitForText(let app, let text, let appear, let timeout):
            let status = try backend.waitForText(app: app, text: text, appear: appear, timeout: timeout)
            return [.text(status)]
        }
    }

    private func observationText(_ observation: Observation) -> String {
        let elements = JSONValue.parse(observation.elementsJSON) ?? .string(observation.elementsJSON)
        return JSONValue.object([
            "snapshot": .number(Double(observation.snapshot)),
            "width": .number(Double(observation.width)),
            "height": .number(Double(observation.height)),
            "ocr_used": .bool(observation.ocrUsed),
            "windows": .array(observation.windowTitles.map { .string($0) }),
            "elements": elements,
        ]).compactJSON()
    }

    private func toolResult(id: JSONValue, content: [ToolContent], isError: Bool) -> String {
        encodeResult(id: id, .object([
            "content": .array(content.map(contentItem)),
            "isError": .bool(isError),
        ]))
    }

    private func contentItem(_ item: ToolContent) -> JSONValue {
        switch item {
        case .text(let text):
            return .object([
                "type": .string("text"),
                "text": .string(text),
            ])
        case .imagePNG(let data):
            return .object([
                "type": .string("image"),
                "data": .string(data.base64EncodedString()),
                "mimeType": .string("image/png"),
            ])
        }
    }
}
