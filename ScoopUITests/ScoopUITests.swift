import XCTest

/// Drives the real app, the share button and the Safari extension in a simulator, against live
/// pages. Every step leaves a screenshot in the results. Needs internet, so a failure can also
/// mean that a site was down or blocked the machine; look at the screenshots first.
final class ScoopUITests: XCTestCase {
    /// A public post with four photos.
    private let post = "https://x.com/perrypumas/status/894001459754180609"
    /// A page with ordinary linked pictures.
    private let gallery = "https://en.wikipedia.org/wiki/Lighthouse"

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
        waitUntilSaved(save)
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
        waitUntilSaved(save)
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

    func test4HoldOnOrdinaryPage() throws {
        try hold(on: gallery)
    }

    func test5HoldOnX() throws {
        try hold(on: post)
    }

    func test6LookInPhotos() {
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        photos.launch()
        sleep(5)
        for name in ["Continue", "Not Now", "Get Started"] where photos.buttons[name].exists {
            photos.buttons[name].firstMatch.tap()
            sleep(2)
        }
        snapshot("Photos")
    }

    // MARK: - Steps

    private func hold(on address: String) throws {
        openInSafari(address)
        let page = safari.webViews.firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 30))
        snapshot("page")

        // The first real picture that's on screen and clear of Safari's bars.
        let visible = CGRect(x: 0, y: 70, width: safari.frame.width, height: safari.frame.height - 180)
        func firstPicture(in element: XCUIElementSnapshot) -> CGRect? {
            let shown = element.frame.intersection(visible)
            if element.elementType == .image, element.frame.width >= 110, shown.width >= 80, shown.height >= 80 {
                return shown
            }
            return element.children.lazy.compactMap(firstPicture).first
        }
        var target: CGRect?
        for _ in 0..<5 {
            target = try firstPicture(in: page.snapshot())
            if target != nil { break }
            safari.swipeUp(velocity: .slow)
            sleep(1)
        }
        // X hides its pictures from accessibility; its first one sits a third of the way down.
        let point = target.map { CGPoint(x: $0.midX, y: $0.midY) }
            ?? CGPoint(x: safari.frame.midX - 40, y: safari.frame.height * 0.4)
        safari.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: point.x, dy: point.y))
            .press(forDuration: 1.2)
        sleep(2)
        snapshot("after holding")

        let save = page.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Save '")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10), "Scoop's sheet didn't open")
        save.tap()
        allowPhotos()
        snapshot("saving")
        let deadline = Date().addingTimeInterval(120)
        while save.exists, Date() < deadline { sleep(1) }
        let finished = !save.exists
        snapshot("after saving")
        XCTAssertTrue(finished, "The sheet didn't finish and close")
    }

    private func openInSafari(_ address: String) {
        safari.terminate()
        // Safari's welcome cards can swallow the first link, so try again if it's on the start page.
        for _ in 0..<3 {
            XCUIDevice.shared.system.open(URL(string: address)!)
            XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 30))
            sleep(8)
            dismissPopUps()
            if !safari.buttons["VoiceSearchButton"].exists { break }
        }
        // X covers the post with "See this post in the app" a few seconds later.
        sleep(5)
        dismissPopUps()
    }

    private func dismissPopUps() {
        for name in ["Continue", "Not Now", "Close", "close", "Dismiss"] {
            let button = safari.buttons[name].firstMatch
            guard button.exists else { continue }
            button.tap()
            sleep(2)
        }
        if safari.staticTexts["See this post in the app"].exists {
            snapshot("X pop-up")
            // Its close button has no name; it's a circle at the top right.
            safari.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 370, dy: 94)).tap()
            sleep(2)
        }
    }

    private func openShareSheet() {
        // Newer Safari keeps Share behind its "More" button.
        if !safari.buttons["ShareButton"].exists {
            safari.buttons["More"].firstMatch.tap()
            sleep(2)
            snapshot("Safari's More menu")
        }
        let share = safari.buttons.matching(
            NSPredicate(format: "identifier == 'ShareButton' OR label == 'Share'")).firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 10), "No Share button in Safari")
        share.tap()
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

    /// The grid says "Saved 4 to Photos" and closes by itself, but only if nothing failed.
    private func waitUntilSaved(_ save: XCUIElement) {
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline {
            guard save.exists else { return }
            let label = save.label
            if label.hasPrefix("Saved") { return snapshot("saved") }
            if label.hasPrefix("Try") { break }
            usleep(300_000)
        }
        snapshot("not saved")
        XCTFail("Saving didn't finish")
    }

    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
