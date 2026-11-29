import Foundation

/// One JSON line per tool call: time, tool, app, ok, error code, typed character count; for `type_secret`
/// also the secret file path and key. Typed text and secrets are never written, nor a secret's length.
/// File mode 0600, folder 0700.
public final class ActionLog {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func record(tool: String, app: String?, ok: Bool, error: String?, chars: Int?,
                       source: String? = nil, key: String? = nil) {
        var entry: [String: Any] = [
            "ts": ISO8601DateFormatter().string(from: Date()),
            "tool": tool,
            "app": app ?? NSNull(),
            "ok": ok,
            "error": error ?? NSNull(),
            "chars": chars ?? NSNull(),
        ]
        if let source {
            entry["source"] = source
            entry["key"] = key ?? NSNull()
        }
        guard var data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        let manager = FileManager.default
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !manager.fileExists(atPath: url.path) {
            manager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }
}
