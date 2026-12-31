import UIKit
import XCTest

@MainActor
final class FlowUITests: XCTestCase {
    private func keep(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func waitForFrames(_ app: XCUIApplication) {
        let use = app.buttons["useFrames"]
        let ready = NSPredicate(format: "exists == true AND isEnabled == true")
        let rendered = expectation(for: ready, evaluatedWith: use)
        wait(for: [rendered], timeout: 60)
    }

    private func launch(_ demo: String, _ language: String? = nil) -> XCUIApplication {
        executionTimeAllowance = 900
        let app = XCUIApplication()
        app.launchArguments = ["-demo", demo]
        if let language { app.launchArguments += ["-AppleLanguages", "(\(language))", "-AppleLocale", language] }
        app.launch()
        return app
    }

    private func localizedShots(_ language: String) {
        var app = launch("home", language)
        XCTAssertTrue(app.buttons["draw"].waitForExistence(timeout: 90))
        sleep(1)
        keep(app, "\(language)-home")
        app.terminate()
        app = launch("editor", language)
        XCTAssertTrue(app.buttons["save"].waitForExistence(timeout: 90))
        sleep(1)
        keep(app, "\(language)-editor")
    }

    func testChinese() { localizedShots("zh-Hans") }

    func testJapanese() { localizedShots("ja") }

    func testHome() {
        let app = launch("home")
        XCTAssertTrue(app.buttons["draw"].waitForExistence(timeout: 90))
        sleep(1)
        keep(app, "store-01-home")
    }

    func testLivePhotoEntryDoesNotReplaceAnyOfTheFourCreationTools() {
        let app = launch("home", "zh-Hans")
        let live = app.buttons["livePhoto"]
        XCTAssertTrue(live.waitForExistence(timeout: 90))
        XCTAssertTrue(live.isHittable)
        XCTAssertEqual(live.label, "实况照片")
        for id in ["video", "draw", "single", "photos"] {
            XCTAssertTrue(app.buttons[id].exists, id)
        }
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testHomeFlipBookPausesJumpsAndResumes() {
        let app = launch("home")
        let auto = app.buttons["autoFlip"]
        XCTAssertTrue(auto.waitForExistence(timeout: 90))
        XCTAssertEqual(auto.isSelected, !UIAccessibility.isReduceMotionEnabled)
        if UIAccessibility.isReduceMotionEnabled {
            XCTAssertEqual(app.staticTexts["pageNumber"].label, "3/12")
        }
        app.descendants(matching: .any).matching(identifier: "flipBook").firstMatch.tap()
        XCTAssertFalse(auto.isSelected)

        let strip = app.scrollViews["sampleStrip"]
        let first = app.buttons["sample-0"]
        for _ in 0..<6 {
            if first.exists && strip.frame.contains(CGPoint(x: first.frame.midX, y: first.frame.midY)) { break }
            strip.swipeRight()
        }
        first.tap()
        XCTAssertEqual(app.staticTexts["pageNumber"].label, "1/12")
        XCTAssertFalse(auto.isSelected)
        auto.tap()
        XCTAssertTrue(auto.isSelected)
    }

    func testEditor() {
        let app = launch("editor")
        XCTAssertTrue(app.buttons["save"].waitForExistence(timeout: 90))
        sleep(1)
        keep(app, "store-02-editor")
        app.buttons["play"].tap()
        sleep(1)
        app.buttons["play"].tap()
    }

    func testDrawThenMakeASet() {
        let app = launch("draw")
        XCTAssertTrue(app.buttons["done"].waitForExistence(timeout: 90))
        sleep(1)
        keep(app, "store-03-draw")
        app.buttons["done"].tap()
        XCTAssertTrue(app.buttons["save"].waitForExistence(timeout: 30))
        keep(app, "store-04-drawn-set")
    }

    func testOnePictureMoves() {
        let app = launch("motion")
        XCTAssertTrue(app.buttons["motion-sway"].waitForExistence(timeout: 90))
        app.buttons["motion-sway"].tap()
        waitForFrames(app)
        sleep(2)
        keep(app, "store-05-motion")
        app.buttons["useFrames"].tap()
        XCTAssertTrue(app.buttons["save"].waitForExistence(timeout: 30))
    }

    func testMotionCanStepPauseAndPlayWithoutChangingTheSet() {
        let app = launch("motion")
        XCTAssertTrue(app.buttons["motionPlay"].waitForExistence(timeout: 90))
        waitForFrames(app)
        let play = app.buttons["motionPlay"]
        let number = app.staticTexts["pageNumber"]
        XCTAssertEqual(play.isSelected, !UIAccessibility.isReduceMotionEnabled)
        if play.isSelected { play.tap() }
        XCTAssertFalse(play.isSelected)
        let initial = number.label
        app.buttons["motionNext"].tap()
        XCTAssertNotEqual(number.label, initial)
        app.buttons["motionPrevious"].tap()
        XCTAssertEqual(number.label, initial)
        play.tap()
        XCTAssertTrue(play.isSelected)
        app.buttons["motionNext"].tap()
        XCTAssertFalse(play.isSelected)
        XCTAssertTrue(app.buttons["useFrames"].isEnabled)
        app.buttons["useFrames"].tap()
        XCTAssertTrue(app.buttons["save"].waitForExistence(timeout: 30))
        XCTAssertEqual(app.staticTexts["pageNumber"].label, "1/8")
    }

    func testReviewDemo() {
        let app = launch("editor")
        XCTAssertTrue(app.buttons["save"].waitForExistence(timeout: 90))
    }
}
