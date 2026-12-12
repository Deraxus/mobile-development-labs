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
    private func launch(_ scenario: String, reset: Bool = true, offline: Bool = false) {
        app = XCUIApplication()
        app.launchArguments = ["--demo", scenario, "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if reset { app.launchArguments += ["--reset-test-session"] }
        if offline { app.launchArguments += ["--offline-demo"] }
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
        XCTAssertTrue(app.staticTexts["A message to retry"].exists)
        shot("unconfirmed-send")
        let retry = app.buttons["retryOutgoing"].firstMatch
        for _ in 0..<4 {
            if retry.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        XCTAssertTrue(retry.isHittable)
        retry.tap()
        XCTAssertTrue(app.buttons["Send again"].waitForExistence(timeout: 5))
        app.buttons["Send again"].tap()
        XCTAssertTrue(app.staticTexts["Could not confirm delivery"].waitForNonExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts.matching(identifier: "A message to retry").count, 1)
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
        XCTAssertTrue(app.staticTexts["Your session has ended. Please sign in again."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.textFields["username"].exists)
    }

    func testCachedHistoryAndQueuedMessageAfterOfflineRelaunch() {
        launch("offline")
        login(); open()
        let cachedText = app.staticTexts["Study message 55"]
        for _ in 0..<4 {
            if cachedText.exists { break }
            app.swipeUp(velocity: .fast)
        }
        XCTAssertTrue(cachedText.waitForExistence(timeout: 10))
        launch("offline", reset: false, offline: true)
        open()
        let restoredText = app.staticTexts["Study message 55"]
        for _ in 0..<4 {
            if restoredText.exists { break }
            app.swipeUp(velocity: .fast)
        }
        XCTAssertTrue(restoredText.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Showing saved data"].exists || app.staticTexts["No internet connection"].exists)
        editor.tap(); editor.typeText("Queued while offline")
        app.buttons["send"].tap()
        XCTAssertTrue(app.staticTexts["Queued"].waitForExistence(timeout: 5))
        shot("offline-queue")
        launch("offline", reset: false, offline: true)
        open()
        XCTAssertTrue(app.staticTexts["Queued"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Queued while offline"].exists)
        let editButton = app.buttons["editQueued"].firstMatch
        for _ in 0..<4 {
            if editButton.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        XCTAssertTrue(editButton.isHittable)
        editButton.tap()
        let edit = app.descendants(matching: .any)["queuedEditText"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        edit.typeText(" edited")
        app.buttons["Save"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["channelActions"].tap()
        app.buttons["Restore network"].tap()
        open()
        XCTAssertTrue(app.staticTexts["Queued"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "edited")).firstMatch.exists)
    }

    func testUnreadAtEndAndWhileReadingOlderMessages() {
        launch("unread")
        login(); open()
        let injected = app.buttons["demoIncoming"]
        XCTAssertTrue(injected.waitForExistence(timeout: 5))
        for _ in 0..<4 { app.swipeDown(velocity: .fast) }
        injected.tap()
        XCTAssertTrue(app.buttons["jumpToNew"].waitForExistence(timeout: 5))
        shot("new-messages")
        app.buttons["jumpToNew"].tap()
        XCTAssertTrue(app.buttons["jumpToNew"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["New message from a channel member"].exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertFalse(app.staticTexts["unread_general@channel"].exists)
    }

    func testLocalNotificationOpensChannelWarmAndCold() {
        launch("notifications")
        login(); open()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        app.buttons["channelActions"].tap()
        app.buttons["Enable notifications"].tap()
        for title in ["Allow", "Разрешить"] {
            let allow = system.buttons[title].firstMatch
            if allow.waitForExistence(timeout: 2) { allow.tap(); break }
        }
        let target = "study@channel"
        app.buttons["channelActions"].tap()
        app.buttons["demoNew_" + target].tap()
        let banner = system.staticTexts[target].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 15))
        banner.tap()
        XCTAssertTrue(app.navigationBars[target].waitForExistence(timeout: 8))

        app.navigationBars.buttons.element(boundBy: 0).tap()
        let coldTarget = "general@channel"
        app.buttons["channelActions"].tap()
        app.buttons["demoNew_" + coldTarget].tap()
        XCTAssertTrue(system.staticTexts[coldTarget].firstMatch.waitForExistence(timeout: 15))
        app.terminate()
        let top = system.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.001))
        let middle = system.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.75))
        top.press(forDuration: 0.1, thenDragTo: middle)
        let delivered = system.staticTexts[coldTarget].firstMatch
        XCTAssertTrue(delivered.waitForExistence(timeout: 8))
        delivered.tap()
        XCTAssertTrue(app.navigationBars[coldTarget].waitForExistence(timeout: 10))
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
