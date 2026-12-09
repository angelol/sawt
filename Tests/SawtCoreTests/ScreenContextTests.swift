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
        let ctx = ScreenContext(ocrText: text)
        let prompt = ctx.prompt!
        XCTAssertLessThanOrEqual(prompt.utf16.count, ScreenContext.promptLimit)
        XCTAssertTrue(prompt.hasPrefix(ctx.promptPrefix))
        // Cut at a line boundary.
        XCTAssertTrue(prompt.hasSuffix("Friday."))
    }

    func testShortTextUnchanged() {
        XCTAssertEqual(ScreenContext(ocrText: "  hello  ").prompt,
                       "Text visible on the user's screen:\nhello")
        XCTAssertNil(ScreenContext(ocrText: " \n ").prompt)
    }

    func testAppNameOpensThePrompt() {
        XCTAssertEqual(ScreenContext(ocrText: "#platform-infra\nTomasz: hi", appName: "Slack").prompt,
                       "Text visible in the user's Slack window:\n#platform-infra\nTomasz: hi")
    }

    func testAppNameWithoutScreenText() {
        XCTAssertEqual(ScreenContext(ocrText: "", appName: "Ghostty").prompt, "The user is dictating into Ghostty.")
        XCTAssertNil(ScreenContext(ocrText: "", appName: "  ").prompt)
        XCTAssertEqual(ScreenContext(ocrText: "", appName: "Ghostty").keywords, [])
    }

    func testPromptWithAppNameRespectsLimit() {
        let text = String(repeating: "Invoice 4711 for Acme GmbH due Friday.\n", count: 100)
        let prompt = ScreenContext(ocrText: text, appName: "Microsoft Outlook").prompt!
        XCTAssertLessThanOrEqual(prompt.utf16.count, ScreenContext.promptLimit)
        XCTAssertTrue(prompt.hasPrefix("Text visible in the user's Microsoft Outlook window:\n"))
    }
}
