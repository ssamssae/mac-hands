import Foundation

/// A running app found by name or bundle id.
public struct AppRef: Equatable, Sendable {
    public let bundleID: String
    public let name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

/// Looks up running apps whose name or bundle id matches (case-insensitive).
public protocol AppResolver {
    func resolve(_ app: String) -> [AppRef]
}

/// Allow list + hard-deny list + stop file. Hard deny always wins; no flag can lift it.
public final class Policy: ToolGuard {
    /// Terminals, Keychain Access and password managers (design rule). Not overridable.
    /// System Settings is not here: like any other app it needs an explicit `--allow-app`.
    public static let hardDenyDefault: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty", "org.alacritty", "com.apple.keychainaccess",
        "com.apple.Passwords", "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
    ]
    /// Display names of the same apps, so `open_app` cannot launch them by name while they are not running.
    public static let hardDenyNames: Set<String> = [
        "terminal", "iterm", "iterm2", "ghostty", "warp", "kitty", "alacritty",
        "keychain access", "passwords", "1password", "1password 7", "bitwarden",
    ]

    private let allow: [String]
    private let hardDeny: Set<String>
    private let stopFile: URL
    private let resolver: AppResolver

    public init(allow: [String], hardDeny: Set<String> = Policy.hardDenyDefault, stopFile: URL, resolver: AppResolver) {
        self.allow = allow.map { $0.lowercased() }
        self.hardDeny = Set(hardDeny.map { $0.lowercased() })
        self.stopFile = stopFile
        self.resolver = resolver
    }

    public func check(tool: String, app: String?) throws {
        if FileManager.default.fileExists(atPath: stopFile.path) {
            throw ToolError(code: "stopped", message: "stop file exists: \(stopFile.path)")
        }
        guard let app else { return }
        let refs = resolver.resolve(app)
        let bundles = Set(refs.map { $0.bundleID.lowercased() })
        if bundles.count > 1 {
            throw ToolError(code: "bad_args", message: "ambiguous app name: \(bundles.count) running apps match")
        }
        guard let ref = refs.first else {
            guard tool == "open_app" else {
                throw ToolError(code: "app_not_running", message: "app is not running")
            }
            let key = app.lowercased()
            if hardDeny.contains(key) || Self.hardDenyNames.contains(key) {
                throw ToolError(code: "hard_denied", message: "this app can never be controlled")
            }
            guard allow.contains(key) else {
                throw ToolError(code: "not_allowed", message: "app is not in --allow-app")
            }
            return
        }
        let bundle = ref.bundleID.lowercased()
        let name = ref.name.lowercased()
        if hardDeny.contains(bundle) || Self.hardDenyNames.contains(name) {
            throw ToolError(code: "hard_denied", message: "this app can never be controlled")
        }
        guard allow.contains(bundle) || allow.contains(name) || allow.contains(app.lowercased()) else {
            throw ToolError(code: "not_allowed", message: "app is not in --allow-app")
        }
    }
}

/// One action at a time per Mac: non-blocking `flock` on each file in order (own `paths`, then the optional
/// `external` locks such as another automation's lock file). Any of them held elsewhere → `busy`, and none stay held.
public final class ActionLock {
    private let paths: [URL]
    private let external: [URL]

    public convenience init(path: URL) {
        self.init(paths: [path])
    }

    public init(paths: [URL], external: [URL] = []) {
        self.paths = paths
        self.external = external
    }

    /// `external: false` holds the own locks only (`holdsExternalLock`).
    public func withLock<T>(external useExternal: Bool = true, _ body: () throws -> T) throws -> T {
        var held: [Int32] = []
        defer {
            for fd in held.reversed() {
                flock(fd, LOCK_UN)
                close(fd)
            }
        }
        for path in paths + (useExternal ? external : []) {
            try? FileManager.default.createDirectory(
                at: path.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let fd = open(path.path, O_CREAT | O_RDWR, 0o600)
            guard fd >= 0 else {
                throw ToolError(code: "busy", message: "cannot open lock file \(path.lastPathComponent)")
            }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                close(fd)
                throw ToolError(code: "busy", message: "another action is running (\(path.lastPathComponent))")
            }
            held.append(fd)
        }
        return try body()
    }
}

/// Tools that only look at the screen (review I-7). A `wait_for_text` of up to 30 s or a slow `observe` must
/// not keep another automation busy, so they hold mac-hands' own lock but not `--external-lock`.
public let lookOnlyTools: Set<String> = ["observe", "wait_for_text"]

public func holdsExternalLock(tool: String) -> Bool {
    !lookOnlyTools.contains(tool)
}

/// True when `query` is the bundle id, a display name, or an app file name (`X.app` → `X`), ignoring case.
/// Display names are localized (Korean macOS: TextEdit = 「텍스트 편집기」), so the file name is checked too.
public func appMatches(_ query: String, bundleID: String?, names: [String?]) -> Bool {
    let key = query.lowercased()
    if bundleID?.lowercased() == key {
        return true
    }
    return names.contains { name in
        guard var lower = name?.lowercased() else { return false }
        if lower.hasSuffix(".app") {
            lower.removeLast(4)
        }
        return lower == key
    }
}
