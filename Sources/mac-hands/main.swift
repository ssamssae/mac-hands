import ApplicationServices
import CoreGraphics
import Foundation
import MacHandsCore
import MacHandsNative

// mac-hands: MCP stdio server. stdout carries protocol lines only; everything else goes to stderr.
let usage = """
usage: mac-hands --allow-app <name|bundle id> [--allow-app ...] [--allow-cursor] [--external-lock <path>] [--log <path>]
                 [--secret-root <dir> ...]
  --allow-app      app that may be controlled (repeat for more). Required.
  --allow-cursor   also use the real mouse cursor where accessibility cannot do a click or scroll
                   (off by default: your cursor and front app are never touched)
  --external-lock  extra flock file held during each action (e.g. another automation's lock);
                   observe and wait_for_text only look and do not hold it
  --log            action log, one JSON line per call, mode 0600 (default ~/.mac-hands/actions.log)
  --secret-root    another folder type_secret may read secret files from (repeat for more);
                   ~/.claude/secrets is always one
Terminals, settings and password managers are always refused. Stop switch: create ~/.mac-hands/STOP
"""

func printError(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

func refuse(_ message: String) -> Never {
    printError("mac-hands: \(message)\n\(usage)")
    exit(2)
}

let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".mac-hands")
var allow: [String] = []
var allowCursor = false
var externalLocks: [URL] = []
var logURL = home.appendingPathComponent("actions.log")
var secretRoots = [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/secrets").path]
var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let flag = arguments.removeFirst()
    if flag == "-h" || flag == "--help" {
        print(usage)
        exit(0)
    }
    if flag == "--allow-cursor" {
        allowCursor = true
        continue
    }
    guard ["--allow-app", "--external-lock", "--log", "--secret-root"].contains(flag) else {
        refuse("unknown argument \(flag)")
    }
    guard let value = arguments.first, !value.hasPrefix("--"), !value.isEmpty else {
        refuse("\(flag) needs a value")
    }
    arguments.removeFirst()
    switch flag {
    case "--allow-app": allow.append(value)
    case "--external-lock": externalLocks.append(URL(fileURLWithPath: (value as NSString).expandingTildeInPath))
    case "--secret-root":
        let root = (value as NSString).expandingTildeInPath
        guard root.hasPrefix("/") else {
            refuse("--secret-root needs an absolute path")
        }
        secretRoots.append(root)
    default: logURL = URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
    }
}
guard !allow.isEmpty else {
    refuse("at least one --allow-app is required")
}

/// Holds the server for the stdin thread (used from that one thread only).
final class StdioLoop: @unchecked Sendable {
    let server: MCPServer

    init(server: MCPServer) {
        self.server = server
    }

    func run() {
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty, let reply = server.handle(line: line) else { continue }
            FileHandle.standardOutput.write(Data((reply + "\n").utf8))
        }
        exit(0)
    }
}

let loop = StdioLoop(server: MCPServer(
    backend: NativeBackend(allowCursor: allowCursor),
    guardRail: Policy(allow: allow, stopFile: home.appendingPathComponent("STOP"), resolver: NativeApps()),
    lock: ActionLock(paths: [home.appendingPathComponent("lock")], external: externalLocks),
    log: ActionLog(url: logURL),
    secretRoots: secretRoots
))
printError("mac-hands: ready · allow \(allow.joined(separator: ", ")) · cursor \(allowCursor ? "allowed" : "never touched") · accessibility \(AXIsProcessTrusted() ? "on" : "OFF") · screen recording \(CGPreflightScreenCaptureAccess() ? "on" : "OFF")")
// stdin is read on its own thread; the main thread runs the run loop so AppKit's running-app list and
// front-app answers stay fresh (they only update while the main run loop runs — review C1).
let reader = Thread { loop.run() }
reader.stackSize = 8 << 20
reader.start()
RunLoop.main.run()
