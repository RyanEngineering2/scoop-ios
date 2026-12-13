import XCTest

/// Drives the real app, the share button and the Safari extension in a simulator, against live
/// pages. Every step leaves a screenshot in the results. Needs internet, so a failure can also
/// mean that a site was down or blocked the machine; look at the screenshots first.
final class ScoopUITests: XCTestCase {
    /// A public post with four photos.
    private let post = "https://x.com/perrypumas/status/894001459754180609"
    /// A page with ordinary linked pictures.
    private let gallery = "https://commons.wikimedia.org/wiki/Category:Featured_pictures_of_lighthouses"

    private let app = XCUIApplication()
    private let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - Tests (numbered because they run in name order)

    func test1LinkToPhotos() {
        app.launch()
        snapshot("home")
        let field = app.textFields["link"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.tap()
        field.typeText(post + "\n")

        let save = app.buttons["save"]
        XCTAssertTrue(save.waitForExistence(timeout: 40), "The grid didn't open")
        XCTAssertEqual(save.label, "Save 4 to Photos")
        sleep(4)  // previews
        snapshot("grid")
        save.tap()
        allowPhotos()
        waitForLabel(of: save, containing: "Saved 4", timeout: 60)
        snapshot("saved")
    }

    func test2ShareFromSafari() {
        openInSafari(post)
        snapshot("post in Safari")
        openShareSheet()
        snapshot("share sheet")
        let scoop = safari.cells["Scoop"].firstMatch
        XCTAssertTrue(scoop.waitForExistence(timeout: 20), "Scoop isn't in the share sheet")
        scoop.tap()

        let save = safari.buttons["save"]
        XCTAssertTrue(save.waitForExistence(timeout: 40), "The share button's grid didn't open")
        sleep(4)
        snapshot("grid")
        XCTAssertEqual(save.label, "Save 4 to Photos")
        save.tap()
        allowPhotos()
        waitForLabel(of: save, containing: "Saved 4", timeout: 60)
        snapshot("saved")
    }

    func test3TurnOnSafariExtension() {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.terminate()
        settings.launch()
        for name in ["Apps", "Safari", "Extensions", "Scoop"] { openRow(name, in: settings) }
        snapshot("extension settings")

        let allow = settings.switches.firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout: 10))
        if allow.value as? String != "1" {
            allow.switches.firstMatch.exists ? allow.switches.firstMatch.tap() : allow.tap()
        }
        sleep(2)
        snapshot("extension on")
        for name in ["All Websites", "Other Websites"] where settings.staticTexts[name].exists {
            settings.staticTexts[name].firstMatch.tap()
            settings.staticTexts["Allow"].firstMatch.tap()
            break
        }
        sleep(1)
        snapshot("websites allowed")
    }

    func test4HoldOnOrdinaryPage() {
        hold(on: gallery, nth: 1)
    }

    func test5HoldOnX() {
        hold(on: post, nth: 0)
    }

    // MARK: - Steps

    private func hold(on address: String, nth: Int) {
        openInSafari(address)
        let page = safari.webViews.firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 30))
        sleep(6)
        snapshot("page")
        // Around the middle of the screen, where the first pictures are on both pages.
        let picture = page.images.allElementsBoundByIndex
            .filter { $0.frame.width >= 100 && $0.frame.height >= 100 && $0.isHittable }
            .dropFirst(nth).first
        let point = picture?.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            ?? safari.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        point.press(forDuration: 1.2)
        sleep(2)
        snapshot("after holding")

        let save = page.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Save '")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10), "Scoop's sheet didn't open")
        save.tap()
        allowPhotos()
        let done = page.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Saved '")).firstMatch
        let finished = done.waitForExistence(timeout: 90)
        snapshot("after saving")
        XCTAssertTrue(finished, "Saving didn't finish")
    }

    private func openInSafari(_ address: String) {
        safari.terminate()
        XCUIDevice.shared.system.open(URL(string: address)!)
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 30))
        sleep(8)
        for name in ["Continue", "Not Now", "Close"] where safari.buttons[name].exists {
            safari.buttons[name].firstMatch.tap()
        }
    }

    private func openShareSheet() {
        let share = safari.buttons["ShareButton"]
        if !share.exists, safari.buttons["MoreMenuButton"].exists {
            safari.buttons["MoreMenuButton"].tap()
            sleep(1)
        }
        let button = share.exists ? share : safari.buttons["Share"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "No Share button in Safari")
        button.tap()
        sleep(3)
    }

    private func openRow(_ name: String, in settings: XCUIApplication) {
        let row = settings.staticTexts[name].firstMatch
        for _ in 0..<12 where !(row.exists && row.isHittable) {
            settings.swipeUp()
        }
        if !row.waitForExistence(timeout: 5) { snapshot("no row called \(name)") }
        XCTAssertTrue(row.exists, "No row called \(name)")
        row.tap()
        sleep(2)
    }

    /// Answers the Photos question if it appears.
    private func allowPhotos() {
        let allow = springboard.buttons.matching(
            NSPredicate(format: "label IN {'Allow', 'OK', 'Add Photos Only', 'Allow Full Access'}")).firstMatch
        if allow.waitForExistence(timeout: 6) {
            snapshot("Photos question")
            allow.tap()
        }
    }

    private func waitForLabel(of element: XCUIElement, containing text: String, timeout: TimeInterval) {
        let matches = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)
        let result = XCTWaiter().wait(for: [matches], timeout: timeout)
        if result != .completed { snapshot("waiting for \(text)") }
        XCTAssertEqual(result, .completed, "Never said “\(text)”")
    }

    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
