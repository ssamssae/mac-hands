import Foundation

/// CGEventFlags bit values (kept here so the core stays free of CoreGraphics).
public enum KeyFlags {
    public static let shift: UInt64 = 0x0002_0000
    public static let control: UInt64 = 0x0004_0000
    public static let option: UInt64 = 0x0008_0000
    public static let command: UInt64 = 0x0010_0000
    public static let function: UInt64 = 0x0080_0000
}

private let modifierFlags: [String: UInt64] = [
    "cmd": KeyFlags.command, "command": KeyFlags.command, "ctrl": KeyFlags.control, "control": KeyFlags.control,
    "alt": KeyFlags.option, "opt": KeyFlags.option, "option": KeyFlags.option, "shift": KeyFlags.shift,
    "fn": KeyFlags.function,
]

/// US virtual key codes.
private let keyCodes: [String: UInt16] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
    "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
    "9": 25, "7": 26, "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40,
    "n": 45, "m": 46,
    "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "esc": 53, "escape": 53,
    "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
    "left": 123, "right": 124, "down": 125, "up": 126,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
    "f10": 109, "f11": 103, "f12": 111,
]

/// "cmd+shift+z" → key code + flags. Exactly one non-modifier key; unknown tokens → `bad_args`.
public func parseKeyCombo(_ s: String) throws -> KeyCombo {
    let tokens = s.lowercased().split(separator: "+", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    var flags: UInt64 = 0
    var key: UInt16?
    for token in tokens {
        if let flag = modifierFlags[token] {
            flags |= flag
        } else if let code = keyCodes[token] {
            guard key == nil else { throw ToolError(code: "bad_args", message: "combo has more than one key") }
            key = code
        } else {
            throw ToolError(code: "bad_args", message: "unknown key token in combo")
        }
    }
    guard let key else { throw ToolError(code: "bad_args", message: "combo has no key") }
    return KeyCombo(keyCode: key, flags: flags)
}

/// ⌘C / ⌘X / ⌘V (any extra modifiers) make the app read or write the clipboard. Refused: no clipboard use anywhere.
public func touchesClipboard(_ combo: KeyCombo) -> Bool {
    let copyCutPaste: Set<UInt16> = [8, 7, 9] // US key codes: c, x, v
    return combo.flags & KeyFlags.command != 0 && copyCutPaste.contains(combo.keyCode)
}

/// A key that types a character (letters, digits, space; Shift or Option allowed). Refused while a
/// password field has focus, so `key` cannot spell a password one call at a time (review I2).
public func isPrintableKey(_ combo: KeyCombo) -> Bool {
    let printable = Set(keyCodes.filter { $0.key.count == 1 || $0.key == "space" }.values)
    return combo.flags & (KeyFlags.command | KeyFlags.control) == 0 && printable.contains(combo.keyCode)
}
