import AppKit
import ApplicationServices
import MacHandsCore

/// Running apps by display name or bundle id (case-insensitive). Background-only processes are skipped.
public struct NativeApps: AppResolver {
    public init() {}

    public func resolve(_ app: String) -> [AppRef] {
        // A plain executable (the test fixture) has no bundle id; its file name stands in for it.
        running(app).compactMap { process in
            guard let id = process.bundleIdentifier ?? process.executableURL?.lastPathComponent else { return nil }
            return AppRef(bundleID: id, name: process.localizedName ?? id)
        }
    }

    /// Apps matching `app`. NSWorkspace's list is cached and only refreshed while the main run loop runs, so
    /// owners of current windows (asked fresh from the window server) are added and dead pids dropped (review C1).
    func running(_ app: String) -> [NSRunningApplication] {
        var byPID: [pid_t: NSRunningApplication] = [:]
        for process in NSWorkspace.shared.runningApplications where alive(process.processIdentifier) {
            byPID[process.processIdentifier] = process
        }
        let windows = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        for info in windows {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, byPID[pid] == nil,
                  let process = NSRunningApplication(processIdentifier: pid) else { continue }
            byPID[pid] = process
        }
        return byPID.keys.sorted().compactMap { byPID[$0] }.filter { process in
            process.activationPolicy != .prohibited
                && appMatches(app, bundleID: process.bundleIdentifier,
                              names: [process.localizedName, process.bundleURL?.lastPathComponent,
                                      process.executableURL?.lastPathComponent])
        }
    }

    /// One running app or a clear error (`app_not_running`, ambiguous → `bad_args`).
    func single(_ app: String) throws -> NSRunningApplication {
        let found = running(app)
        guard let first = found.first else {
            throw ToolError(code: "app_not_running", message: "app is not running")
        }
        let bundles = Set(found.map { ($0.bundleIdentifier ?? $0.executableURL?.path ?? "").lowercased() })
        if bundles.count > 1 {
            throw ToolError(code: "bad_args", message: "ambiguous app name: \(bundles.count) running apps match")
        }
        return first
    }

    /// Installed app bundle by bundle id, else by `<name>.app` in the usual folders.
    func installedURL(_ app: String) -> URL? {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) {
            return url
        }
        let wanted = app.lowercased() + ".app"
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications",
                       "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        for folder in folders {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            if let name = names.first(where: { $0.lowercased() == wanted }) {
                return URL(fileURLWithPath: folder).appendingPathComponent(name)
            }
        }
        return nil
    }

    /// Launches the app in the background (no activation) and waits up to `timeout` seconds for an accessibility window.
    /// Hard-denied bundles are refused here too, after the name is turned into a bundle id.
    func open(_ app: String, timeout: Double = 5) throws -> (process: NSRunningApplication, windows: Int) {
        if let runningNow = try? single(app) {
            let bundleID = (runningNow.bundleIdentifier ?? "").lowercased()
            if Policy.hardDenyDefault.contains(where: { $0.lowercased() == bundleID }) {
                throw ToolError(code: "hard_denied", message: "this app can never be controlled")
            }
            return (runningNow, try waitForWindow(runningNow.processIdentifier, timeout: timeout))
        }
        guard let url = installedURL(app) else {
            throw ToolError(code: "bad_args", message: "no installed app with that name or bundle id")
        }
        let bundleID = (Bundle(url: url)?.bundleIdentifier ?? "").lowercased()
        if Policy.hardDenyDefault.contains(where: { $0.lowercased() == bundleID }) {
            throw ToolError(code: "hard_denied", message: "this app can never be controlled")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        // Never take the front: the person may be using the Mac (background mode).
        configuration.activates = false
        let opened = OpenResult()
        let done = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { process, error in
            opened.set(pid: process?.processIdentifier, error: error.map { String(describing: $0) })
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            throw ToolError(code: "timeout", message: "app did not start within \(Int(timeout)) s")
        }
        let (pid, failure) = opened.get()
        guard let pid, let process = NSRunningApplication(processIdentifier: pid) else {
            throw ToolError(code: "bad_args", message: "could not open app: \(failure ?? "unknown error")")
        }
        return (process, try waitForWindow(pid, timeout: timeout))
    }

    private func waitForWindow(_ pid: pid_t, timeout: Double) throws -> Int {
        let deadline = Date().addingTimeInterval(timeout)
        var windows = AX.windows(pid).count
        while windows == 0, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.25)
            windows = AX.windows(pid).count
        }
        return windows
    }
}

private final class OpenResult: @unchecked Sendable {
    private let lock = NSLock()
    private var pid: pid_t?
    private var error: String?

    func set(pid: pid_t?, error: String?) {
        lock.lock()
        self.pid = pid
        self.error = error
        lock.unlock()
    }

    func get() -> (pid_t?, String?) {
        lock.lock()
        defer { lock.unlock() }
        return (pid, error)
    }
}

private func alive(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0 || errno == EPERM
}
