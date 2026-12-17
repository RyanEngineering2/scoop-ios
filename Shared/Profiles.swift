import WebKit

/// Someone's posts, read a batch at a time, newest first: an X account or a pixiv artist.
@MainActor
protocol ProfileReader: AnyObject {
    /// Who it is, as their folder in Files is called: "@NASA", "花月 (pixiv)".
    var account: String { get }
    /// Their profile. Downloads name it as where they come from.
    var page: URL { get }
    /// Whether another batch may come.
    var hasMore: Bool { get }
    /// Something worth telling, such as works that need a sign-in.
    var note: String? { get }
    /// The site whose sign-in would show more.
    var wantsSignIn: Site? { get }
    /// A web view that has to sit in a window to keep loading, or nil.
    var hiddenPage: WKWebView? { get }
    /// The next batch. The first call gets the newest.
    func next() async throws -> [Picture]
    func stop()
}

enum Profiles {
    enum ProfileError: LocalizedError {
        case nothing(String, signIn: Site?)

        var errorDescription: String? {
            switch self {
            case .nothing(let reason, _): reason
            }
        }
    }

    /// A reader if this is a link to someone's profile.
    @MainActor static func reader(for url: URL) -> ProfileReader? {
        if let handle = XPost.profileHandle(in: url) {
            return XProfile(handle: handle, cookies: SignIns.cookies(for: .x))
        }
        if let id = PixivWork.artistID(in: url) {
            return PixivProfile(artistID: id, cookies: SignIns.cookies(for: .pixiv))
        }
        return nil
    }
}

// MARK: - pixiv

/// pixiv lists all of an artist's works by number; each one is then looked up as a single work is.
@MainActor
final class PixivProfile: ProfileReader {
    private enum Outcome {
        case pictures([Picture])
        case restricted
        case animation
        case failed
    }

    /// Works looked up for each batch. A manga can have dozens of pages.
    private static let batch = 24

    private let artistID: String
    private let cookies: [HTTPCookie]
    /// The works not looked up yet, newest first. Nil until the list came.
    private var waiting: [String]?
    private var restricted = 0
    private var animations = 0
    private var failed = 0
    private(set) var account: String
    let hiddenPage: WKWebView? = nil

    init(artistID: String, cookies: [HTTPCookie]) {
        self.artistID = artistID
        self.cookies = cookies
        account = PixivWork.folderName(for: "artist \(artistID)")
    }

    var page: URL { URL(string: "https://www.pixiv.net/users/\(artistID)")! }
    var hasMore: Bool { waiting.map { !$0.isEmpty } ?? true }
    var wantsSignIn: Site? { restricted > 0 ? .pixiv : nil }

    var note: String? {
        var parts: [String] = []
        if restricted > 0 {
            let works = restricted == 1 ? "1 work is" : "\(restricted) works are"
            parts.append(cookies.isEmpty
                ? "\(works) only shown to people who are signed in, such as R-18 ones. Sign in to pixiv to include them."
                : "\(works) hidden even with your sign-in. For R-18 works, turn them on in pixiv's settings (Viewing restrictions).")
        }
        if animations > 0 {
            parts.append("\(animations == 1 ? "1 animation" : "\(animations) animations") didn't load as a GIF "
                + "and \(animations == 1 ? "was" : "were") left out.")
        }
        if failed > 0 {
            parts.append("\(failed == 1 ? "1 work" : "\(failed) works") didn't load.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    func next() async throws -> [Picture] {
        if waiting == nil {
            let (ids, name) = try await PixivWork.works(ofArtist: artistID, cookies: cookies)
            if let name { account = PixivWork.folderName(for: name) }
            guard !ids.isEmpty else {
                throw Profiles.ProfileError.nothing("This pixiv artist hasn't posted any illustrations or manga.", signIn: nil)
            }
            waiting = ids
        }
        let ids = Array((waiting ?? []).prefix(Self.batch))
        waiting?.removeFirst(ids.count)

        // Four at a time, kept in order.
        let cookies = self.cookies
        var outcomes = [Outcome?](repeating: nil, count: ids.count)
        await withTaskGroup(of: (Int, Outcome).self) { group in
            var started = 0
            for _ in 0..<min(4, ids.count) {
                let index = started
                group.addTask { (index, await Self.read(ids[index], cookies: cookies)) }
                started += 1
            }
            while let (index, outcome) = await group.next() {
                outcomes[index] = outcome
                guard started < ids.count else { continue }
                let next = started
                group.addTask { (next, await Self.read(ids[next], cookies: cookies)) }
                started += 1
            }
        }

        var pictures: [Picture] = []
        for outcome in outcomes {
            switch outcome {
            case .pictures(let some): pictures += some
            case .restricted: restricted += 1
            case .animation: animations += 1
            case .failed, nil: failed += 1
            }
        }
        return pictures
    }

    nonisolated private static func read(_ id: String, cookies: [HTTPCookie]) async -> Outcome {
        for attempt in 0..<2 {
            do {
                let found = try await PixivWork.lookUp(id: id, cookies: cookies, withArtist: false)
                // An animation whose frames pixiv didn't hand out: only its first frame came.
                if let first = found.pictures.first, first.animation == nil,
                   first.id.lastPathComponent.contains("_ugoira") { return .animation }
                return .pictures(found.pictures)
            } catch PixivWork.LookupError.unavailable {
                return .restricted
            } catch PixivWork.LookupError.stillUnavailable {
                return .restricted
            } catch {
                // Usually pixiv asking to slow down.
                if attempt == 0 { try? await Task.sleep(for: .seconds(2)) }
            }
        }
        return .failed
    }

    func stop() {}
}

// MARK: - X

/// Opens the profile on X's own website with the person's X sign-in, scrolls down its Media tab the
/// way a person would, and keeps the posts the website gets (see xpage.js). X's website only shows
/// the Media tab to people who are signed in; without, the profile shows a few of the newest posts.
///
/// The web view has to sit in a window (PickerView puts it behind the grid), or WebKit pauses the
/// page and nothing more loads.
@MainActor
final class XProfile: NSObject, ProfileReader, WKNavigationDelegate {
    private let handle: String
    private let cookies: [HTTPCookie]
    private let webView: WKWebView
    /// The posts already handed on.
    private var seen: Set<String> = []
    private var started = false
    private var failure: Error?
    /// Where X's website tried to take the page instead, if it did.
    private var wentTo: URL?
    private(set) var account: String
    private(set) var hasMore = true
    private(set) var note: String?

    init(handle: String, cookies: [HTTPCookie]) {
        self.handle = handle
        self.cookies = cookies
        account = "@\(handle)"
        webView = XPage.makeWebView()
        super.init()
        webView.navigationDelegate = self
    }

    var page: URL { URL(string: "https://x.com/\(handle)")! }
    var wantsSignIn: Site? { cookies.isEmpty ? .x : nil }
    var hiddenPage: WKWebView? { webView }

    func next() async throws -> [Picture] {
        if !started {
            started = true
            let store = webView.configuration.websiteDataStore.httpCookieStore
            for cookie in cookies { await store.setCookie(cookie) }
            let address = cookies.isEmpty ? "https://x.com/\(handle)" : "https://x.com/\(handle)/media"
            webView.load(URLRequest(url: URL(string: address)!, timeoutInterval: 20))
        } else {
            scrollDown()
        }

        let found = try await collect()
        if cookies.isEmpty {
            hasMore = false
            note = "X only shows a few of the newest posts to people who aren't signed in. Sign in to X to get them all."
        } else if found.isEmpty {
            hasMore = false
            note = "No more posts came from X. That may be all of them, or X may be limiting how much it shows "
                + "for now: try again later."
        }
        if found.isEmpty && seen.isEmpty {
            var reason = cookies.isEmpty
                ? "X didn't show any posts from \(account) to Scoop. Sign in to X to see the whole profile."
                : "No posts with pictures or videos came from \(account). The account may be private or not exist, "
                    + "or X may be limiting how much it shows for now."
            if cookies.isEmpty, let wentTo, Self.isSignIn(wentTo.path) {
                reason = "X only shows \(account)'s posts to people who are signed in. Sign in to X to see them."
            }
            if UserDefaults.standard.bool(forKey: "ScoopDebug") { reason += await whatHappened() }
            throw Profiles.ProfileError.nothing(reason, signIn: .x)
        }
        return found
    }

    /// Waits for posts to arrive: about 24 pictures' worth, or until X goes quiet.
    private func collect() async throws -> [Picture] {
        var found: [Picture] = []
        var quiet = 0
        for _ in 0..<80 {
            try await Task.sleep(for: .milliseconds(500))
            if let failure { throw failure }
            if !cookies.isEmpty, Self.isSignIn(webView.url?.path ?? "") { throw XPost.LookupError.signInExpired }
            let new = await take()
            found += new
            if !new.isEmpty { quiet = 0 } else if !webView.isLoading { quiet += 1 }
            if found.count >= 24 && quiet >= 2 { break }
            if !found.isEmpty && quiet >= 6 { break }
            if quiet >= 20 { break }
            // X loads older posts as the page nears its end. Nudge it now and then.
            if !cookies.isEmpty && quiet > 0 && quiet % 4 == 0 { scrollDown() }
        }
        return found
    }

    /// The account's posts that arrived since last time, newest first.
    private func take() async -> [Picture] {
        let text = try? await webView.callAsyncJavaScript(
            "return window.scoopXPage ? window.scoopXPage.take(handle) : null",
            arguments: ["handle": handle], in: nil, contentWorld: .page) as? String
        guard let text, let posts = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]]
        else { return [] }
        var pictures: [Picture] = []
        for post in posts {
            guard let read = XPost.ownPictures(fromWebsite: post), seen.insert(read.id).inserted else { continue }
            if let account = read.account { self.account = account }
            pictures += read.pictures
        }
        return pictures
    }

    private func scrollDown() {
        webView.evaluateJavaScript(
            "window.scrollBy(0, -600); setTimeout(() => window.scrollTo(0, document.documentElement.scrollHeight), 250); 0")
    }

    /// For the simulator tests: what the hidden page shows, to tell why nothing came.
    private func whatHappened() async -> String {
        let page = try? await webView.callAsyncJavaScript(
            "return [window.scoopXPage ? window.scoopXPage.count() : -1, document.title, "
                + "(document.body ? document.body.innerText : '').slice(0, 200)]",
            arguments: [:], in: nil, contentWorld: .page) as? [Any]
        return " [Test: at \(webView.url?.absoluteString ?? "nothing"), X tried \(wentTo?.absoluteString ?? "nothing"), "
            + "loading \(webView.isLoading), page \(page.map { "\($0)" } ?? "didn't answer")]"
    }

    private static func isSignIn(_ path: String) -> Bool {
        let path = path.lowercased()
        return ["/login", "/i/flow/login", "/i/jf/onboarding", "/i/flow/signup"].contains { path.hasPrefix($0) }
    }

    /// A page of this profile: x.com/NASA, x.com/NASA/media…
    private func isProfile(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(),
              ["x.com", "twitter.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return false }
        return url.pathComponents.dropFirst().first?.lowercased() == handle.lowercased()
    }

    func stop() {
        webView.stopLoading()
    }

    /// X's website may send people on to its sign-in page, or elsewhere, which would lose the posts
    /// the profile already brought. The page stays on the profile.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard navigationAction.targetFrame?.isMainFrame == true, let url = navigationAction.request.url,
              url.scheme != "about", !isProfile(url) else { return .allow }
        wentTo = url
        if !cookies.isEmpty && Self.isSignIn(url.path) { failure = XPost.LookupError.signInExpired }
        return .cancel
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // Stopped on purpose, or by Scoop staying on the profile (see above).
        guard (error as? URLError)?.code != .cancelled, wentTo == nil else { return }
        failure = error
    }
}
