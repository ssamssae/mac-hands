import Foundation

/// Splits text into pieces of at most `maxUTF16` UTF-16 units without splitting a grapheme cluster.
/// A single grapheme longer than the limit becomes its own piece.
public func unicodeChunks(_ text: String, maxUTF16: Int = 20) -> [String] {
    var chunks: [String] = []
    var current = ""
    for character in text {
        let size = String(character).utf16.count
        if !current.isEmpty && current.utf16.count + size > maxUTF16 {
            chunks.append(current)
            current = ""
        }
        current.append(character)
    }
    if !current.isEmpty { chunks.append(current) }
    return chunks
}
