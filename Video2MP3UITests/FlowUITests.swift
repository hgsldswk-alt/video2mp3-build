import XCTest

final class FlowUITests: XCTestCase {
    private enum StoreLanguage: String, CaseIterable {
        case english = "en", simplified = "zh-Hans", traditional = "zh-Hant", japanese = "ja"

        var locale: String {
            switch self {
            case .english: return "en_US"
            case .simplified: return "zh_CN"
            case .traditional: return "zh_TW"
            case .japanese: return "ja_JP"
            }
        }
    }

    private var app: XCUIApplication!
    private var sandbox = UUID()

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        sandbox = UUID()
    }

    private func launch(language: StoreLanguage = .english, flags: [String] = []) {
        app.launchArguments = ["-seed", "-AppleLanguages", "(\(language.rawValue))",
                               "-AppleLocale", language.locale] + flags
        app.launchEnvironment["VIDEO2MP3_SEED_SANDBOX"] = sandbox.uuidString
        app.launch()
    }

    private func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
    private func label(_ id: String) -> XCUIElement { app.staticTexts[id].firstMatch }

    private func tap(_ id: String, timeout: TimeInterval = 22) {
        let element = button(id)
        makeVisible(element, id: id, timeout: timeout)
        XCTAssertTrue(element.isEnabled, id)
        element.tap()
    }

    private func makeVisible(_ element: XCUIElement, id: String, timeout: TimeInterval = 12) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), id)
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<6 where !element.isHittable {
            if scroll.exists { scroll.swipeUp() } else { app.swipeUp() }
        }
        XCTAssertTrue(element.isHittable, id)
    }

    private func shot(_ name: String) throws {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let path = ProcessInfo.processInfo.environment["SHOTS_DIR"]
            ?? ProcessInfo.processInfo.environment["TEST_RUNNER_SHOTS_DIR"] {
            let target = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try screenshot.pngRepresentation.write(to: target.appendingPathComponent(name + ".png"))
        }
    }

    func testDefaultMP3ShareAndRecent() {
        launch()
        tap("home.choose")
        XCTAssertEqual(button("editor.export").label, "Export MP3")
        tap("editor.export")
        XCTAssertTrue(label("result.ready").waitForExistence(timeout: 35))
        XCTAssertEqual(label("result.format").label, "MP3")
        XCTAssertTrue(label("result.filename").label.hasSuffix(".mp3"))
        XCTAssertEqual(label("result.bitrate").label, "192 kbps")
        tap("result.play")
        XCTAssertTrue(app.sliders["result.seek"].firstMatch.waitForExistence(timeout: 8))
        tap("result.share")
        let close = app.buttons.matching(NSPredicate(format: "label IN %@", ["Close", "Cancel"])).firstMatch
        let copy = app.buttons["Copy"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 4) || copy.waitForExistence(timeout: 12),
                      "The native activity sheet must appear")
        if close.exists && close.isHittable { close.tap() }
        else {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.52))
            start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        }
        tap("result.home")
        tap("home.recent.0")
        XCTAssertEqual(label("result.format").label, "MP3")
    }

    func testM4AOriginalMode() {
        launch()
        tap("quality.original")
        tap("home.choose")
        tap("editor.export")
        XCTAssertTrue(label("result.ready").waitForExistence(timeout: 35))
        XCTAssertEqual(label("result.format").label, "M4A")
        XCTAssertTrue(label("result.filename").label.hasSuffix(".m4a"))
    }

    func testCustomSelection() {
        launch()
        tap("home.choose")
        tap("quality.custom")
        let trim = app.switches["custom.trim"].firstMatch
        makeVisible(trim, id: "custom.trim")
        trim.tap()
        let end = app.textFields["custom.end"].firstMatch
        makeVisible(end, id: "custom.end")
        end.tap()
        let text = end.value as? String ?? ""
        end.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count) + "2")
        if app.keyboards.firstMatch.exists {
            let dismiss = app.keyboards.buttons["Done"].firstMatch
            if dismiss.waitForExistence(timeout: 2) { dismiss.tap() }
            else { app.scrollViews.firstMatch.swipeDown() }
        }
        tap("editor.export")
        XCTAssertTrue(label("result.ready").waitForExistence(timeout: 35))
        XCTAssertEqual(label("result.duration").label, "00:02")
    }

    func testCodeRequiresPreviewBeforeApplying() {
        launch()
        tap("home.settings")
        tap("settings.code")
        let input = app.textFields["code.input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap()
        input.typeText("V2MP3:MP3:320")
        XCTAssertFalse(button("code.apply").exists)
        tap("code.preview")
        XCTAssertTrue(label("code.review").waitForExistence(timeout: 8))
        tap("code.apply")
        tap("home.choose")
        XCTAssertTrue(button("editor.export").waitForExistence(timeout: 20))
    }

    func testBatchTwoVideos() {
        launch()
        tap("home.seedBatch")
        tap("batch.export")
        XCTAssertTrue(button("batch.result.0").waitForExistence(timeout: 40))
        XCTAssertTrue(button("batch.result.1").waitForExistence(timeout: 40))
        XCTAssertEqual(label("batch.count").label, "2 of 2 exported")
        XCTAssertTrue(button("batch.saveAll").exists)
    }

    func testReviewDemo() {
        launch()
        tap("home.choose")
        tap("editor.export")
        XCTAssertTrue(label("result.ready").waitForExistence(timeout: 35))
        tap("result.play")
        tap("result.delivery")
        XCTAssertTrue(button("delivery.save").waitForExistence(timeout: 8))
    }

    func testStoreScreenshots() throws {
        executionTimeAllowance = 900
        for language in StoreLanguage.allCases {
            let prefix = "store-\(language.rawValue)"
            launch(language: language, flags: ["-store-shots"])
            XCTAssertTrue(button("home.choose").waitForExistence(timeout: 15))
            try shot("\(prefix)-01-home")
            tap("home.choose")
            tap("quality.custom")
            let trim = app.switches["custom.trim"].firstMatch
            makeVisible(trim, id: "custom.trim")
            trim.tap()
            makeVisible(app.textFields["custom.end"].firstMatch, id: "custom.end")
            try shot("\(prefix)-02-editor")
            tap("editor.export")
            XCTAssertTrue(label("result.ready").waitForExistence(timeout: 35))
            try shot("\(prefix)-03-result")
            tap("result.delivery")
            XCTAssertTrue(button("delivery.ringtone").waitForExistence(timeout: 8))
            try shot("\(prefix)-05-delivery")
            app.terminate()
            launch(language: language, flags: ["-store-shots", "-seed-batch"])
            tap("home.choose")
            tap("batch.export")
            XCTAssertTrue(button("batch.result.1").waitForExistence(timeout: 40))
            try shot("\(prefix)-04-batch")
            app.terminate()
        }
    }
}
