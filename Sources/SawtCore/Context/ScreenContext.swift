import Foundation

/// Turns OCR text of the frontmost window into transcription context (R4).
public struct ScreenContext: Equatable, Sendable {
    /// The API rejects a `prompt` longer than this many characters
    /// (measured with the harness: "maximum length 1024").
    public static let promptLimit = 1024
    public static let promptPrefix = "Text visible on the user's screen while they dictate:\n"

    public let ocrText: String

    public init(ocrText: String) {
        self.ocrText = ocrText
    }

    /// Prefix plus OCR text, cut to the API limit at a line or word boundary.
    public var prompt: String? {
        let text = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let budget = Self.promptLimit - Self.promptPrefix.count
        return Self.promptPrefix + Self.cut(text, toUTF16: budget)
    }

    /// Every distinct word of the OCR text, in order of first appearance, with
    /// surrounding punctuation removed. No selection or ranking.
    /// Words are kept as written (case-sensitive) because spelling is the point.
    public var keywords: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in ocrText.split(whereSeparator: { $0.isWhitespace }) {
            let word = Self.clean(String(raw))
            guard word.count >= 2, word.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            if seen.insert(word).inserted { result.append(word) }
        }
        return result
    }

    /// Strips leading/trailing punctuation and characters the API forbids in a
    /// keyword (`<`, `>`, CR, LF).
    static func clean(_ word: String) -> String {
        let forbidden: Set<Character> = ["<", ">", "\r", "\n"]
        let filtered = String(word.filter { !forbidden.contains($0) })
        let edge = CharacterSet.punctuationCharacters.union(.symbols).subtracting(CharacterSet(charactersIn: "#@$€%+&"))
        return filtered.trimmingCharacters(in: edge)
    }

    /// Cuts `text` to at most `limit` UTF-16 units, at the last newline or space
    /// before the limit when there is one in the last fifth.
    static func cut(_ text: String, toUTF16 limit: Int) -> String {
        guard text.utf16.count > limit else { return text }
        var result = ""
        var count = 0
        for ch in text {
            let n = String(ch).utf16.count
            if count + n > limit { break }
            result.append(ch); count += n
        }
        // Prefer a line break, then a space, if one is in the last fifth.
        for boundary: Character in ["\n", " "] {
            if let i = result.lastIndex(of: boundary),
               result.distance(from: i, to: result.endIndex) < limit / 5 {
                return String(result[..<i])
            }
        }
        return result
    }
}
