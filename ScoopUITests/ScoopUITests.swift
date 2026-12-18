import XCTest

/// Drives the real app, the share button and the Safari extension in a simulator, against live
/// pages. Every step leaves a screenshot in the results. Needs internet, so a failure can also
/// mean that a site was down or blocked the machine; look at the screenshots first.
final class ScoopUITests: XCTestCase {
    /// A public post with four photos.
    private let post = "https://x.com/perrypumas/status/894001459754180609"
    /// A public post with a photo and a short video.
    private let videoPost = "https://x.com/i/status/1577855540407197696"
    /// A public post with only a video, in 720p, 360p and 180p.
    private let singleVideoPost = "https://x.com/i/status/1065692031626829824"
    /// A four-page work from pixiv's own account.
    private let work = "https://www.pixiv.net/artworks/152819011"
    /// An all-ages work that pixiv only shows to people who are signed in.
    private let signedInOnlyWork = "https://www.pixiv.net/artworks/153209413"
    /// No such post.
    private let missingPost = "https://x.com/i/status/1"
    /// A page with ordinary linked pictures.
    private let gallery = "https://en.wikipedia.org/wiki/Lighthouse"
    /// A pixiv artist with about 40 works.
    private let pixivArtist = "https://www.pixiv.net/en/users/34037353"
    /// An X account whose newest posts have pictures.
    private let xAccount = "https://x.com/NASA"
    /// A pixiv animation (ugoira) of 12 frames, which anyone can see.
    private let animation = "https://www.pixiv.net/artworks/153250765"

    private let app = XCUIApplication()
    private let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    /// Set by test3. Without the extension there's nothing to hold a picture for.
    private static var extensionIsOn = false

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - Tests (numbered because they run in name order)

    func test1LinkToPhotos() {
        save(4, from: post)
    }

    func test1PixivLinkToPhotos() {
        save(4, from: work)
    }

    func test1VideoLinkToPhotos() {
        save(2, from: videoPost, quality: "480p")
    }

    /// The way a signed-in look-up goes: X's own website in a web view nobody sees. Without an
    /// account here, X only shows what anyone may see, which is enough to check the way.
    func test1VideoLinkFromXWebsite() {
        save(1, from: singleVideoPost, quality: "360p", arguments: ["-ScoopReadsXWebsite", "YES"])
    }

    func test2ShareFromSafari() {
        openInSafari(post)
        snapshot("post in Safari")
        let save = shareToScoop()
        sleep(4)
        snapshot("grid")
        XCTAssertEqual(save.label, "Save 4 to Photos")
        save.tap()
        allowPhotos()
        waitUntilSaved(save)
    }

    func test3TurnOnSafariExtension() {
        // Safari only lists the extension once the app has been opened.
        app.launch()
        sleep(5)
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.terminate()
        settings.launch()
        for name in ["Apps", "Safari", "Extensions", "Scoop"] { openRow(name, in: settings) }
        snapshot("extension settings")

        let allow = settings.switches.firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout: 10))
        if allow.value as? String != "1" {
            flip(allow)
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
        Self.extensionIsOn = true
    }

    func test4HoldOnOrdinaryPage() throws {
        try hold(on: gallery)
    }

    func test5HoldOnX() throws {
        try hold(on: post)
    }

    func test5HoldOnXVideo() throws {
        try hold(on: singleVideoPost, quality: "360p")
    }

    /// With the setting on, sharing a post saves it without a tap on Save.
    func test6ShareStraightAway() {
        openInSafari(post)
        _ = shareToScoop()
        let straightAway = safari.switches["straight-away"].firstMatch
        XCTAssertTrue(straightAway.waitForExistence(timeout: 10), "The setting isn't shown for an X post")
        XCTAssertEqual(straightAway.value as? String, "0", "It should be off until someone turns it on")
        flip(straightAway)
        sleep(1)
        snapshot("setting on")
        XCTAssertEqual(straightAway.value as? String, "1", "The setting didn't turn on")
        XCTAssertEqual(safari.buttons["save"].label, "Save 4 to Photos", "Turning it on shouldn't save by itself")
        safari.buttons["Cancel"].firstMatch.tap()
        sleep(3)

        // Nothing taps Save from here on.
        let save = shareToScoop()
        snapshot("saving by itself")
        allowPhotos()
        waitUntilSaved(save)
    }

    /// What didn't load offers the site's own sign-in page. (Signing in needs a real account.)
    func test8SignInPages() {
        for (link, site) in [(signedInOnlyWork, "pixiv"), (missingPost, "X")] {
            app.launch()
            let field = app.textFields["link"]
            XCTAssertTrue(field.waitForExistence(timeout: 20))
            field.tap()
            field.typeText(link + "\n")
            let signIn = app.buttons["sign-in"]
            XCTAssertTrue(signIn.waitForExistence(timeout: 40), "No sign-in button for \(site)")
            snapshot("\(site) needs a sign-in")
            XCTAssertEqual(signIn.label, "Sign In to \(site)")
            signIn.tap()

            let page = app.webViews.firstMatch
            XCTAssertTrue(page.waitForExistence(timeout: 20), "\(site)'s sign-in page didn't open")
            sleep(8)
            snapshot("\(site) sign-in page")
            // GitHub's machines can get a "Performing security verification" page instead, which a
            // phone at home normally doesn't. So this is only looked at in the screenshots.
            var hasForm = false
            for _ in 0..<30 where !hasForm {
                hasForm = page.textFields.firstMatch.exists || page.secureTextFields.firstMatch.exists
                if !hasForm { sleep(1) }
            }
            snapshot("\(site) sign-in page \(hasForm ? "with" : "without") a form")
            app.navigationBars["Sign In to \(site)"].buttons["Cancel"].tap()
            sleep(1)
            XCTAssertTrue(signIn.exists, "Cancel didn't go back")
            app.terminate()
        }
    }

    func test7LookInPhotos() {
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        photos.launch()
        sleep(5)
        for name in ["Continue", "Not Now", "Get Started"] where photos.buttons[name].exists {
            photos.buttons[name].firstMatch.tap()
            sleep(2)
        }
        snapshot("Photos")
    }

    /// A whole pixiv profile, a batch at a time, into Files: the app's own folder, so the CI can
    /// list what arrived.
    func test9aPixivProfileToFiles() {
        let save = open(pixivArtist, arguments: ["-ScoopFilesInDocuments", "YES", "-destination", "files"])
        let loadMore = app.buttons["load-more"]
        XCTAssertTrue(loadMore.waitForExistence(timeout: 20), "No Load More")
        let first = count(in: save.label)
        XCTAssertGreaterThanOrEqual(first, 24, "The first batch is smaller than 24 works")
        XCTAssertTrue(app.staticTexts["Posts by 花月 (pixiv), newest first"].exists)
        sleep(3)  // previews
        snapshot("pixiv profile")
        loadMore.tap()
        let deadline = Date().addingTimeInterval(60)
        while count(in: save.label) == first && Date() < deadline { sleep(1) }
        XCTAssertGreaterThan(count(in: save.label), first, "Load More added nothing")
        snapshot("pixiv profile, more")

        // Load More scrolled the grid down: pick three of the tiles in view.
        let selectNone = app.buttons["Select None"]
        let top = selectNone.frame.maxY + 30
        let bottom = app.descendants(matching: .any)["destination"].firstMatch.frame.minY
        selectNone.tap()
        let tiles = app.buttons.matching(NSPredicate(format: "label == 'Picture'"))
        var picked = 0
        for index in 0..<tiles.count where picked < 3 {
            let tile = tiles.element(boundBy: index)
            guard tile.frame.minY > top, tile.frame.maxY < bottom, tile.isHittable else { continue }
            tile.tap()
            picked += 1
        }
        XCTAssertEqual(save.label, "Save 3 to Files")
        XCTAssertTrue(app.descendants(matching: .any)["folder"].firstMatch.label.hasSuffix("Scoop › 花月 (pixiv)"))
        snapshot("three picked")
        save.tap()
        waitUntilSaved(save)
    }

    /// The folder picker, the first time Files is chosen, then saving into a folder picked once.
    /// The picker runs apart from the app, where the tests can't reach, so a launch argument picks
    /// a folder for them the way the picker hands it over.
    func test9bFolderPicker() {
        var save = open(work, arguments: ["-destination", "files"])
        save.tap()
        sleep(4)
        snapshot("folder picker")
        save = open(work, arguments: ["-destination", "files", "-ScoopPicksFolder", "YES"])
        save.tap()
        waitUntilSaved(save)
        // Picked once: from then on it's there without asking.
        save = open(work, arguments: ["-destination", "files"])
        let folder = app.descendants(matching: .any)["folder"].firstMatch
        XCTAssertTrue(folder.exists && folder.label.hasPrefix("Saves in Picked › "), "No folder: \(folder.exists ? folder.label : "")")
        snapshot("folder remembered")
    }

    /// Without an X account, X shows only a few posts of a profile, and Scoop offers to sign in.
    func test9cXProfileSignedOut() throws {
        let save = open(xAccount, arguments: ["-ScoopDebug", "YES"], mayFail: true)
        if !save.exists {
            let said = shownTexts().joined(separator: " | ")
            XCTAssertTrue(app.buttons["sign-in"].exists, "No sign-in: \(said)")
            // GitHub's machines get X's "Just a moment..." check instead of the profile. Phones don't.
            if said.contains("Just a moment") { throw XCTSkip("X checked this machine instead: \(said)") }
            return XCTFail("The grid didn't open: \(said)")
        }
        XCTAssertGreaterThanOrEqual(count(in: save.label), 3)
        XCTAssertTrue(app.buttons["sign-in"].waitForExistence(timeout: 5), "No sign-in for the rest")
        XCTAssertFalse(app.buttons["load-more"].exists)
        sleep(4)  // previews
        snapshot("X profile, signed out")
        app.swipeUp()
        snapshot("X profile, signed out, end")
    }

    /// A pixiv animation made into a GIF, saved straight into the folder picked: no folder for the artist.
    func test9dAnimationAsGIFToFiles() {
        let save = open(animation, arguments: ["-ScoopFilesInDocuments", "YES", "-destination", "files"])
        XCTAssertTrue(app.buttons["GIF"].waitForExistence(timeout: 5), "No GIF tile")
        XCTAssertTrue(app.navigationBars["1 GIF"].exists, "The title doesn't say 1 GIF")
        let perAccount = app.switches["per-account"]
        XCTAssertTrue(perAccount.exists, "No switch for a folder per account")
        // The switch itself is at the row's end; a tap in the middle can miss it.
        if perAccount.value as? String == "1" { perAccount.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        XCTAssertEqual(perAccount.value as? String, "0")
        XCTAssertEqual(app.descendants(matching: .any)["folder"].firstMatch.label, "Saves in Scoop")
        sleep(2)  // preview
        snapshot("animation")
        save.tap()
        waitUntilSaved(save)
    }

    // MARK: - Steps

    /// Types a link into the app and waits for the grid.
    private func open(_ link: String, arguments: [String] = [], mayFail: Bool = false) -> XCUIElement {
        app.launchArguments = arguments
        app.launch()
        let field = app.textFields["link"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.tap()
        field.typeText(link + "\n")
        let save = app.buttons["save"]
        if !save.waitForExistence(timeout: 60) {
            snapshot("no grid")
            if !mayFail { XCTFail("The grid didn't open: \(shownTexts().joined(separator: " | "))") }
        }
        return save
    }

    /// The last few lines on the screen, such as why the grid didn't open.
    private func shownTexts() -> [String] {
        guard let screen = try? app.snapshot() else { return [] }
        var texts: [String] = []
        func look(at element: XCUIElementSnapshot) {
            if element.elementType == .staticText { texts.append(element.label) }
            for child in element.children { look(at: child) }
        }
        look(at: screen)
        return Array(texts.suffix(3))
    }

    /// 12 in "Save 12 to Photos".
    private func count(in label: String) -> Int {
        Int(label.split(separator: " ").dropFirst().first ?? "") ?? 0
    }

    /// Types a link to a post into the app and saves everything in it.
    private func save(_ count: Int, from link: String, quality: String? = nil, arguments: [String] = []) {
        app.launchArguments = arguments
        app.launch()
        snapshot("home")
        let field = app.textFields["link"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.tap()
        field.typeText(link + "\n")

        let save = app.buttons["save"]
        XCTAssertTrue(save.waitForExistence(timeout: 40), "The grid didn't open")
        XCTAssertEqual(save.label, "Save \(count) to Photos")
        sleep(4)  // previews
        snapshot("grid")
        if let quality {
            // Its label is "Video quality, Best (720p) · 16 MB", or the quality an earlier test
            // picked, which the app remembers.
            let menu = app.buttons["quality"]
            XCTAssertTrue(menu.waitForExistence(timeout: 10), "No menu with video qualities")
            menu.tap()
            sleep(1)
            snapshot("video qualities")
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", quality)).firstMatch.tap()
            sleep(1)
            snapshot("quality chosen")
        }
        save.tap()
        allowPhotos()
        waitUntilSaved(save)
    }

    private func hold(on address: String, quality: String? = nil) throws {
        try XCTSkipUnless(Self.extensionIsOn, "Scoop's Safari extension isn't on")
        openInSafari(address)
        let isX = address.contains("//x.com/")
        if isX { closePopUpOnX() }
        closeTip()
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
        for _ in 0..<5 where !isX {
            target = try firstPicture(in: page.snapshot())
            if target != nil { break }
            safari.swipeUp(velocity: .slow)
            sleep(1)
        }
        // X hides its pictures and videos from accessibility; the first one sits a third of the way down.
        let point = target.map { CGPoint(x: $0.midX, y: $0.midY) }
            ?? CGPoint(x: safari.frame.midX - 40, y: safari.frame.height * 0.4)
        press(point, seconds: 1.2)
        sleep(2)
        snapshot("after holding")

        // Pages can have a Save button of their own (Wikipedia does), so match Scoop's exact words.
        let save = page.buttons.matching(NSPredicate(format: "label MATCHES 'Save [0-9]+ to Photos'")).firstMatch
        // A video is looked up first, and the simulator can take 20 seconds to start Scoop's part of that.
        XCTAssertTrue(save.waitForExistence(timeout: 90), "Scoop's sheet didn't open")
        if let quality {
            let menu = page.descendants(matching: .any)
                .matching(NSPredicate(format: "value BEGINSWITH 'Best (' OR label BEGINSWITH 'Best ('")).firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 20), "No menu with video qualities")
            sleep(3)  // file sizes
            snapshot("video in the sheet")
            menu.tap()
            sleep(2)
            snapshot("video qualities in Safari")
            safari.descendants(matching: .any)
                .matching(NSPredicate(format: "label BEGINSWITH %@", quality)).firstMatch.tap()
            sleep(1)
            snapshot("quality chosen in Safari")
        }
        save.tap()
        snapshot("saving")
        // "Save 4…" becomes "Saving 1 of 4…", then "Saved"; the sheet closes itself if all went well.
        let button = page.buttons.matching(
            NSPredicate(format: "label MATCHES 'Save [0-9]+ to Photos|Saving [0-9]+ of .*|Saved|Try .*'")).firstMatch
        let deadline = Date().addingTimeInterval(180)
        // The Photos question comes once Scoop's part has started, which can take a while too.
        while button.exists, Date() < deadline { allowPhotos(within: 1) }
        let finished = !button.exists
        snapshot("after saving")
        XCTAssertTrue(finished, "The sheet didn't finish and close")
    }

    /// X covers the post with "See this post in the app" after a while. Closing that can reload the
    /// page, which brings it back, so this goes on until it stays away.
    private func closePopUpOnX() {
        let close = safari.webViews.buttons["Dismiss"].firstMatch
        for _ in 0..<6 {
            guard close.waitForExistence(timeout: 20) else { return }
            // It can be gone again by now, which snapshot() survives and tap() doesn't.
            if let shown = try? close.snapshot() {
                press(CGPoint(x: shown.frame.midX, y: shown.frame.midY), seconds: 0.1)
            }
            sleep(3)
        }
    }

    /// Safari explains its buttons on the first page it shows, and the next touch only closes that.
    private func closeTip() {
        let close = safari.otherElements["TipView"].buttons["Close"].firstMatch
        guard close.waitForExistence(timeout: 5), let shown = try? close.snapshot() else { return }
        press(CGPoint(x: shown.frame.midX, y: shown.frame.midY), seconds: 0.1)
        sleep(2)
    }

    private func press(_ point: CGPoint, seconds: TimeInterval, in other: XCUIApplication? = nil) {
        (other ?? safari).coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: point.x, dy: point.y))
            .press(forDuration: seconds)
    }

    private func openInSafari(_ address: String) {
        safari.terminate()
        // Safari's welcome cards can swallow the first link, so try again if it's on the start page.
        for _ in 0..<3 {
            XCUIDevice.shared.system.open(URL(string: address)!)
            XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 30))
            // Coming straight from Settings, Safari asks "Open this page in "Safari"?" first.
            let question = safari.descendants(matching: .any)
                .matching(NSPredicate(format: "label BEGINSWITH 'Open this page in'")).firstMatch
            if question.waitForExistence(timeout: 5) {
                snapshot("Safari asks to open the page")
                safari.buttons["Open"].firstMatch.tap()
            }
            sleep(8)
            dismiss(["Continue", "Not Now"])
            // The first page after installing can take a while to replace the start page.
            let startPage = safari.staticTexts["Privacy Report"].firstMatch
            for _ in 0..<15 where startPage.exists { sleep(2) }
            if !startPage.exists, !safari.buttons["VoiceSearchButton"].exists { break }
        }
    }

    private func dismiss(_ names: [String]) {
        for name in names {
            let button = safari.buttons[name].firstMatch
            guard button.exists, button.isHittable else { continue }
            button.tap()
            sleep(2)
        }
    }

    /// Picks Scoop in Safari's share sheet and returns the Save button of the grid that opens.
    private func shareToScoop() -> XCUIElement {
        let scoop = safari.cells["Scoop"].firstMatch
        // A tap on Share does nothing if Safari's menu is still opening, so it may take another.
        for _ in 0..<3 where !scoop.exists {
            openShareSheet()
            _ = scoop.waitForExistence(timeout: 40)
        }
        snapshot("share sheet")
        XCTAssertTrue(scoop.exists, "Scoop isn't in the share sheet")
        scoop.tap()
        let save = safari.buttons["save"]
        XCTAssertTrue(save.waitForExistence(timeout: 40), "The share button's grid didn't open")
        return save
    }

    /// Tapping the words next to a switch does nothing, so tap the switch itself.
    private func flip(_ row: XCUIElement) {
        row.switches.firstMatch.exists ? row.switches.firstMatch.tap() : row.tap()
    }

    private func openShareSheet() {
        let share = safari.buttons.matching(
            NSPredicate(format: "identifier == 'ShareButton' OR label == 'Share'")).firstMatch
        // Newer Safari keeps Share behind its "More" button.
        if !share.exists {
            safari.buttons["More"].firstMatch.tap()
            sleep(2)
            snapshot("Safari's More menu")
        }
        XCTAssertTrue(share.waitForExistence(timeout: 10), "No Share button in Safari")
        share.tap()
        sleep(3)
    }

    private func openRow(_ name: String, in settings: XCUIApplication) {
        let row = settings.staticTexts[name].firstMatch
        _ = row.waitForExistence(timeout: 15)
        let clearOfBars = settings.frame.insetBy(dx: 0, dy: 120)
        var last: CGRect?
        for _ in 0..<30 {
            sleep(1)
            let frame = (try? row.snapshot())?.frame
            if let frame, clearOfBars.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                // Two looks in the same place: the screen has stopped moving. (isHittable and tap()
                // fail the test if it hasn't.)
                if frame == last {
                    press(CGPoint(x: frame.midX, y: frame.midY), seconds: 0.1, in: settings)
                    sleep(2)
                    return
                }
            } else {
                settings.swipeUp(velocity: .slow)
            }
            last = frame
        }
        snapshot("no row called \(name)")
        XCTFail("No row called \(name)")
    }

    /// Answers the Photos question if it appears.
    private func allowPhotos(within seconds: TimeInterval = 6) {
        let allow = springboard.buttons.matching(
            NSPredicate(format: "label IN {'Allow', 'OK', 'Add Photos Only', 'Allow Full Access'}")).firstMatch
        if allow.waitForExistence(timeout: seconds) {
            snapshot("Photos question")
            allow.tap()
        }
    }

    /// The grid says "Saved 4 to Photos" and closes by itself, but only if nothing failed.
    private func waitUntilSaved(_ save: XCUIElement) {
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline {
            // With a video, iOS can ask about Photos only once it has downloaded.
            allowPhotos(within: 0)
            // Not save.label, which fails the test if the grid closes at that very moment.
            guard let label = (try? save.snapshot())?.label else { return }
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
