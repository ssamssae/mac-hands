import Foundation

/// One JSON line per tool call: time, tool, app, ok, error code, typed character count.
/// The typed text itself is never written. File mode 0600, folder 0700.
public final class ActionLog {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func record(tool: String, app: String?, ok: Bool, error: String?, chars: Int?) {
        let entry: [String: Any] = [
            "ts": ISO8601DateFormatter().string(from: Date()),
            "tool": tool,
            "app": app ?? NSNull(),
            "ok": ok,
            "error": error ?? NSNull(),
            "chars": chars ?? NSNull(),
        ]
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
