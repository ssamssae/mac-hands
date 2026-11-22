import Foundation

/// True when `needle` is in one of `texts`, or in all of them read in order (text wrapped over lines).
/// Spaces, line breaks and letter case are ignored — screen text recognition splits and joins words freely.
public func containsText(_ texts: [String], _ needle: String) -> Bool {
    let target = squeezed(needle)
    guard !target.isEmpty else { return false }
    if texts.contains(where: { squeezed($0).contains(target) }) {
        return true
    }
    return squeezed(texts.joined()).contains(target)
}

private func squeezed(_ text: String) -> String {
    String(text.lowercased().unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(Character.init))
}
