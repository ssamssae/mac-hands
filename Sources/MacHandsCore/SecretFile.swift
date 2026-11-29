import Foundation

/// A secret read for `type_secret`: its UTF-8 bytes, overwritten with zeros when released. Printing,
/// interpolating or dumping it shows `<secret>`, never the value.
public final class SecretValue: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private var bytes: [UInt8]

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    deinit {
        wipe(&bytes)
    }

    /// The value as a string for the duration of `body` only; do not keep it or pass it on.
    public func withString<T>(_ body: (String) throws -> T) rethrows -> T {
        try body(String(decoding: bytes, as: UTF8.self))
    }

    public var description: String { "<secret>" }
    public var debugDescription: String { "<secret>" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Overwrites the bytes with zeros (`memset_s`, which the compiler may not drop).
func wipe(_ bytes: inout [UInt8]) {
    bytes.withUnsafeMutableBytes { raw in
        guard let base = raw.baseAddress, raw.count > 0 else { return }
        _ = memset_s(base, raw.count, 0, raw.count)
    }
}

/// `key` goes with `.json` sources only, and they need it. Checked before the file is touched.
public func checkSecretKeyArgument(source: String, key: String?) throws {
    let isJSON = (source as NSString).pathExtension.lowercased() == "json"
    if let key {
        guard isJSON else {
            throw ToolError(code: "bad_args", message: "key is only for .json sources")
        }
        guard !key.isEmpty else {
            throw ToolError(code: "bad_args", message: "key is empty")
        }
    } else if isJSON {
        throw ToolError(code: "bad_args", message: "a .json source needs key: the top-level field to type")
    }
}

/// Reads `type_secret` files. Only a regular file inside one of `roots` (links in the path resolved), not a
/// symbolic link itself, owned by `uid`, no group or other permission bits (600 or 400), at most `maxBytes`.
/// Plain file: the whole file minus one trailing newline. `.json`: the non-empty string at top-level `key`.
/// Empty values, newlines and other control characters are refused.
/// Errors carry a code and the rule only — never the content, a part of it or its length.
public struct SecretFileReader: Sendable {
    public static let maxBytes = 64 * 1024

    public let roots: [String]
    public let uid: uid_t

    public init(roots: [String], uid: uid_t = getuid()) {
        self.roots = roots
        self.uid = uid
    }

    public func read(source: String, key: String?) throws -> SecretValue {
        guard source.hasPrefix("/") else {
            throw ToolError(code: "bad_args", message: "source must be an absolute path")
        }
        try checkSecretKeyArgument(source: source, key: key)
        let resolved = try resolveInsideRoot(source)
        var link = stat()
        guard lstat(source, &link) == 0 else {
            throw unreadable("the file does not exist or cannot be read")
        }
        if link.st_mode & S_IFMT == S_IFLNK {
            throw ToolError(code: "secret_symlink", message: "the source is a symbolic link; point at the file itself")
        }
        guard link.st_mode & S_IFMT == S_IFREG else {
            throw ToolError(code: "secret_not_file", message: "the source is not a regular file")
        }
        let fd = open(resolved, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            throw errno == ELOOP
                ? ToolError(code: "secret_symlink", message: "the source is a symbolic link; point at the file itself")
                : unreadable("the file cannot be opened")
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_dev == link.st_dev, info.st_ino == link.st_ino else {
            throw unreadable("the file changed while it was opened")
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw ToolError(code: "secret_not_file", message: "the source is not a regular file")
        }
        guard info.st_uid == uid else {
            throw ToolError(code: "secret_owner", message: "the file must belong to the user running mac-hands")
        }
        guard info.st_mode & 0o077 == 0 else {
            throw ToolError(code: "secret_permissions", message: "only the owner may read the file (chmod 600)")
        }
        guard info.st_size <= Self.maxBytes else {
            throw tooLarge()
        }
        var buffer = [UInt8](repeating: 0, count: Self.maxBytes + 1)
        defer { wipe(&buffer) }
        var total = 0
        while total < buffer.count {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress! + total, raw.count - total)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw unreadable("the file cannot be read")
            }
            if count == 0 { break }
            total += count
        }
        guard total <= Self.maxBytes else {
            throw tooLarge()
        }
        if let key {
            return try jsonValue(buffer, count: total, key: key)
        }
        var end = total
        if end >= 2, buffer[end - 2] == 0x0D, buffer[end - 1] == 0x0A {
            end -= 2
        } else if end >= 1, buffer[end - 1] == 0x0A {
            end -= 1
        }
        return try secretValue(buffer[0..<end])
    }

    /// The real path of `source` when it lies inside a root. A missing file outside every root is
    /// `secret_outside_root` too, so the answer never tells whether a file exists elsewhere.
    private func resolveInsideRoot(_ source: String) throws -> String {
        let realRoots = roots.compactMap(realPath)
        guard let resolved = realPath(source) else {
            let lexical = lexicalPath(source)
            if (roots.map(lexicalPath) + realRoots).contains(where: { isInside(lexical, $0) }) {
                throw unreadable("the file does not exist or cannot be read")
            }
            throw outsideRoot()
        }
        guard realRoots.contains(where: { isInside(resolved, $0) }) else {
            throw outsideRoot()
        }
        return resolved
    }

    private func jsonValue(_ buffer: [UInt8], count: Int, key: String) throws -> SecretValue {
        var data = Data(buffer[0..<count])
        defer { data.resetBytes(in: 0..<data.count) }
        guard let object = try? JSONSerialization.jsonObject(with: data), let fields = object as? [String: Any] else {
            throw unreadable("the .json file is not a JSON object")
        }
        guard let field = fields[key] else {
            throw ToolError(code: "secret_key_missing", message: "the file has no such top-level key")
        }
        guard let text = field as? String else {
            throw ToolError(code: "secret_not_string", message: "that key does not hold a string")
        }
        var bytes = Array(text.utf8)
        defer { wipe(&bytes) }
        return try secretValue(bytes[...])
    }

    /// Checks the bytes in place (no string copy): UTF-8, not empty, no line break or other control character.
    private func secretValue(_ bytes: ArraySlice<UInt8>) throws -> SecretValue {
        guard !bytes.isEmpty else {
            throw ToolError(code: "secret_empty", message: "the secret is empty")
        }
        var decoder = UTF8()
        var iterator = bytes.makeIterator()
        decoding: while true {
            switch decoder.decode(&iterator) {
            case .scalarValue(let scalar):
                if scalar == "\n" || scalar == "\r" {
                    throw ToolError(code: "secret_multiline",
                                    message: "the secret has a line break inside; only one trailing newline is removed")
                }
                if scalar.properties.generalCategory == .control {
                    throw ToolError(code: "secret_control_char", message: "the secret has a control character (such as a tab)")
                }
            case .emptyInput:
                break decoding
            case .error:
                throw unreadable("the file is not UTF-8 text")
            }
        }
        return SecretValue(bytes: Array(bytes))
    }

    private func unreadable(_ why: String) -> ToolError {
        ToolError(code: "secret_unreadable", message: why)
    }

    private func outsideRoot() -> ToolError {
        ToolError(code: "secret_outside_root",
                  message: "the source is not inside an allowed secret folder (~/.claude/secrets or --secret-root)")
    }

    private func tooLarge() -> ToolError {
        ToolError(code: "secret_too_large", message: "the file is larger than a secret file may be (64 KB)")
    }
}

private func realPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
}

/// `.` and `..` removed without touching the disk.
private func lexicalPath(_ path: String) -> String {
    var parts: [Substring] = []
    for part in path.split(separator: "/") {
        if part == "." { continue }
        if part == ".." {
            _ = parts.popLast()
            continue
        }
        parts.append(part)
    }
    return "/" + parts.joined(separator: "/")
}

private func isInside(_ path: String, _ root: String) -> Bool {
    let base = root.hasSuffix("/") ? root : root + "/"
    return path.count > base.count && path.hasPrefix(base)
}
