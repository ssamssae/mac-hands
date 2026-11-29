import AppKit

// mac-hands-fixture: a local test window (no network, no files). Flow: type the phrase → Continue
// → one deliberate temporary error → Continue again → scroll → Finish → "Verified: <phrase>".
// `--two-windows` adds a second window with one text field behind the first, for the focus_window check.
// `--password-field` adds a password field; Continue then shows whether it holds `fixturePassword` (type_secret check,
// the value itself is never shown).
let fixturePassword = "mac-hands-fixture-secret"

@MainActor
final class Fixture: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var field: NSTextField!
    var label: NSTextField!
    var retries = 0
    var second: NSWindow?
    var password: NSSecureTextField?
    var passwordCheck: NSTextField?

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect: NSRect(x: 240, y: 220, width: 650, height: 440),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "mac-hands fixture"
        window.isReleasedWhenClosed = false
        let root = window.contentView!
        add(label("mac-hands verification", bold: 24), to: root, NSRect(x: 30, y: 370, width: 570, height: 40))
        add(label("Enter the supplied phrase, then press Continue."), to: root, NSRect(x: 30, y: 310, width: 580, height: 30))
        field = NSTextField(frame: NSRect(x: 30, y: 250, width: 560, height: 38))
        field.placeholderString = "Verification phrase"
        field.setAccessibilityLabel("Verification phrase")
        root.addSubview(field)
        add(NSButton(title: "Continue", target: self, action: #selector(next)), to: root, NSRect(x: 30, y: 180, width: 150, height: 44))
        label = label("Waiting for input")
        add(label, to: root, NSRect(x: 30, y: 115, width: 560, height: 40))
        if CommandLine.arguments.contains("--password-field") {
            let secure = NSSecureTextField(frame: NSRect(x: 200, y: 183, width: 390, height: 38))
            secure.placeholderString = "Fixture password"
            secure.setAccessibilityLabel("Fixture password")
            root.addSubview(secure)
            password = secure
            let check = label("Password check: not yet")
            add(check, to: root, NSRect(x: 30, y: 70, width: 560, height: 30))
            passwordCheck = check
        }
        window.center()
        if CommandLine.arguments.contains("--two-windows") {
            let other = NSWindow(contentRect: NSRect(x: 300, y: 160, width: 420, height: 200),
                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
            other.title = "mac-hands fixture 2"
            other.isReleasedWhenClosed = false
            add(label("Second window"), to: other.contentView!, NSRect(x: 20, y: 140, width: 380, height: 30))
            let otherField = NSTextField(frame: NSRect(x: 20, y: 80, width: 380, height: 32))
            otherField.placeholderString = "Second field"
            otherField.setAccessibilityLabel("Second field")
            other.contentView!.addSubview(otherField)
            other.orderFront(nil)
            second = other
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc func next() {
        if let password, let passwordCheck {
            passwordCheck.stringValue = password.stringValue == fixturePassword ? "Password check: ok"
                : password.stringValue.isEmpty ? "Password check: empty" : "Password check: different"
        }
        guard !field.stringValue.isEmpty else {
            label.stringValue = "Please enter a phrase first"
            return
        }
        if retries == 0 {
            retries += 1
            label.stringValue = "Temporary error. Press Continue again."
            return
        }
        window.contentView!.subviews.forEach { $0.removeFromSuperview() }
        let scroll = NSScrollView(frame: NSRect(x: 20, y: 20, width: 610, height: 400))
        scroll.hasVerticalScroller = true
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 585, height: 1050))
        add(label("Step 2: Scroll down, then press Finish"), to: document, NSRect(x: 20, y: 980, width: 550, height: 30))
        for row in 0..<10 {
            add(label("Local-only verification row \(row + 1)"), to: document, NSRect(x: 20, y: 900 - row * 70, width: 540, height: 30))
        }
        add(NSButton(title: "Finish", target: self, action: #selector(done)), to: document, NSRect(x: 30, y: 35, width: 160, height: 45))
        scroll.documentView = document
        window.contentView!.addSubview(scroll)
        document.scroll(NSPoint(x: 0, y: 650))
    }

    @objc func done() {
        window.contentView!.subviews.forEach { $0.removeFromSuperview() }
        add(label("Verified: \(field.stringValue)", bold: 22), to: window.contentView!, NSRect(x: 30, y: 200, width: 580, height: 50))
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    private func label(_ text: String, bold size: CGFloat? = nil) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        if let size {
            field.font = .boldSystemFont(ofSize: size)
        }
        return field
    }

    private func add(_ view: NSView, to parent: NSView, _ frame: NSRect) {
        view.frame = frame
        parent.addSubview(view)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let fixture = Fixture()
app.delegate = fixture
app.run()
