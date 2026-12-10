import Foundation

/// An edit to apply to the focused text field.
public enum TypingOp: Equatable, Sendable {
    case type(String)
    /// Delete this many characters (grapheme clusters) before the cursor.
    case backspace(Int)
}

/// Turns transcript events of one dictation into keystrokes (R6.4–R6.7).
///
/// - Turns are ordered by the first time their `item_id` appears, which the
///   harness showed matches the order they were spoken and committed.
/// - Only the earliest unfinished turn (the head) is typed. Later turns wait
///   until the head's final transcript has been applied.
/// - For every update, the planner computes the text the head turn should show
///   and emits the difference to what it has typed: usually plain typing, and
///   Backspace plus retyping when the final transcript differs (R6.5).
/// - Leading whitespace of the dictation is dropped, and replaced by one space
///   when `leadingSpace` is set because the text continues earlier text
///   (R6.4.3). Between turns exactly one space separates them (R6.4.2).
/// - A correction that would delete more than `maxCorrection` characters is
///   skipped: the typed text stays, and only text the final adds at the end is
///   typed. With one turn per dictation, an early difference would otherwise
///   delete everything after it, possibly minutes of text (R6.5.1).
public struct TypingPlanner: Sendable {
    struct Turn: Sendable {
        let itemId: String
        var deltas = ""
        var final: String?
        var typed = ""
        var done: Bool { final != nil }
    }

    private var turns: [Turn] = []
    private var head = 0
    public let maxCorrection: Int

    /// Number of final transcripts whose correction was skipped because it was too large.
    public private(set) var skippedCorrections = 0

    /// Start the dictation with a space, because the character before the cursor
    /// isn't whitespace. Can be set until the first character is typed.
    public var leadingSpace: Bool {
        get { _leadingSpace }
        set { if !hasTyped { _leadingSpace = newValue } }
    }
    private var _leadingSpace: Bool

    public init(maxCorrection: Int = 40, leadingSpace: Bool = false) {
        self.maxCorrection = maxCorrection
        self._leadingSpace = leadingSpace
    }

    /// True once any character has been typed (R1.3 cancels only before that).
    public private(set) var hasTyped = false

    /// True when every turn seen so far has its final transcript applied.
    public var allTurnsFinished: Bool { head == turns.count }

    /// Final text of the whole dictation as it should appear, including turns
    /// that couldn't be typed. Used for the clipboard fallback (R6.6).
    public var fullText: String {
        var text = ""
        for turn in turns {
            text += Self.normalize(turn.final ?? turn.deltas, after: text, leadingSpace: _leadingSpace)
        }
        return text
    }

    /// The text that was actually typed (differs from `fullText` when a
    /// correction was skipped or typing stopped).
    public var typedText: String {
        turns.reduce("") { $0 + $1.typed }
    }

    public mutating func delta(itemId: String, text: String) -> [TypingOp] {
        let i = index(for: itemId)
        guard !turns[i].done else { return [] }
        turns[i].deltas += text
        return drain()
    }

    public mutating func completed(itemId: String, transcript: String) -> [TypingOp] {
        let i = index(for: itemId)
        guard !turns[i].done else { return [] }
        turns[i].final = transcript
        return drain()
    }

    /// A turn whose transcription failed keeps the text typed from its deltas.
    public mutating func failed(itemId: String) -> [TypingOp] {
        let i = index(for: itemId)
        guard !turns[i].done else { return [] }
        turns[i].final = turns[i].deltas
        return drain()
    }

    /// Registers a committed turn so ordering holds even if it has no deltas yet.
    public mutating func committed(itemId: String) {
        _ = index(for: itemId)
    }

    // MARK: - Private

    private mutating func index(for itemId: String) -> Int {
        if let i = turns.firstIndex(where: { $0.itemId == itemId }) { return i }
        turns.append(Turn(itemId: itemId))
        return turns.count - 1
    }

    private func textBefore(_ index: Int) -> String {
        turns[..<index].reduce("") { $0 + $1.typed }
    }

    private mutating func drain() -> [TypingOp] {
        var ops: [TypingOp] = []
        while head < turns.count {
            let turn = turns[head]
            let desired = Self.normalize(turn.final ?? turn.deltas, after: textBefore(head),
                                         leadingSpace: _leadingSpace)
            var turnOps = Self.diff(from: turn.typed, to: desired)
            if case .backspace(let n)? = turnOps.first, n > maxCorrection {
                skippedCorrections += 1
                turnOps = []
            } else {
                turns[head].typed = desired
            }
            ops += turnOps
            if !desired.isEmpty { hasTyped = true }
            guard turn.done else { break }
            head += 1
        }
        return Self.merge(ops)
    }

    /// Text a turn should show, given everything typed before it.
    static func normalize(_ raw: String, after previous: String, leadingSpace: Bool = false) -> String {
        let body = String(sanitize(raw).drop(while: { $0.isWhitespace }))
        guard !body.isEmpty else { return "" }
        if previous.isEmpty { return leadingSpace ? " " + body : body }
        if previous.last!.isWhitespace { return body }
        return " " + body
    }

    /// Removes control characters and Apple PUA function keys (U+F700–U+F8FF)
    /// that could execute commands, switch editor modes, move the cursor, or
    /// submit forms when posted as synthetic key events. Line/tab controls become
    /// spaces so adjacent words stay separated.
    static func sanitize(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        out.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v == 0x09 || v == 0x0A || v == 0x0D || v == 0x2028 || v == 0x2029 {
                if out.last != " " { out.append(" ") }
            } else if v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) || (v >= 0xF700 && v <= 0xF8FF) {
                continue
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// Backspaces and typing that turn `old` into `new`.
    static func diff(from old: String, to new: String) -> [TypingOp] {
        let o = Array(old), n = Array(new)
        var common = 0
        while common < o.count, common < n.count, o[common] == n[common] { common += 1 }
        var ops: [TypingOp] = []
        if o.count > common { ops.append(.backspace(o.count - common)) }
        if n.count > common { ops.append(.type(String(n[common...]))) }
        return ops
    }

    static func merge(_ ops: [TypingOp]) -> [TypingOp] {
        var out: [TypingOp] = []
        for op in ops {
            switch (out.last, op) {
            case let (.type(a)?, .type(b)): out[out.count - 1] = .type(a + b)
            case let (.backspace(a)?, .backspace(b)): out[out.count - 1] = .backspace(a + b)
            default: out.append(op)
            }
        }
        return out
    }
}
