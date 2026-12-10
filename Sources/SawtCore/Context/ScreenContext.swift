import Foundation

/// Turns the name of the app being dictated into and the OCR text of its
/// window into transcription context.
///
/// The prompt describes the scene, as OpenAI recommends for transcription
/// prompts, instead of restating the task:
///
///     Text visible in the user's Slack window:
///     <OCR text, cut to fit>
public struct ScreenContext: Equatable, Sendable {
    /// The API rejects a `prompt` longer than this many characters
    /// (measured with the harness: "maximum length 1024").
    public static let promptLimit = 1024
    /// Bounds the `session.update` payload on unusually dense screens (typical
    /// windows have 100–300 distinct words) and drops encoded blobs/long URLs.
    public static let maxKeywords = 1000
    public static let maxKeywordLength = 100

    public let ocrText: String
    /// Name of the app that receives the text, e.g. "Slack".
    public let appName: String?

    public init(ocrText: String, appName: String? = nil) {
        self.ocrText = ocrText
        let name = appName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.appName = (name?.isEmpty ?? true) ? nil : name
    }

    /// The opening line(s) before the screen text.
    var promptPrefix: String {
        if let appName { return "Text visible in the user's \(appName) window:\n" }
        return "Text visible on the user's screen:\n"
    }

    /// Scene description plus OCR text, cut to the API limit at a line or word boundary.
    /// Without screen text, only the app is named; with neither, there is no prompt.
    public var prompt: String? {
        let text = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            return appName.map { "The user is dictating into \($0)." }
        }
        let prefix = promptPrefix
        let budget = Self.promptLimit - prefix.utf16.count
        return prefix + Self.cut(text, toUTF16: budget)
    }

    /// Every distinct word of the OCR text, in order of first appearance, with
    /// surrounding punctuation removed. No selection or ranking.
    /// Words are kept as written (case-sensitive) because spelling is the point.
    public var keywords: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in ocrText.split(whereSeparator: { $0.isWhitespace }) {
            let word = Self.clean(String(raw))
            guard word.count >= 2, word.utf16.count <= Self.maxKeywordLength,
                  word.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            if seen.insert(word).inserted {
                result.append(word)
                if result.count >= Self.maxKeywords { break }
            }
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
