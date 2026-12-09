import XCTest
@testable import SawtCore

final class ScreenContextTests: XCTestCase {
    func testKeywordsAreDistinctCleanedWords() {
        let ctx = ScreenContext(ocrText: "Tomasz Szczepański 10:17 AM\nThe PR SAWT-1192 bumps Zitadel. Zitadel, again! <b>bold</b> a")
        XCTAssertEqual(ctx.keywords, ["Tomasz", "Szczepański", "10:17", "AM", "The", "PR", "SAWT-1192",
                                      "bumps", "Zitadel", "again", "bbold/b"])
    }

    func testKeywordsHaveNoForbiddenCharacters() {
        let ctx = ScreenContext(ocrText: "a<b>c x>y\r\nz")
        for k in ctx.keywords {
            XCTAssertFalse(k.contains("<") || k.contains(">") || k.contains("\r") || k.contains("\n"), k)
        }
    }

    func testPromptRespectsLimit() {
        let text = String(repeating: "Invoice 4711 for Acme GmbH due Friday.\n", count: 100)
        let prompt = ScreenContext(ocrText: text).prompt!
        XCTAssertLessThanOrEqual(prompt.utf16.count, ScreenContext.promptLimit)
        XCTAssertTrue(prompt.hasPrefix(ScreenContext.promptPrefix))
        // Cut at a line boundary.
        XCTAssertTrue(prompt.hasSuffix("Friday."))
    }

    func testShortTextUnchanged() {
        XCTAssertEqual(ScreenContext(ocrText: "  hello  ").prompt, ScreenContext.promptPrefix + "hello")
        XCTAssertNil(ScreenContext(ocrText: " \n ").prompt)
    }
}
