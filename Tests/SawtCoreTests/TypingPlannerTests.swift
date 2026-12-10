import XCTest
@testable import SawtCore

final class TypingPlannerTests: XCTestCase {
    /// Applies ops to a string the way a text field would.
    func apply(_ ops: [TypingOp], to field: inout String) {
        for op in ops {
            switch op {
            case .type(let s): field += s
            case .backspace(let n): field.removeLast(min(n, field.count))
            }
        }
    }

    func testLiveDeltasDropLeadingSpaceOfDictation() {
        var p = TypingPlanner()
        var field = ""
        apply(p.delta(itemId: "a", text: " Please"), to: &field)
        apply(p.delta(itemId: "a", text: " send"), to: &field)
        XCTAssertEqual(field, "Please send")
        XCTAssertTrue(p.hasTyped)
        // Final equal to joined deltas apart from the leading space: no edits.
        XCTAssertEqual(p.completed(itemId: "a", transcript: "Please send"), [])
        XCTAssertTrue(p.allTurnsFinished)
    }

    func testFinalCorrectsTypedText() {
        var p = TypingPlanner()
        var field = ""
        apply(p.delta(itemId: "a", text: " the Drant cluster"), to: &field)
        let ops = p.completed(itemId: "a", transcript: "the Qdrant cluster.")
        // Common prefix "the " stays; "Drant cluster" (13 characters) is replaced.
        XCTAssertEqual(ops, [.backspace(13), .type("Qdrant cluster.")])
        apply(ops, to: &field)
        XCTAssertEqual(field, "the Qdrant cluster.")
    }

    func testLaterTurnWaitsForEarlierFinal() {
        var p = TypingPlanner()
        var field = ""
        apply(p.delta(itemId: "a", text: " One"), to: &field)
        p.committed(itemId: "a")
        // Turn b's deltas arrive before a's final: held back.
        XCTAssertEqual(p.delta(itemId: "b", text: " Two"), [])
        XCTAssertEqual(field, "One")
        apply(p.completed(itemId: "a", transcript: "One."), to: &field)
        XCTAssertEqual(field, "One. Two")
        apply(p.completed(itemId: "b", transcript: "Two."), to: &field)
        XCTAssertEqual(field, "One. Two.")
        XCTAssertEqual(p.fullText, "One. Two.")
    }

    func testOutOfOrderFinals() {
        var p = TypingPlanner()
        var field = ""
        apply(p.delta(itemId: "a", text: " One"), to: &field)
        apply(p.delta(itemId: "b", text: " Two"), to: &field)
        // b's final first: still held back until a is done.
        XCTAssertEqual(p.completed(itemId: "b", transcript: "Two."), [])
        apply(p.completed(itemId: "a", transcript: "One."), to: &field)
        XCTAssertEqual(field, "One. Two.")
        XCTAssertTrue(p.allTurnsFinished)
    }

    func testSeparatorNotDoubled() {
        var p = TypingPlanner()
        var field = ""
        apply(p.completed(itemId: "a", transcript: "Line one. "), to: &field)
        apply(p.completed(itemId: "b", transcript: " Line two."), to: &field)
        XCTAssertEqual(field, "Line one. Line two.")
    }

    func testEmptyTurnTypesNothing() {
        var p = TypingPlanner()
        XCTAssertEqual(p.completed(itemId: "a", transcript: ""), [])
        XCTAssertFalse(p.hasTyped)
        XCTAssertTrue(p.allTurnsFinished)
    }

    func testFailedTurnKeepsDeltas() {
        var p = TypingPlanner()
        var field = ""
        apply(p.delta(itemId: "a", text: " Partial"), to: &field)
        XCTAssertEqual(p.failed(itemId: "a"), [])
        XCTAssertEqual(field, "Partial")
        XCTAssertTrue(p.allTurnsFinished)
    }

    func testGraphemeAwareBackspace() {
        var p = TypingPlanner()
        var field = ""
        apply(p.delta(itemId: "a", text: "Grüße 👋🏽 x"), to: &field)
        let ops = p.completed(itemId: "a", transcript: "Grüße 👋🏽 y")
        XCTAssertEqual(ops, [.backspace(1), .type("y")])
        apply(ops, to: &field)
        XCTAssertEqual(field, "Grüße 👋🏽 y")
    }

    func testLargeCorrectionIsSkipped() {
        var p = TypingPlanner(maxCorrection: 10)
        var field = ""
        apply(p.delta(itemId: "a", text: " Hello wrold, this is a long dictation that goes on"), to: &field)
        // Fixing "wrold" would delete ~40 characters: skipped, typed text stays.
        XCTAssertEqual(p.completed(itemId: "a", transcript: "Hello world, this is a long dictation that goes on."), [])
        XCTAssertEqual(field, "Hello wrold, this is a long dictation that goes on")
        XCTAssertEqual(p.skippedCorrections, 1)
        XCTAssertEqual(p.fullText, "Hello world, this is a long dictation that goes on.")
        XCTAssertTrue(p.allTurnsFinished)
    }

    func testAppendOnlyFinalIsNotCapped() {
        var p = TypingPlanner(maxCorrection: 2)
        var field = ""
        apply(p.delta(itemId: "a", text: " Short"), to: &field)
        apply(p.completed(itemId: "a", transcript: "Short sentence with more words at the end."), to: &field)
        XCTAssertEqual(field, "Short sentence with more words at the end.")
    }

    func testLeadingSpaceWhenContinuingText() {
        var p = TypingPlanner(leadingSpace: true)
        var field = "First dictation."
        apply(p.delta(itemId: "a", text: " Second"), to: &field)
        apply(p.completed(itemId: "a", transcript: "Second one."), to: &field)
        XCTAssertEqual(field, "First dictation. Second one.")
        XCTAssertEqual(p.fullText, " Second one.")
    }

    func testLeadingSpaceFixedOnceTyped() {
        var p = TypingPlanner()
        var field = ""
        apply(p.delta(itemId: "a", text: " Hello"), to: &field)
        p.leadingSpace = true  // too late: text is already typed
        apply(p.completed(itemId: "a", transcript: "Hello."), to: &field)
        XCTAssertEqual(field, "Hello.")
    }

    func testLeadingSpaceSetBeforeFirstText() {
        var p = TypingPlanner()
        p.leadingSpace = true
        var field = "Before."
        apply(p.completed(itemId: "a", transcript: "After."), to: &field)
        XCTAssertEqual(field, "Before. After.")
    }

    func testDeltasAfterFinalIgnored() {
        var p = TypingPlanner()
        var field = ""
        apply(p.completed(itemId: "a", transcript: "Done."), to: &field)
        XCTAssertEqual(p.delta(itemId: "a", text: " late"), [])
        XCTAssertEqual(field, "Done.")
    }

    func testControlCharactersSanitizedInDeltasAndFinals() {
        var p = TypingPlanner()
        var field = ""
        let raw = " run\r\ncmd \nnow\t\u{2028}line\u{2029}end\u{001B}:!id\u{0003}\u{007F}\u{0085}\u{F700}\u{F728}ok"
        apply(p.delta(itemId: "a", text: raw), to: &field)
        XCTAssertEqual(field, "run cmd now line end:!idok")
        apply(p.completed(itemId: "a", transcript: raw), to: &field)
        XCTAssertEqual(field, "run cmd now line end:!idok")
        XCTAssertEqual(p.fullText, "run cmd now line end:!idok")
        XCTAssertFalse(field.unicodeScalars.contains {
            $0.value < 0x20 || $0.value == 0x7F
                || ($0.value >= 0x80 && $0.value <= 0x9F)
                || $0.value == 0x2028 || $0.value == 0x2029
                || ($0.value >= 0xF700 && $0.value <= 0xF8FF)
        })
    }

    func testControlSanitizationPreservesDiacriticsAndEmoji() {
        var p = TypingPlanner()
        var field = ""
        apply(p.completed(itemId: "a", transcript: " Grüße 👋🏽 صوت — Szczepański"), to: &field)
        XCTAssertEqual(field, "Grüße 👋🏽 صوت — Szczepański")
    }
}
