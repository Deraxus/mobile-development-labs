import XCTest
import UIKit

@MainActor
final class ChatUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        addUIInterruptionMonitor(withDescription: "Password suggestion") { alert in
            for label in ["Not Now", "Не сейчас"] {
                if alert.buttons[label].exists { alert.buttons[label].tap(); return true }
            }
            return false
        }
    }
    override func tearDown() async throws {
        app?.terminate()
        XCUIDevice.shared.orientation = .portrait
    }
    private func launch(_ scenario: String, reset: Bool = true) {
        app = XCUIApplication()
        app.launchArguments = ["--demo", scenario, "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if reset { app.launchArguments += ["--reset-test-session"] }
        app.launch()
    }
    private func login(_ user: String = "student", password: String = "lab3") {
        let username = app.textFields["username"]
        XCTAssertTrue(username.waitForExistence(timeout: 10))
        username.tap(); username.typeText(user)
        let secret = app.secureTextFields["password"]
        secret.tap(); secret.typeText(password)
        app.buttons["login"].tap()
    }
    private func open(_ channel: String = "general@channel") {
        XCTAssertTrue(app.buttons["channel_" + channel].waitForExistence(timeout: 10))
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        _ = system.buttons["Не сейчас"].waitForExistence(timeout: 2)
        for label in ["Not Now", "Не сейчас"] {
            if system.buttons[label].exists { system.buttons[label].tap() }
            if app.buttons[label].exists { app.buttons[label].tap() }
        }
        let button = app.buttons["channel_" + channel]
        if button.isHittable { button.tap() }
        else { button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
    }
    private var editor: XCUIElement { app.descendants(matching: .any).matching(identifier: "draft").firstMatch }
    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testWrongPasswordThenLogin() {
        launch("login")
        login(password: "wrong")
        XCTAssertTrue(app.otherElements["loginError"].waitForExistence(timeout: 5) || app.staticTexts["Incorrect username or password"].exists)
        let secret = app.secureTextFields["password"]
        secret.tap()
        secret.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "lab3")
        app.buttons["login"].tap()
        XCTAssertTrue(app.buttons["channel_general@channel"].waitForExistence(timeout: 10))
        shot("channels")
    }
    func testDraftsRestoreAfterSwitchRotationAndRelaunch() {
        launch("drafts")
        login(); open()
        let first = editor
        first.tap(); first.typeText("First draft")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        open("study@channel")
        editor.tap(); editor.typeText("Second draft")
        XCUIDevice.shared.orientation = .landscapeLeft
        let rotated = expectation(for: NSPredicate { _, _ in self.app.windows.firstMatch.frame.width > self.app.windows.firstMatch.frame.height }, evaluatedWith: app)
        wait(for: [rotated], timeout: 5)
        XCTAssertEqual(editor.value as? String, "Second draft")
        shot("landscape-draft")
        app.buttons["channel_general@channel"].tap()
        XCTAssertEqual(editor.value as? String, "First draft")
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments.removeAll { $0 == "--reset-test-session" }
        app.launch()
        open()
        XCTAssertEqual(editor.value as? String, "First draft")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        open("study@channel")
        XCTAssertEqual(editor.value as? String, "Second draft")
    }
    func testUnconfirmedSendManualRetryAndLogout() {
        launch("sendFailure")
        login(); open()
        editor.tap(); editor.typeText("A message to retry")
        app.buttons["send"].tap()
        XCTAssertTrue(app.staticTexts["Could not confirm delivery"].waitForExistence(timeout: 10))
        XCTAssertEqual(editor.value as? String, "A message to retry")
        shot("unconfirmed-send")
        app.buttons["send"].tap()
        XCTAssertTrue(app.buttons["Send again"].waitForExistence(timeout: 5))
        app.buttons["Send again"].tap()
        XCTAssertTrue(app.staticTexts["Sent"].waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["logout"].tap()
        XCTAssertTrue(app.textFields["username"].waitForExistence(timeout: 5))
    }
    func testImageStaysOpenAcrossRotationAndReturnsToChat() {
        launch("images")
        login(); open()
        let photo = app.buttons["Open image"]
        _ = photo.waitForExistence(timeout: 5)
        for _ in 0..<4 {
            if photo.exists { break }
            app.swipeDown()
        }
        XCTAssertTrue(photo.waitForExistence(timeout: 5)); photo.tap()
        XCTAssertTrue(app.buttons["closeImage"].waitForExistence(timeout: 5))
        app.pinch(withScale: 2, velocity: 1)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["closeImage"].waitForExistence(timeout: 5))
        shot("full-image")
        app.buttons["closeImage"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["general@channel"].exists)
    }
    func testPaginationRetainsMessages() {
        launch("pages")
        login(); open()
        for _ in 0..<8 {
            if app.buttons["older"].isHittable { break }
            app.swipeDown(velocity: .fast)
        }
        XCTAssertTrue(app.buttons["older"].isHittable)
        let text = "Study message 36"
        let message = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR value == %@", text, text)).firstMatch
        XCTAssertTrue(message.exists)
        let originalY = message.frame.minY
        app.buttons["older"].tap()
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertTrue(message.isHittable)
        XCTAssertEqual(message.frame.minY, originalY, accuracy: 120)
        shot("message-history")
    }
    func testUnauthorizedEndsSession() {
        launch("unauthorized")
        login()
        XCTAssertTrue(app.buttons["channel_general@channel"].waitForExistence(timeout: 10))
        app.buttons["channel_general@channel"].tap()
        XCTAssertTrue(app.textFields["username"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Your session has ended. Please sign in again."].exists)
    }

    func testLargeTextWithKeyboard() {
        app = XCUIApplication()
        app.launchArguments = ["--demo", "largeText", "--reset-test-session", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        app.launch()
        login(); open()
        editor.tap()
        editor.typeText("A long draft that remains editable with the keyboard and large system text. More text on the next line.")
        XCTAssertTrue(app.buttons["send"].isHittable)
        XCTAssertTrue(editor.isHittable)
        shot("large-text-keyboard")
    }
}
